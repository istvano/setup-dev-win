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

    It 'names allowManagedMcpServersOnly set to false' {
        $policy = Get-FreshPolicy
        $policy.allowManagedMcpServersOnly = $false
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*allowManagedMcpServersOnly*'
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
        function script:Get-PolicyDirName {
            @(Get-ChildItem -LiteralPath $script:PolicyDir -Force | ForEach-Object Name | Sort-Object)
        }
        function script:Write-ExistingTarget {
            param([Parameter(Mandatory)][string]$Text)
            New-Item -ItemType Directory -Path $script:PolicyDir -Force | Out-Null
            [System.IO.File]::WriteAllText($script:PolicyTarget, $Text)
        }
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'refuses a -Source that is a copy of the declared file elsewhere, and writes nothing' {
        $copy = Join-Path $TestDrive "copy-$([guid]::NewGuid().ToString('N')).json"
        Copy-Item -LiteralPath $script:Declared -Destination $copy
        Invoke-ElevatedMain -Source $copy | Should-Be 2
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
        Invoke-ElevatedMain -Source $source | Should-Be 0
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
        Invoke-ElevatedMain -Source $bad | Should-Be 2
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
        Invoke-ElevatedMain -Source $link | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *reparse point*'
    }

    It 'refuses a declared file that is missing' {
        $missing = Join-Path $TestDrive "missing-$([guid]::NewGuid().ToString('N')).json"
        Mock Get-PolicyDeclaredPath ({ $missing }.GetNewClosure())
        Invoke-ElevatedMain -Source $missing | Should-Be 2
        Test-Path -LiteralPath $script:PolicyDir | Should-BeFalse
    }

    It 'an absent target: creates the directory and writes through a temp file in it' {
        $script:Moves = [System.Collections.Generic.List[hashtable]]::new()
        Mock Move-PolicyFile {
            $script:Moves.Add(@{ Path = $Path; Destination = $Destination })
            [System.IO.File]::Move($Path, $Destination, $true)
        }
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 0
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
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 0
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
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 0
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
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 0
        Should-NotInvoke Move-PolicyFile
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be $text
        Get-PolicyDirName | Should-BeCollection @('managed-settings.json')
    }

    It 'a write failure exits 1, logs [fail], and leaves no temp file' {
        Mock Move-PolicyFile { throw 'Access to the path is denied.' }
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 1
        Test-Path -LiteralPath $script:PolicyTarget | Should-BeFalse
        Get-PolicyDirName | Should-BeCollection @()
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *Access to the path is denied*'
    }

    It 'a failed replace keeps the original target and its backup' {
        Write-ExistingTarget -Text '{ "operator": "hand-written" }'
        Mock Move-PolicyFile { throw 'The process cannot access the file.' }
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 1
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
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 1
        [System.IO.File]::ReadAllText($backup) | Should-Be 'earlier backup'
        [System.IO.File]::ReadAllText($script:PolicyTarget) | Should-Be '{ "operator": "hand-written" }'
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *'
    }

    It 'a file where the directory should be exits 1 and logs [fail]' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:PolicyDir) | Out-Null
        [System.IO.File]::WriteAllText($script:PolicyDir, 'not a directory')
        Invoke-ElevatedMain -Source $script:Declared | Should-Be 1
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '*`[fail`] *'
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
