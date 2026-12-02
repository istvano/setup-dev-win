#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# pwsh -File script\mcp.ps1: the Claude Code MCP policy, and the servers it admits. The same
# command, words and output formats as setup-dev-mac's script/mcp and setup-dev-linux-wsl's
# script/mcp:
#
#   list                         the catalogue and the local file, and what Claude Code has registered
#   install NAME...|-All         register user-source servers with Claude Code (claude mcp add -s user)
#   versions                     each pin against the latest release in npm or PyPI; read-only
#   repin NAME...|-All [-DryRun] move catalogue pins to the latest release; never commits
#   policy apply|verify|diff|suspend|resume
#
# mcp\catalogue.json is the source; mcp\managed-settings.json is its committed render. The policy
# itself is ClaudePolicy.psm1's: apply and resume are Install-ClaudePolicy (the same path the
# dotfiles stage takes), suspend is the elevated Set-ClaudePolicy.ps1 -Suspend. Each external
# call goes through one mockable function: Invoke-ClaudeCli and Invoke-McpRegistry.

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'Common.psm1') -Force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'McpCatalogue.psm1') -Force
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'ClaudePolicy.psm1') -Force

$script:Commands = @('list', 'install', 'versions', 'repin', 'policy')
$script:PolicyVerbs = @('apply', 'verify', 'diff', 'suspend', 'resume')
$script:ApplyHint = 'run pwsh -File script\mcp.ps1 policy apply first.'
$script:ElevatedLog = '%LOCALAPPDATA%\setup-dev-win\elevated.log'
# A concrete version starts with a digit: never a dist-tag such as latest or next.
$script:VersionPattern = '\A[0-9][0-9A-Za-z.+!_-]*\z'
# A package name that can go into a registry URL as it is: an optional @scope/ and a plain name.
$script:PackagePattern = '\A(?:@[A-Za-z0-9._~-]+/)?[A-Za-z0-9._~-]+\z'

function Write-McpUsage {
    # Internal. The command's usage.
    [CmdletBinding()]
    param()
    $lines = @(
        'Usage: pwsh -File script\mcp.ps1 <command>'
        ''
        'Commands:'
        '  list                          the catalogue and local servers, and whether each is registered'
        '  install NAME...|-All          register user-source servers with Claude Code'
        '  versions                      compare each pin with the latest release (no changes)'
        '  repin NAME...|-All [-DryRun]  rewrite catalogue pins to the latest release; never commits'
        '  policy apply | verify | diff | suspend | resume'
    )
    foreach ($line in $lines) { Write-Host $line }
}

function Write-McpPolicyUsage {
    # Internal. The policy verbs' usage.
    [CmdletBinding()]
    param()
    $lines = @(
        'Usage: pwsh -File script\mcp.ps1 policy <apply|verify|diff|suspend|resume>'
        ''
        '  apply     install the declared policy and the machine-local drop-in; ends a suspension'
        '  verify    non-zero when the policy is missing, drifted or suspended'
        '  diff      show the installed policy and drop-in against the declared ones'
        '  suspend   move the policy aside; Claude Code then loads any MCP server'
        '  resume    reinstall the declared policy after a suspension'
    )
    foreach ($line in $lines) { Write-Host $line }
}

function Get-McpExactKey {
    # Internal. The key of a dictionary that equals -Key exactly (case-sensitive), or $null:
    # a parsed hashtable compares keys without case, Claude Code does not.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]$Dictionary,
        [Parameter(Mandatory)][string]$Key
    )
    if ($Dictionary -isnot [System.Collections.IDictionary]) { return $null }
    foreach ($candidate in @($Dictionary.PSBase.Keys)) {
        if ([string]$candidate -ceq $Key) { return [string]$candidate }
    }
    return $null
}

function Test-McpSameList {
    # Internal. Two argument lists are equal: the same strings, in the same order, compared
    # exactly. "a b" is never ["a", "b"].
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Left,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Right
    )
    if ($Left.Count -ne $Right.Count) { return $false }
    for ($i = 0; $i -lt $Left.Count; $i++) {
        if ($Left[$i] -isnot [string] -or $Right[$i] -isnot [string]) { return $false }
        if ($Left[$i] -cne $Right[$i]) { return $false }
    }
    return $true
}

function Get-McpRow {
    # Internal. Every entry, the catalogue first and then the machine-local file, as
    # Get-McpCatalogueRow's rows with the entry itself added as Definition. Throws when the
    # catalogue is invalid or the local file is refused.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $path = Get-ClaudePolicyCataloguePath
    $catalogue = @(Read-McpCatalogue -Path $path)
    $problems = @(Test-McpCatalogue -Entries $catalogue)
    if ($problems.Count -gt 0) { throw "The MCP catalogue $path is invalid: $($problems -join '; ')." }
    $local = Read-ClaudePolicyLocal
    if (@($local.Problems).Count -gt 0) {
        throw "The machine-local MCP file $($local.Path) was refused: $(@($local.Problems) -join '; ')."
    }
    foreach ($set in @(@{ Entries = $catalogue; Origin = 'catalogue' }, @{ Entries = @($local.Entries); Origin = 'local' })) {
        if ($set.Entries.Count -eq 0) { continue }
        $rows = @(Get-McpCatalogueRow -Entries $set.Entries -Origin $set.Origin)
        for ($i = 0; $i -lt $rows.Count; $i++) {
            $rows[$i] | Add-Member -NotePropertyName 'Definition' -NotePropertyValue $set.Entries[$i]
            $rows[$i]
        }
    }
}

function Find-McpRow {
    # Internal. The row named -Name, matched exactly; throws when there is none.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Row,
        [Parameter(Mandatory)][string]$Name
    )
    foreach ($candidate in $Row) {
        if ($candidate.Name -ceq $Name) { return $candidate }
    }
    throw "Unknown MCP server: $Name"
}

function Select-McpName {
    # Internal. The names a command was asked about: the arguments, or with -All every
    # user-source entry (with -PinnedOnly, only catalogue entries with a registry pin).
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Row,
        [AllowEmptyCollection()][string[]]$Name = @(),
        [switch]$All,
        [switch]$PinnedOnly
    )
    foreach ($item in $Name) {
        if ($item.StartsWith('-', [System.StringComparison]::Ordinal)) { throw "Unknown option: $item" }
    }
    $selected = [System.Collections.Generic.List[string]]::new()
    foreach ($item in $Name) { $selected.Add($item) }
    if ($All) {
        if ($selected.Count -gt 0) { throw 'Give either names or -All, not both.' }
        foreach ($candidate in $Row) {
            if ($candidate.Source -cne 'user') { continue }
            if ($PinnedOnly -and ($candidate.Origin -cne 'catalogue' -or $candidate.Registry -eq '-')) { continue }
            $selected.Add($candidate.Name)
        }
    }
    if ($selected.Count -eq 0) { throw 'Name at least one MCP server, or use -All.' }
    return $selected.ToArray()
}

function Get-McpCommandArgument {
    # Internal. A command entry's argument list, element by element.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]$Row
    )
    return [string[]]@($Row.Definition.command)
}

function Get-McpClaudeConfigPath {
    # Internal. Claude Code's user configuration, whose top-level mcpServers are the user-scope
    # registrations. SETUP_DEV_WIN_CLAUDE_CONFIG is a test override.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($env:SETUP_DEV_WIN_CLAUDE_CONFIG) { return $env:SETUP_DEV_WIN_CLAUDE_CONFIG }
    if (-not $env:USERPROFILE) { throw 'USERPROFILE is not set; cannot locate Claude Code''s configuration (.claude.json).' }
    return (Join-Path -Path $env:USERPROFILE -ChildPath '.claude.json')
}

function Read-McpClaudeConfig {
    # Internal. Claude Code's configuration as a dictionary, or $null when there is none or it
    # cannot be read (then every server shows as not registered).
    [CmdletBinding()]
    param()
    $path = Get-McpClaudeConfigPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $parsed = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($path)) -AsHashtable -NoEnumerate
    }
    catch {
        Write-Warn "Cannot read $path ($($_.Exception.Message)); every server is shown as not registered."
        return $null
    }
    if ($parsed -isnot [System.Collections.IDictionary]) { return $null }
    return $parsed
}

function Get-McpRegistrationState {
    # Internal. yes | differs | no: is the row registered at user scope exactly as declared?
    # A command is compared as an argument list ([command] + args), never as a joined string.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Row,
        [AllowNull()]$Config
    )
    $serversKey = Get-McpExactKey -Dictionary $Config -Key 'mcpServers'
    if (-not $serversKey) { return 'no' }
    $servers = $Config[$serversKey]
    $nameKey = Get-McpExactKey -Dictionary $servers -Key $Row.Name
    if (-not $nameKey) { return 'no' }
    $server = $servers[$nameKey]
    if ($server -isnot [System.Collections.IDictionary]) { return 'differs' }
    if ($Row.Kind -eq 'url') {
        $urlKey = Get-McpExactKey -Dictionary $server -Key 'url'
        if ($urlKey -and $server[$urlKey] -is [string] -and $server[$urlKey] -ceq $Row.Entry) { return 'yes' }
        return 'differs'
    }
    $commandKey = Get-McpExactKey -Dictionary $server -Key 'command'
    if (-not $commandKey -or $server[$commandKey] -isnot [string]) { return 'differs' }
    $have = [System.Collections.Generic.List[object]]::new()
    $have.Add($server[$commandKey])
    $argsKey = Get-McpExactKey -Dictionary $server -Key 'args'
    if ($argsKey -and $null -ne $server[$argsKey]) {
        if ($server[$argsKey] -isnot [System.Collections.IList]) { return 'differs' }
        foreach ($item in $server[$argsKey]) { $have.Add($item) }
    }
    if (Test-McpSameList -Left $have.ToArray() -Right (Get-McpCommandArgument -Row $Row)) { return 'yes' }
    return 'differs'
}

function Test-McpInstalledPolicyEntry {
    # Internal. Does the INSTALLED policy allow the row, by content? A catalogue entry is looked
    # for in the managed file, a machine-local one in the drop-in. Missing, unreadable or
    # suspended (moved aside) is no.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]$Row
    )
    $path = if ($Row.Origin -eq 'local') { Get-ClaudePolicyDropInTargetPath } else { Get-ClaudePolicyTargetPath }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    try {
        $policy = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($path)) -AsHashtable -NoEnumerate
    }
    catch {
        return $false
    }
    $allowedKey = Get-McpExactKey -Dictionary $policy -Key 'allowedMcpServers'
    if (-not $allowedKey -or $policy[$allowedKey] -isnot [System.Collections.IList]) { return $false }
    foreach ($allowed in $policy[$allowedKey]) {
        if ($allowed -isnot [System.Collections.IDictionary] -or $allowed.Count -ne 1) { continue }
        if ($Row.Kind -eq 'url') {
            $urlKey = Get-McpExactKey -Dictionary $allowed -Key 'serverUrl'
            if ($urlKey -and $allowed[$urlKey] -is [string] -and $allowed[$urlKey] -ceq $Row.Entry) { return $true }
        }
        else {
            $commandKey = Get-McpExactKey -Dictionary $allowed -Key 'serverCommand'
            if (-not $commandKey -or $allowed[$commandKey] -isnot [System.Collections.IList]) { continue }
            if (Test-McpSameList -Left @($allowed[$commandKey]) -Right (Get-McpCommandArgument -Row $Row)) { return $true }
        }
    }
    return $false
}

function Get-ClaudeCliPath {
    # Internal, mockable. The claude executable on PATH, or '' when there is none.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $found = @(Get-Command -Name 'claude' -CommandType Application -ErrorAction SilentlyContinue)
    if ($found.Count -eq 0) { return '' }
    return [string]$found[0].Source
}

function Invoke-ClaudeCli {
    # Internal, mockable: the one call to the claude CLI. Each element of -Argument reaches claude
    # as exactly one argument; nothing is joined and re-split. Only claude.exe is run: a .cmd or
    # .bat shim hands its arguments to cmd.exe, which can re-split them. Throws when claude is
    # missing, is not an .exe, or exits non-zero.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Argument
    )
    $path = Get-ClaudeCliPath
    if (-not $path) { throw 'The claude CLI is not installed; there is nothing to register with.' }
    if (-not $path.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "The claude CLI on PATH is $path, not an .exe; a .cmd or .bat shim passes its arguments through cmd.exe, which can re-split them. Put Claude Code's native claude.exe first on PATH."
    }
    $result = Invoke-Native -FilePath $path -ArgumentList $Argument
    foreach ($line in @($result.Output)) { Write-Host $line }
}

function Invoke-McpRegistry {
    # Internal, mockable: the one network call. A GET of a registry's JSON document.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri
    )
    Invoke-RestMethod -Uri $Uri -Method Get -ConnectionTimeoutSeconds 15 -OperationTimeoutSeconds 30 -ErrorAction Stop
}

function Get-McpLatestRelease {
    # Internal. The latest release of a package, or '' when the registry cannot be reached, does
    # not answer with a concrete version, or the package name is not plain.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Registry,
        [Parameter(Mandatory)][string]$Package
    )
    if (-not [regex]::IsMatch($Package, $script:PackagePattern)) { return '' }
    if ($Registry -ceq 'npm') { $uri = "https://registry.npmjs.org/$Package" }
    elseif ($Registry -ceq 'pypi') { $uri = "https://pypi.org/pypi/$Package/json" }
    else { return '' }
    try {
        $body = Invoke-McpRegistry -Uri $uri
        $latest = if ($Registry -ceq 'npm') { $body.'dist-tags'.latest } else { $body.info.version }
    }
    catch {
        return ''
    }
    if ($latest -isnot [string] -or -not [regex]::IsMatch($latest, $script:VersionPattern)) { return '' }
    return $latest
}

function Show-McpList {
    # Internal. list: one tab-separated line per entry; REGISTERED is yes, differs or no for a
    # user-source entry and - for the others.
    [CmdletBinding()]
    param()
    $rows = @(Get-McpRow)
    $config = Read-McpClaudeConfig
    Write-Host "NAME`tSOURCE`tORIGIN`tENTRY`tREGISTERED"
    foreach ($row in $rows) {
        $state = if ($row.Source -ceq 'user') { Get-McpRegistrationState -Row $row -Config $config } else { '-' }
        Write-Host (@($row.Name, $row.Source, $row.Origin, $row.Entry, $state) -join "`t")
    }
}

function Register-McpServer {
    # Internal. install: every name is checked before any is registered, and a name is only
    # registered when the INSTALLED policy allows its entry by content.
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][string[]]$Name = @(),
        [switch]$All
    )
    $rows = @(Get-McpRow)
    $chosen = [System.Collections.Generic.List[object]]::new()
    foreach ($item in @(Select-McpName -Row $rows -Name $Name -All:$All)) {
        $row = Find-McpRow -Row $rows -Name $item
        if ($row.Source -ceq 'connector') { throw "$item is brought by claude.ai; there is nothing to install." }
        if ($row.Source -ceq 'plugin') { throw "$item is brought by its plugin; there is nothing to install." }
        if ($row.Source -ceq 'project') { throw "$item is brought by a project's .mcp.json; there is nothing to install." }
        if (-not (Test-McpInstalledPolicyEntry -Row $row)) { throw "$item is not in the installed policy; $script:ApplyHint" }
        $chosen.Add($row)
    }
    $config = Read-McpClaudeConfig
    foreach ($row in $chosen) {
        $state = Get-McpRegistrationState -Row $row -Config $config
        if ($state -eq 'yes') {
            Write-Info "$($row.Name) is already registered."
            continue
        }
        if ($state -eq 'differs') {
            Write-Info "$($row.Name) is registered differently; replacing it."
            Invoke-ClaudeCli -Argument @('mcp', 'remove', '-s', 'user', $row.Name)
        }
        if ($row.Kind -eq 'url') {
            Invoke-ClaudeCli -Argument @('mcp', 'add', '--transport', 'http', '-s', 'user', $row.Name, $row.Entry)
        }
        else {
            $arguments = [System.Collections.Generic.List[string]]::new()
            foreach ($token in @('mcp', 'add', '-s', 'user', $row.Name, '--')) { $arguments.Add($token) }
            foreach ($token in @(Get-McpCommandArgument -Row $row)) { $arguments.Add($token) }
            Invoke-ClaudeCli -Argument $arguments.ToArray()
        }
        Write-Ok "Registered $($row.Name)."
    }
}

function Show-McpVersion {
    # Internal. versions: each pin against the registry's latest release. Read-only.
    [CmdletBinding()]
    param()
    foreach ($row in @(Get-McpRow)) {
        $suffix = if ($row.Source -ceq 'plugin') { ' (pin follows the plugin)' } else { '' }
        if ($row.Kind -eq 'url') {
            Write-Host ('no pin   {0} (url){1}' -f $row.Name, $suffix)
            continue
        }
        if ($row.Registry -eq '-') {
            Write-Host ('no pin   {0} (command){1}' -f $row.Name, $suffix)
            continue
        }
        $latest = Get-McpLatestRelease -Registry $row.Registry -Package $row.Package
        if (-not $latest) {
            Write-Host ('unknown  {0} {1} (registry unreachable){2}' -f $row.Name, $row.Version, $suffix)
        }
        elseif ($latest -ceq $row.Version) {
            Write-Host ('current  {0} {1}{2}' -f $row.Name, $row.Version, $suffix)
        }
        else {
            Write-Host ('behind   {0} {1} -> {2}{3}' -f $row.Name, $row.Version, $latest, $suffix)
        }
    }
}

function Test-McpDeclaredFile {
    # Internal, mockable. The policy checks a repin must pass before it reports success: the
    # catalogue is valid and byte for byte its canonical text, and the render is byte for byte
    # the catalogue's render and passes the policy rules. Returns the problems.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$CataloguePath,
        [Parameter(Mandatory)][string]$DeclaredPath
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    try {
        $catalogueBytes = [System.IO.File]::ReadAllBytes($CataloguePath)
        $declaredBytes = [System.IO.File]::ReadAllBytes($DeclaredPath)
        $entries = @(ConvertFrom-McpCatalogueJson -Text $utf8.GetString($catalogueBytes) -Label 'mcp\catalogue.json')
    }
    catch {
        return @($_.Exception.Message)
    }
    $problems = [System.Collections.Generic.List[string]]::new()
    foreach ($problem in @(Test-McpCatalogue -Entries $entries)) { $problems.Add("mcp\catalogue.json: $problem") }
    if ($problems.Count -gt 0) { return $problems.ToArray() }
    $canonical = $utf8.GetBytes((ConvertTo-McpCatalogueText -Entries $entries))
    if ([Convert]::ToHexString($catalogueBytes) -cne [Convert]::ToHexString($canonical)) {
        $problems.Add('mcp\catalogue.json is not in the canonical formatting (one entry per line, LF, no BOM)')
    }
    $render = $utf8.GetBytes((ConvertTo-McpPolicyText -Entries $entries))
    if ([Convert]::ToHexString($declaredBytes) -cne [Convert]::ToHexString($render)) {
        $problems.Add('mcp\managed-settings.json is not the render of mcp\catalogue.json')
    }
    try {
        $policy = ConvertFrom-Json -InputObject $utf8.GetString($declaredBytes) -AsHashtable -NoEnumerate
    }
    catch {
        $policy = $null
    }
    if ($policy -isnot [hashtable]) {
        $problems.Add('mcp\managed-settings.json is not a JSON object')
    }
    else {
        foreach ($problem in @(Test-ClaudePolicyCatalogue -Policy $policy)) { $problems.Add("mcp\managed-settings.json: $problem") }
    }
    return $problems.ToArray()
}

function Copy-McpRepinFile {
    # Internal, mockable. Puts one file back from its backup: a copy beside it, then a rename over
    # it, so the file is never half written.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Backup,
        [Parameter(Mandatory)][string]$Path
    )
    $restore = "$Path.restore"
    [System.IO.File]::Copy($Backup, $restore, $true)
    [System.IO.File]::Move($restore, $Path, $true)
}

function Restore-McpRepinBackup {
    # Internal. Puts the catalogue and its render back from the backup; $false when either could
    # not be restored (the backup is then kept).
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Backup,
        [Parameter(Mandatory)][string]$CataloguePath,
        [Parameter(Mandatory)][string]$DeclaredPath
    )
    $ok = $true
    try {
        if (Test-Path -LiteralPath "$DeclaredPath.new") { Remove-Item -LiteralPath "$DeclaredPath.new" -Force }
    }
    catch {
        $ok = $false
    }
    foreach ($file in @(@{ Path = $CataloguePath; Name = 'catalogue.json' }, @{ Path = $DeclaredPath; Name = 'managed-settings.json' })) {
        try {
            Copy-McpRepinFile -Backup (Join-Path -Path $Backup -ChildPath $file.Name) -Path $file.Path
        }
        catch {
            $ok = $false
        }
    }
    return $ok
}

function Update-McpCataloguePin {
    # Internal. Rewrites the planned pins and re-renders mcp\managed-settings.json, after backing
    # both files up. Any failure, or an interruption (Ctrl-C runs the finally block), puts both
    # back byte for byte; a restore that fails keeps the backup and names it.
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object[]]$Plan
    )
    $catalogue = Get-ClaudePolicyCataloguePath
    $declared = Get-ClaudePolicyDeclaredPath
    if (-not $PSCmdlet.ShouldProcess($catalogue, 'Repin')) { return }
    $backup = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "setup-dev-win-repin-$([guid]::NewGuid().ToString('N'))"
    $null = [System.IO.Directory]::CreateDirectory($backup)
    [System.IO.File]::Copy($catalogue, (Join-Path -Path $backup -ChildPath 'catalogue.json'))
    [System.IO.File]::Copy($declared, (Join-Path -Path $backup -ChildPath 'managed-settings.json'))
    $done = $false
    $restored = $false
    $failure = ''
    try {
        foreach ($step in $Plan) {
            try {
                Set-McpCatalogueVersion -Path $catalogue -Name $step.Name -Version $step.To
            }
            catch {
                throw "Could not repin $($step.Name): $($_.Exception.Message)."
            }
        }
        try {
            $text = ConvertTo-McpPolicyText -Entries @(Read-McpCatalogue -Path $catalogue)
            # Written beside the target, so the move is a rename.
            [System.IO.File]::WriteAllText("$declared.new", $text, [System.Text.UTF8Encoding]::new($false))
            [System.IO.File]::Move("$declared.new", $declared, $true)
        }
        catch {
            throw "Could not render mcp\managed-settings.json: $($_.Exception.Message)."
        }
        $problems = @(Test-McpDeclaredFile -CataloguePath $catalogue -DeclaredPath $declared)
        if ($problems.Count -gt 0) { throw "The repinned catalogue failed the policy checks: $($problems -join '; ')." }
        $done = $true
    }
    catch {
        $failure = $_.Exception.Message
    }
    finally {
        if (-not $done) {
            $restored = Restore-McpRepinBackup -Backup $backup -CataloguePath $catalogue -DeclaredPath $declared
            if (-not $failure) {
                if ($restored) {
                    Write-Warn 'Interrupted. Both mcp\catalogue.json and mcp\managed-settings.json were restored; nothing was changed.'
                }
                else {
                    Write-Warn "Interrupted. mcp\catalogue.json and mcp\managed-settings.json could not be restored; the originals are in $backup (copy both back into mcp\ by hand)."
                }
            }
        }
        if ($done -or $restored) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if ($restored) { throw "$failure Both mcp\catalogue.json and mcp\managed-settings.json were restored; nothing was changed." }
    if (-not $done) {
        throw "$failure mcp\catalogue.json and mcp\managed-settings.json could not be restored; the originals are in $backup (copy both back into mcp\ by hand)."
    }
}

function Invoke-McpRepin {
    # Internal. repin: decides everything before it edits anything, then hands the plan to
    # Update-McpCataloguePin.
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][string[]]$Name = @(),
        [switch]$All,
        [switch]$DryRun
    )
    $rows = @(Get-McpRow)
    $plan = [System.Collections.Generic.List[object]]::new()
    foreach ($item in @(Select-McpName -Row $rows -Name $Name -All:$All -PinnedOnly)) {
        $row = Find-McpRow -Row $rows -Name $item
        if ($row.Origin -eq 'local') { throw "$item is machine-local; edit $(Get-ClaudePolicyLocalPath)" }
        if ($row.Source -ceq 'plugin') { throw "$item's pin follows its plugin" }
        if ($row.Registry -eq '-') { throw "$item has no version to pin" }
        $latest = Get-McpLatestRelease -Registry $row.Registry -Package $row.Package
        if (-not $latest) {
            if ($All) {
                Write-Warn "${item}: registry unreachable; left as it is."
                continue
            }
            throw "${item}: the $($row.Registry) registry could not be reached; nothing was changed."
        }
        if ($latest -ceq $row.Version) {
            Write-Info "$item is already at $($row.Version)."
            continue
        }
        $plan.Add([pscustomobject]@{ Name = $item; From = $row.Version; To = $latest })
    }
    if ($plan.Count -eq 0) {
        Write-Info 'Nothing to repin.'
        return
    }
    $lines = @(foreach ($step in $plan) { '  {0} {1} -> {2}' -f $step.Name, $step.From, $step.To })
    if ($DryRun) {
        Write-Host 'Would repin:'
        foreach ($line in $lines) { Write-Host $line }
        Write-Info 'Dry run: nothing was changed.'
        return
    }
    Update-McpCataloguePin -Plan $plan.ToArray()
    Write-Host 'Make the same change in setup-dev-mac (mcp/catalogue.json) and setup-dev-linux-wsl (mcp/catalogue.json):'
    foreach ($line in $lines) { Write-Host $line }
    $names = @(foreach ($step in $plan) { $step.Name })
    Write-Host ('Next: commit, then pwsh -File script\mcp.ps1 policy apply && pwsh -File script\mcp.ps1 install ' + ($names -join ' '))
}

function Invoke-McpPolicyInstall {
    # Internal. policy apply and resume: Install-ClaudePolicy, the path the dotfiles stage takes.
    [CmdletBinding()]
    param(
        [switch]$Resume
    )
    $code = Install-ClaudePolicy -Resume:$Resume
    if ($code -ne 0) {
        throw "The Claude Code managed policy was not installed (exit $code); the elevated log is $script:ElevatedLog."
    }
    if ($Resume) { Write-Ok 'Resumed the Claude Code MCP policy.' }
    Write-Info 'Restart any running Claude Code session for the policy to take effect.'
}

function Suspend-McpPolicy {
    # Internal. policy suspend: the elevated Set-ClaudePolicy.ps1 -Suspend moves the managed file
    # and the drop-in to suspended\. Refused here, without a UAC prompt, when there is nothing
    # to suspend.
    [CmdletBinding()]
    param()
    if (Test-ClaudePolicySuspended) {
        throw "The Claude Code MCP policy is already suspended: $(Get-ClaudePolicySuspendedMessage -Since (Get-ClaudePolicySuspendedSince))"
    }
    $present = [System.Collections.Generic.List[string]]::new()
    foreach ($path in @((Get-ClaudePolicyTargetPath), (Get-ClaudePolicyDropInTargetPath))) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { $present.Add($path) }
    }
    if ($present.Count -eq 0) { throw 'No Claude Code MCP policy is installed; nothing to suspend.' }
    Write-Warn "Suspending moves $($present -join ' and ') into $(Get-ClaudePolicySuspendedPath). Claude Code then starts any MCP server, and Claude Code in WSL falls back to /etc/claude-code, until pwsh -File script\mcp.ps1 policy resume."
    Write-Info 'Suspending the Claude Code MCP policy (approve the UAC prompt).'
    $code = Invoke-ElevatedScript -Name 'Set-ClaudePolicy' -ArgumentList @('-Suspend')
    if ($code -ne 0) {
        throw "The Claude Code MCP policy was not suspended (exit $code); the elevated log is $script:ElevatedLog."
    }
    Write-Warn 'The Claude Code MCP policy is suspended. Run pwsh -File script\mcp.ps1 policy resume to restore it.'
}

function Get-McpManagedPolicyProblem {
    # Internal. verify.ps1's 'Claude Code managed policy' check, with this command's hint.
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

function Get-McpDropInProblem {
    # Internal. verify.ps1's 'Claude Code MCP drop-in' check, with this command's hint.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Hint
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    $installed = Get-ClaudePolicyDropInTargetPath
    # While suspended the drop-in was moved with the policy; the managed check says SUSPENDED.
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

function Write-McpCheck {
    # Internal. One OK or FAIL line, as verify.ps1 prints it; $true when the check passed.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyString()][string]$Reason = ''
    )
    if ($Reason) {
        Write-Host "FAIL ${Name}: $Reason" -ForegroundColor Red
        return $false
    }
    Write-Host "OK $Name" -ForegroundColor Green
    return $true
}

function Test-McpPolicy {
    # Internal. policy verify: verify.ps1's two policy checks (SUSPENDED included); 1 when either
    # fails. Reads only.
    [CmdletBinding()]
    [OutputType([int])]
    param()
    $hint = 'pwsh -File script\mcp.ps1 policy apply.'
    try {
        $managed = [string](Get-McpManagedPolicyProblem -Hint $hint)
    }
    catch {
        $managed = $_.Exception.Message
    }
    try {
        $dropIn = [string](Get-McpDropInProblem -Hint $hint)
    }
    catch {
        $dropIn = $_.Exception.Message
    }
    $managedOk = Write-McpCheck -Name 'Claude Code managed policy' -Reason $managed
    $dropInOk = Write-McpCheck -Name 'Claude Code MCP drop-in' -Reason $dropIn
    if ($managedOk -and $dropInOk) { return 0 }
    return 1
}

function Write-McpText {
    # Internal. A file's text, line by line.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )
    foreach ($line in @(($Text -replace "`r`n", "`n").TrimEnd("`n") -split "`n")) { Write-Host $line }
}

function Show-McpPolicyDiff {
    # Internal. policy diff: the installed policy and drop-in against the declared ones. Reads
    # only; never elevates.
    [CmdletBinding()]
    param()
    if (Test-ClaudePolicySuspended) { Write-Warn (Get-ClaudePolicySuspendedMessage -Since (Get-ClaudePolicySuspendedSince)) }
    $declared = [System.IO.File]::ReadAllText((Get-ClaudePolicyDeclaredPath))
    $target = Get-ClaudePolicyTargetPath
    if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
        Write-Warn "No policy is installed at $target."
        Write-Info 'Declared policy:'
        Write-McpText -Text $declared
    }
    elseif ((Get-ClaudePolicyState) -eq 'matches') {
        Write-Ok 'Installed policy matches the declared policy.'
    }
    else {
        try {
            $installed = [System.IO.File]::ReadAllText($target)
            Write-Info 'The installed policy differs from the declared policy (- installed, + declared).'
            foreach ($line in @(Get-ClaudePolicyLineDiff -Before $installed -After $declared)) { Write-Host $line }
        }
        catch {
            Write-Warn "The installed policy $target cannot be read: $($_.Exception.Message)"
        }
    }

    $dropIn = Get-ClaudePolicyDropInTargetPath
    $present = Test-Path -LiteralPath $dropIn -PathType Leaf
    $local = Read-ClaudePolicyLocal
    if (@($local.Problems).Count -gt 0) {
        Write-Warn "The machine-local MCP file $($local.Path) is refused, so its drop-in cannot be compared: $(@($local.Problems) -join '; ')."
    }
    elseif ($local.DropInText) {
        if (-not $present) {
            Write-Info "The local drop-in $dropIn is not installed; $($local.Path) declares:"
            Write-McpText -Text $local.DropInText
        }
        else {
            try {
                $installedDropIn = [System.IO.File]::ReadAllText($dropIn)
                if ($installedDropIn -ceq $local.DropInText) {
                    Write-Ok 'Installed drop-in matches the local file.'
                }
                else {
                    Write-Info 'The installed drop-in differs from the local file (- installed, + declared).'
                    foreach ($line in @(Get-ClaudePolicyLineDiff -Before $installedDropIn -After $local.DropInText)) { Write-Host $line }
                }
            }
            catch {
                Write-Warn "The installed drop-in $dropIn cannot be read: $($_.Exception.Message)"
            }
        }
    }
    elseif ($present) {
        Write-Info "The drop-in $dropIn is installed but no local file declares it ($($local.Path))."
    }
    $others = @(Get-ClaudePolicyOtherDropIn)
    if ($others.Count -gt 0) {
        Write-Warn "Other drop-ins in $(Split-Path -Parent $dropIn) also widen the policy: $($others -join ', ')."
    }
}

function Invoke-McpCommand {
    <#
    .SYNOPSIS
        Runs one pwsh -File script\mcp.ps1 command and returns the exit code.
    .DESCRIPTION
        list, install NAME...|-All, versions, repin NAME...|-All [-DryRun], and policy
        apply|verify|diff|suspend|resume; the same words and output formats as setup-dev-mac's
        script/mcp. Refuses to run elevated: policy apply, suspend and resume raise their own
        UAC prompt through script\elevated\Set-ClaudePolicy.ps1.
    .PARAMETER Command
        list, install, versions, repin, policy, or help.
    .PARAMETER Argument
        The names, or the policy verb.
    .PARAMETER All
        install and repin: every user-source entry (repin: every pinned catalogue entry).
    .PARAMETER DryRun
        repin: show the change and write nothing.
    .OUTPUTS
        [int] 0 done, 1 failed or refused, 2 usage.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowEmptyString()][string]$Command = '',
        [AllowEmptyCollection()][string[]]$Argument = @(),
        [switch]$All,
        [switch]$DryRun
    )
    $arguments = [string[]]@($Argument | Where-Object { $null -ne $_ })
    if ($Command -in 'help', '-h', '--help') {
        Write-McpUsage
        return 0
    }
    if ($script:Commands -notcontains $Command) {
        Write-McpUsage
        if ($Command) { Write-Warn "Unknown command: $Command." }
        return 2
    }
    if ($Command -eq 'policy') {
        if ($arguments.Count -eq 1 -and $arguments[0] -in 'help', '-h', '--help') {
            Write-McpPolicyUsage
            return 0
        }
        if ($arguments.Count -ne 1 -or $script:PolicyVerbs -notcontains $arguments[0] -or $All -or $DryRun) {
            Write-McpPolicyUsage
            return 2
        }
    }
    if (Test-IsElevated) {
        Write-Warn 'Run pwsh -File script\mcp.ps1 from a normal (non-elevated) terminal; policy apply, suspend and resume raise their own UAC prompt.'
        return 1
    }
    try {
        if ($All -and $Command -notin 'install', 'repin') { throw "-All applies to install and repin, not $Command." }
        if ($DryRun -and $Command -ne 'repin') { throw "-DryRun applies to repin, not $Command." }
        if ($Command -in 'list', 'versions' -and $arguments.Count -gt 0) { throw "$Command takes no arguments." }
        if ($Command -eq 'list') { Show-McpList }
        elseif ($Command -eq 'versions') { Show-McpVersion }
        elseif ($Command -eq 'install') { Register-McpServer -Name $arguments -All:$All }
        elseif ($Command -eq 'repin') { Invoke-McpRepin -Name $arguments -All:$All -DryRun:$DryRun }
        else {
            $verb = $arguments[0].ToLowerInvariant()
            if ($verb -eq 'verify') { return (Test-McpPolicy) }
            if ($verb -eq 'apply') { Invoke-McpPolicyInstall }
            elseif ($verb -eq 'resume') { Invoke-McpPolicyInstall -Resume }
            elseif ($verb -eq 'suspend') { Suspend-McpPolicy }
            else { Show-McpPolicyDiff }
        }
        return 0
    }
    catch {
        Write-Warn $_.Exception.Message
        return 1
    }
}

Export-ModuleMember -Function Invoke-McpCommand
