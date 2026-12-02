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

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'McpCatalogue.psm1') -Force

$script:TopLevelKeys = @('allowManagedMcpServersOnly', 'allowedMcpServers', 'deniedMcpServers', 'wslInheritsWindowsSettings')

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
    foreach ($flag in 'allowManagedMcpServersOnly', 'wslInheritsWindowsSettings') {
        if (-not $Policy.ContainsKey($flag)) { $problems.Add("$flag is missing; it must be true.") }
        elseif ($Policy[$flag] -isnot [bool] -or -not $Policy[$flag]) { $problems.Add("$flag must be true.") }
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
        [string] absent (no target file), matches, differs, or unreadable (the target exists
        but cannot be read, for example access is denied, or is not a JSON object; Claude Code
        may not start, or may run without the policy).
        Throws when the declared file itself cannot be read.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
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

Export-ModuleMember -Function Get-ClaudePolicyDeclaredPath, Read-ClaudePolicy, Test-ClaudePolicyCatalogue, Get-ClaudePolicyTargetPath, Get-ClaudePolicyState, Get-ClaudePolicyLatestBackup
