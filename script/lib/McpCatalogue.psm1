#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# The named MCP catalogue. mcp\catalogue.json is the source of truth, byte for byte the same
# file as setup-dev-mac's and setup-dev-linux-wsl's mcp/catalogue.json; mcp\managed-settings.json
# is its committed render, and tests\McpCatalogue.Tests.ps1 fails when the two differ.
#
# The rules are setup-dev-mac's script/lib/mcp_catalogue.py and setup-dev-linux-wsl's
# script/agent-policy, ported: servers are allowlisted by serverCommand or serverUrl, every
# package spec carries an explicit version, a URL is one exact endpoint. This module is the
# ONE implementation of the entry rules in this repository: ClaudePolicy.psm1 calls
# Get-McpUrlProblem and Get-McpCommandProblem for every policy entry rather than keeping its own.

# Programs that fetch a package at run time: the package spec they are given must be pinned.
$script:Resolvers = @('npx', 'uvx', 'pipx', 'bunx', 'pnpm', 'dlx')
# Programs that fetch a package through a subcommand (npm exec pkg, uv tool run pkg): what
# follows the subcommand is checked as a resolver's arguments. npm reads exe as exec (an
# abbreviation), and uv tool uvx is uv tool run under another name. A flag before the
# subcommand is refused: uv tool --offline run pkg still runs pkg.
$script:SubcommandResolvers = @{
    npm = @('exec', 'exe', 'x')
    pnpm = @('dlx')
    yarn = @('dlx')
    bun = @('x')
    uv = @('tool run', 'tool uvx')
    pipx = @('run')
}
# Resolvers that install from the npm registry. npm reads a partial version (1, 1.2, 1.x) as a
# range, so their package specs need a full x.y.z version; uv reads @1 as ==1.
$script:NpmResolvers = @('npx', 'bunx', 'pnpm', 'dlx', 'npm', 'yarn', 'bun')
$script:FullVersionPattern = '\A[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?\z'
# A shell runs a string the policy cannot check (cmd /c npx pkg, sh -c 'npx pkg'): refused as
# the program of any command.
$script:Shells = @('cmd', 'powershell', 'pwsh', 'sh', 'bash', 'zsh')
# Claude Code expands ${VAR} and ${VAR:-default} in serverCommand and serverUrl entries before it
# matches them, so an entry carrying one is not the entry that was reviewed.
$script:ExpansionMarker = '${'
# The registry each resolver installs from, for the version check.
$script:Registry = @{ npx = 'npm'; uvx = 'pypi' }
# Resolver flags whose value names a package: each one is a package spec too, so it must be
# pinned, or `npx --package=evil safe@1.0` runs evil unpinned.
$script:ValueFlags = @('--package', '-p', '--from')
# The only other flags allowed before the package spec. Anything else (--with, --registry,
# --with-requirements, ...) lets a pinned spec run unpinned code or fetch from elsewhere.
$script:NoValueFlags = @('-y', '--yes', '-q', '--quiet')
$script:FlagRule = 'only -y, --yes, -q, --quiet and pinned --package/-p/--from are'
$script:Sources = @('user', 'plugin', 'connector', 'project')
# Plaintext http is allowed in the local file only, and only to these hosts.
$script:Loopback = @('127.0.0.1', 'localhost', '[::1]')
# Matched in full: \A and \z, never ^ and $ (a $ also matches before a trailing newline).
$script:NamePattern = '\A[a-z0-9][a-z0-9-]*\z'
# A concrete version starts with a digit: it cannot be a dist-tag such as latest, next or stable.
$script:VersionPattern = '\A[0-9][0-9A-Za-z.+!_-]*\z'
# name@version, where a leading @scope/ is not a version separator.
$script:SpecPattern = '\A(?:@[^/@]+/)?[^@/][^@]*@[0-9][0-9A-Za-z.+!_-]*\z'
$script:UnpinnedPattern = '@(?:latest|next|beta|canary|\*)\z'
$script:DnsHostPattern = '\A[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*\z'
$script:Ipv6HostPattern = '\A\[[0-9A-Fa-f:.]+\]\z'
# The key sets an entry may have, each sorted ordinally and joined with a comma.
$script:CatalogueKeySets = @('command,name,source', 'name,source,url')
$script:LocalKeySets = @('command,name,source', 'name,source,url', 'command,name', 'name,url')

function ConvertTo-McpJsonString {
    # Internal. A JSON string exactly as Python's json.dumps writes it (ensure_ascii): quote and
    # backslash escaped, \b \f \n \r \t short, every other character outside space..tilde as a
    # lowercase \uXXXX. The canonical text must be byte for byte the other repositories'.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )
    $builder = [System.Text.StringBuilder]::new()
    [void]$builder.Append([char]'"')
    foreach ($char in $Value.ToCharArray()) {
        $code = [int]$char
        if ($code -eq 0x22) { [void]$builder.Append('\"') }
        elseif ($code -eq 0x5C) { [void]$builder.Append('\\') }
        elseif ($code -eq 0x08) { [void]$builder.Append('\b') }
        elseif ($code -eq 0x0C) { [void]$builder.Append('\f') }
        elseif ($code -eq 0x0A) { [void]$builder.Append('\n') }
        elseif ($code -eq 0x0D) { [void]$builder.Append('\r') }
        elseif ($code -eq 0x09) { [void]$builder.Append('\t') }
        elseif ($code -lt 0x20 -or $code -gt 0x7E) { [void]$builder.Append(('\u{0:x4}' -f $code)) }
        else { [void]$builder.Append($char) }
    }
    [void]$builder.Append([char]'"')
    return $builder.ToString()
}

function ConvertTo-McpJsonArray {
    # Internal. A list of strings as json.dumps writes it: ["a", "b"].
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Value
    )
    $items = foreach ($item in $Value) { ConvertTo-McpJsonString -Value ([string]$item) }
    return '[' + (@($items) -join ', ') + ']'
}

function Format-McpValue {
    # Internal. A value for a message: a string JSON-quoted, so a control character in it never
    # reaches the terminal; anything else by its type.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]$Value
    )
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [string]) { return (ConvertTo-McpJsonString -Value $Value) }
    return "a $($Value.GetType().Name)"
}

function Get-McpEntryMap {
    # Internal. One entry as a case-sensitive dictionary, whether it came as a parsed object or
    # a hashtable; $null when it is neither. Keys are compared exactly: Name is not name.
    [CmdletBinding()]
    [OutputType([System.Collections.Generic.Dictionary[string, object]])]
    param(
        [AllowNull()]$Entry
    )
    $map = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    if ($Entry -is [System.Collections.IDictionary]) {
        # PSBase: a key named "Keys" must not shadow the dictionary's own Keys property.
        foreach ($key in @($Entry.PSBase.Keys)) { $map[[string]$key] = $Entry[$key] }
    }
    elseif ($Entry -is [System.Management.Automation.PSCustomObject]) {
        foreach ($property in @($Entry.PSObject.Properties)) { $map[$property.Name] = $property.Value }
    }
    else {
        return $null
    }
    return , $map
}

function Get-McpProgramName {
    # Internal. The program a command runs, as the resolver list names it: the last path
    # component up to its first dot, so C:\Program Files\nodejs\npx.cmd is npx. Win32 path
    # normalisation drops trailing dots and spaces from the last component, so npx.cmd. and
    # 'npx ' launch npx too: they are trimmed first, and again before the first dot.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Path
    )
    $leaf = @($Path -split '[\\/]')[-1].TrimEnd([char[]]@('.', ' '))
    $dot = $leaf.IndexOf([char]'.')
    if ($dot -ge 0) { $leaf = $leaf.Substring(0, $dot) }
    return $leaf.TrimEnd([char[]]@('.', ' '))
}

function Test-McpResolver {
    # Internal. Does the command run a resolver? Compared without case: Windows runs NPX.CMD
    # as npx.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Program
    )
    return ($script:Resolvers -contains $Program)
}

function Get-McpResolverStart {
    # Internal. Where a resolver's own arguments start in a command: 1 for npx pkg, after the
    # subcommand for npm exec pkg or uv tool run pkg, -1 when the command runs no resolver.
    # Label names the resolver in messages, Npm says it installs from the npm registry, and
    # Problem is set when a flag comes before a subcommand. Compared without case.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]]$Command
    )
    $program = Get-McpProgramName -Path $Command[0]
    $start = [pscustomobject]@{ Index = -1; Label = $program; Npm = ($script:NpmResolvers -contains $program); Problem = '' }
    if ($script:SubcommandResolvers.ContainsKey($program)) {
        foreach ($subcommand in $script:SubcommandResolvers[$program]) {
            $words = @($subcommand -split ' ')
            $matched = $true
            for ($i = 0; $i -lt $words.Count; $i++) {
                $at = 1 + $i
                if ($at -ge $Command.Count) { $matched = $false; break }
                if ($Command[$at].StartsWith('-', [System.StringComparison]::Ordinal)) {
                    $equals = $Command[$at].IndexOf([char]'=')
                    $flag = if ($equals -ge 0) { $Command[$at].Substring(0, $equals) } else { $Command[$at] }
                    $start.Problem = "$program flag $flag is not allowed before the subcommand; name the subcommand first"
                    return $start
                }
                if ($Command[$at] -ine $words[$i]) { $matched = $false; break }
            }
            if ($matched) {
                $start.Index = 1 + $words.Count
                $start.Label = "$program $subcommand"
                return $start
            }
        }
    }
    if (Test-McpResolver -Program $program) { $start.Index = 1 }
    return $start
}

function Get-McpSpecProblem {
    # Internal. What is wrong with a package spec, or '' when nothing is: whitespace, no
    # concrete version, or with -Npm a version that is not a full x.y.z. What names it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Spec,
        [Parameter(Mandatory)][string]$What,
        [switch]$Npm
    )
    if ([regex]::IsMatch($Spec, '\s')) { return "$What '$Spec' must not contain whitespace" }
    if (-not (Test-McpSpecPinned -Spec $Spec)) { return "$What '$Spec' is unpinned; it needs an explicit version" }
    if ($Npm -and -not [regex]::IsMatch((Split-McpSpec -Spec $Spec).Version, $script:FullVersionPattern)) {
        return "$What '$Spec' needs a full version (x.y.z); npm reads a partial version as a range"
    }
    return ''
}

function Test-McpSpecPinned {
    # Internal. A package spec must carry an explicit, concrete version.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Spec
    )
    $ignoreCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if ([regex]::IsMatch($Spec, $script:UnpinnedPattern, $ignoreCase)) { return $false }
    return [regex]::IsMatch($Spec, $script:SpecPattern)
}

function Split-McpSpec {
    # Internal. '@scope/name@1.2' is package '@scope/name', version '1.2': the version follows
    # the LAST '@', and a leading '@' is a scope, not a separator.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Spec
    )
    $at = $Spec.LastIndexOf([char]'@')
    if ($at -le 0) { return [pscustomobject]@{ Package = $Spec; Version = '' } }
    return [pscustomobject]@{ Package = $Spec.Substring(0, $at); Version = $Spec.Substring($at + 1) }
}

function Get-McpResolverScan {
    # Internal. Walks a resolver command from -Start (Get-McpResolverStart) up to its package
    # spec: the first argument that is not an allowed flag. Index is the spec's index or -1;
    # Problems names the flags before it. -Label names the resolver, -Npm requires full versions.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]]$Command,
        [Parameter(Mandatory)][int]$Start,
        [Parameter(Mandatory)][string]$Label,
        [switch]$Npm
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    $index = $Start
    while ($index -lt $Command.Count) {
        $arg = $Command[$index]
        $equals = $arg.IndexOf([char]'=')
        $flag = if ($equals -ge 0) { $arg.Substring(0, $equals) } else { $arg }
        if ($script:ValueFlags -ccontains $flag) {
            if ($equals -ge 0) {
                $value = $arg.Substring($equals + 1)
            }
            else {
                if ($index + 1 -ge $Command.Count) {
                    $problems.Add("$Label $flag names no value")
                    return [pscustomobject]@{ Index = -1; Problems = $problems.ToArray() }
                }
                $index++
                $value = $Command[$index]
            }
            $problem = Get-McpSpecProblem -Spec $value -What "$Label $flag" -Npm:$Npm
            if ($problem) { $problems.Add($problem) }
        }
        elseif ($script:NoValueFlags -cnotcontains $arg) {
            if ($arg.StartsWith('-', [System.StringComparison]::Ordinal)) {
                $problems.Add("$Label flag $flag is not allowed before the package spec; $script:FlagRule")
                return [pscustomobject]@{ Index = -1; Problems = $problems.ToArray() }
            }
            # The first argument that is not a flag is the package spec; what follows it
            # belongs to the server being run, not to the resolver.
            return [pscustomobject]@{ Index = $index; Problems = $problems.ToArray() }
        }
        $index++
    }
    return [pscustomobject]@{ Index = -1; Problems = $problems.ToArray() }
}

function Get-McpPackageSpecIndex {
    # Internal. The index of the package spec in a resolver command, or -1.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string[]]$Command
    )
    $start = Get-McpResolverStart -Command $Command
    if ($start.Problem -or $start.Index -lt 0) { return -1 }
    return (Get-McpResolverScan -Command $Command -Start $start.Index -Label $start.Label).Index
}

function Get-McpUrlProblem {
    <#
    .SYNOPSIS
        The problems of one server URL, as plain strings.
    .DESCRIPTION
        The URL is checked as written and then parsed: the scheme literally http or https, no
        wildcard (*) and no ${ (Claude Code expands ${VAR}) anywhere, no userinfo ('@' before the host), a port of digits only, and
        https only unless -Local. With -Local a plaintext http URL is allowed to a loopback
        host (127.0.0.1, localhost, [::1]) with an explicit numeric port. When those checks
        pass, the host must be a plain DNS name or address and [System.Uri] must read the same
        scheme, host and port: a URL two parsers read differently is refused.
    .PARAMETER Url
        The URL, as the catalogue or the policy carries it.
    .PARAMETER Local
        Apply the local file's rules (loopback http allowed).
    .OUTPUTS
        [string[]] The problems; empty when the URL is acceptable.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()]$Url,
        [switch]$Local
    )
    if ($Url -isnot [string] -or $Url.Length -eq 0) { return @('url must be a non-empty string') }
    if ([regex]::IsMatch($Url, '[^\x21-\x7E]')) {
        return @("url must not contain whitespace, control characters or non-ASCII characters, got $(ConvertTo-McpJsonString -Value $Url)")
    }
    $problems = [System.Collections.Generic.List[string]]::new()
    if ($Url.Contains($script:ExpansionMarker)) {
        $problems.Add("url must not contain `${: Claude Code expands `${VAR} before it matches the entry, got '$Url'")
    }
    # Literally, not after a parser's lowercasing: the allowlist compares the string as written.
    $separator = $Url.IndexOf('://', [System.StringComparison]::Ordinal)
    $scheme = if ($separator -ge 0) { $Url.Substring(0, $separator) } else { '' }
    if ($scheme -cne 'http' -and $scheme -cne 'https') { $problems.Add("url scheme must be http or https (got '$scheme')") }
    if (-not $Local -and $scheme -cne 'https') { $problems.Add("url must start with https://, got '$Url'") }
    # A wildcard anywhere widens the entry past the one endpoint that was reviewed:
    # https://127.0.0.1:443* also matches https://127.0.0.1:443@attacker.example/.
    if ($Url.Contains([char]'*')) { $problems.Add("url must not contain a wildcard (*), got '$Url'") }
    $rest = if ($separator -ge 0) { $Url.Substring($separator + 3) } else { '' }
    $end = $rest.IndexOfAny([char[]]@('/', '?', '#'))
    $netloc = if ($end -ge 0) { $rest.Substring(0, $end) } else { $rest }
    if ($netloc.Contains([char]'@')) {
        # Everything before '@' is userinfo, so the real host is whatever follows it.
        $problems.Add('url must not carry userinfo (''@'' before the host)')
        return $problems.ToArray()
    }
    if ($netloc.StartsWith('[', [System.StringComparison]::Ordinal)) {
        $close = $netloc.IndexOf([char]']')
        $after = if ($close -ge 0) { $netloc.Substring($close + 1) } else { '' }
        if ($close -lt 0 -or ($after -and -not $after.StartsWith(':', [System.StringComparison]::Ordinal))) {
            $problems.Add('url host is not a valid bracketed address')
            return $problems.ToArray()
        }
        $hostName = $netloc.Substring(0, $close + 1)
        $port = if ($after) { $after.Substring(1) } else { '' }
    }
    else {
        $colon = $netloc.IndexOf([char]':')
        $hostName = if ($colon -ge 0) { $netloc.Substring(0, $colon) } else { $netloc }
        $port = if ($colon -ge 0) { $netloc.Substring($colon + 1) } else { '' }
    }
    if (-not $hostName) { $problems.Add('url must name a host') }
    if ($port -and -not [regex]::IsMatch($port, '\A[0-9]{1,5}\z')) { $problems.Add("url port must be empty or digits (got '$port')") }
    if ($Local -and $scheme -ceq 'http') {
        if ($script:Loopback -notcontains $hostName) {
            $problems.Add('plaintext http is only acceptable on loopback (127.0.0.1, localhost or [::1])')
        }
        elseif (-not $port) {
            $problems.Add('a loopback http url needs an explicit numeric port')
        }
    }
    if ($problems.Count -gt 0) { return $problems.ToArray() }

    # The checks above read the string as written; a URL parser must read it the same way.
    # [System.Uri] alone normalises (127.1 is 127.0.0.1, a backslash is a slash), so it only
    # confirms, never decides.
    if (-not ([regex]::IsMatch($hostName, $script:DnsHostPattern) -or [regex]::IsMatch($hostName, $script:Ipv6HostPattern))) {
        return @("url host '$hostName' must be a DNS name, an IPv4 address or a bracketed IPv6 address")
    }
    $uri = $null
    if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri)) {
        return @("url cannot be parsed as an absolute URI, got '$Url'")
    }
    $samePort = (-not $port) -or ($uri.Port -eq [int]$port)
    if ($uri.Scheme -cne $scheme -or $uri.UserInfo -or $uri.Host -ne $hostName -or -not $samePort) {
        return @("url is read differently by a URL parser (scheme '$($uri.Scheme)', host '$($uri.Host)', port $($uri.Port)); write it plainly")
    }
    return @()
}

function Get-McpCommandProblem {
    <#
    .SYNOPSIS
        The problems of one server command, as plain strings.
    .DESCRIPTION
        A command is a non-empty list of non-empty, printable strings with no ${ in any of them
        (Claude Code expands ${VAR} before matching), and its program is not a shell (cmd,
        powershell, pwsh, sh, bash, zsh). When it runs a resolver (npx, uvx, pipx, bunx, pnpm,
        dlx, or npm exec|exe|x, pnpm dlx, yarn dlx, bun x, uv tool run|uvx, pipx run, with no
        flag before the subcommand), only -y, --yes, -q, --quiet and a pinned
        --package/-p/--from may come before the package spec, and the package spec must carry
        an explicit version and no whitespace. A resolver that installs from the npm registry
        needs a full x.y.z version: npm reads 1, 1.2 or 1.x as a range.
    .PARAMETER Command
        The command and its arguments.
    .OUTPUTS
        [string[]] The problems; empty when the command is acceptable.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()]$Command
    )
    $shape = 'command must be a non-empty list of non-empty strings'
    if ($null -eq $Command -or $Command -is [string] -or $Command -isnot [System.Collections.IList] -or $Command.Count -eq 0) {
        return @($shape)
    }
    foreach ($item in $Command) {
        if ($item -isnot [string] -or $item.Length -eq 0) { return @($shape) }
    }
    # A tab or newline would corrupt a listing; a plain space is fine (paths need it).
    foreach ($item in $Command) {
        if ([regex]::IsMatch($item, '(?! )[\p{C}\p{Z}]')) {
            return @('every command argument must be printable (no control characters)')
        }
    }
    foreach ($item in $Command) {
        if ($item.Contains($script:ExpansionMarker)) {
            return @("command argument $(ConvertTo-McpJsonString -Value $item) must not contain `${: Claude Code expands `${VAR} before it matches the entry")
        }
    }
    $items = [string[]]@($Command)
    $program = Get-McpProgramName -Path $items[0]
    if ($script:Shells -contains $program) {
        return @("$program is a shell, which runs a string the policy cannot check; name the program directly")
    }
    $start = Get-McpResolverStart -Command $items
    if ($start.Problem) { return @($start.Problem) }
    if ($start.Index -lt 0) { return @() }
    $scan = Get-McpResolverScan -Command $items -Start $start.Index -Label $start.Label -Npm:$start.Npm
    if ($scan.Problems.Count -gt 0) { return $scan.Problems }
    if ($scan.Index -lt 0) { return @("$($start.Label) invocation names no package") }
    $problem = Get-McpSpecProblem -Spec $items[$scan.Index] -What "$($start.Label) package" -Npm:$start.Npm
    if ($problem) { return @($problem) }
    return @()
}

function Get-McpEntryProblem {
    # Internal. The problems of one catalogue or local entry, as plain strings.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()]$Entry,
        [switch]$Local
    )
    $map = Get-McpEntryMap -Entry $Entry
    if ($null -eq $map) { return @('each entry must be an object') }
    $keys = [string[]]@($map.PSBase.Keys)
    [Array]::Sort($keys, [System.StringComparer]::Ordinal)
    $allowed = if ($Local) { $script:LocalKeySets } else { $script:CatalogueKeySets }
    if ($allowed -cnotcontains ($keys -join ',')) {
        $optional = if ($Local) { ' (source optional)' } else { '' }
        return @("keys must be exactly name, source and one of command or url$optional (got $($keys -join ', '))")
    }
    $problems = [System.Collections.Generic.List[string]]::new()
    $name = $map['name']
    if ($name -isnot [string] -or -not [regex]::IsMatch($name, $script:NamePattern)) {
        $problems.Add("name $(Format-McpValue -Value $name) must match ^[a-z0-9][a-z0-9-]*`$")
    }
    $source = if ($map.ContainsKey('source')) { $map['source'] } else { 'user' }
    if ($source -isnot [string] -or $script:Sources -cnotcontains $source) {
        $problems.Add("source $(Format-McpValue -Value $source) must be one of $($script:Sources -join ', ')")
    }
    if ($source -is [string] -and $source -ceq 'connector' -and -not $map.ContainsKey('url')) {
        $problems.Add('a connector must have a url, not a command')
    }
    if ($map.ContainsKey('url')) {
        foreach ($problem in @(Get-McpUrlProblem -Url $map['url'] -Local:$Local)) { $problems.Add($problem) }
    }
    else {
        foreach ($problem in @(Get-McpCommandProblem -Command $map['command'])) { $problems.Add($problem) }
    }
    return $problems.ToArray()
}

function ConvertFrom-McpCatalogueJson {
    <#
    .SYNOPSIS
        Parses catalogue text into its entries.
    .DESCRIPTION
        Keys are read case-sensitively (a hashtable), dates are left as strings, and each
        object becomes a [pscustomobject] with its keys in file order; anything else in the
        list is passed through for the validator to name. Read-McpCatalogue reads a file with
        it; the machine-local file is read once and its text parsed here, so the bytes that
        are checked are the bytes that are rendered.
    .PARAMETER Text
        The catalogue text.
    .PARAMETER Label
        The source, for messages (a path).
    .OUTPUTS
        [pscustomobject] One per entry. Throws when the text is empty, not JSON, or not a JSON
        list.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][string]$Label
    )
    if ([string]::IsNullOrWhiteSpace($Text)) { throw "The MCP catalogue is empty: $Label" }
    try {
        $parsed = ConvertFrom-Json -InputObject $Text -AsHashtable -NoEnumerate -DateKind String
    }
    catch {
        throw "The MCP catalogue is not valid JSON: ${Label}: $($_.Exception.Message)"
    }
    if ($null -eq $parsed -or $parsed -is [string] -or $parsed -isnot [System.Collections.IList]) {
        throw "The MCP catalogue must be a JSON list: $Label"
    }
    foreach ($item in $parsed) {
        if ($item -is [System.Collections.IDictionary]) {
            $object = [pscustomobject]@{}
            try {
                foreach ($key in @($item.PSBase.Keys)) {
                    $object.PSObject.Properties.Add([psnoteproperty]::new([string]$key, $item[$key]))
                }
            }
            catch {
                throw "The MCP catalogue has an entry with keys that differ only in case: $Label"
            }
            $object
        }
        else {
            # Unwrapped: a nested list stays one entry for the validator to name.
            Write-Output -InputObject $item -NoEnumerate
        }
    }
}

function Read-McpCatalogue {
    <#
    .SYNOPSIS
        Reads a catalogue file into its entries.
    .DESCRIPTION
        Reads only; validation is Test-McpCatalogue. Each JSON object becomes a
        [pscustomobject] with its keys (name, source, command or url) in file order.
    .PARAMETER Path
        The catalogue file, for example mcp\catalogue.json.
    .OUTPUTS
        [pscustomobject] One per entry, in file order. Throws when the file is missing, empty,
        not valid JSON or not a JSON list.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $full = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "The MCP catalogue file is missing: $Path" }
    ConvertFrom-McpCatalogueJson -Text ([System.IO.File]::ReadAllText($full)) -Label $Path
}

function Test-McpCatalogue {
    <#
    .SYNOPSIS
        Validates catalogue entries.
    .DESCRIPTION
        Each entry has exactly the keys name, source and one of command or url (with -Local,
        source may be left out and means user). A name matches ^[a-z0-9][a-z0-9-]*$ in full
        and is unique; a source is user, plugin, connector or project; a connector has a url.
        URLs follow Get-McpUrlProblem and commands Get-McpCommandProblem.
    .PARAMETER Entries
        The entries, as Read-McpCatalogue returns them.
    .PARAMETER Local
        Apply the local file's rules: source optional, loopback http with a port allowed.
    .PARAMETER ReservedNames
        Names a local entry must not take (the catalogue's names).
    .OUTPUTS
        [string[]] The problems, each "<name or entry N>: <problem>"; empty when valid.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()][object[]]$Entries,
        [switch]$Local,
        [AllowNull()][AllowEmptyCollection()][string[]]$ReservedNames = @()
    )
    $reserved = @($ReservedNames | Where-Object { $null -ne $_ })
    $problems = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $index = 0
    foreach ($entry in $Entries) {
        $map = Get-McpEntryMap -Entry $entry
        $name = if ($null -ne $map -and $map.ContainsKey('name')) { $map['name'] } else { $null }
        $named = $name -is [string] -and [regex]::IsMatch($name, $script:NamePattern)
        $label = if ($named) { $name } else { "entry $index" }
        foreach ($problem in @(Get-McpEntryProblem -Entry $entry -Local:$Local)) {
            $problems.Add(('{0}: {1}' -f $label, $problem))
        }
        if ($name -is [string]) {
            if (-not $seen.Add($name)) { $problems.Add(('{0}: duplicate name {1}' -f $label, (ConvertTo-McpJsonString -Value $name))) }
            if ($reserved -ccontains $name) { $problems.Add(('{0}: name {1} is already in the catalogue' -f $label, (ConvertTo-McpJsonString -Value $name))) }
        }
        $index++
    }
    return $problems.ToArray()
}

function Get-McpPolicyLine {
    # Internal. One allowedMcpServers entry in the policy formatting.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]$Entry
    )
    $map = Get-McpEntryMap -Entry $Entry
    if ($null -ne $map -and $map.ContainsKey('url')) {
        return ('    {{ "serverUrl": {0} }}' -f (ConvertTo-McpJsonString -Value ([string]$map['url'])))
    }
    if ($null -ne $map -and $map.ContainsKey('command')) {
        return ('    {{ "serverCommand": {0} }}' -f (ConvertTo-McpJsonArray -Value @($map['command'])))
    }
    throw 'An MCP catalogue entry has neither a command nor a url; validate it first.'
}

function ConvertTo-McpPolicyText {
    <#
    .SYNOPSIS
        Renders the Claude Code managed policy from catalogue entries.
    .DESCRIPTION
        setup-dev-mac's render, one line per entry in catalogue order, plus
        "wslInheritsWindowsSettings": true as the last key. LF, with a trailing newline.
        mcp\managed-settings.json is this text for mcp\catalogue.json. Validate first.
    .PARAMETER Entries
        The entries, as Read-McpCatalogue returns them.
    .OUTPUTS
        [string] The policy file's text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries
    )
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('{')
    $lines.Add('  "allowManagedMcpServersOnly": false,')
    if ($Entries.Count -gt 0) {
        $lines.Add('  "allowedMcpServers": [')
        $lines.Add((@($Entries | ForEach-Object { Get-McpPolicyLine -Entry $_ }) -join ",`n"))
        $lines.Add('  ],')
    }
    else {
        $lines.Add('  "allowedMcpServers": [],')
    }
    $lines.Add('  "deniedMcpServers": [],')
    $lines.Add('  "wslInheritsWindowsSettings": true')
    $lines.Add('}')
    return ($lines -join "`n") + "`n"
}

function Get-McpRenderProblem {
    <#
    .SYNOPSIS
        Is the declared policy the render of the catalogue?
    .DESCRIPTION
        The catalogue bytes must parse and pass Test-McpCatalogue, and the declared bytes must
        be byte for byte ConvertTo-McpPolicyText of its entries (UTF-8, no BOM). The one
        render check: Install-ClaudePolicy runs it before anything is elevated, and repin runs
        it before it reports success. setup-dev-mac refuses the same drift at apply time.
    .PARAMETER CatalogueBytes
        The bytes of mcp\catalogue.json.
    .PARAMETER DeclaredBytes
        The bytes of mcp\managed-settings.json, as the caller read them.
    .OUTPUTS
        [string[]] The problems; empty when the declared policy is the render.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$CatalogueBytes,
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$DeclaredBytes
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    try {
        $entries = @(ConvertFrom-McpCatalogueJson -Text $utf8.GetString($CatalogueBytes) -Label 'mcp\catalogue.json')
    }
    catch {
        return @($_.Exception.Message)
    }
    $problems = @(Test-McpCatalogue -Entries $entries | ForEach-Object { "mcp\catalogue.json: $_" })
    if ($problems.Count -gt 0) { return $problems }
    $render = $utf8.GetBytes((ConvertTo-McpPolicyText -Entries $entries))
    if ([Convert]::ToHexString($DeclaredBytes) -cne [Convert]::ToHexString($render)) {
        return @('mcp\managed-settings.json is not the render of mcp\catalogue.json')
    }
    return @()
}

function ConvertTo-McpDropInText {
    <#
    .SYNOPSIS
        Renders a managed-settings.d drop-in from local entries.
    .DESCRIPTION
        {"allowedMcpServers": [...]} with one line per entry, in the policy's line format. LF,
        with a trailing newline. Validate first.
    .PARAMETER Entries
        The entries, as Read-McpCatalogue returns them.
    .OUTPUTS
        [string] The drop-in file's text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries
    )
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('{')
    $lines.Add('  "allowedMcpServers": [')
    if ($Entries.Count -gt 0) {
        $lines.Add((@($Entries | ForEach-Object { Get-McpPolicyLine -Entry $_ }) -join ",`n"))
    }
    $lines.Add('  ]')
    $lines.Add('}')
    return ($lines -join "`n") + "`n"
}

function ConvertTo-McpCatalogueText {
    <#
    .SYNOPSIS
        Renders entries in the catalogue's canonical formatting.
    .DESCRIPTION
        One line per entry, keys in the order name, source, command or url, values as
        Python's json.dumps writes them; LF, with a trailing newline. A source the entry does
        not carry is left out. mcp\catalogue.json is byte for byte this text.
    .PARAMETER Entries
        The entries, as Read-McpCatalogue returns them.
    .OUTPUTS
        [string] The catalogue file's text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries
    )
    if ($Entries.Count -eq 0) { return "[]`n" }
    $lines = foreach ($entry in $Entries) {
        $map = Get-McpEntryMap -Entry $entry
        if ($null -eq $map -or -not $map.ContainsKey('name')) { throw 'An MCP catalogue entry has no name; validate it first.' }
        $parts = [System.Collections.Generic.List[string]]::new()
        $parts.Add('"name": ' + (ConvertTo-McpJsonString -Value ([string]$map['name'])))
        if ($map.ContainsKey('source')) { $parts.Add('"source": ' + (ConvertTo-McpJsonString -Value ([string]$map['source']))) }
        if ($map.ContainsKey('command')) { $parts.Add('"command": ' + (ConvertTo-McpJsonArray -Value @($map['command']))) }
        if ($map.ContainsKey('url')) { $parts.Add('"url": ' + (ConvertTo-McpJsonString -Value ([string]$map['url']))) }
        '  { ' + ($parts -join ', ') + ' }'
    }
    return "[`n" + (@($lines) -join ",`n") + "`n]`n"
}

function Get-McpCatalogueRow {
    <#
    .SYNOPSIS
        One row per entry, for listing and version checks.
    .PARAMETER Entries
        The entries, as Read-McpCatalogue returns them; validate first.
    .PARAMETER Origin
        Where the entries came from: catalogue or local.
    .OUTPUTS
        [pscustomobject] Name, Source (user when absent), Kind (command or url), Entry (the
        url, or the command joined by spaces), Registry (npm for npx, pypi for uvx, else -),
        Package and Version (from the package spec, else -), Origin.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries,
        [Parameter(Mandatory)][ValidateSet('catalogue', 'local')][string]$Origin
    )
    foreach ($entry in $Entries) {
        $map = Get-McpEntryMap -Entry $entry
        $source = if ($map.ContainsKey('source')) { [string]$map['source'] } else { 'user' }
        if ($map.ContainsKey('url')) {
            [pscustomobject]@{
                Name = [string]$map['name']; Source = $source; Kind = 'url'; Entry = [string]$map['url']
                Registry = '-'; Package = '-'; Version = '-'; Origin = $Origin
            }
            continue
        }
        $command = [string[]]@($map['command'])
        $registry = '-'
        $package = '-'
        $version = '-'
        $program = Get-McpProgramName -Path $command[0]
        $index = Get-McpPackageSpecIndex -Command $command
        if ($index -ge 0 -and $script:Registry.ContainsKey($program)) {
            $registry = $script:Registry[$program]
            $split = Split-McpSpec -Spec $command[$index]
            $package = $split.Package
            $version = $split.Version
        }
        [pscustomobject]@{
            Name = [string]$map['name']; Source = $source; Kind = 'command'; Entry = ($command -join ' ')
            Registry = $registry; Package = $package; Version = $version; Origin = $Origin
        }
    }
}

function Set-McpCatalogueVersion {
    <#
    .SYNOPSIS
        Pins one catalogue entry's package spec to a version and rewrites the file.
    .DESCRIPTION
        The whole result is rendered in the canonical formatting and validated before the file
        is touched; it then replaces the file through a temporary file in the same directory.
        Nothing is written when the version is not concrete, the name is unknown, the entry
        has no package spec, the catalogue or the result has problems, or nothing changes.
    .PARAMETER Path
        The catalogue file.
    .PARAMETER Name
        The entry's name, matched exactly.
    .PARAMETER Version
        The new version: starts with a digit; no tag, whitespace or '@'.
    .OUTPUTS
        None. Throws on any refusal.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Version
    )
    if (-not [regex]::IsMatch($Version, $script:VersionPattern)) {
        throw "$(ConvertTo-McpJsonString -Value $Version) is not a concrete version (it must start with a digit; no tags, spaces or '@')"
    }
    $full = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "The MCP catalogue file is missing: $Path" }
    $before = [System.IO.File]::ReadAllText($full)
    $entries = @(ConvertFrom-McpCatalogueJson -Text $before -Label $Path)
    $problems = @(Test-McpCatalogue -Entries $entries)
    if ($problems.Count -gt 0) { throw "$Path has problems; nothing was written: $($problems -join '; ')" }
    $found = $null
    foreach ($entry in $entries) {
        if ([string]$entry.name -ceq $Name) { $found = $entry; break }
    }
    if ($null -eq $found) { throw "$Name is not in $Path" }
    if ($found.PSObject.Properties.Name -cnotcontains 'command') { throw "$Name has no version to pin" }
    $command = [string[]]@($found.command)
    $index = Get-McpPackageSpecIndex -Command $command
    if ($index -lt 0) { throw "$Name has no version to pin" }
    $command[$index] = (Split-McpSpec -Spec $command[$index]).Package + '@' + $Version
    $found.command = [object[]]$command
    $text = ConvertTo-McpCatalogueText -Entries $entries
    $problems = @(Test-McpCatalogue -Entries @(ConvertFrom-McpCatalogueJson -Text $text -Label $Path))
    if ($problems.Count -gt 0) { throw "The result would fail validation; nothing was written: $($problems -join '; ')" }
    if ($text -ceq $before) { return }
    if (-not $PSCmdlet.ShouldProcess($Path, "Pin $Name to $Version")) { return }
    $directory = Split-Path -Parent $full
    $temporary = Join-Path -Path $directory -ChildPath ".mcp-catalogue-$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [System.IO.File]::WriteAllText($temporary, $text, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::Move($temporary, $full, $true)
    }
    finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}

Export-ModuleMember -Function Read-McpCatalogue, ConvertFrom-McpCatalogueJson, Test-McpCatalogue, Get-McpUrlProblem, Get-McpCommandProblem, ConvertTo-McpPolicyText, Get-McpRenderProblem, ConvertTo-McpDropInText, ConvertTo-McpCatalogueText, Get-McpCatalogueRow, Set-McpCatalogueVersion
