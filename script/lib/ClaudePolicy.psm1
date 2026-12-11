#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# The Claude Code managed policy: the Mac's approved MCP catalogue, installed as the Windows
# managed-settings.json. This module declares and validates it, names the installed target
# and compares the two; script/elevated/Set-ClaudePolicy.ps1 writes it. The rules are the Mac's
# (setup-dev-mac tests/mcp-policy.sh): servers are allowlisted by serverCommand or serverUrl,
# never by serverName, and every package spec carries an explicit version. The URL and command
# rules are McpCatalogue.psm1's (Get-McpUrlProblem, Get-McpCommandProblem): one implementation
# for the catalogue, the local file and the policy, so the three cannot drift apart.
#
# Servers this machine alone needs live in the machine-local file
# (%USERPROFILE%\.config\setup-dev-win\mcp-local.json, or SETUP_DEV_WIN_MCP_LOCAL) and are
# installed as the drop-in managed-settings.d\50-local.json, which Claude Code merges with the
# managed file. Install-ClaudePolicy is the one path to both: it validates, renders the drop-in,
# shows what it allows, and makes one elevated call. The policy can be suspended: the elevated
# script moves both files to suspended\, and any install ends the suspension.

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'Common.psm1') -Force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'McpCatalogue.psm1') -Force

$script:TopLevelKeys = @('allowManagedMcpServersOnly', 'allowedMcpServers', 'deniedMcpServers', 'wslInheritsWindowsSettings')
$script:DropInName = '50-local.json'
$script:SidSystem = 'S-1-5-18'
$script:SidAdministrators = 'S-1-5-32-544'
$script:SidTrustedInstaller = 'S-1-5-80-956008885-3425870976-2464573445-421718599-2238075698'
# FileSystemRights bits that let a principal change a file or what a directory holds: WriteData
# (create files), AppendData (create directories), DeleteSubdirectoriesAndFiles, Delete,
# ChangePermissions, TakeOwnership, GENERIC_WRITE and GENERIC_ALL. Set-ClaudePolicy.ps1 carries
# the same mask; a test asserts the two name the same writers.
$script:WriteMask = 0x2 -bor 0x4 -bor 0x40 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x40000000 -bor 0x10000000
$script:SuspendedHint = 'run pwsh -File script\mcp.ps1 policy resume'

function Get-ClaudePolicyDeclaredPath {
    <#
    .SYNOPSIS
        The declared policy file in the repository.
    .OUTPUTS
        [string] <repo>\mcp\managed-settings.json
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Join-Path -Path (Join-Path -Path $repo -ChildPath 'mcp') -ChildPath 'managed-settings.json'
}

function Read-ClaudePolicy {
    <#
    .SYNOPSIS
        Reads a policy file as a hashtable.
    .PARAMETER Path
        The JSON file to read.
    .OUTPUTS
        [hashtable]. Throws when the file is missing, is not valid JSON or is not a JSON object.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "The Claude Code policy file is missing: $Path"
    }
    $parsed = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
    if ($parsed -isnot [hashtable]) {
        throw "The Claude Code policy file is not a JSON object: $Path"
    }
    return $parsed
}

function Get-ClaudePolicyEntryProblem {
    # Internal. The problems of one allowedMcpServers entry. Keys are compared exactly, as
    # Claude Code reads them; the value rules are McpCatalogue.psm1's.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][int]$Index,
        [AllowNull()]$Entry
    )
    $where = "allowedMcpServers[$Index]"
    if ($Entry -isnot [System.Collections.IDictionary]) { return @("$where is not an object.") }
    $keys = @($Entry.PSBase.Keys)
    if ($keys.Count -ne 1) { return @("$where must have exactly one key, serverCommand or serverUrl; it has: $($keys -join ', ').") }
    $key = [string]$keys[0]
    $value = $Entry[$key]
    if ($key -ceq 'serverName') { return @("$where uses serverName; allowlist by serverCommand or serverUrl.") }
    if ($key -ceq 'serverUrl') {
        return @(Get-McpUrlProblem -Url $value | ForEach-Object { "$where serverUrl: $_." })
    }
    if ($key -cne 'serverCommand') { return @("$where has the unknown key $key; the only keys are serverCommand and serverUrl.") }
    return @(Get-McpCommandProblem -Command $value | ForEach-Object { "$where serverCommand: $_." })
}

function Test-ClaudePolicyCatalogue {
    <#
    .SYNOPSIS
        Validates a policy against the catalogue rules.
    .PARAMETER Policy
        The parsed policy, as Read-ClaudePolicy returns it.
    .OUTPUTS
        [string[]] The problems found; empty when the policy is valid.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Policy
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    foreach ($key in $Policy.Keys) {
        if ($script:TopLevelKeys -notcontains $key) { $problems.Add("Unknown top-level key: $key.") }
    }
    # allowManagedMcpServersOnly is false, written out (ADR-035): the allowlist is a soft one,
    # so project and user settings can add entries. wslInheritsWindowsSettings stays true.
    $flags = [ordered]@{ allowManagedMcpServersOnly = $false; wslInheritsWindowsSettings = $true }
    foreach ($flag in $flags.Keys) {
        $wanted = $flags[$flag].ToString().ToLowerInvariant()
        if (-not $Policy.ContainsKey($flag)) { $problems.Add("$flag is missing; it must be $wanted.") }
        elseif ($Policy[$flag] -isnot [bool] -or $Policy[$flag] -ne $flags[$flag]) { $problems.Add("$flag must be $wanted.") }
    }
    if (-not $Policy.ContainsKey('deniedMcpServers')) { $problems.Add('deniedMcpServers is missing.') }
    elseif ($Policy['deniedMcpServers'] -isnot [System.Collections.IList]) { $problems.Add('deniedMcpServers must be a list (a JSON array).') }
    if (-not $Policy.ContainsKey('allowedMcpServers')) {
        $problems.Add('allowedMcpServers is missing.')
    }
    else {
        $index = 0
        foreach ($entry in @($Policy['allowedMcpServers'])) {
            foreach ($problem in @(Get-ClaudePolicyEntryProblem -Index $index -Entry $entry)) { $problems.Add($problem) }
            $index++
        }
    }
    return $problems.ToArray()
}

function Get-ClaudePolicyTargetPath {
    <#
    .SYNOPSIS
        The installed Windows policy file Claude Code reads.
    .DESCRIPTION
        %ProgramFiles%\ClaudeCode\managed-settings.json. The legacy ProgramData location is not
        read by Claude Code and is never used.
    .OUTPUTS
        [string] The target path. Throws when ProgramFiles is not set.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (-not $env:ProgramFiles) { throw 'ProgramFiles is not set; cannot locate the Claude Code managed settings.' }
    Join-Path -Path (Join-Path -Path $env:ProgramFiles -ChildPath 'ClaudeCode') -ChildPath 'managed-settings.json'
}

function ConvertTo-ClaudePolicyCanonicalJson {
    # Internal. Compact JSON with object keys sorted (ordinal) at every depth and array order
    # kept, so two documents compare equal exactly when their parsed values are equal: key
    # order and whitespace do not count. Set-ClaudePolicy.ps1 carries a copy of this function
    # (it runs elevated and imports nothing); a test asserts the two give the same output.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]$Value
    )
    if ($Value -is [System.Collections.IDictionary]) {
        # PSBase: a key named "Keys" must not shadow the dictionary's own Keys property.
        $keys = [string[]]@($Value.PSBase.Keys)
        [Array]::Sort($keys, [System.StringComparer]::Ordinal)
        $members = foreach ($key in $keys) {
            (ConvertTo-Json -InputObject $key -Compress) + ':' + (ConvertTo-ClaudePolicyCanonicalJson -Value $Value[$key])
        }
        return '{' + (@($members) -join ',') + '}'
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        $items = foreach ($item in $Value) { ConvertTo-ClaudePolicyCanonicalJson -Value $item }
        return '[' + (@($items) -join ',') + ']'
    }
    return [string](ConvertTo-Json -InputObject $Value -Compress)
}

function Get-ClaudePolicyState {
    <#
    .SYNOPSIS
        Compares the installed policy with the declared one.
    .DESCRIPTION
        Parsed comparison: key order and whitespace are not a difference. Reads only.
    .OUTPUTS
        [string] suspended (suspended\ exists: the policy was moved aside, see
        Get-ClaudePolicySuspendedSince), absent (no target file), matches, differs, or
        unreadable (the target exists but cannot be read, for example access is denied, or is
        not a JSON object; Claude Code may not start, or may run without the policy).
        Throws when the declared file itself cannot be read.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (Test-ClaudePolicySuspended) { return 'suspended' }
    $target = Get-ClaudePolicyTargetPath
    if (-not (Test-Path -LiteralPath $target)) { return 'absent' }
    $declared = Read-ClaudePolicy -Path (Get-ClaudePolicyDeclaredPath)
    try {
        $installed = Read-ClaudePolicy -Path $target
    }
    catch {
        return 'unreadable'
    }
    if ((ConvertTo-ClaudePolicyCanonicalJson -Value $installed) -ceq (ConvertTo-ClaudePolicyCanonicalJson -Value $declared)) {
        return 'matches'
    }
    return 'differs'
}

function Get-ClaudePolicyLatestBackup {
    <#
    .SYNOPSIS
        The newest backup Set-ClaudePolicy.ps1 left beside the installed policy.
    .DESCRIPTION
        Looks for managed-settings.json.backup.<UTC yyyyMMddTHHmmssfffZ> in the target's
        directory, which a standard user can read. The newest is chosen by its stamp, not
        by file time: a backup is a copy and keeps the original's write time. Reads only and
        never throws for a missing or unreadable directory.
    .OUTPUTS
        [string] The backup's full path, or an empty string when there is none.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $directory = Split-Path -Parent (Get-ClaudePolicyTargetPath)
    try {
        $names = @(Get-ChildItem -LiteralPath $directory -File -Force -ErrorAction Stop |
                Where-Object { $_.Name -match '^managed-settings\.json\.backup\.\d{8}T\d{9}Z$' } |
                ForEach-Object Name)
    }
    catch {
        return ''
    }
    if ($names.Count -eq 0) { return '' }
    $sorted = [string[]]$names
    [Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    return (Join-Path -Path $directory -ChildPath $sorted[-1])
}

function Get-ClaudePolicyDirectory {
    # Internal. %ProgramFiles%\ClaudeCode: the target's directory, so a mocked target moves
    # the drop-in and suspended\ with it.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Split-Path -Parent (Get-ClaudePolicyTargetPath)
}

function Get-ClaudePolicyDropInTargetPath {
    <#
    .SYNOPSIS
        The installed machine-local drop-in.
    .OUTPUTS
        [string] %ProgramFiles%\ClaudeCode\managed-settings.d\50-local.json
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Join-Path -Path (Get-ClaudePolicyDirectory) -ChildPath 'managed-settings.d') -ChildPath $script:DropInName
}

function Get-ClaudePolicySuspendedPath {
    <#
    .SYNOPSIS
        The directory a suspension moves the policy into.
    .OUTPUTS
        [string] %ProgramFiles%\ClaudeCode\suspended
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Get-ClaudePolicyDirectory) -ChildPath 'suspended'
}

function Get-ClaudePolicyCataloguePath {
    <#
    .SYNOPSIS
        The MCP catalogue in the repository, whose names a local entry must not take.
    .OUTPUTS
        [string] <repo>\mcp\catalogue.json
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Split-Path -Parent (Get-ClaudePolicyDeclaredPath)) -ChildPath 'catalogue.json'
}

function Get-ClaudePolicyLocalPath {
    <#
    .SYNOPSIS
        The machine-local MCP file.
    .DESCRIPTION
        SETUP_DEV_WIN_MCP_LOCAL when set: the operator's override, honoured by setup and verify
        alike. Otherwise %USERPROFILE%\.config\setup-dev-win\mcp-local.json.
    .OUTPUTS
        [string] The path. Throws when neither the override nor USERPROFILE is set.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($env:SETUP_DEV_WIN_MCP_LOCAL) { return $env:SETUP_DEV_WIN_MCP_LOCAL }
    if (-not $env:USERPROFILE) { throw 'USERPROFILE is not set; cannot locate the machine-local MCP file.' }
    Join-Path -Path (Join-Path -Path (Join-Path -Path $env:USERPROFILE -ChildPath '.config') -ChildPath 'setup-dev-win') -ChildPath 'mcp-local.json'
}

function Get-ClaudePolicyDropInSourcePath {
    <#
    .SYNOPSIS
        Where the drop-in is rendered for the elevated script, the only -DropInSource it accepts.
    .OUTPUTS
        [string] %LOCALAPPDATA%\setup-dev-win\50-local.json. Throws when LOCALAPPDATA is not set.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (-not $env:LOCALAPPDATA) { throw 'LOCALAPPDATA is not set; cannot render the machine-local drop-in.' }
    Join-Path -Path (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'setup-dev-win') -ChildPath $script:DropInName
}

function Get-ClaudePolicySha256 {
    # Internal. The lowercase hex sha256 of some bytes, as the elevated script computes it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes
    )
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-ClaudePolicyCurrentUserSid {
    # Internal, mockable. The SID of the user running this process.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function Initialize-ClaudePolicyAclType {
    # Internal. Loads the ACL types; Get-Acl loads them only on its own first use.
    [CmdletBinding()]
    param()
    Add-Type -AssemblyName 'System.Security.AccessControl', 'System.IO.FileSystem.AccessControl', 'System.Security.Principal.Windows'
}

function Get-ClaudePolicyStreamSecurity {
    # Internal, mockable. The security descriptor of an open file: the owner and ACL of the
    # bytes that are read, not of whatever the path names a moment later.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.FileStream]$Stream
    )
    Initialize-ClaudePolicyAclType
    [System.IO.FileSystemAclExtensions]::GetAccessControl($Stream)
}

function Get-ClaudePolicyPathSecurity {
    # Internal, mockable. The security descriptor of a directory or file, by path.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    Initialize-ClaudePolicyAclType
    if (Test-Path -LiteralPath $Path -PathType Container) {
        return [System.IO.FileSystemAclExtensions]::GetAccessControl([System.IO.DirectoryInfo]::new($Path))
    }
    [System.IO.FileSystemAclExtensions]::GetAccessControl([System.IO.FileInfo]::new($Path))
}

function Format-ClaudePolicySid {
    # Internal. A SID for a message: "NAME (SID)" when it translates, else the SID.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Sid
    )
    if (-not $Sid) { return 'nobody' }
    try {
        $name = ([System.Security.Principal.SecurityIdentifier]::new($Sid)).Translate([System.Security.Principal.NTAccount]).Value
        return "$name ($Sid)"
    }
    catch {
        return $Sid
    }
}

function Get-ClaudePolicyAclWriter {
    # Internal. The SIDs, other than -Allowed, that an Allow ACE applying to the object itself
    # gives write, modify or full control (Deny and inherit-only ACEs do not count), sorted.
    # Set-ClaudePolicy.ps1 carries a copy (Get-PolicyWriter); a test asserts the two agree.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]$Security,
        [Parameter(Mandatory)][string[]]$Allowed
    )
    $found = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($rule in @($Security.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))) {
        if ([string]$rule.AccessControlType -ne 'Allow') { continue }
        if (([int]$rule.PropagationFlags -band 2) -ne 0) { continue }
        if (([int]$rule.FileSystemRights -band $script:WriteMask) -eq 0) { continue }
        $sid = [string]$rule.IdentityReference.Value
        if ($Allowed -contains $sid) { continue }
        [void]$found.Add($sid)
    }
    return [string[]]@($found)
}

function Get-ClaudePolicyAclForeignOwner {
    # Internal. The owner's SID when it is not one of -Allowed ('' when there is no owner), else
    # nothing. An owner holds READ_CONTROL and WRITE_DAC without any ACE, so an owner that is not
    # allowed to write can grant itself write. Set-ClaudePolicy.ps1 carries a copy
    # (Get-PolicyForeignOwner); a test asserts the two agree.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]$Security,
        [Parameter(Mandatory)][string[]]$Allowed
    )
    $owner = $Security.GetOwner([System.Security.Principal.SecurityIdentifier])
    $sid = if ($null -ne $owner) { [string]$owner.Value } else { '' }
    if ($sid -and $Allowed -contains $sid) { return [string[]]@() }
    return [string[]]@($sid)
}

function Get-ClaudePolicyLocalAclProblem {
    # Internal. Why the machine-local file's security refuses it: its servers are installed by
    # an administrator, so it must be the current user's alone. Owner the current user; no
    # Allow ACE giving write, modify or full control to anyone but the current user, SYSTEM and
    # Administrators.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]$Security
    )
    $me = Get-ClaudePolicyCurrentUserSid
    $problems = [System.Collections.Generic.List[string]]::new()
    $owner = $Security.GetOwner([System.Security.Principal.SecurityIdentifier])
    $ownerSid = if ($null -ne $owner) { [string]$owner.Value } else { '' }
    if ($ownerSid -ne $me) {
        $problems.Add("must be owned by you, $(Format-ClaudePolicySid -Sid $me); it is owned by $(Format-ClaudePolicySid -Sid $ownerSid)")
    }
    $writers = @(Get-ClaudePolicyAclWriter -Security $Security -Allowed @($me, $script:SidSystem, $script:SidAdministrators) |
            ForEach-Object { Format-ClaudePolicySid -Sid $_ })
    if ($writers.Count -gt 0) {
        $problems.Add("grants write access to $($writers -join ', '); only you, SYSTEM and Administrators may write it")
    }
    return $problems.ToArray()
}

function Read-ClaudePolicyLocal {
    <#
    .SYNOPSIS
        Reads, checks and renders the machine-local MCP file, from one read.
    .DESCRIPTION
        The file is opened once: its owner and ACL are read from the open handle, then its
        bytes, which are validated (the catalogue's rules with -Local: source optional,
        loopback http with an explicit port allowed, no catalogue name) and rendered into the
        drop-in text. A file that is absent, empty or an empty list declares no servers.
        Refused when its owner is not the current user, or when an Allow ACE gives write,
        modify or full control to anyone but the current user, SYSTEM and Administrators.
    .OUTPUTS
        [pscustomobject] Path, Exists, Entries, Problems (empty when the file is accepted) and
        DropInText (the drop-in to install, or '' when the file declares no servers).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $path = Get-ClaudePolicyLocalPath
    $result = [pscustomobject]@{ Path = $path; Exists = $false; Entries = @(); Problems = @(); DropInText = '' }
    if (-not (Test-Path -LiteralPath $path)) { return $result }
    $result.Exists = $true
    try {
        $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    }
    catch {
        $result.Problems = @("cannot be read: $($_.Exception.Message)")
        return $result
    }
    try {
        $problems = @(Get-ClaudePolicyLocalAclProblem -Security (Get-ClaudePolicyStreamSecurity -Stream $stream))
        if ($problems.Count -gt 0) {
            $result.Problems = $problems
            return $result
        }
        $memory = [System.IO.MemoryStream]::new()
        $stream.CopyTo($memory)
        $bytes = $memory.ToArray()
    }
    finally {
        $stream.Dispose()
    }
    try {
        $text = [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        if ([string]::IsNullOrWhiteSpace($text)) { return $result }
        $entries = @(ConvertFrom-McpCatalogueJson -Text $text -Label $path)
        $reserved = @(Read-McpCatalogue -Path (Get-ClaudePolicyCataloguePath) |
                Where-Object { @($_.PSObject.Properties | ForEach-Object Name) -ccontains 'name' } |
                ForEach-Object { [string]$_.name })
    }
    catch {
        $result.Problems = @($_.Exception.Message)
        return $result
    }
    $problems = @(Test-McpCatalogue -Entries $entries -Local -ReservedNames $reserved)
    if ($problems.Count -gt 0) {
        $result.Problems = $problems
        return $result
    }
    $result.Entries = $entries
    if ($entries.Count -gt 0) { $result.DropInText = ConvertTo-McpDropInText -Entries $entries }
    return $result
}

function Get-ClaudePolicyDropInState {
    <#
    .SYNOPSIS
        Compares the installed drop-in with the one the machine-local file renders.
    .PARAMETER Expected
        The drop-in text Read-ClaudePolicyLocal rendered; empty when the local file declares
        no servers.
    .OUTPUTS
        [string] absent (no drop-in installed), matches (byte for byte), differs, or stale (a
        drop-in is installed but no local file declares one).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Expected = ''
    )
    $path = Get-ClaudePolicyDropInTargetPath
    if ($null -eq (Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue)) { return 'absent' }
    if (-not $Expected) { return 'stale' }
    try {
        $installed = [System.IO.File]::ReadAllBytes($path)
    }
    catch {
        return 'differs'
    }
    $want = [System.Text.UTF8Encoding]::new($false).GetBytes($Expected)
    if ([Convert]::ToHexString($installed) -ceq [Convert]::ToHexString($want)) { return 'matches' }
    return 'differs'
}

function Test-ClaudePolicySuspended {
    <#
    .SYNOPSIS
        Is the policy suspended (does suspended\ exist)?
    .OUTPUTS
        [bool]
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return (Test-Path -LiteralPath (Get-ClaudePolicySuspendedPath) -PathType Container)
}

function Get-ClaudePolicySuspendedSince {
    <#
    .SYNOPSIS
        When the policy was suspended, from the stamp on the files moved into suspended\.
    .OUTPUTS
        [datetime] UTC, or $null when the policy is not suspended or no stamp can be read.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param()
    $directory = Get-ClaudePolicySuspendedPath
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return $null }
    $stamps = foreach ($name in @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction SilentlyContinue | ForEach-Object Name)) {
        $match = [regex]::Match($name, '\.(\d{8}T\d{6}Z)\z')
        if ($match.Success) { $match.Groups[1].Value }
    }
    $sorted = [string[]]@($stamps)
    if ($sorted.Count -eq 0) { return $null }
    [Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($sorted[0], 'yyyyMMdd''T''HHmmss''Z''', [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $null }
    return $parsed
}

function Get-ClaudePolicySuspendedMessage {
    <#
    .SYNOPSIS
        The line verify and the mcp command print while the policy is suspended.
    .PARAMETER Since
        Get-ClaudePolicySuspendedSince's answer; $null reads as "an unknown time".
    .OUTPUTS
        [string] Claude Code MCP policy SUSPENDED since <yyyy-MM-ddTHH:mm:ssZ>; run pwsh -File
        script\mcp.ps1 policy resume
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]$Since
    )
    $when = if ($Since -is [datetime]) { $Since.ToUniversalTime().ToString('yyyy-MM-dd''T''HH:mm:ss''Z''', [System.Globalization.CultureInfo]::InvariantCulture) } else { 'an unknown time' }
    return "Claude Code MCP policy SUSPENDED since $when; $script:SuspendedHint"
}

function Get-ClaudePolicyOtherDropIn {
    <#
    .SYNOPSIS
        The drop-ins in managed-settings.d other than 50-local.json.
    .DESCRIPTION
        Claude Code merges every managed-settings.d\*.json, so any other one can widen the
        allowlist or change allowManagedMcpServersOnly. Hidden files count. Reads only.
    .OUTPUTS
        [string[]] Their names, sorted; empty when there are none.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $directory = Split-Path -Parent (Get-ClaudePolicyDropInTargetPath)
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return @() }
    $names = [string[]]@(Get-ChildItem -LiteralPath $directory -Force |
            Where-Object { $_.Name.EndsWith('.json', [System.StringComparison]::OrdinalIgnoreCase) -and $_.Name -ine $script:DropInName } |
            ForEach-Object Name)
    [Array]::Sort($names, [System.StringComparer]::Ordinal)
    return $names
}

function Test-ClaudePolicyReparsePoint {
    # Internal. Is the path a reparse point (a symbolic link or junction)? A dangling link counts.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    return ($null -ne $item -and $item.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint))
}

function Get-ClaudePolicyIntegrityProblem {
    <#
    .SYNOPSIS
        Problems with the installed policy's directories and files.
    .DESCRIPTION
        %ProgramFiles%\ClaudeCode and managed-settings.d must be plain directories (not reparse
        points), owned by SYSTEM, Administrators or TrustedInstaller (an owner can grant itself
        write without any ACE), that grant write, modify or full control to no one but those
        three: a writer there could replace the policy or add a drop-in. The
        installed managed-settings.json and 50-local.json must not be reparse points. What does
        not exist is not checked. Set-ClaudePolicy.ps1 refuses the same things before it
        installs; a test asserts the two agree.
    .OUTPUTS
        [string[]] The problems; empty when there are none.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $problems = [System.Collections.Generic.List[string]]::new()
    $allowed = @($script:SidSystem, $script:SidAdministrators, $script:SidTrustedInstaller)
    foreach ($path in @((Get-ClaudePolicyDirectory), (Split-Path -Parent (Get-ClaudePolicyDropInTargetPath)))) {
        if ($null -eq (Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue)) { continue }
        if (Test-ClaudePolicyReparsePoint -Path $path) {
            $problems.Add("$path is a reparse point (a link); the policy directory must be a plain directory")
            continue
        }
        $security = Get-ClaudePolicyPathSecurity -Path $path
        foreach ($owner in @(Get-ClaudePolicyAclForeignOwner -Security $security -Allowed $allowed)) {
            $problems.Add("$path is owned by $(Format-ClaudePolicySid -Sid $owner); only SYSTEM, Administrators or TrustedInstaller may own a policy directory")
        }
        $writers = @(Get-ClaudePolicyAclWriter -Security $security -Allowed $allowed |
                ForEach-Object { Format-ClaudePolicySid -Sid $_ })
        if ($writers.Count -gt 0) {
            $problems.Add("$path grants write access to $($writers -join ', '); only SYSTEM, Administrators and TrustedInstaller may write there")
        }
    }
    foreach ($path in @((Get-ClaudePolicyTargetPath), (Get-ClaudePolicyDropInTargetPath))) {
        if (Test-ClaudePolicyReparsePoint -Path $path) {
            $problems.Add("$path is a reparse point (a link); the policy must be a plain file")
        }
    }
    return $problems.ToArray()
}

function Get-ClaudePolicyManagedProblem {
    <#
    .SYNOPSIS
        The 'Claude Code managed policy' check: why it fails, or '' when it passes.
    .DESCRIPTION
        The one implementation behind verify.ps1's check and pwsh -File script\mcp.ps1 policy
        verify, so the two cannot disagree. While suspended, exactly the SUSPENDED line.
        Otherwise the installed state (absent, differs, unreadable) and every integrity problem
        of the policy directories and files, joined with spaces. Reads only. Throws when the
        declared policy cannot be read.
    .PARAMETER Hint
        The command that fixes it, ending in a full stop, as the caller names it.
    .OUTPUTS
        [string] The reason; empty when the check passes.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Hint
    )
    $state = Get-ClaudePolicyState
    if ($state -eq 'suspended') { return (Get-ClaudePolicySuspendedMessage -Since (Get-ClaudePolicySuspendedSince)) }
    $problems = [System.Collections.Generic.List[string]]::new()
    if ($state -eq 'absent') { $problems.Add("not installed; run $Hint") }
    elseif ($state -eq 'differs') { $problems.Add("differs from mcp\managed-settings.json; run $Hint") }
    elseif ($state -eq 'unreadable') { $problems.Add("cannot be read or is not valid JSON; Claude Code may not start or may run without the policy; run $Hint") }
    foreach ($problem in @(Get-ClaudePolicyIntegrityProblem)) { $problems.Add("$problem.") }
    return ($problems -join ' ')
}

function Get-ClaudePolicyDropInProblem {
    <#
    .SYNOPSIS
        The 'Claude Code MCP drop-in' check: why it fails, or '' when it passes.
    .DESCRIPTION
        The one implementation behind verify.ps1's check and pwsh -File script\mcp.ps1 policy
        verify. Unless suspended (the drop-in moved with the policy, and the managed check says
        SUSPENDED): a refused machine-local file, or an installed drop-in that is missing,
        differs from the local file's render, or is installed with no local file declaring it.
        Always: any other drop-in in managed-settings.d. Joined with spaces. Reads only.
    .PARAMETER Hint
        The command that fixes it, ending in a full stop, as the caller names it.
    .OUTPUTS
        [string] The reason; empty when the check passes.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Hint
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    $installed = Get-ClaudePolicyDropInTargetPath
    if (-not (Test-ClaudePolicySuspended)) {
        $local = Read-ClaudePolicyLocal
        if (@($local.Problems).Count -gt 0) {
            $problems.Add("the machine-local MCP file $($local.Path) is refused ($(@($local.Problems) -join '; ')); fix it, then run $Hint")
        }
        else {
            $state = Get-ClaudePolicyDropInState -Expected $local.DropInText
            if ($state -eq 'absent' -and $local.DropInText) { $problems.Add("$installed is not installed ($($local.Path) declares machine-local servers); run $Hint") }
            elseif ($state -eq 'differs') { $problems.Add("$installed differs from the render of $($local.Path); run $Hint") }
            elseif ($state -eq 'stale') { $problems.Add("$installed is installed but no local file declares it ($($local.Path)); run $Hint") }
        }
    }
    $others = @(Get-ClaudePolicyOtherDropIn)
    if ($others.Count -gt 0) {
        $problems.Add("unexpected drop-ins in $(Split-Path -Parent $installed): $($others -join ', '); each can widen the allowlist, so review and remove them.")
    }
    return ($problems -join ' ')
}

function Get-ClaudePolicyLineDiff {
    <#
    .SYNOPSIS
        A line diff of two texts, diff -u style.
    .DESCRIPTION
        Every line of both texts in order, prefixed ' ' when kept, '-' when only in -Before and
        '+' when only in -After. CRLF reads as LF. Small files only (a longest-common-subsequence
        table). Install-ClaudePolicy shows the drop-in with it before the UAC prompt, and
        pwsh -File script\mcp.ps1 policy diff the installed files against the declared ones.
    .PARAMETER Before
        The installed text.
    .PARAMETER After
        The declared text.
    .OUTPUTS
        [string[]] The prefixed lines.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowEmptyString()][string]$Before = '',
        [AllowEmptyString()][string]$After = ''
    )
    $old = if ($Before) { [string[]]@(($Before -replace "`r`n", "`n").TrimEnd("`n") -split "`n") } else { [string[]]@() }
    $new = if ($After) { [string[]]@(($After -replace "`r`n", "`n").TrimEnd("`n") -split "`n") } else { [string[]]@() }
    $n = $old.Count
    $m = $new.Count
    # $lcs[$i * $width + $j]: the longest common subsequence of $old[$i..] and $new[$j..].
    $width = $m + 1
    $lcs = [int[]]::new(($n + 1) * $width)
    for ($i = $n - 1; $i -ge 0; $i--) {
        for ($j = $m - 1; $j -ge 0; $j--) {
            if ($old[$i] -ceq $new[$j]) { $lcs[$i * $width + $j] = $lcs[($i + 1) * $width + $j + 1] + 1 }
            else { $lcs[$i * $width + $j] = [Math]::Max($lcs[($i + 1) * $width + $j], $lcs[$i * $width + $j + 1]) }
        }
    }
    $lines = [System.Collections.Generic.List[string]]::new()
    $i = 0
    $j = 0
    while ($i -lt $n -and $j -lt $m) {
        if ($old[$i] -ceq $new[$j]) {
            $lines.Add(' ' + $old[$i])
            $i++
            $j++
        }
        elseif ($lcs[($i + 1) * $width + $j] -ge $lcs[$i * $width + $j + 1]) {
            $lines.Add('-' + $old[$i])
            $i++
        }
        else {
            $lines.Add('+' + $new[$j])
            $j++
        }
    }
    while ($i -lt $n) {
        $lines.Add('-' + $old[$i])
        $i++
    }
    while ($j -lt $m) {
        $lines.Add('+' + $new[$j])
        $j++
    }
    return $lines.ToArray()
}

function Show-ClaudePolicyDropIn {
    # Internal. Before the UAC prompt: the exact text of the drop-in to install (the hashed
    # bytes), and a line diff against the installed drop-in, or, while suspended, against the
    # copy that was moved aside.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$LocalPath
    )
    $installed = Get-ClaudePolicyDropInTargetPath
    $base = ''
    if (Test-ClaudePolicySuspended) {
        $suspended = Get-ClaudePolicySuspendedPath
        $copies = [string[]]@(Get-ChildItem -LiteralPath $suspended -Force -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '\A50-local\.json\.\d{8}T\d{6}Z\z' } |
                ForEach-Object FullName)
        if ($copies.Count -gt 0) {
            [Array]::Sort($copies, [System.StringComparer]::Ordinal)
            $base = $copies[-1]
        }
    }
    if (-not $base -and (Test-Path -LiteralPath $installed -PathType Leaf)) { $base = $installed }
    Write-Host "Claude Code drop-in $installed, from $LocalPath, allows:"
    foreach ($line in @(($Text.TrimEnd("`n")) -split "`n")) { Write-Host $line }
    if (-not $base) {
        Write-Host 'No drop-in is installed now, so every entry above is new.'
    }
    else {
        try {
            $before = [System.IO.File]::ReadAllText($base)
        }
        catch {
            $before = ''
        }
        if ($before -ceq $Text) {
            Write-Host "Unchanged from $base."
        }
        else {
            Write-Host "Changes from $base (- installed, + to install):"
            foreach ($line in @(Get-ClaudePolicyLineDiff -Before $before -After $Text)) { Write-Host $line }
        }
    }
    Write-Host 'These entries widen the allowlist on this machine.'
}

function Install-ClaudePolicy {
    <#
    .SYNOPSIS
        Installs the declared policy and the machine-local drop-in, with one elevated call.
    .DESCRIPTION
        The one path the dotfiles stage and pwsh -File script\mcp.ps1 policy apply|resume share.
        It reads mcp\managed-settings.json once, validates it, requires it to be byte for byte
        the render of mcp\catalogue.json (Get-McpRenderProblem) and hashes those bytes; reads the
        machine-local file once (Read-ClaudePolicyLocal), renders the drop-in to
        %LOCALAPPDATA%\setup-dev-win\50-local.json and hashes it. A local file that is refused
        is named in a warning and nothing local is installed or removed; the managed policy
        still is. Before the UAC prompt it prints what will be replaced and the exact drop-in
        text with a line diff. Then one call to Set-ClaudePolicy.ps1 with -Source and
        -SourceSha256, -DropInSource and -DropInSha256 (a drop-in to install) or -RemoveDropIn
        (an installed drop-in no local file declares), and -Resume while suspended: any
        install ends a suspension. Nothing is elevated when everything already matches.
        Throws when the declared policy is invalid or is not the catalogue's render, when
        -Resume is given and the policy is not suspended, and when the elevated call throws
        (for example, UAC declined).
    .PARAMETER Resume
        Require a suspension to end (pwsh -File script\mcp.ps1 policy resume).
    .OUTPUTS
        [int] The elevated script's exit code (0 installed, 1 a step failed, 2 refused), or 0
        when nothing needed installing.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [switch]$Resume
    )
    $declared = Get-ClaudePolicyDeclaredPath
    if (-not (Test-Path -LiteralPath $declared -PathType Leaf)) { throw "The Claude Code policy file is missing: $declared" }
    # Read once: the elevated script requires the sha256 of exactly these bytes.
    $bytes = [System.IO.File]::ReadAllBytes($declared)
    $policy = $null
    try {
        $policy = ConvertFrom-Json -InputObject ([System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)) -AsHashtable -NoEnumerate
    }
    catch {
        $policy = $null
    }
    if ($policy -isnot [hashtable]) { throw 'mcp\managed-settings.json is not a valid JSON object.' }
    $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
    if ($problems.Count -gt 0) { throw "mcp\managed-settings.json is invalid ($($problems -join '; '))." }
    # Entry rules are not enough: an entry added to the render but not to the catalogue would be
    # installed as administrator and never listed. The same check repin runs.
    $catalogue = Get-ClaudePolicyCataloguePath
    if (-not (Test-Path -LiteralPath $catalogue -PathType Leaf)) { throw "The MCP catalogue file is missing: $catalogue" }
    $problems = @(Get-McpRenderProblem -CatalogueBytes ([System.IO.File]::ReadAllBytes($catalogue)) -DeclaredBytes $bytes)
    if ($problems.Count -gt 0) {
        throw "mcp\managed-settings.json is not the render of mcp\catalogue.json, so nothing was installed ($($problems -join '; ')). Re-render it as docs\OPERATIONS.md shows (Approve a new server), run pwsh -File script\test.ps1, and commit both files."
    }
    $sourceSha = Get-ClaudePolicySha256 -Bytes $bytes

    $state = Get-ClaudePolicyState
    $suspended = $state -eq 'suspended'
    if ($Resume -and -not $suspended) { throw 'The Claude Code MCP policy is not suspended; nothing to resume.' }

    $local = Read-ClaudePolicyLocal
    $dropInState = ''
    if (@($local.Problems).Count -gt 0) {
        Write-Warn "The machine-local MCP file $($local.Path) was refused, so no machine-local server is installed or removed: $(@($local.Problems) -join '; ')."
    }
    else {
        $dropInState = Get-ClaudePolicyDropInState -Expected $local.DropInText
    }
    $needDropIn = [bool]$local.DropInText -and $dropInState -ne 'matches'
    $removeDropIn = $dropInState -eq 'stale'
    $needMain = $state -ne 'matches'
    if (-not ($needMain -or $needDropIn -or $removeDropIn)) {
        Write-Ok 'Claude Code managed policy is up to date.'
        Write-ClaudePolicyOtherDropInWarning
        return 0
    }

    # The elevated window closes when it is done, so the operator hears about a replacement
    # here: before the prompt, and the backup's name after it.
    if ($state -eq 'differs') {
        Write-Warn 'The installed Claude Code policy differs and will be replaced; the previous file is kept beside it as managed-settings.json.backup.<UTC stamp>.'
    }
    elseif ($state -eq 'unreadable') {
        Write-Warn 'The installed Claude Code policy cannot be read or is not valid JSON (Claude Code may not start or may run without the policy); it will be replaced and the previous file kept beside it as managed-settings.json.backup.<UTC stamp>.'
    }
    elseif ($suspended) {
        Write-Warn "$(Get-ClaudePolicySuspendedMessage -Since (Get-ClaudePolicySuspendedSince)). This run installs the declared policy and ends the suspension."
    }
    if ($removeDropIn) {
        Write-Warn "No machine-local MCP servers are declared ($($local.Path)), so the installed drop-in $(Get-ClaudePolicyDropInTargetPath) will be removed; a backup is kept beside it."
    }

    $arguments = [System.Collections.Generic.List[string]]::new()
    foreach ($token in '-Source', $declared, '-SourceSha256', $sourceSha) { $arguments.Add($token) }
    $render = ''
    if ($needDropIn) {
        # The render goes where the elevated script requires it; it hashes the bytes it reads
        # there against the sha256 of these, which are the bytes printed below.
        $render = Get-ClaudePolicyDropInSourcePath
        $renderBytes = [System.Text.UTF8Encoding]::new($false).GetBytes([string]$local.DropInText)
        $null = [System.IO.Directory]::CreateDirectory((Split-Path -Parent $render))
        [System.IO.File]::WriteAllBytes($render, $renderBytes)
        foreach ($token in '-DropInSource', $render, '-DropInSha256', (Get-ClaudePolicySha256 -Bytes $renderBytes)) { $arguments.Add($token) }
        Show-ClaudePolicyDropIn -Text ([System.Text.UTF8Encoding]::new($false).GetString($renderBytes)) -LocalPath $local.Path
    }
    elseif ($removeDropIn) {
        $arguments.Add('-RemoveDropIn')
    }
    if ($suspended) { $arguments.Add('-Resume') }

    $replacing = $state -in 'differs', 'unreadable'
    $backupBefore = if ($replacing) { Get-ClaudePolicyLatestBackup } else { '' }
    Write-Info 'Installing the Claude Code managed policy (approve the UAC prompt).'
    try {
        $code = Invoke-ElevatedScript -Name 'Set-ClaudePolicy' -ArgumentList $arguments.ToArray()
    }
    finally {
        if ($render -and (Test-Path -LiteralPath $render)) { Remove-Item -LiteralPath $render -Force -ErrorAction SilentlyContinue }
    }
    if ($code -ne 0) { return $code }
    Write-Ok 'Claude Code managed policy installed.'
    if ($needDropIn) { Write-Ok "Machine-local MCP servers from $($local.Path) installed." }
    if ($removeDropIn) { Write-Ok 'The machine-local drop-in was removed.' }
    if ($replacing) {
        # Only a backup this run made: the newest one, if it is not the one from before.
        $backupAfter = Get-ClaudePolicyLatestBackup
        if ($backupAfter -and $backupAfter -ne $backupBefore) {
            Write-Info "The previous Claude Code policy is kept as $backupAfter."
        }
    }
    Write-ClaudePolicyOtherDropInWarning
    return 0
}

function Write-ClaudePolicyOtherDropInWarning {
    # Internal. Names any drop-in that is not ours; verify fails until each is removed.
    [CmdletBinding()]
    param()
    $others = @(Get-ClaudePolicyOtherDropIn)
    if ($others.Count -gt 0) {
        Write-Warn "Other drop-ins in $(Split-Path -Parent (Get-ClaudePolicyDropInTargetPath)) also widen the policy: $($others -join ', '). verify fails until they are removed."
    }
}

Export-ModuleMember -Function Get-ClaudePolicyDeclaredPath, Read-ClaudePolicy, Test-ClaudePolicyCatalogue,
Get-ClaudePolicyTargetPath, Get-ClaudePolicyState, Get-ClaudePolicyLatestBackup, Get-ClaudePolicyDropInTargetPath,
Get-ClaudePolicySuspendedPath, Get-ClaudePolicyCataloguePath, Get-ClaudePolicyLocalPath, Get-ClaudePolicyDropInSourcePath,
Read-ClaudePolicyLocal, Get-ClaudePolicyDropInState, Test-ClaudePolicySuspended, Get-ClaudePolicySuspendedSince,
Get-ClaudePolicySuspendedMessage, Get-ClaudePolicyOtherDropIn, Get-ClaudePolicyIntegrityProblem, Get-ClaudePolicyManagedProblem,
Get-ClaudePolicyDropInProblem, Get-ClaudePolicyLineDiff, Install-ClaudePolicy
