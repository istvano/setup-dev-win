#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# The Claude Code managed policy: the Mac's approved MCP catalogue, installed as the Windows
# managed-settings.json. This part declares and validates it; the target path, the state
# comparison and the elevated writer follow in the same module. The rules are the Mac's
# (setup-dev-mac tests/mcp-policy.sh): servers are allowlisted by serverCommand or serverUrl,
# never by serverName, and every package spec carries an explicit version.

$script:Resolvers = @('npx', 'uvx', 'pipx', 'bunx', 'pnpm', 'dlx')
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

function Test-ClaudePolicySpec {
    # Internal. A package spec must carry an explicit version, and not a floating one.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Spec
    )
    if ($Spec -match '@(latest|next|beta|canary|\*)$') { return $false }
    # A leading scope's @ is not a version separator.
    $body = if ($Spec.StartsWith('@')) { $Spec.Substring(1) } else { $Spec }
    return $body.Contains('@')
}

function Get-ClaudePolicyEntryProblem {
    # Internal. The problems of one allowedMcpServers entry.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][int]$Index,
        [AllowNull()]$Entry
    )
    $where = "allowedMcpServers[$Index]"
    if ($Entry -isnot [System.Collections.IDictionary]) { return @("$where is not an object.") }
    $keys = @($Entry.Keys)
    if ($keys.Count -ne 1) { return @("$where must have exactly one key, serverCommand or serverUrl; it has: $($keys -join ', ').") }
    $key = [string]$keys[0]
    $value = $Entry[$key]
    if ($key -eq 'serverName') { return @("$where uses serverName; allowlist by serverCommand or serverUrl.") }
    if ($key -eq 'serverUrl') {
        if ($value -isnot [string] -or -not $value.StartsWith('https://')) { return @("$where serverUrl must be an https:// string.") }
        return @()
    }
    if ($key -ne 'serverCommand') { return @("$where has the unknown key $key; the only keys are serverCommand and serverUrl.") }
    $command = @($value)
    if ($command.Count -eq 0 -or @($command | Where-Object { $_ -isnot [string] -or -not $_ }).Count -gt 0) {
        return @("$where serverCommand must be a non-empty list of strings.")
    }
    $resolver = [System.IO.Path]::GetFileNameWithoutExtension([string]$command[0])
    if ($script:Resolvers -notcontains $resolver) { return @() }
    $spec = @($command | Select-Object -Skip 1 | Where-Object { -not $_.StartsWith('-') } | Select-Object -First 1)
    if ($spec.Count -eq 0) { return @("$where runs $resolver without a package spec.") }
    if (-not (Test-ClaudePolicySpec -Spec $spec[0])) { return @("$where package spec $($spec[0]) carries no explicit version.") }
    return @()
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
    return , [string[]]$problems.ToArray()
}

Export-ModuleMember -Function Get-ClaudePolicyDeclaredPath, Read-ClaudePolicy, Test-ClaudePolicyCatalogue
