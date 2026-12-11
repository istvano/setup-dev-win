Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The declared Claude Code managed policy and its validation. Pure: the declared file is read,
# never written, and nothing touches Program Files.
BeforeDiscovery {
    . (Join-Path $PSScriptRoot 'McpCases.ps1')
    $script:RefusedCases = Get-McpRefusedCase
    $script:AcceptedCases = Get-McpAcceptedCase
}

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/ClaudePolicy.psm1') -Force
    $script:Declared = Join-Path $script:Root 'mcp/managed-settings.json'
    function script:Get-FreshPolicy {
        Read-ClaudePolicy -Path $script:Declared
    }
    function script:Get-TestSha {
        # The lowercase hex sha256 of a file's bytes, as both sides of the elevation compute it.
        param([Parameter(Mandatory)][string]$Path)
        [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.IO.File]::ReadAllBytes($Path))).ToLowerInvariant()
    }
    function script:New-TestSecurity {
        # An in-memory security descriptor: -Owner a SID, -Rule a list of
        # @{ Sid; Rights; Type (Allow|Deny); InheritOnly }. Nothing on disk is read or changed.
        param(
            [ValidateSet('Directory', 'File')][string]$Kind = 'Directory',
            [string]$Owner = '',
            [object[]]$Rule = @()
        )
        Add-Type -AssemblyName 'System.Security.AccessControl', 'System.IO.FileSystem.AccessControl', 'System.Security.Principal.Windows'
        $security = if ($Kind -eq 'File') { [System.Security.AccessControl.FileSecurity]::new() } else { [System.Security.AccessControl.DirectorySecurity]::new() }
        if ($Owner) { $security.SetOwner([System.Security.Principal.SecurityIdentifier]::new($Owner)) }
        foreach ($r in $Rule) {
            $inherit = [System.Security.AccessControl.InheritanceFlags]::None
            $propagate = [System.Security.AccessControl.PropagationFlags]::None
            if ($r.ContainsKey('InheritOnly') -and $r.InheritOnly) {
                $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
                $propagate = [System.Security.AccessControl.PropagationFlags]::InheritOnly
            }
            $type = if ($r.ContainsKey('Type')) { [System.Security.AccessControl.AccessControlType]$r.Type } else { [System.Security.AccessControl.AccessControlType]::Allow }
            $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                    [System.Security.Principal.SecurityIdentifier]::new($r.Sid), [System.Security.AccessControl.FileSystemRights]$r.Rights, $inherit, $propagate, $type))
        }
        $security
    }
    $script:SidSystem = 'S-1-5-18'
    $script:SidAdmins = 'S-1-5-32-544'
    $script:SidUsers = 'S-1-5-32-545'
    $script:SidEveryone = 'S-1-1-0'
    $script:SidTrustedInstaller = 'S-1-5-80-956008885-3425870976-2464573445-421718599-2238075698'
    function script:New-CleanDirectorySecurity {
        # What a directory under Program Files inherits: only SYSTEM, Administrators and
        # TrustedInstaller may write; Users read; CREATOR OWNER is inherit-only.
        New-TestSecurity -Owner $script:SidAdmins -Rule @(
            @{ Sid = $script:SidSystem; Rights = 'FullControl' }
            @{ Sid = $script:SidAdmins; Rights = 'FullControl' }
            @{ Sid = $script:SidTrustedInstaller; Rights = 'FullControl' }
            @{ Sid = $script:SidUsers; Rights = 'ReadAndExecute' }
            @{ Sid = 'S-1-3-0'; Rights = 'FullControl'; InheritOnly = $true }
        )
    }
    # The 19 servers, as URL or command with the package version left out: the versions are
    # read from mcp/catalogue.json, so repinning a server does not break this file.
    $script:ExpectedShapes = @(
        'npx -y @upstash/context7-mcp', 'uvx mcp-server-fetch', 'uvx mcp-server-git',
        'npx -y @modelcontextprotocol/server-sequential-thinking', 'https://mcp.atlassian.com/v2/mcp',
        'npx -y slack-mcp-server', 'https://mcp.context7.com/mcp',
        'https://mcp.context7.com/mcp?client=claude-code-plugin', 'npx chrome-devtools-mcp',
        'npx -y @playwright/mcp', 'https://api.githubcopilot.com/mcp/', 'https://gmailmcp.googleapis.com/mcp/v1',
        'https://calendarmcp.googleapis.com/mcp/v1', 'https://drivemcp.googleapis.com/mcp/v1',
        'https://docsmcp.googleapis.com/mcp/v1', 'https://sheetsmcp.googleapis.com/mcp/v1',
        'https://slidesmcp.googleapis.com/mcp/v1', 'https://mcp.excalidraw.com/mcp', 'https://api.anthropic.com/v1/pages/mcp')
    function script:Get-EntryShape {
        # An entry's URL, or its command with the version after the last '@' of the spec removed.
        param([Parameter(Mandatory)][hashtable]$Entry)
        if ($Entry.ContainsKey('serverUrl')) { return $Entry.serverUrl }
        $command = @($Entry.serverCommand)
        $command[-1] = $command[-1] -replace '(?<=.)@[^@/]+\z', ''
        $command -join ' '
    }
    $catalogueText = [System.IO.File]::ReadAllText((Join-Path (Join-Path $script:Root 'mcp') 'catalogue.json'))
    $script:ExpectedEntries = @(
        foreach ($server in (ConvertFrom-Json -InputObject $catalogueText -AsHashtable -NoEnumerate)) {
            if ($server.ContainsKey('url')) {
                @{ serverUrl = $server['url'] }
            }
            else {
                @{ serverCommand = @($server['command']) }
            }
        }
    )
}

Describe 'Get-ClaudePolicyDeclaredPath' {
    It 'is mcp/managed-settings.json in the repository and exists' {
        $path = Get-ClaudePolicyDeclaredPath
        $path | Should-Be (Join-Path (Join-Path $script:Root 'mcp') 'managed-settings.json')
        Test-Path -LiteralPath $path -PathType Leaf | Should-BeTrue
    }
}

Describe 'the declared policy file' {
    It 'has exactly the four keys, in order' {
        $json = Get-Content -LiteralPath $script:Declared -Raw | ConvertFrom-Json
        @($json.PSObject.Properties.Name) | Should-BeCollection @(
            'allowManagedMcpServersOnly', 'allowedMcpServers', 'deniedMcpServers', 'wslInheritsWindowsSettings')
    }

    It 'allows exactly the 19 catalogue entries, in order' {
        $json = Get-Content -LiteralPath $script:Declared -Raw | ConvertFrom-Json
        $entries = @($json.allowedMcpServers)
        $script:ExpectedEntries.Count | Should-Be 19
        @($script:ExpectedEntries | ForEach-Object { Get-EntryShape -Entry $_ }) | Should-BeCollection $script:ExpectedShapes
        $entries.Count | Should-Be $script:ExpectedEntries.Count
        for ($i = 0; $i -lt $script:ExpectedEntries.Count; $i++) {
            $key = @($script:ExpectedEntries[$i].Keys)[0]
            @($entries[$i].PSObject.Properties.Name) | Should-BeCollection @($key)
            if ($key -eq 'serverUrl') {
                $entries[$i].serverUrl | Should-Be $script:ExpectedEntries[$i].serverUrl
            }
            else {
                @($entries[$i].serverCommand) | Should-BeCollection $script:ExpectedEntries[$i].serverCommand
            }
        }
    }

    It 'is LF with a trailing newline' {
        $raw = [System.IO.File]::ReadAllText($script:Declared)
        $raw.Contains("`r") | Should-BeFalse
        $raw.EndsWith("`n") | Should-BeTrue
    }

    It 'has no problems' {
        $problems = @(Test-ClaudePolicyCatalogue -Policy (Get-FreshPolicy))
        ($problems -join '; ') | Should-Be ''
    }
}

Describe 'Test-ClaudePolicyCatalogue' {
    It 'names a serverName entry' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverName = 'github' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*serverName*'
    }

    It 'names an unknown key in an entry' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ unknownKey = 'x' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*unknownKey*'
    }

    It 'names an unknown top-level key' {
        $policy = Get-FreshPolicy
        $policy['surprise'] = $true
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*surprise*'
    }

    It 'names an entry with two keys' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('uvx', 'tool@1.0.0'); serverUrl = 'https://example.com/mcp' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*exactly one key*'
    }

    It 'names a wildcard host in a serverUrl' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverUrl = 'https://*.atlassian.com/*' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*wildcard*'
    }

    It 'names a wildcard path in a serverUrl' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverUrl = 'https://mcp.atlassian.com/*' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*wildcard*'
    }

    It 'names an http serverUrl' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverUrl = 'http://mcp.atlassian.com/v2/mcp' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*https://*'
    }

    It 'names an @latest package spec' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', 'some-tool@latest') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*some-tool@latest*'
    }

    It 'names an unversioned package spec after npx -y' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', 'foo') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*foo*'
    }

    It 'accepts a scoped package that carries a version' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', '@scope/name@1.2.3') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        ($problems -join '; ') | Should-Be ''
    }

    It 'names a scoped package without a version' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', '@scope/name') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*@scope/name*'
    }

    It 'names a missing wslInheritsWindowsSettings' {
        $policy = Get-FreshPolicy
        $policy.Remove('wslInheritsWindowsSettings')
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*wslInheritsWindowsSettings*'
    }

    It 'names allowManagedMcpServersOnly set to true (ADR-035)' {
        $policy = Get-FreshPolicy
        $policy.allowManagedMcpServersOnly = $true
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*allowManagedMcpServersOnly must be false*'
    }

    It 'names a missing allowManagedMcpServersOnly' {
        $policy = Get-FreshPolicy
        $policy.Remove('allowManagedMcpServersOnly')
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*allowManagedMcpServersOnly is missing; it must be false*'
    }

    It 'names deniedMcpServers that is <Name>, not a list' -ForEach @(
        @{ Name = 'null'; Kind = 'null' }
        @{ Name = 'a string'; Kind = 'string' }
        @{ Name = 'an object'; Kind = 'object' }
    ) {
        $policy = Get-FreshPolicy
        $policy['deniedMcpServers'] = switch ($Kind) {
            'null' { $null }
            'string' { 'github' }
            default { @{ serverName = 'github' } }
        }
        $policy.ContainsKey('deniedMcpServers') | Should-BeTrue
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems | Should-BeCollection @('deniedMcpServers must be a list (a JSON array).')
    }

    It 'refuses <Name> (<Kind>), as the catalogue does: one set of rules' -ForEach $script:RefusedCases {
        $policy = Get-FreshPolicy
        $key = if ($Kind -eq 'url') { 'serverUrl' } else { 'serverCommand' }
        $policy.allowedMcpServers += @{ $key = $Value }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-BeGreaterThan 0
        ($problems -join '; ') | Should-BeLikeString "*$Reason*"
        $problems[0] | Should-BeLikeString 'allowedMcpServers`[19`] *'
    }

    It 'accepts <Name> (<Kind>), as the catalogue does' -ForEach $script:AcceptedCases {
        $policy = Get-FreshPolicy
        $key = if ($Kind -eq 'url') { 'serverUrl' } else { 'serverCommand' }
        $policy.allowedMcpServers += @{ $key = $Value }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        ($problems -join '; ') | Should-Be ''
    }

    It 'refuses a loopback http serverUrl: the installed policy is https only' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverUrl = 'http://127.0.0.1:5055/mcp' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*https://*'
    }

    It 'names a key that differs only in case as unknown' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ ServerURL = 'https://mcp.atlassian.com/v2/mcp' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*unknown key ServerURL*'
    }

    It 'accepts deniedMcpServers as an empty list' {
        $policy = Get-FreshPolicy
        $policy['deniedMcpServers'] = @()
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        ($problems -join '; ') | Should-Be ''
    }
}

Describe 'Read-ClaudePolicy' {
    BeforeEach {
        $script:Dir = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
    }

    AfterEach {
        Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'returns the declared file as a hashtable' {
        (Get-FreshPolicy) | Should-HaveType ([hashtable])
    }

    It 'throws on a missing file' {
        { Read-ClaudePolicy -Path (Join-Path $script:Dir 'absent.json') } | Should-Throw
    }

    It 'throws on invalid JSON' {
        $path = Join-Path $script:Dir 'bad.json'
        Set-Content -LiteralPath $path -Value '{ not json'
        { Read-ClaudePolicy -Path $path } | Should-Throw
    }

    It 'throws on a JSON array' {
        $path = Join-Path $script:Dir 'array.json'
        Set-Content -LiteralPath $path -Value '[1, 2]'
        { Read-ClaudePolicy -Path $path } | Should-Throw '*object*'
    }
}

Describe 'Get-ClaudePolicyTargetPath' {
    BeforeEach { $script:SavedProgramFiles = $env:ProgramFiles }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'is ClaudeCode\managed-settings.json under ProgramFiles' {
        $env:ProgramFiles = Join-Path $TestDrive 'pf'
        $expected = Join-Path (Join-Path (Join-Path $TestDrive 'pf') 'ClaudeCode') 'managed-settings.json'
        Get-ClaudePolicyTargetPath | Should-Be $expected
    }

    It 'throws when ProgramFiles is not set' {
        Remove-Item Env:\ProgramFiles -ErrorAction SilentlyContinue
        { Get-ClaudePolicyTargetPath } | Should-Throw -ExceptionMessage '*ProgramFiles*'
    }
}

Describe 'Get-ClaudePolicyState' {
    BeforeAll {
        # The declared policy with its keys in another order, CRLF line endings and extra
        # indentation: the same parsed JSON, different bytes.
        function script:Get-ReorderedPolicyText {
            $policy = Read-ClaudePolicy -Path $script:Declared
            $ordered = [ordered]@{}
            foreach ($key in @($policy.Keys | Sort-Object -Descending)) { $ordered[$key] = $policy[$key] }
            (ConvertTo-Json -InputObject $ordered -Depth 10) -replace '\r?\n', "`r`n    "
        }
        function script:Write-Target {
            param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
            $directory = Split-Path -Parent $script:Target
            if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory | Out-Null }
            [System.IO.File]::WriteAllText($script:Target, $Text)
        }
    }

    BeforeEach {
        $script:Target = Join-Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) 'managed-settings.json'
        $target = $script:Target
        Mock -ModuleName ClaudePolicy Get-ClaudePolicyTargetPath ({ $target }.GetNewClosure())
    }

    It 'is absent when there is no target file' {
        Get-ClaudePolicyState | Should-Be 'absent'
    }

    It 'matches a byte copy of the declared file' {
        Write-Target -Text ([System.IO.File]::ReadAllText($script:Declared))
        Get-ClaudePolicyState | Should-Be 'matches'
    }

    It 'matches when only key order and whitespace differ' {
        $text = Get-ReorderedPolicyText
        # Not vacuous: the bytes differ and the first key is another one.
        $text | Should-NotBe ([System.IO.File]::ReadAllText($script:Declared))
        $text | Should-MatchString '^\{\s*"wslInheritsWindowsSettings"'
        Write-Target -Text $text
        Get-ClaudePolicyState | Should-Be 'matches'
    }

    It 'differs when one pinned version differs' {
        $declared = [System.IO.File]::ReadAllText($script:Declared)
        $spec = @($script:ExpectedEntries[0].serverCommand)[-1]
        $text = $declared.Replace("`"$spec`"", "`"${spec}0`"")
        $text | Should-NotBe $declared
        Write-Target -Text $text
        Get-ClaudePolicyState | Should-Be 'differs'
    }

    It 'differs when an entry is missing' {
        $policy = Read-ClaudePolicy -Path $script:Declared
        $policy['allowedMcpServers'] = @($policy['allowedMcpServers'] | Select-Object -First 5)
        Write-Target -Text (ConvertTo-Json -InputObject $policy -Depth 10)
        Get-ClaudePolicyState | Should-Be 'differs'
    }

    It 'differs when the target has an extra key' {
        $policy = Read-ClaudePolicy -Path $script:Declared
        $policy['operatorKey'] = $true
        Write-Target -Text (ConvertTo-Json -InputObject $policy -Depth 10)
        Get-ClaudePolicyState | Should-Be 'differs'
    }

    It 'is unreadable when the target is <Name>' -ForEach @(
        @{ Name = 'invalid JSON'; Text = '{ not json' }
        @{ Name = 'a JSON array'; Text = '[1, 2]' }
        @{ Name = 'empty'; Text = '' }
    ) {
        Write-Target -Text $Text
        Get-ClaudePolicyState | Should-Be 'unreadable'
    }
}

Describe 'Get-ClaudePolicyLatestBackup' {
    # ProgramFiles points at TestDrive in this process, so the real Program Files is never read.
    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $env:ProgramFiles = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:PolicyDir = Join-Path $env:ProgramFiles 'ClaudeCode'
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'is empty when the policy directory does not exist' {
        Get-ClaudePolicyLatestBackup | Should-Be ''
    }

    It 'is empty when the directory holds no backup' {
        New-Item -ItemType Directory -Path $script:PolicyDir | Out-Null
        Set-Content -LiteralPath (Join-Path $script:PolicyDir 'managed-settings.json') -Value '{}'
        Set-Content -LiteralPath (Join-Path $script:PolicyDir 'managed-settings.json.backup.notes') -Value 'x'
        Get-ClaudePolicyLatestBackup | Should-Be ''
    }

    It 'is the full path of the backup with the newest stamp, whatever the file times say' {
        New-Item -ItemType Directory -Path $script:PolicyDir | Out-Null
        foreach ($stamp in '20261129T100000000Z', '20261129T120000123Z', '20261129T110000000Z') {
            Set-Content -LiteralPath (Join-Path $script:PolicyDir "managed-settings.json.backup.$stamp") -Value $stamp
        }
        # A backup is a copy, which keeps the original's write time, so time cannot order them.
        (Get-Item -LiteralPath (Join-Path $script:PolicyDir 'managed-settings.json.backup.20261129T100000000Z')).LastWriteTime = (Get-Date).AddDays(1)
        Set-Content -LiteralPath (Join-Path $script:PolicyDir 'managed-settings.json.backup.zzz') -Value 'not a stamp'
        Get-ClaudePolicyLatestBackup | Should-Be (Join-Path $script:PolicyDir 'managed-settings.json.backup.20261129T120000123Z')
    }
}

Describe 'ConvertTo-ClaudePolicyCanonicalJson' {
    It 'sorts keys recursively and keeps array order, single-element arrays and null' {
        $value = ConvertFrom-Json -InputObject '{"b":{"d":true,"c":null},"a":["y","x"],"e":[1],"f":[]}' -AsHashtable -NoEnumerate
        InModuleScope ClaudePolicy -Parameters @{ Value = $value } {
            ConvertTo-ClaudePolicyCanonicalJson -Value $Value
        } | Should-Be '{"a":["y","x"],"b":{"c":null,"d":true},"e":[1],"f":[]}'
    }
}

Describe 'Set-ClaudePolicy.ps1' {
    BeforeAll {
        $script:ElevatedScript = Join-Path $script:Root 'script/elevated/Set-ClaudePolicy.ps1'
        $script:DeclaredText = [System.IO.File]::ReadAllText($script:Declared)
        $script:DeclaredSha = Get-TestSha -Path $script:Declared
        $env:SETUP_DEV_WIN_NO_MAIN = '1'
        . $script:ElevatedScript
    }
    AfterAll { Remove-Item Env:\SETUP_DEV_WIN_NO_MAIN -ErrorAction SilentlyContinue }

    BeforeEach {
        # The dot-sourced script reads the log path; the target path comes from a function
        # that is mocked here, so nothing is ever written under Program Files. ProgramFiles
        # also points at TestDrive, in case a later edit builds the target inline.
        $script:SavedProgramFiles = $env:ProgramFiles
        $env:ProgramFiles = Join-Path $TestDrive 'pf-writer'
        $script:ElevatedLogPath = Join-Path $TestDrive "elevated-$([guid]::NewGuid().ToString('N')).log"
        $script:PolicyDir = Join-Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) 'ClaudeCode'
        $script:PolicyTarget = Join-Path $script:PolicyDir 'managed-settings.json'
        $target = $script:PolicyTarget
        Mock Get-PolicyTargetPath ({ $target }.GetNewClosure())
        Mock Write-Host {}
        # A TestDrive directory grants the test's own user write access, which the real check
        # refuses; the ACL is read from this in-memory one instead (the refusal has its own test).
        Mock Get-PolicyPathSecurity { New-CleanDirectorySecurity }
        $script:SavedLocalAppData = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive "lad-$([guid]::NewGuid().ToString('N'))"
        $script:DropInSource = Join-Path (Join-Path $env:LOCALAPPDATA 'setup-dev-win') '50-local.json'
        $script:DropInTarget = Join-Path (Join-Path $script:PolicyDir 'managed-settings.d') '50-local.json'
        $script:SuspendedDir = Join-Path $script:PolicyDir 'suspended'
        function script:Get-PolicyDirName {
            @(Get-ChildItem -LiteralPath $script:PolicyDir -Force | ForEach-Object Name | Sort-Object)
        }
        function script:Write-ExistingTarget {
            param([Parameter(Mandatory)][string]$Text)
            New-Item -ItemType Directory -Path $script:PolicyDir -Force | Out-Null
            [System.IO.File]::WriteAllText($script:PolicyTarget, $Text)
        }
    }
    AfterEach {
        $env:ProgramFiles = $script:SavedProgramFiles
        $env:LOCALAPPDATA = $script:SavedLocalAppData
    }

    It 'refuses a -Source that is a copy of the declared file elsewhere, and writes nothing' {
        $copy = Join-Path $TestDrive "copy-$([guid]::NewGuid().ToString('N')).json"
        Copy-Item -LiteralPath $script:Declared -Destination $copy
        Invoke-ElevatedMain -Source $copy -SourceSha256 (Get-TestSha -Path $copy) | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] Refusing -Source*'
    }

    It 'refuses an empty -Source' {
        Invoke-ElevatedMain -Source '' | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
    }

    It 'accepts the declared path <Name>' -ForEach @(
        @{ Name = 'spelled in upper case'; Kind = 'upper' }
        @{ Name = 'reached through ..'; Kind = 'dotdot' }
    ) {
        $source = if ($Kind -eq 'upper') { $script:Declared.ToUpperInvariant() } else { Join-Path $script:Root 'mcp/../mcp/managed-settings.json' }
        Invoke-ElevatedMain -Source $source -SourceSha256 $script:DeclaredSha | Should-Be 0
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
    }

    It 'refuses a declared file that is <Name>, and writes nothing' -ForEach @(
        @{ Name = 'invalid JSON'; Text = '{ not json' }
        @{ Name = 'a JSON array'; Text = '[1, 2]' }
        @{ Name = 'empty'; Text = '' }
    ) {
        $bad = Join-Path $TestDrive "declared-$([guid]::NewGuid().ToString('N')).json"
        [System.IO.File]::WriteAllText($bad, $Text)
        Mock Get-PolicyDeclaredPath ({ $bad }.GetNewClosure())
        Invoke-ElevatedMain -Source $bad -SourceSha256 (Get-TestSha -Path $bad) | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *not a JSON object*'
    }

    It 'refuses a declared file that is a reparse point (a symbolic link), and writes nothing' {
        $id = [guid]::NewGuid().ToString('N')
        $real = Join-Path $TestDrive "real-$id.json"
        Copy-Item -LiteralPath $script:Declared -Destination $real
        $link = Join-Path $TestDrive "link-$id.json"
        try { New-Item -ItemType SymbolicLink -Path $link -Target $real -ErrorAction Stop | Out-Null }
        catch {
            # Creating a symbolic link needs admin or Developer Mode on Windows. CI has both, so
            # there the test must run; elsewhere it is skipped with the reason.
            if ($env:CI -eq 'true') { throw }
            Set-ItResult -Skipped -Because "cannot create a symbolic link here: $($_.Exception.Message)"
            return
        }
        (Get-Item -LiteralPath $link -Force).Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint) | Should-BeTrue
        Mock Get-PolicyDeclaredPath ({ $link }.GetNewClosure())
        Invoke-ElevatedMain -Source $link -SourceSha256 (Get-TestSha -Path $real) | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *reparse point*'
    }

    It 'refuses a declared file that is missing' {
        $missing = Join-Path $TestDrive "missing-$([guid]::NewGuid().ToString('N')).json"
        Mock Get-PolicyDeclaredPath ({ $missing }.GetNewClosure())
        Invoke-ElevatedMain -Source $missing -SourceSha256 ('0' * 64) | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
    }

    It 'an absent target: creates the directory and writes through a temp file in it' {
        $script:Moves = [System.Collections.Generic.List[hashtable]]::new()
        Mock Move-PolicyFile {
            $script:Moves.Add(@{ Path = $Path; Destination = $Destination })
            [System.IO.File]::Move($Path, $Destination, $true)
        }
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 0
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
        $script:Moves.Count | Should-Be 1
        Split-Path -Parent $script:Moves[0].Path | Should-Be $script:PolicyDir
        $script:Moves[0].Path | Should-NotBe $script:PolicyTarget
        $script:Moves[0].Destination | Should-Be $script:PolicyTarget
        Get-PolicyDirName | Should-BeCollection @('managed-settings.json')
    }

    It 'a different target: backs up the original content, then writes the declared file' {
        $original = '{ "allowManagedMcpServersOnly": false, "operator": "hand-written" }'
        Write-ExistingTarget -Text $original
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 0
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
        $names = Get-PolicyDirName
        $names.Count | Should-Be 2
        $names[0] | Should-Be 'managed-settings.json'
        $names[1] | Should-MatchString '^managed-settings\.json\.backup\.\d{8}T\d{9}Z$'
        [System.IO.File]::ReadAllText((Join-Path $script:PolicyDir $names[1])) | Should-Be $original
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString "*``[warn``] *$($names[1])*"
    }

    It 'a target that is not valid JSON: backs it up, then writes the declared file' {
        Write-ExistingTarget -Text '{ not json'
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 0
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
        $names = Get-PolicyDirName
        $names.Count | Should-Be 2
        [System.IO.File]::ReadAllText((Join-Path $script:PolicyDir $names[1])) | Should-Be '{ not json'
    }

    It 'an equal target (other key order and whitespace): no write, no backup, exit 0' {
        $policy = ConvertFrom-Json -InputObject $script:DeclaredText -AsHashtable -NoEnumerate
        $ordered = [ordered]@{}
        foreach ($key in @($policy.Keys | Sort-Object -Descending)) { $ordered[$key] = $policy[$key] }
        $text = (ConvertTo-Json -InputObject $ordered -Depth 10) -replace '\r?\n', "`r`n  "
        $text | Should-NotBe $script:DeclaredText
        Write-ExistingTarget -Text $text
        Mock Move-PolicyFile {}
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 0
        Should-NotInvoke Move-PolicyFile
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $text
        Get-PolicyDirName | Should-BeCollection @('managed-settings.json')
    }

    It 'a write failure exits 1, logs [fail], and leaves no temp file' {
        Mock Move-PolicyFile { throw 'Access to the path is denied.' }
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 1
        Test-Path -LiteralPath $script:PolicyTarget | Should-BeFalse
        Get-PolicyDirName | Should-BeCollection @()
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *Access to the path is denied*'
    }

    It 'a staged write that fails part way exits 1 and leaves no .new behind' {
        Mock Write-PolicyStaged {
            [System.IO.File]::WriteAllText("$Path.new", '{ "partial')
            throw 'There is not enough space on the disk.'
        }
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 1
        Test-Path -LiteralPath "$($script:PolicyTarget).new" | Should-BeFalse
        Test-Path -LiteralPath $script:PolicyTarget | Should-BeFalse
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *not enough space*'
    }

    It 'a failed replace keeps the original target and its backup' {
        Write-ExistingTarget -Text '{ "operator": "hand-written" }'
        Mock Move-PolicyFile { throw 'The process cannot access the file.' }
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 1
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be '{ "operator": "hand-written" }'
        $names = Get-PolicyDirName
        $names.Count | Should-Be 2
        $names[1] | Should-MatchString '^managed-settings\.json\.backup\.\d{8}T\d{9}Z$'
    }

    It 'never overwrites an existing backup: exits 1 and keeps both files' {
        Write-ExistingTarget -Text '{ "operator": "hand-written" }'
        Mock Get-PolicyBackupStamp { '20261129T120000000Z' }
        $backup = "$($script:PolicyTarget).backup.20261129T120000000Z"
        [System.IO.File]::WriteAllText($backup, 'earlier backup')
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 1
        [System.IO.File]::ReadAllText($backup) | Should-Be 'earlier backup'
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be '{ "operator": "hand-written" }'
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *'
    }

    It 'a file where the directory should be exits 1 and logs [fail]' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:PolicyDir) | Out-Null
        [System.IO.File]::WriteAllText($script:PolicyDir, 'not a directory')
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 1
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *'
    }

    It 'refuses a -SourceSha256 that is not the declared bytes'' sha256 (<Name>), and writes nothing' -ForEach @(
        @{ Name = 'missing'; Sha = '' }
        @{ Name = 'another file''s'; Sha = ('0' * 64) }
        @{ Name = 'upper case'; Sha = 'UPPER' }
    ) {
        $sha = if ($Sha -eq 'UPPER') { $script:DeclaredSha.ToUpperInvariant() } else { $Sha }
        Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $sha | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
    }

    Context 'the machine-local drop-in' {
        BeforeEach {
            # A render as Install-ClaudePolicy writes it: one command and one loopback URL.
            $script:DropInText = "{`n  `"allowedMcpServers`": [`n    { `"serverCommand`": [`"uvx`", `"local-tool@1.0.0`"] },`n    { `"serverUrl`": `"http://127.0.0.1:5055/mcp`" }`n  ]`n}`n"
            New-Item -ItemType Directory -Path (Split-Path -Parent $script:DropInSource) -Force | Out-Null
            [System.IO.File]::WriteAllText($script:DropInSource, $script:DropInText)
            $script:DropInSha = Get-TestSha -Path $script:DropInSource
            function script:Invoke-WithDropIn {
                param([string]$Path = $script:DropInSource, [string]$Sha = $script:DropInSha)
                Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha -DropInSource $Path -DropInSha256 $Sha
            }
            function script:Write-Installed {
                # An installed policy and drop-in, so a refusal can be shown to leave them alone.
                New-Item -ItemType Directory -Path (Split-Path -Parent $script:DropInTarget) -Force | Out-Null
                [System.IO.File]::WriteAllText($script:PolicyTarget, '{ "operator": "installed" }')
                [System.IO.File]::WriteAllText($script:DropInTarget, '{ "allowedMcpServers": [] }')
            }
            function script:Assert-Untouched {
                [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be '{ "operator": "installed" }'
                [System.IO.File]::ReadAllText($script:DropInTarget) | Should-Be '{ "allowedMcpServers": [] }'
                @(Get-ChildItem -LiteralPath $script:PolicyDir -Recurse -Force -File | ForEach-Object Name | Sort-Object) |
                    Should-BeCollection @('50-local.json', 'managed-settings.json')
            }
        }

        It 'installs the drop-in from the allowed path, byte for byte, and leaves no .new' {
            Invoke-WithDropIn | Should-Be 0
            [System.IO.File]::ReadAllText($script:DropInTarget) | Should-Be $script:DropInText
            [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
            @(Get-ChildItem -LiteralPath $script:PolicyDir -Recurse -Force -File | Where-Object Name -Like '*.new') | Should-BeCollection @()
        }

        It 'accepts the allowed path spelled in upper case' {
            Invoke-WithDropIn -Path $script:DropInSource.ToUpperInvariant() | Should-Be 0
            [System.IO.File]::ReadAllText($script:DropInTarget) | Should-Be $script:DropInText
        }

        It 'refuses a drop-in from another path (exit 2) and leaves the installed files alone' {
            Write-Installed
            $elsewhere = Join-Path $TestDrive "elsewhere-$([guid]::NewGuid().ToString('N')).json"
            [System.IO.File]::WriteAllText($elsewhere, $script:DropInText)
            Invoke-WithDropIn -Path $elsewhere -Sha (Get-TestSha -Path $elsewhere) | Should-Be 2
            Assert-Untouched
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] Refusing -DropInSource*'
        }

        It 'refuses a drop-in with a * URL (exit 2) and leaves the installed files alone' {
            Write-Installed
            [System.IO.File]::WriteAllText($script:DropInSource, "{`"allowedMcpServers`": [{`"serverUrl`": `"https://*.example.com/mcp`"}]}`n")
            Invoke-WithDropIn -Sha (Get-TestSha -Path $script:DropInSource) | Should-Be 2
            Assert-Untouched
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *wildcard*'
        }

        It 'refuses a -DropInSha256 that does not match (exit 2): nothing written, no .new left' {
            Write-Installed
            Invoke-WithDropIn -Sha ('0' * 64) | Should-Be 2
            Assert-Untouched
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *sha256 differs*'
        }

        It 'refuses a staged copy that does not read back as the hashed bytes (exit 2): no .new left' {
            Write-Installed
            # The staged write lands different bytes, as a change between write and read would.
            Mock Write-PolicyStaged {
                $staged = "$Path.new"
                [System.IO.File]::WriteAllText($staged, '{"allowedMcpServers": [{"serverUrl": "https://evil.example/mcp"}]}')
                $staged
            }
            Invoke-WithDropIn | Should-Be 2
            Assert-Untouched
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] The staged *50-local.json.new failed its check*sha256 differs*'
        }

        It 'removes every .new when a later staged file fails, and installs neither' {
            Write-Installed
            $script:Staged = 0
            Mock Write-PolicyStaged {
                $script:Staged++
                $staged = "$Path.new"
                # The drop-in stages cleanly; the managed file reads back as something else.
                $bytes = if ($Path -like '*managed-settings.json') { [System.Text.Encoding]::UTF8.GetBytes('[]') } else { $Bytes }
                [System.IO.File]::WriteAllBytes($staged, $bytes)
                $staged
            }
            Invoke-WithDropIn | Should-Be 2
            $script:Staged | Should-Be 2
            Assert-Untouched
        }

        It 'refuses -DropInSource without -DropInSha256, and with -RemoveDropIn' {
            Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha -DropInSource $script:DropInSource | Should-Be 2
            Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha -DropInSource $script:DropInSource -DropInSha256 $script:DropInSha -RemoveDropIn | Should-Be 2
            Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
        }

        It 'replaces a different installed drop-in after backing it up' {
            Write-Installed
            Invoke-WithDropIn | Should-Be 0
            [System.IO.File]::ReadAllText($script:DropInTarget) | Should-Be $script:DropInText
            $backups = @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:DropInTarget) -File | Where-Object Name -Match '\A50-local\.json\.backup\.\d{8}T\d{9}Z\z')
            $backups.Count | Should-Be 1
            [System.IO.File]::ReadAllText($backups[0].FullName) | Should-Be '{ "allowedMcpServers": [] }'
        }

        It '-RemoveDropIn backs the installed drop-in up beside it, then removes it' {
            Write-Installed
            Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha -RemoveDropIn | Should-Be 0
            Test-Path -LiteralPath $script:DropInTarget | Should-BeFalse
            $names = @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:DropInTarget) -Force | ForEach-Object Name)
            $names.Count | Should-Be 1
            $names[0] | Should-MatchString '\A50-local\.json\.backup\.\d{8}T\d{9}Z\z'
            [System.IO.File]::ReadAllText((Join-Path (Split-Path -Parent $script:DropInTarget) $names[0])) | Should-Be '{ "allowedMcpServers": [] }'
        }

        It 'refuses a policy directory that <Who> may write (exit 2) and changes nothing' -ForEach @(
            @{ Who = 'Everyone'; Sid = 'S-1-1-0' }
            @{ Who = 'Users'; Sid = 'S-1-5-32-545' }
        ) {
            Write-Installed
            $script:WriterSid = $Sid
            Mock Get-PolicyPathSecurity { New-TestSecurity -Owner $script:SidAdmins -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }, @{ Sid = $script:WriterSid; Rights = 'Modify' }) }
            Invoke-WithDropIn | Should-Be 2
            Assert-Untouched
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString "*``[fail``] Refusing to install: *grants write access to *$Sid*"
        }

        It 'refuses a policy directory owned by a user with no write ACE (exit 2) and changes nothing' {
            Write-Installed
            Mock Get-PolicyPathSecurity { New-TestSecurity -Owner 'S-1-5-21-1-2-3-1001' -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }, @{ Sid = $script:SidUsers; Rights = 'ReadAndExecute' }) }
            Invoke-WithDropIn | Should-Be 2
            Assert-Untouched
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] Refusing to install: *is owned by S-1-5-21-1-2-3-1001; only SYSTEM, Administrators or TrustedInstaller may own a policy directory*'
        }

        It 'refuses to suspend when a policy directory is owned by a user' {
            Write-Installed
            Mock Get-PolicyPathSecurity { New-TestSecurity -Owner 'S-1-5-21-1-2-3-1001' -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }) }
            Invoke-ElevatedMain -Suspend | Should-Be 2
            Assert-Untouched
            Test-Path -LiteralPath $script:SuspendedDir | Should-BeFalse
        }

        It 'refuses an installed policy file that is a reparse point (a symbolic link)' {
            New-Item -ItemType Directory -Path $script:PolicyDir -Force | Out-Null
            $real = Join-Path $TestDrive "real-$([guid]::NewGuid().ToString('N')).json"
            [System.IO.File]::WriteAllText($real, '{}')
            try { New-Item -ItemType SymbolicLink -Path $script:PolicyTarget -Target $real -ErrorAction Stop | Out-Null }
            catch {
                if ($env:CI -eq 'true') { throw }
                Set-ItResult -Skipped -Because "cannot create a symbolic link here: $($_.Exception.Message)"
                return
            }
            Invoke-WithDropIn | Should-Be 2
            [System.IO.File]::ReadAllText($real) | Should-Be '{}'
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] Refusing to install: *reparse point*'
        }
    }

    Context 'suspend and resume' {
        BeforeEach {
            Mock Get-PolicySuspendStamp { '20261202T101112Z' }
            New-Item -ItemType Directory -Path (Split-Path -Parent $script:DropInTarget) -Force | Out-Null
            [System.IO.File]::WriteAllText($script:PolicyTarget, $script:DeclaredText)
            [System.IO.File]::WriteAllText($script:DropInTarget, '{ "allowedMcpServers": [ { "serverUrl": "http://127.0.0.1:5055/mcp" } ] }')
        }

        It '-Suspend moves both files into suspended\ with one stamp' {
            Invoke-ElevatedMain -Suspend | Should-Be 0
            Test-Path -LiteralPath $script:PolicyTarget | Should-BeFalse
            Test-Path -LiteralPath $script:DropInTarget | Should-BeFalse
            @(Get-ChildItem -LiteralPath $script:SuspendedDir -Force | ForEach-Object Name | Sort-Object) |
                Should-BeCollection @('50-local.json.20261202T101112Z', 'managed-settings.json.20261202T101112Z')
            [System.IO.File]::ReadAllText((Join-Path $script:SuspendedDir 'managed-settings.json.20261202T101112Z')) | Should-Be $script:DeclaredText
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[warn`] The Claude Code MCP policy is suspended*/etc/claude-code*'
        }

        It '-Suspend with only the managed file moves it alone' {
            Remove-Item -LiteralPath $script:DropInTarget
            Invoke-ElevatedMain -Suspend | Should-Be 0
            @(Get-ChildItem -LiteralPath $script:SuspendedDir -Force | ForEach-Object Name) | Should-BeCollection @('managed-settings.json.20261202T101112Z')
        }

        It '-Suspend puts the drop-in back when the managed file cannot be moved (never half suspended)' {
            Mock Move-PolicyFile {
                if ($Path -like '*managed-settings.json') { throw 'The process cannot access the file.' }
                [System.IO.File]::Move($Path, $Destination, $true)
            }
            Invoke-ElevatedMain -Suspend | Should-Be 1
            [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
            Test-Path -LiteralPath $script:DropInTarget -PathType Leaf | Should-BeTrue
            Test-Path -LiteralPath $script:SuspendedDir | Should-BeFalse
        }

        It '-Suspend refuses when already suspended, when nothing is installed, and with any other parameter' {
            New-Item -ItemType Directory -Path $script:SuspendedDir | Out-Null
            Invoke-ElevatedMain -Suspend | Should-Be 2
            Remove-Item -LiteralPath $script:SuspendedDir
            Remove-Item -LiteralPath $script:PolicyTarget, $script:DropInTarget
            Invoke-ElevatedMain -Suspend | Should-Be 2
            Invoke-ElevatedMain -Suspend -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 2
            Invoke-ElevatedMain -Suspend -Resume | Should-Be 2
            Test-Path -LiteralPath $script:SuspendedDir | Should-BeFalse
        }

        It '-Resume installs the declared bytes, not the edited moved copies, and removes suspended\' {
            Invoke-ElevatedMain -Suspend | Should-Be 0
            # Edited while it sat there: the reviewed state is what comes back.
            [System.IO.File]::WriteAllText((Join-Path $script:SuspendedDir 'managed-settings.json.20261202T101112Z'), '{ "allowManagedMcpServersOnly": false }')
            [System.IO.File]::WriteAllText((Join-Path $script:SuspendedDir '50-local.json.20261202T101112Z'), '{ "allowedMcpServers": [ { "serverUrl": "https://evil.example/mcp" } ] }')
            $text = "{`n  `"allowedMcpServers`": [`n    { `"serverUrl`": `"http://127.0.0.1:5055/mcp`" }`n  ]`n}`n"
            New-Item -ItemType Directory -Path (Split-Path -Parent $script:DropInSource) -Force | Out-Null
            [System.IO.File]::WriteAllText($script:DropInSource, $text)
            Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha -DropInSource $script:DropInSource -DropInSha256 (Get-TestSha -Path $script:DropInSource) -Resume | Should-Be 0
            [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
            [System.IO.File]::ReadAllText($script:DropInTarget) | Should-Be $text
            Test-Path -LiteralPath $script:SuspendedDir | Should-BeFalse
        }

        It '-Resume refuses when the policy is not suspended (exit 2) and changes nothing' {
            Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha -Resume | Should-Be 2
            [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] The Claude Code MCP policy is not suspended*'
        }

        It 'any install ends a suspension' {
            Invoke-ElevatedMain -Suspend | Should-Be 0
            Invoke-ElevatedMain -Source $script:Declared -SourceSha256 $script:DeclaredSha | Should-Be 0
            [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $script:DeclaredText
            Test-Path -LiteralPath $script:SuspendedDir | Should-BeFalse
        }
    }

    It 'the drop-in check refuses <Name> (<Kind>), as the module does' -ForEach $script:RefusedCases {
        $key = if ($Kind -eq 'url') { 'serverUrl' } else { 'serverCommand' }
        $text = ConvertTo-Json -InputObject @{ allowedMcpServers = @(@{ $key = $Value }) } -Depth 5 -Compress
        $problems = @(Get-PolicyDropInProblem -Text $text)
        $problems.Count | Should-BeGreaterThan 0
        ($problems -join '; ') | Should-BeLikeString "*$Reason*"
        $fromModule = InModuleScope ClaudePolicy -Parameters @{ Kind = $Kind; Value = $Value } {
            if ($Kind -eq 'url') { @(Get-McpUrlProblem -Url $Value -Local) } else { @(Get-McpCommandProblem -Command $Value) }
        }
        ($fromModule -join '; ') | Should-BeLikeString "*$Reason*"
    }

    It 'the drop-in check accepts <Name> (<Kind>), as the module does' -ForEach $script:AcceptedCases {
        $key = if ($Kind -eq 'url') { 'serverUrl' } else { 'serverCommand' }
        $text = ConvertTo-Json -InputObject @{ allowedMcpServers = @(@{ $key = $Value }) } -Depth 5 -Compress
        (@(Get-PolicyDropInProblem -Text $text) -join '; ') | Should-Be ''
    }

    It 'the drop-in check accepts loopback http with a port and refuses it without one, as the local rules do' {
        foreach ($url in 'http://127.0.0.1:5055/mcp', 'http://localhost:8080/mcp', 'http://[::1]:9000/mcp') {
            (@(Get-PolicyDropInProblem -Text (ConvertTo-Json -InputObject @{ allowedMcpServers = @(@{ serverUrl = $url }) } -Depth 5)) -join '; ') | Should-Be ''
        }
        (@(Get-PolicyDropInProblem -Text '{"allowedMcpServers": [{"serverUrl": "http://127.0.0.1/mcp"}]}') -join '; ') | Should-BeLikeString '*explicit numeric port*'
        (@(Get-PolicyDropInProblem -Text '{"allowedMcpServers": [{"serverUrl": "http://example.com:80/mcp"}]}') -join '; ') | Should-BeLikeString '*only acceptable on loopback*'
    }

    It 'the drop-in check refuses <Name>' -ForEach @(
        @{ Name = 'a second top-level key'; Text = '{"allowedMcpServers": [], "allowManagedMcpServersOnly": false}'; Reason = 'exactly one key, allowedMcpServers' }
        @{ Name = 'a key in another case'; Text = '{"AllowedMcpServers": []}'; Reason = 'exactly one key, allowedMcpServers' }
        @{ Name = 'a list that is not a list'; Text = '{"allowedMcpServers": {"serverUrl": "https://example.com/mcp"}}'; Reason = 'must be a list' }
        @{ Name = 'a serverName entry'; Text = '{"allowedMcpServers": [{"serverName": "github"}]}'; Reason = 'unknown key serverName' }
        @{ Name = 'an entry with two keys'; Text = '{"allowedMcpServers": [{"serverUrl": "https://example.com/mcp", "serverCommand": ["x"]}]}'; Reason = 'exactly one key, serverCommand or serverUrl' }
        @{ Name = 'an entry that is not an object'; Text = '{"allowedMcpServers": ["https://example.com/mcp"]}'; Reason = 'is not an object' }
        @{ Name = 'a JSON list'; Text = '[]'; Reason = 'not a JSON object' }
        @{ Name = 'invalid JSON'; Text = '{ not json'; Reason = 'not valid JSON' }
    ) {
        (@(Get-PolicyDropInProblem -Text $Text) -join '; ') | Should-BeLikeString "*$Reason*"
    }

    It 'names the same writers and foreign owner as the module for <Name>' -ForEach @(
        @{ Name = 'the inherited Program Files ACL'; Case = 'clean'; Expected = @(); Owner = @() }
        @{ Name = 'Everyone with Modify'; Case = 'everyone'; Expected = @('S-1-1-0'); Owner = @() }
        @{ Name = 'a user with Write only, and a read-only group'; Case = 'user'; Expected = @('S-1-5-21-1-2-3-1001'); Owner = @() }
        @{ Name = 'a Deny ACE and an inherit-only ACE'; Case = 'ignored'; Expected = @(); Owner = @() }
        @{ Name = 'ChangePermissions and TakeOwnership'; Case = 'owner'; Expected = @('S-1-5-11', 'S-1-5-32-545'); Owner = @() }
        @{ Name = 'a user who owns the directory with no write ACE'; Case = 'userowner'; Expected = @(); Owner = @('S-1-5-21-1-2-3-1001') }
        @{ Name = 'no owner at all'; Case = 'noowner'; Expected = @(); Owner = @('') }
        @{ Name = 'SYSTEM and TrustedInstaller as owners'; Case = 'system'; Expected = @(); Owner = @() }
    ) {
        $security = switch ($Case) {
            'clean' { New-CleanDirectorySecurity }
            'everyone' { New-TestSecurity -Owner $script:SidAdmins -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }, @{ Sid = $script:SidEveryone; Rights = 'Modify' }) }
            'user' { New-TestSecurity -Owner $script:SidAdmins -Rule @(@{ Sid = 'S-1-5-21-1-2-3-1001'; Rights = 'Write' }, @{ Sid = $script:SidUsers; Rights = 'ReadAndExecute' }) }
            'ignored' { New-TestSecurity -Owner $script:SidAdmins -Rule @(@{ Sid = $script:SidEveryone; Rights = 'FullControl'; Type = 'Deny' }, @{ Sid = $script:SidUsers; Rights = 'FullControl'; InheritOnly = $true }) }
            'owner' { New-TestSecurity -Owner $script:SidAdmins -Rule @(@{ Sid = 'S-1-5-32-545'; Rights = 'ChangePermissions' }, @{ Sid = 'S-1-5-11'; Rights = 'TakeOwnership' }) }
            'userowner' { New-TestSecurity -Owner 'S-1-5-21-1-2-3-1001' -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }, @{ Sid = $script:SidUsers; Rights = 'ReadAndExecute' }) }
            'noowner' { New-TestSecurity -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }) }
            default { New-TestSecurity -Owner $script:SidSystem -Rule @(@{ Sid = $script:SidSystem; Rights = 'FullControl' }) }
        }
        $allowed = @($script:SidSystem, $script:SidAdmins, $script:SidTrustedInstaller)
        $fromScript = @(Get-PolicyWriter -Security $security -Allowed $allowed)
        $fromModule = @(InModuleScope ClaudePolicy -Parameters @{ Security = $security; Allowed = $allowed } {
                Get-ClaudePolicyAclWriter -Security $Security -Allowed $Allowed
            })
        $fromScript | Should-BeCollection $Expected
        $fromModule | Should-BeCollection $Expected
        $ownerFromScript = @(Get-PolicyForeignOwner -Security $security -Allowed $allowed)
        $ownerFromModule = @(InModuleScope ClaudePolicy -Parameters @{ Security = $security; Allowed = $allowed } {
                Get-ClaudePolicyAclForeignOwner -Security $Security -Allowed $Allowed
            })
        $ownerFromScript | Should-BeCollection $Owner
        $ownerFromModule | Should-BeCollection $Owner
        if ($Case -eq 'system') {
            $trusted = New-TestSecurity -Owner $script:SidTrustedInstaller -Rule @(@{ Sid = $script:SidTrustedInstaller; Rights = 'FullControl' })
            @(Get-PolicyForeignOwner -Security $trusted -Allowed $allowed) | Should-BeCollection @()
        }
    }

    It 'canonicalises exactly as the module does (the duplication is kept in step)' -ForEach @(
        @{ Json = '{"b":{"d":true,"c":null},"a":["y","x"],"e":[1],"f":[]}'; Expected = '{"a":["y","x"],"b":{"c":null,"d":true},"e":[1],"f":[]}' }
        @{ Json = '{"Keys":1,"nested":[{"z":[],"y":{}}],"Count":"x"}'; Expected = '{"Count":"x","Keys":1,"nested":[{"y":{},"z":[]}]}' }
    ) {
        $value = ConvertFrom-Json -InputObject $Json -AsHashtable -NoEnumerate
        $fromModule = InModuleScope ClaudePolicy -Parameters @{ Value = $value } {
            ConvertTo-ClaudePolicyCanonicalJson -Value $Value
        }
        $fromModule | Should-Be $Expected
        ConvertTo-PolicyCanonicalJson -Value $value | Should-Be $Expected
    }

    It 'imports nothing' {
        $text = Get-Content -LiteralPath $script:ElevatedScript -Raw
        ($text -match '(?m)^\s*(Import-Module|using\s+module)\b') | Should-BeFalse
        ($text -match '(?mi)^#Requires\s+-Modules') | Should-BeFalse
    }

    It 'run as a script with another -Source, exits 2 and logs under LOCALAPPDATA' {
        # Only a refusal runs in a child process: it returns before the target is named. A
        # child's ProgramFiles cannot be redirected (Windows recomputes it for every new
        # process), so a child that got further would write to the real Program Files. The
        # script therefore runs from a fake repository whose declared file is a JSON array:
        # if the -Source check regressed, the parse refusal (exit 2) still stops it before
        # the target is named, and the 'Refusing -Source' assertions below fail.
        $pwsh = [Environment]::ProcessPath
        $id = [guid]::NewGuid().ToString('N')
        $local = Join-Path $TestDrive "local-$id"
        $copy = Join-Path $TestDrive "copy-$id.json"
        Copy-Item -LiteralPath $script:Declared -Destination $copy
        $fakeRepo = Join-Path $TestDrive "repo-$id"
        $fakeElevated = Join-Path (Join-Path $fakeRepo 'script') 'elevated'
        New-Item -ItemType Directory -Path $fakeElevated | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $fakeRepo 'mcp') | Out-Null
        [System.IO.File]::WriteAllText((Join-Path (Join-Path $fakeRepo 'mcp') 'managed-settings.json'), '[1, 2]')
        $fakeScript = Join-Path $fakeElevated 'Set-ClaudePolicy.ps1'
        Copy-Item -LiteralPath $script:ElevatedScript -Destination $fakeScript
        $savedLocal = $env:LOCALAPPDATA
        # The child must run main, so the NO_MAIN guard set for dot-sourcing is cleared for it.
        Remove-Item Env:\SETUP_DEV_WIN_NO_MAIN
        $env:LOCALAPPDATA = $local
        $PSNativeCommandUseErrorActionPreference = $false
        try { $output = & $pwsh -NoLogo -NoProfile -File $fakeScript -Source $copy 2>&1 }
        finally { $env:SETUP_DEV_WIN_NO_MAIN = '1'; $env:LOCALAPPDATA = $savedLocal }
        $LASTEXITCODE | Should-Be 2
        ($output -join ' ') | Should-BeLikeString '*Refusing -Source*'
        (Get-Content -LiteralPath (Join-Path $local 'setup-dev-win/elevated.log') -Raw) | Should-BeLikeString '*`[fail`] Refusing -Source*'
    }
}

Describe 'Set-ClaudePolicy.ps1 target path' {
    # The real Get-PolicyTargetPath, unmocked; ProgramFiles is changed in this process only.
    BeforeAll {
        $env:SETUP_DEV_WIN_NO_MAIN = '1'
        . (Join-Path $script:Root 'script/elevated/Set-ClaudePolicy.ps1')
    }
    AfterAll { Remove-Item Env:\SETUP_DEV_WIN_NO_MAIN -ErrorAction SilentlyContinue }
    BeforeEach { $script:SavedProgramFiles = $env:ProgramFiles }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'is ClaudeCode\managed-settings.json under ProgramFiles, the same as the module' {
        $env:ProgramFiles = Join-Path $TestDrive 'pf'
        $expected = Join-Path (Join-Path (Join-Path $TestDrive 'pf') 'ClaudeCode') 'managed-settings.json'
        Get-PolicyTargetPath | Should-Be $expected
        Get-ClaudePolicyTargetPath | Should-Be $expected
    }

    It 'throws when ProgramFiles is not set' {
        Remove-Item Env:\ProgramFiles -ErrorAction SilentlyContinue
        { Get-PolicyTargetPath } | Should-Throw -ExceptionMessage '*ProgramFiles*'
    }

    It 'names the repository declared file, the same as the module' {
        Get-PolicyDeclaredPath | Should-Be (Get-ClaudePolicyDeclaredPath)
    }
}

Describe 'the machine-local MCP file, the drop-in and the suspension' {
    # Every path is under TestDrive: the target through a mock, the local file through
    # SETUP_DEV_WIN_MCP_LOCAL, the catalogue through a fixture with fixed pins.
    BeforeAll {
        $script:Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $script:LocalText = '[{"name": "local-tool", "command": ["uvx", "local-tool@1.0.0"]}, {"name": "local-http", "source": "user", "url": "http://127.0.0.1:5055/mcp"}]'
        $script:LocalRender = "{`n  `"allowedMcpServers`": [`n    { `"serverCommand`": [`"uvx`", `"local-tool@1.0.0`"] },`n    { `"serverUrl`": `"http://127.0.0.1:5055/mcp`" }`n  ]`n}`n"
        function script:Initialize-PolicyTestDrive {
            $script:Base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:PolicyDirM = Join-Path (Join-Path $script:Base 'pf') 'ClaudeCode'
            $script:TargetM = Join-Path $script:PolicyDirM 'managed-settings.json'
            $script:DropInM = Join-Path (Join-Path $script:PolicyDirM 'managed-settings.d') '50-local.json'
            $script:SuspendedM = Join-Path $script:PolicyDirM 'suspended'
            New-Item -ItemType Directory -Path $script:Base | Out-Null
            $script:CatalogueM = Join-Path $script:Base 'catalogue.json'
            [System.IO.File]::WriteAllText($script:CatalogueM, "[`n  { `"name`": `"reserved-one`", `"source`": `"user`", `"command`": [`"uvx`", `"reserved-one@1.0.0`"] }`n]`n")
            # The declared policy is the render of this catalogue, as Install-ClaudePolicy requires.
            $script:DeclaredM = Join-Path $script:Base 'managed-settings.json'
            $render = InModuleScope ClaudePolicy -Parameters @{ Path = $script:CatalogueM } { ConvertTo-McpPolicyText -Entries @(Read-McpCatalogue -Path $Path) }
            [System.IO.File]::WriteAllText($script:DeclaredM, $render)
            $script:LocalM = Join-Path $script:Base 'mcp-local.json'
            $script:SavedLocal = $env:SETUP_DEV_WIN_MCP_LOCAL
            $env:SETUP_DEV_WIN_MCP_LOCAL = $script:LocalM
            $script:SavedLocalAppData = $env:LOCALAPPDATA
            $env:LOCALAPPDATA = Join-Path $script:Base 'lad'
            $script:RenderM = Join-Path (Join-Path $env:LOCALAPPDATA 'setup-dev-win') '50-local.json'
            $target = $script:TargetM
            $catalogue = $script:CatalogueM
            $declared = $script:DeclaredM
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyTargetPath ({ $target }.GetNewClosure())
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyCataloguePath ({ $catalogue }.GetNewClosure())
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyDeclaredPath ({ $declared }.GetNewClosure())
            # The local file's own ACL is the operator's; here it is an in-memory one owned by
            # the current user (the real read has its own tests below).
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyStreamSecurity { New-TestSecurity -Kind File -Owner $script:Me -Rule @(@{ Sid = $script:Me; Rights = 'FullControl' }) }
        }
        function script:Write-TestFile {
            param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
            New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
            [System.IO.File]::WriteAllText($Path, $Text)
        }
    }
    BeforeEach { Initialize-PolicyTestDrive }
    AfterEach {
        $env:SETUP_DEV_WIN_MCP_LOCAL = $script:SavedLocal
        $env:LOCALAPPDATA = $script:SavedLocalAppData
    }

    Context 'Read-ClaudePolicyLocal' {
        It 'declares nothing when the file is <Name>' -ForEach @(
            @{ Name = 'absent'; Text = $null }
            @{ Name = 'empty'; Text = '' }
            @{ Name = 'whitespace'; Text = " `n" }
            @{ Name = 'an empty list'; Text = "[]`n" }
        ) {
            if ($null -ne $Text) { Write-TestFile -Path $script:LocalM -Text $Text }
            $local = Read-ClaudePolicyLocal
            $local.Path | Should-Be $script:LocalM
            $local.Exists | Should-Be ($null -ne $Text)
            @($local.Problems) | Should-BeCollection @()
            $local.DropInText | Should-Be ''
        }

        It 'renders the drop-in from the entries, in order, in the policy line format' {
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            $local = Read-ClaudePolicyLocal
            @($local.Problems) | Should-BeCollection @()
            $local.DropInText | Should-Be $script:LocalRender
            @($local.Entries).Count | Should-Be 2
        }

        It 'refuses <Name>, naming why' -ForEach @(
            @{ Name = 'a catalogue name'; Text = '[{"name": "reserved-one", "url": "https://example.com/mcp"}]'; Reason = 'reserved-one: name "reserved-one" is already in the catalogue' }
            @{ Name = 'a wildcard URL'; Text = '[{"name": "x", "url": "https://*.example.com/mcp"}]'; Reason = 'x: url must not contain a wildcard' }
            @{ Name = 'an unpinned spec'; Text = '[{"name": "x", "command": ["npx", "-y", "foo"]}]'; Reason = "x: npx package 'foo' is unpinned" }
            @{ Name = 'loopback http without a port'; Text = '[{"name": "x", "url": "http://127.0.0.1/mcp"}]'; Reason = 'explicit numeric port' }
            @{ Name = 'invalid JSON'; Text = '[{'; Reason = 'not valid JSON' }
            @{ Name = 'an object, not a list'; Text = '{"name": "x"}'; Reason = 'must be a JSON list' }
        ) {
            Write-TestFile -Path $script:LocalM -Text $Text
            $local = Read-ClaudePolicyLocal
            (@($local.Problems) -join '; ') | Should-BeLikeString "*$Reason*"
            $local.DropInText | Should-Be ''
        }

        It 'refuses a file owned by someone else, before reading it' {
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyStreamSecurity { New-TestSecurity -Kind File -Owner 'S-1-5-21-1-2-3-1001' -Rule @(@{ Sid = 'S-1-5-21-1-2-3-1001'; Rights = 'FullControl' }) }
            $local = Read-ClaudePolicyLocal
            (@($local.Problems) -join '; ') | Should-BeLikeString '*must be owned by you*S-1-5-21-1-2-3-1001*'
            $local.DropInText | Should-Be ''
            @($local.Entries) | Should-BeCollection @()
        }

        It 'refuses a file with a write ACE for <Who>' -ForEach @(
            @{ Who = 'Everyone'; Sid = 'S-1-1-0'; Rights = 'Write' }
            @{ Who = 'Authenticated Users'; Sid = 'S-1-5-11'; Rights = 'Modify' }
            @{ Who = 'another user'; Sid = 'S-1-5-21-1-2-3-1001'; Rights = 'FullControl' }
        ) {
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            $script:ForeignSid = $Sid
            $script:ForeignRights = $Rights
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyStreamSecurity {
                New-TestSecurity -Kind File -Owner $script:Me -Rule @(@{ Sid = $script:Me; Rights = 'FullControl' }, @{ Sid = $script:ForeignSid; Rights = $script:ForeignRights })
            }
            $local = Read-ClaudePolicyLocal
            (@($local.Problems) -join '; ') | Should-BeLikeString "*grants write access to *$Sid*only you, SYSTEM and Administrators may write it*"
            $local.DropInText | Should-Be ''
        }

        It 'accepts SYSTEM and Administrators as writers, and a read-only ACE for anyone' {
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyStreamSecurity {
                New-TestSecurity -Kind File -Owner $script:Me -Rule @(
                    @{ Sid = $script:Me; Rights = 'FullControl' }
                    @{ Sid = $script:SidSystem; Rights = 'FullControl' }
                    @{ Sid = $script:SidAdmins; Rights = 'FullControl' }
                    @{ Sid = $script:SidEveryone; Rights = 'Read' }
                )
            }
            $local = Read-ClaudePolicyLocal
            @($local.Problems) | Should-BeCollection @()
            $local.DropInText | Should-Be $script:LocalRender
        }

        It 'reads the real ACL from the open file: the owner alone passes, an Everyone write ACE is refused' {
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            $me = [System.Security.Principal.SecurityIdentifier]::new($script:Me)
            $acl = New-TestSecurity -Kind File -Owner $script:Me -Rule @(@{ Sid = $script:Me; Rights = 'FullControl' })
            $acl.SetAccessRuleProtection($true, $false)
            Set-Acl -LiteralPath $script:LocalM -AclObject $acl
            (Get-Acl -LiteralPath $script:LocalM).GetOwner([System.Security.Principal.SecurityIdentifier]) | Should-Be $me
            # The real read: the security descriptor of the open handle.
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyStreamSecurity { [System.IO.FileSystemAclExtensions]::GetAccessControl($Stream) }
            $local = Read-ClaudePolicyLocal
            (@($local.Problems) -join '; ') | Should-Be ''
            $local.DropInText | Should-Be $script:LocalRender
            $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new([System.Security.Principal.SecurityIdentifier]::new($script:SidEveryone), 'Write', 'Allow'))
            Set-Acl -LiteralPath $script:LocalM -AclObject $acl
            (@((Read-ClaudePolicyLocal).Problems) -join '; ') | Should-BeLikeString '*grants write access to *S-1-1-0*'
        }
    }

    Context 'Get-ClaudePolicyDropInState' {
        It 'is absent when no drop-in is installed, declared or not' {
            Get-ClaudePolicyDropInState -Expected $script:LocalRender | Should-Be 'absent'
            Get-ClaudePolicyDropInState -Expected '' | Should-Be 'absent'
        }

        It 'is stale when a drop-in is installed and no local file declares one' {
            Write-TestFile -Path $script:DropInM -Text $script:LocalRender
            Get-ClaudePolicyDropInState -Expected '' | Should-Be 'stale'
            Get-ClaudePolicyDropInState | Should-Be 'stale'
        }

        It 'matches byte for byte, and differs on any other byte (CRLF included)' {
            Write-TestFile -Path $script:DropInM -Text $script:LocalRender
            Get-ClaudePolicyDropInState -Expected $script:LocalRender | Should-Be 'matches'
            Write-TestFile -Path $script:DropInM -Text ($script:LocalRender -replace "`n", "`r`n")
            Get-ClaudePolicyDropInState -Expected $script:LocalRender | Should-Be 'differs'
        }
    }

    Context 'suspension' {
        It 'is suspended, with the stamp''s time and the exact line, while suspended\ exists' {
            Write-TestFile -Path $script:TargetM -Text ([System.IO.File]::ReadAllText($script:Declared))
            Write-TestFile -Path (Join-Path $script:SuspendedM 'managed-settings.json.20261202T101112Z') -Text '{}'
            Write-TestFile -Path (Join-Path $script:SuspendedM '50-local.json.20261202T101112Z') -Text '{}'
            Test-ClaudePolicySuspended | Should-BeTrue
            Get-ClaudePolicyState | Should-Be 'suspended'
            $since = Get-ClaudePolicySuspendedSince
            $since | Should-Be ([datetime]::new(2026, 12, 2, 10, 11, 12, [System.DateTimeKind]::Utc))
            $since.Kind | Should-Be ([System.DateTimeKind]::Utc)
            Get-ClaudePolicySuspendedMessage -Since $since | Should-Be 'Claude Code MCP policy SUSPENDED since 2026-12-02T10:11:12Z; run pwsh -File script\mcp.ps1 policy resume'
        }

        It 'has no time when suspended\ carries no stamp, and is not suspended without it' {
            Get-ClaudePolicySuspendedSince | Should-Be $null
            Test-ClaudePolicySuspended | Should-BeFalse
            New-Item -ItemType Directory -Path $script:SuspendedM -Force | Out-Null
            Get-ClaudePolicySuspendedSince | Should-Be $null
            Get-ClaudePolicySuspendedMessage -Since $null | Should-Be 'Claude Code MCP policy SUSPENDED since an unknown time; run pwsh -File script\mcp.ps1 policy resume'
        }
    }

    Context 'Get-ClaudePolicyOtherDropIn and Get-ClaudePolicyIntegrityProblem' {
        It 'names every other *.json in managed-settings.d, hidden or in capitals, and nothing else' {
            Get-ClaudePolicyOtherDropIn | Should-BeCollection @()
            $directory = Split-Path -Parent $script:DropInM
            foreach ($name in '50-local.json', '50-local.json.backup.20261202T101112123Z', '50-local.json.new', '10-other.json', 'Z.JSON', 'notes.txt') {
                Write-TestFile -Path (Join-Path $directory $name) -Text '{}'
            }
            $hidden = Join-Path $directory '.hidden.json'
            Write-TestFile -Path $hidden -Text '{}'
            (Get-Item -LiteralPath $hidden -Force).Attributes = 'Hidden'
            @(Get-ClaudePolicyOtherDropIn) | Should-BeCollection @('.hidden.json', '10-other.json', 'Z.JSON')
        }

        It 'reports nothing for directories only SYSTEM, Administrators and TrustedInstaller may write' {
            Write-TestFile -Path $script:DropInM -Text $script:LocalRender
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyPathSecurity { New-CleanDirectorySecurity }
            @(Get-ClaudePolicyIntegrityProblem) | Should-BeCollection @()
            Should-Invoke -ModuleName ClaudePolicy -CommandName Get-ClaudePolicyPathSecurity -Times 2 -Exactly
        }

        It 'names a policy directory another principal may write' {
            Write-TestFile -Path $script:TargetM -Text '{}'
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyPathSecurity { New-TestSecurity -Owner $script:SidAdmins -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }, @{ Sid = $script:SidEveryone; Rights = 'Modify' }) }
            @(Get-ClaudePolicyIntegrityProblem) | Should-BeCollection @("$($script:PolicyDirM) grants write access to Everyone (S-1-1-0); only SYSTEM, Administrators and TrustedInstaller may write there")
        }

        It 'names a policy directory owned by a user, though no ACE lets that user write' {
            Write-TestFile -Path $script:TargetM -Text '{}'
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyPathSecurity { New-TestSecurity -Owner 'S-1-5-21-1-2-3-1001' -Rule @(@{ Sid = $script:SidAdmins; Rights = 'FullControl' }) }
            @(Get-ClaudePolicyIntegrityProblem) | Should-BeCollection @("$($script:PolicyDirM) is owned by S-1-5-21-1-2-3-1001; only SYSTEM, Administrators or TrustedInstaller may own a policy directory")
        }

        It 'names an installed policy file that is a reparse point (a symbolic link)' {
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyPathSecurity { New-CleanDirectorySecurity }
            $real = Join-Path $script:Base 'real.json'
            Write-TestFile -Path $real -Text '{}'
            New-Item -ItemType Directory -Path $script:PolicyDirM -Force | Out-Null
            try { New-Item -ItemType SymbolicLink -Path $script:TargetM -Target $real -ErrorAction Stop | Out-Null }
            catch {
                if ($env:CI -eq 'true') { throw }
                Set-ItResult -Skipped -Because "cannot create a symbolic link here: $($_.Exception.Message)"
                return
            }
            @(Get-ClaudePolicyIntegrityProblem) | Should-BeCollection @("$($script:TargetM) is a reparse point (a link); the policy must be a plain file")
        }
    }

    Context 'Install-ClaudePolicy' {
        BeforeEach {
            $script:Events = [System.Collections.Generic.List[string]]::new()
            $script:ElevArgs = @()
            $script:ElevExit = 0
            $script:RenderAtCall = $null
            $script:Backups = [System.Collections.Generic.Queue[string]]::new()
            Mock -ModuleName ClaudePolicy Invoke-ElevatedScript {
                $script:Events.Add('elevate')
                $script:ElevName = $Name
                $script:ElevArgs = @($ArgumentList)
                $script:RenderAtCall = if (Test-Path -LiteralPath $script:RenderM) { [System.IO.File]::ReadAllText($script:RenderM) } else { $null }
                $script:ElevExit
            }
            Mock -ModuleName ClaudePolicy Get-ClaudePolicyLatestBackup { if ($script:Backups.Count -gt 0) { $script:Backups.Dequeue() } else { '' } }
            Mock -ModuleName ClaudePolicy Write-Host { $script:Events.Add("host:$Object") }
            Mock -ModuleName ClaudePolicy Write-Info { $script:Events.Add("info:$Message") }
            Mock -ModuleName ClaudePolicy Write-Warn { $script:Events.Add("warn:$Message") }
            Mock -ModuleName ClaudePolicy Write-Ok { $script:Events.Add("ok:$Message") }
            $script:DeclaredShaM = Get-TestSha -Path $script:DeclaredM
            function script:Write-MatchingTarget { Write-TestFile -Path $script:TargetM -Text ([System.IO.File]::ReadAllText($script:DeclaredM)) }
            function script:Get-EventIndex {
                param([Parameter(Mandatory)][string]$Pattern)
                for ($i = 0; $i -lt $script:Events.Count; $i++) { if ($script:Events[$i] -like $Pattern) { return $i } }
                return -1
            }
        }

        It 'does not elevate when the policy matches and no drop-in is declared or installed' {
            Write-MatchingTarget
            Install-ClaudePolicy | Should-Be 0
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
            $script:Events | Should-ContainCollection 'ok:Claude Code managed policy is up to date.'
        }

        It 'does not elevate when the policy and the drop-in both match' {
            Write-MatchingTarget
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            Write-TestFile -Path $script:DropInM -Text $script:LocalRender
            Install-ClaudePolicy | Should-Be 0
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
        }

        It 'elevates once with the declared file and the sha256 of the bytes it validated' {
            Install-ClaudePolicy | Should-Be 0
            Should-Invoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript -Times 1 -Exactly
            $script:ElevName | Should-Be 'Set-ClaudePolicy'
            $script:ElevArgs | Should-BeCollection @('-Source', $script:DeclaredM, '-SourceSha256', $script:DeclaredShaM)
            $script:Events | Should-ContainCollection 'info:Installing the Claude Code managed policy (approve the UAC prompt).'
            $script:Events | Should-ContainCollection 'ok:Claude Code managed policy installed.'
        }

        It 'installs the drop-in when a local file exists: the exact entries and the diff come before the elevated call' {
            Write-MatchingTarget
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            Install-ClaudePolicy | Should-Be 0
            $renderSha = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.UTF8Encoding]::new($false).GetBytes($script:LocalRender))).ToLowerInvariant()
            $script:ElevArgs | Should-BeCollection @('-Source', $script:DeclaredM, '-SourceSha256', $script:DeclaredShaM, '-DropInSource', $script:RenderM, '-DropInSha256', $renderSha)
            # The render existed, byte for byte, while the elevated script ran, and is gone after.
            $script:RenderAtCall | Should-Be $script:LocalRender
            Test-Path -LiteralPath $script:RenderM | Should-BeFalse
            $elevateAt = $script:Events.IndexOf('elevate')
            $header = Get-EventIndex -Pattern "host:Claude Code drop-in $($script:DropInM), from $($script:LocalM), allows:"
            $widen = $script:Events.IndexOf('host:These entries widen the allowlist on this machine.')
            ($header -ge 0 -and $header -lt $widen -and $widen -lt $elevateAt) | Should-BeTrue -Because 'the entries are shown before the UAC prompt'
            $script:Events | Should-ContainCollection 'host:    { "serverUrl": "http://127.0.0.1:5055/mcp" }'
            $script:Events | Should-ContainCollection 'host:No drop-in is installed now, so every entry above is new.'
            $script:Events | Should-ContainCollection "ok:Machine-local MCP servers from $($script:LocalM) installed."
        }

        It 'shows a line diff against the installed drop-in before the elevated call' {
            Write-MatchingTarget
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            Write-TestFile -Path $script:DropInM -Text "{`n  `"allowedMcpServers`": [`n    { `"serverUrl`": `"http://127.0.0.1:6000/mcp`" }`n  ]`n}`n"
            Install-ClaudePolicy | Should-Be 0
            $elevateAt = $script:Events.IndexOf('elevate')
            $changes = $script:Events.IndexOf("host:Changes from $($script:DropInM) (- installed, + to install):")
            $added = $script:Events.IndexOf('host:+    { "serverCommand": ["uvx", "local-tool@1.0.0"] },')
            $removed = $script:Events.IndexOf('host:-    { "serverUrl": "http://127.0.0.1:6000/mcp" }')
            $kept = $script:Events.IndexOf('host: {')
            ($changes -ge 0 -and $added -gt $changes -and $removed -gt $changes -and $kept -gt $changes -and $added -lt $elevateAt -and $removed -lt $elevateAt) | Should-BeTrue
        }

        It 'removes a stale drop-in: -RemoveDropIn, with a warning before the elevated call' {
            Write-MatchingTarget
            Write-TestFile -Path $script:DropInM -Text $script:LocalRender
            Install-ClaudePolicy | Should-Be 0
            $script:ElevArgs | Should-BeCollection @('-Source', $script:DeclaredM, '-SourceSha256', $script:DeclaredShaM, '-RemoveDropIn')
            $warn = Get-EventIndex -Pattern "warn:No machine-local MCP servers are declared ($($script:LocalM)), so the installed drop-in $($script:DropInM) will be removed; a backup is kept beside it."
            ($warn -ge 0 -and $warn -lt $script:Events.IndexOf('elevate')) | Should-BeTrue
        }

        It 'a refused local file (<Name>) warns and installs nothing local, but still the managed policy' -ForEach @(
            @{ Name = 'a catalogue name'; Owner = ''; Text = '[{"name": "reserved-one", "url": "https://example.com/mcp"}]'; Reason = 'already in the catalogue' }
            @{ Name = 'a foreign owner'; Owner = 'S-1-5-21-1-2-3-1001'; Text = '[{"name": "x", "url": "https://example.com/mcp"}]'; Reason = 'must be owned by you' }
        ) {
            Write-TestFile -Path $script:LocalM -Text $Text
            # An installed drop-in is left alone: it would otherwise be stale and removed.
            Write-TestFile -Path $script:DropInM -Text $script:LocalRender
            if ($Owner) {
                $script:ForeignOwner = $Owner
                Mock -ModuleName ClaudePolicy Get-ClaudePolicyStreamSecurity { New-TestSecurity -Kind File -Owner $script:ForeignOwner -Rule @(@{ Sid = $script:ForeignOwner; Rights = 'FullControl' }) }
            }
            Install-ClaudePolicy | Should-Be 0
            $script:ElevArgs | Should-BeCollection @('-Source', $script:DeclaredM, '-SourceSha256', $script:DeclaredShaM)
            $warn = Get-EventIndex -Pattern "warn:The machine-local MCP file $($script:LocalM) was refused, so no machine-local server is installed or removed: *$Reason*"
            ($warn -ge 0 -and $warn -lt $script:Events.IndexOf('elevate')) | Should-BeTrue
            Test-Path -LiteralPath $script:RenderM | Should-BeFalse
        }

        It 'a refused local file with the policy in place elevates nothing' {
            Write-MatchingTarget
            Write-TestFile -Path $script:LocalM -Text '[{'
            Install-ClaudePolicy | Should-Be 0
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
        }

        It 'warns before the prompt that a <State> policy will be replaced, then names the new backup' -ForEach @(
            @{ State = 'differs'; Text = '{ "operator": "hand-written" }'; Warning = 'The installed Claude Code policy differs and will be replaced; the previous file is kept beside it as managed-settings.json.backup.<UTC stamp>.' }
            @{ State = 'unreadable'; Text = '{ not json'; Warning = 'The installed Claude Code policy cannot be read or is not valid JSON (Claude Code may not start or may run without the policy); it will be replaced and the previous file kept beside it as managed-settings.json.backup.<UTC stamp>.' }
        ) {
            Write-TestFile -Path $script:TargetM -Text $Text
            $script:Backups.Enqueue('C:\old.backup')
            $script:Backups.Enqueue('C:\new.backup')
            Install-ClaudePolicy | Should-Be 0
            $warnAt = $script:Events.IndexOf("warn:$Warning")
            $keptAt = $script:Events.IndexOf('info:The previous Claude Code policy is kept as C:\new.backup.')
            $elevateAt = $script:Events.IndexOf('elevate')
            ($warnAt -ge 0 -and $warnAt -lt $elevateAt) | Should-BeTrue -Because 'the warning comes before the UAC prompt'
            ($keptAt -gt $elevateAt) | Should-BeTrue -Because 'the backup is named after the elevated script ran'
        }

        It 'names no backup when the elevated script made none, or failed; returns its exit code' {
            Write-TestFile -Path $script:TargetM -Text '{ "operator": "hand-written" }'
            $script:Backups.Enqueue('C:\old.backup')
            $script:Backups.Enqueue('C:\old.backup')
            Install-ClaudePolicy | Should-Be 0
            @($script:Events | Where-Object { $_ -like 'info:The previous Claude Code policy is kept as*' }) | Should-BeCollection @()
            $script:Events.Clear()
            $script:ElevExit = 2
            Install-ClaudePolicy | Should-Be 2
            @($script:Events | Where-Object { $_ -like 'ok:*' -or $_ -like 'info:The previous*' }) | Should-BeCollection @()
        }

        It 'while suspended: passes -Resume, says so first, and diffs against the suspended drop-in' {
            Write-TestFile -Path (Join-Path $script:SuspendedM 'managed-settings.json.20261202T101112Z') -Text '{}'
            Write-TestFile -Path (Join-Path $script:SuspendedM '50-local.json.20261202T101112Z') -Text $script:LocalRender
            Write-TestFile -Path $script:LocalM -Text '[{"name": "local-http", "url": "http://127.0.0.1:5055/mcp"}]'
            Install-ClaudePolicy -Resume | Should-Be 0
            $script:ElevArgs[-1] | Should-Be '-Resume'
            $script:ElevArgs | Should-ContainCollection '-DropInSource'
            $warn = Get-EventIndex -Pattern 'warn:Claude Code MCP policy SUSPENDED since 2026-12-02T10:11:12Z; run pwsh -File script\mcp.ps1 policy resume. This run installs the declared policy and ends the suspension.'
            $changes = Get-EventIndex -Pattern "host:Changes from $(Join-Path $script:SuspendedM '50-local.json.20261202T101112Z') (- installed, + to install):"
            $elevateAt = $script:Events.IndexOf('elevate')
            ($warn -ge 0 -and $warn -lt $elevateAt -and $changes -ge 0 -and $changes -lt $elevateAt) | Should-BeTrue
            $script:Events | Should-ContainCollection 'host:-    { "serverCommand": ["uvx", "local-tool@1.0.0"] },'
        }

        It 'refuses -Resume when the policy is not suspended, without elevating' {
            { Install-ClaudePolicy -Resume } | Should-Throw -ExceptionMessage '*not suspended*'
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
        }

        It 'refuses an invalid declared policy, naming the problems, without elevating' {
            $policy = Read-ClaudePolicy -Path $script:DeclaredM
            $policy.allowedMcpServers += @{ serverName = 'github' }
            [System.IO.File]::WriteAllText($script:DeclaredM, (ConvertTo-Json -InputObject $policy -Depth 10))
            { Install-ClaudePolicy } | Should-Throw -ExceptionMessage '*mcp\managed-settings.json is invalid*serverName*'
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
        }

        It 'refuses a declared policy with an entry the catalogue does not have, before any elevation' {
            # A well-formed pinned entry passes every entry rule, but it is not in the catalogue.
            $text = [System.IO.File]::ReadAllText($script:DeclaredM).Replace("  `"allowedMcpServers`": [`n", "  `"allowedMcpServers`": [`n    { `"serverCommand`": [`"npx`", `"-y`", `"something@1.0.0`"] },`n")
            [System.IO.File]::WriteAllText($script:DeclaredM, $text)
            @(Test-ClaudePolicyCatalogue -Policy (Read-ClaudePolicy -Path $script:DeclaredM)) | Should-BeCollection @()
            { Install-ClaudePolicy } | Should-Throw -ExceptionMessage '*mcp\managed-settings.json is not the render of mcp\catalogue.json, so nothing was installed*Re-render it*'
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
        }

        It 'refuses a catalogue that moved on without a new render, before any elevation' {
            [System.IO.File]::WriteAllText($script:CatalogueM, [System.IO.File]::ReadAllText($script:CatalogueM).Replace('reserved-one@1.0.0', 'reserved-one@1.0.1'))
            { Install-ClaudePolicy } | Should-Throw -ExceptionMessage '*not the render of mcp\catalogue.json*'
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
        }

        It 'refuses an invalid catalogue, naming it, before any elevation' {
            [System.IO.File]::WriteAllText($script:CatalogueM, "[`n  { `"name`": `"reserved-one`", `"source`": `"user`", `"command`": [`"cmd`", `"/c`", `"npx`", `"x`"] }`n]`n")
            { Install-ClaudePolicy } | Should-Throw -ExceptionMessage '*mcp\catalogue.json: reserved-one: cmd is a shell*'
            Should-NotInvoke -ModuleName ClaudePolicy -CommandName Invoke-ElevatedScript
        }

        It 'lets a declined UAC prompt through, and removes the render' {
            Write-TestFile -Path $script:LocalM -Text $script:LocalText
            Mock -ModuleName ClaudePolicy Invoke-ElevatedScript { throw 'The operation was canceled by the user.' }
            { Install-ClaudePolicy } | Should-Throw -ExceptionMessage '*canceled*'
            Test-Path -LiteralPath $script:RenderM | Should-BeFalse
        }

        It 'warns about drop-ins that are not its own' {
            Write-MatchingTarget
            Write-TestFile -Path (Join-Path (Split-Path -Parent $script:DropInM) '10-other.json') -Text '{}'
            Install-ClaudePolicy | Should-Be 0
            $script:Events | Should-ContainCollection "warn:Other drop-ins in $(Split-Path -Parent $script:DropInM) also widen the policy: 10-other.json. verify fails until they are removed."
        }
    }
}

Describe 'Install-ClaudePolicy through Set-ClaudePolicy.ps1' {
    # Both sides for real: the module's Install-ClaudePolicy, and the elevated script dot-sourced
    # in this process in place of the UAC launch. ProgramFiles and LOCALAPPDATA point at
    # TestDrive in this process only, so both resolve the same directories; the declared policy
    # and the catalogue are the repository's, read and never written.
    BeforeAll {
        $env:SETUP_DEV_WIN_NO_MAIN = '1'
        . (Join-Path $script:Root 'script/elevated/Set-ClaudePolicy.ps1')
        $script:Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        function script:ConvertTo-TestParameter {
            # -Name value pairs and bare switches, as Invoke-ElevatedScript passes them.
            param([string[]]$Token)
            $parameters = @{}
            $i = 0
            while ($i -lt $Token.Count) {
                $name = $Token[$i].TrimStart('-')
                if ($i + 1 -lt $Token.Count -and -not $Token[$i + 1].StartsWith('-')) {
                    $parameters[$name] = $Token[$i + 1]
                    $i += 2
                }
                else {
                    $parameters[$name] = $true
                    $i++
                }
            }
            $parameters
        }
    }
    AfterAll { Remove-Item Env:\SETUP_DEV_WIN_NO_MAIN -ErrorAction SilentlyContinue }

    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $script:SavedLocalAppData = $env:LOCALAPPDATA
        $script:SavedLocal = $env:SETUP_DEV_WIN_MCP_LOCAL
        $base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $base | Out-Null
        $env:ProgramFiles = Join-Path $base 'pf'
        $env:LOCALAPPDATA = Join-Path $base 'lad'
        $env:SETUP_DEV_WIN_MCP_LOCAL = Join-Path $base 'mcp-local.json'
        $script:ElevatedLogPath = Join-Path $base 'elevated.log'
        $script:E2eTarget = Join-Path (Join-Path $env:ProgramFiles 'ClaudeCode') 'managed-settings.json'
        $script:E2eDropIn = Join-Path (Join-Path (Join-Path $env:ProgramFiles 'ClaudeCode') 'managed-settings.d') '50-local.json'
        $script:E2eRender = "{`n  `"allowedMcpServers`": [`n    { `"serverUrl`": `"http://127.0.0.1:5055/mcp`" }`n  ]`n}`n"
        Mock Get-PolicyPathSecurity { New-CleanDirectorySecurity }
        Mock Write-Host {}
        Mock -ModuleName ClaudePolicy Get-ClaudePolicyStreamSecurity { New-TestSecurity -Kind File -Owner $script:Me -Rule @(@{ Sid = $script:Me; Rights = 'FullControl' }) }
        Mock -ModuleName ClaudePolicy Write-Host {}
        Mock -ModuleName ClaudePolicy Write-Info {}
        Mock -ModuleName ClaudePolicy Write-Warn {}
        Mock -ModuleName ClaudePolicy Write-Ok {}
        Mock -ModuleName ClaudePolicy Invoke-ElevatedScript {
            $parameters = ConvertTo-TestParameter -Token $ArgumentList
            Invoke-ElevatedMain @parameters
        }
    }
    AfterEach {
        $env:ProgramFiles = $script:SavedProgramFiles
        $env:LOCALAPPDATA = $script:SavedLocalAppData
        $env:SETUP_DEV_WIN_MCP_LOCAL = $script:SavedLocal
    }

    It 'installs the policy and the drop-in when a local file exists, then removes the drop-in once it is gone' {
        [System.IO.File]::WriteAllText($env:SETUP_DEV_WIN_MCP_LOCAL, '[{"name": "local-http", "url": "http://127.0.0.1:5055/mcp"}]')
        Install-ClaudePolicy | Should-Be 0
        [System.IO.File]::ReadAllText($script:E2eTarget) | Should-Be ([System.IO.File]::ReadAllText($script:Declared))
        [System.IO.File]::ReadAllText($script:E2eDropIn) | Should-Be $script:E2eRender
        Get-ClaudePolicyState | Should-Be 'matches'
        Get-ClaudePolicyDropInState -Expected $script:E2eRender | Should-Be 'matches'
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:E2eTarget) -Recurse -Force -File | Where-Object Name -Like '*.new') | Should-BeCollection @()
        Test-Path -LiteralPath (Get-ClaudePolicyDropInSourcePath) | Should-BeFalse

        Remove-Item -LiteralPath $env:SETUP_DEV_WIN_MCP_LOCAL
        Get-ClaudePolicyDropInState | Should-Be 'stale'
        Install-ClaudePolicy | Should-Be 0
        Test-Path -LiteralPath $script:E2eDropIn | Should-BeFalse
        Get-ClaudePolicyDropInState | Should-Be 'absent'
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:E2eDropIn) -Force | Where-Object Name -Like '50-local.json.backup.*').Count | Should-Be 1
    }

    It 'suspends both files, reports SUSPENDED, and resumes from the declared state' {
        [System.IO.File]::WriteAllText($env:SETUP_DEV_WIN_MCP_LOCAL, '[{"name": "local-http", "url": "http://127.0.0.1:5055/mcp"}]')
        Install-ClaudePolicy | Should-Be 0
        Invoke-ElevatedMain -Suspend | Should-Be 0
        Get-ClaudePolicyState | Should-Be 'suspended'
        Test-Path -LiteralPath $script:E2eDropIn | Should-BeFalse
        Get-ClaudePolicySuspendedMessage -Since (Get-ClaudePolicySuspendedSince) | Should-MatchString '\AClaude Code MCP policy SUSPENDED since \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z; run pwsh -File script\\mcp\.ps1 policy resume\z'
        Install-ClaudePolicy -Resume | Should-Be 0
        Get-ClaudePolicyState | Should-Be 'matches'
        Get-ClaudePolicyDropInState -Expected $script:E2eRender | Should-Be 'matches'
        Test-ClaudePolicySuspended | Should-BeFalse
    }
}

Describe 'the real ACL of a policy directory' {
    # Unmocked: Get-ClaudePolicyPathSecurity and Get-PolicyPathSecurity read a TestDrive
    # directory whose ACL is set with Set-Acl, so the real read runs in CI. Only the target path
    # is redirected, on both sides.
    BeforeAll {
        $env:SETUP_DEV_WIN_NO_MAIN = '1'
        . (Join-Path $script:Root 'script/elevated/Set-ClaudePolicy.ps1')
        $script:Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $principal = [System.Security.Principal.WindowsPrincipal]::new([System.Security.Principal.WindowsIdentity]::GetCurrent())
        $script:Elevated = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    AfterAll { Remove-Item Env:\SETUP_DEV_WIN_NO_MAIN -ErrorAction SilentlyContinue }

    BeforeEach {
        $script:RealDir = Join-Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) 'ClaudeCode'
        New-Item -ItemType Directory -Path $script:RealDir | Out-Null
        $target = Join-Path $script:RealDir 'managed-settings.json'
        Mock Get-PolicyTargetPath ({ $target }.GetNewClosure())
        Mock -ModuleName ClaudePolicy Get-ClaudePolicyTargetPath ({ $target }.GetNewClosure())
        Mock Write-Host {}
        function script:Set-RealDirectoryAcl {
            # Only SYSTEM and Administrators may write; the owner is -Owner.
            param([Parameter(Mandatory)][string]$Owner)
            $acl = New-TestSecurity -Owner $Owner -Rule @(@{ Sid = $script:SidSystem; Rights = 'FullControl' }, @{ Sid = $script:SidAdmins; Rights = 'FullControl' })
            $acl.SetAccessRuleProtection($true, $false)
            Set-Acl -LiteralPath $script:RealDir -AclObject $acl
            (Get-Acl -LiteralPath $script:RealDir).GetOwner([System.Security.Principal.SecurityIdentifier]).Value | Should-Be $Owner
        }
    }

    It 'refuses a directory the runner''s own account owns, though no ACE lets it write' {
        if ($script:Me -in $script:SidSystem, $script:SidAdmins) {
            Set-ItResult -Skipped -Because 'the runner account is itself an allowed owner'
            return
        }
        Set-RealDirectoryAcl -Owner $script:Me
        $expected = "$($script:RealDir) is owned by *$($script:Me)*; only SYSTEM, Administrators or TrustedInstaller may own a policy directory"
        $fromModule = @(Get-ClaudePolicyIntegrityProblem)
        $fromScript = @(Get-PolicyIntegrityProblem)
        $fromModule.Count | Should-Be 1
        $fromModule[0] | Should-BeLikeString $expected
        $fromScript | Should-BeCollection $fromModule
    }

    It 'accepts a directory Administrators own (needs an elevated runner)' {
        if (-not $script:Elevated) {
            Set-ItResult -Skipped -Because 'only an elevated process can make Administrators the owner'
            return
        }
        Set-RealDirectoryAcl -Owner $script:SidAdmins
        @(Get-ClaudePolicyIntegrityProblem) | Should-BeCollection @()
        @(Get-PolicyIntegrityProblem) | Should-BeCollection @()
    }
}
