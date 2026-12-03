#Requires -Version 7.6
<#
.SYNOPSIS
    Installs the repository's Claude Code managed policy and the machine-local drop-in under
    %ProgramFiles%\ClaudeCode, or suspends and resumes them.
.DESCRIPTION
    Launched by Invoke-ElevatedScript in a fresh pwsh, once per run, from Install-ClaudePolicy
    (the dotfiles stage and pwsh -File script\mcp.ps1 policy apply|resume) or for -Suspend.
    Like Enable-Features.ps1 it does not rely on the caller's module state and imports
    nothing, so the checks it needs are written here; they duplicate ClaudePolicy.psm1 and
    McpCatalogue.psm1 on purpose, and tests assert that both sides decide alike.

    Install (the default). -Source must resolve (case-insensitively) to this repository's
    mcp\managed-settings.json, found from this script's own location, must be a plain file
    (not a reparse point), must hash to -SourceSha256 (the sha256 of the bytes the caller
    validated) and must parse as a JSON object. -DropInSource, when given, must be exactly
    %LOCALAPPDATA%\setup-dev-win\50-local.json, a plain file that hashes to -DropInSha256 (the
    bytes the caller showed before the UAC prompt) and is exactly {"allowedMcpServers": [...]}
    whose entries each have one key: serverCommand (a list of strings with no ${ and no shell
    as the program; a resolver's package spec pinned, a full x.y.z for an npm-registry
    resolver, only -y, --yes, -q, --quiet and a pinned --package/-p/--from before it) or
    serverUrl (no wildcard, no ${, no userinfo, a numeric port, the scheme literally http or https,
    http only to loopback with a port). %ProgramFiles%\ClaudeCode and managed-settings.d must
    be plain directories that grant write, modify or full control to no one but SYSTEM,
    Administrators and TrustedInstaller and are owned by one of them, and the installed files
    must not be reparse points.
    Anything else is refused (exit 2) before anything is written. These checks guard against
    caller mistakes and a changed file; the trust boundary is the checkout's integrity plus
    UAC consent (ADR-030, ADR-004).

    Each file that needs installing is written to <file>.new, read back, and required to hash
    to its sha256 (and, for the drop-in, to pass the drop-in check again); only when every
    staged file passes is any moved into place. A failure removes every .new: a refused one is
    exit 2, a failed step exit 1. A file whose content already matches is left alone (the
    managed file compared as parsed JSON). A file that is replaced is first copied to
    <file>.backup.<UTC yyyyMMddTHHmmssfffZ> beside it; an existing backup is never overwritten
    (exit 1). -RemoveDropIn copies the installed drop-in to such a backup and deletes it. Any
    install removes suspended\, which ends a suspension; -Resume requires one. Directories are
    created when absent and keep the ACL they inherit from Program Files; no ACL is edited.

    -Suspend moves 50-local.json, then managed-settings.json, into
    %ProgramFiles%\ClaudeCode\suspended\ as <name>.<UTC yyyyMMddTHHmmssZ>, one stamp for both;
    if the second move fails the first is put back. Claude Code then starts any MCP server
    until the policy is installed again.

    Exit 0 = done (or already equal), 1 = a step failed, 2 = refused input.
    [warn] and [fail] lines are also appended, timestamped, to
    %LOCALAPPDATA%\setup-dev-win\elevated.log, as Enable-Features.ps1 does.
.PARAMETER Source
    The declared policy file: <repository>\mcp\managed-settings.json.
.PARAMETER SourceSha256
    The lowercase hex sha256 of the declared policy as the caller validated it.
.PARAMETER DropInSource
    The rendered drop-in: %LOCALAPPDATA%\setup-dev-win\50-local.json.
.PARAMETER DropInSha256
    The lowercase hex sha256 of the drop-in as the caller rendered and showed it.
.PARAMETER RemoveDropIn
    Back up and remove the installed drop-in (no local file declares one).
.PARAMETER Suspend
    Move the policy aside; no other parameter is accepted with it.
.PARAMETER Resume
    Install as above and end a suspension; refused when the policy is not suspended.
#>
[CmdletBinding()]
param(
    [string]$Source = '',
    [string]$SourceSha256 = '',
    [string]$DropInSource = '',
    [string]$DropInSha256 = '',
    [switch]$RemoveDropIn,
    [switch]$Suspend,
    [switch]$Resume
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$script:RepositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$script:ElevatedLogPath = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA (Join-Path 'setup-dev-win' 'elevated.log') } else { $null }

# Copies of McpCatalogue.psm1's rule constants (keep the two in step).
$script:ElevatedResolvers = @('npx', 'uvx', 'pipx', 'bunx', 'pnpm', 'dlx')
$script:ElevatedSubcommandResolvers = @{
    npm = @('exec', 'exe', 'x')
    pnpm = @('dlx')
    yarn = @('dlx')
    bun = @('x')
    uv = @('tool run', 'tool uvx')
    pipx = @('run')
}
$script:ElevatedNpmResolvers = @('npx', 'bunx', 'pnpm', 'dlx', 'npm', 'yarn', 'bun')
$script:ElevatedFullVersionPattern = '\A[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?\z'
$script:ElevatedShells = @('cmd', 'powershell', 'pwsh', 'sh', 'bash', 'zsh')
$script:ElevatedExpansionMarker = '${'
$script:ElevatedValueFlags = @('--package', '-p', '--from')
$script:ElevatedNoValueFlags = @('-y', '--yes', '-q', '--quiet')
$script:ElevatedFlagRule = 'only -y, --yes, -q, --quiet and pinned --package/-p/--from are'
$script:ElevatedLoopback = @('127.0.0.1', 'localhost', '[::1]')
$script:ElevatedSpecPattern = '\A(?:@[^/@]+/)?[^@/][^@]*@[0-9][0-9A-Za-z.+!_-]*\z'
$script:ElevatedUnpinnedPattern = '@(?:latest|next|beta|canary|\*)\z'
$script:ElevatedDnsHostPattern = '\A[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*\z'
$script:ElevatedIpv6HostPattern = '\A\[[0-9A-Fa-f:.]+\]\z'
# Copies of ClaudePolicy.psm1's ACL constants: who may write the policy directories, and the
# FileSystemRights bits that count as write (see $script:WriteMask there).
$script:ElevatedDirectoryWriters = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3425870976-2464573445-421718599-2238075698')
$script:ElevatedWriteMask = 0x2 -bor 0x4 -bor 0x40 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x40000000 -bor 0x10000000
$script:ElevatedShaPattern = '\A[0-9a-f]{64}\z'

function Write-ElevatedLine {
    # Prints the line; [warn] and [fail] lines are also appended to the log. A
    # log that cannot be written never changes the exit code.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('info', 'warn', 'fail')][string]$Level,
        [Parameter(Mandatory)][string]$Message
    )
    Write-Host "[$Level] $Message"
    if ($Level -eq 'info' -or -not $script:ElevatedLogPath) { return }
    try {
        $directory = Split-Path -Parent $script:ElevatedLogPath
        if ($directory -and -not (Test-Path -LiteralPath $directory)) {
            $null = New-Item -ItemType Directory -Path $directory -Force
        }
        $line = '{0} [{1}] {2}' -f [datetime]::UtcNow.ToString('o'), $Level, $Message
        Add-Content -LiteralPath $script:ElevatedLogPath -Value $line -Encoding utf8NoBOM
    }
    catch {
        Write-Host "[warn] Could not write $($script:ElevatedLogPath): $($_.Exception.Message)"
    }
}

function Get-PolicyDeclaredPath {
    # The only -Source this script accepts: the repository's declared policy.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Join-Path -Path $script:RepositoryRoot -ChildPath 'mcp') -ChildPath 'managed-settings.json'
}

function Get-PolicyTargetPath {
    # The installed policy. Tests mock this or change ProgramFiles in their own process; a child
    # process cannot be redirected that way (Windows recomputes ProgramFiles for each process).
    # The drop-in and suspended\ are found from it, so a mocked target moves them too.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (-not $env:ProgramFiles) { throw 'ProgramFiles is not set; cannot locate the Claude Code managed settings.' }
    Join-Path -Path (Join-Path -Path $env:ProgramFiles -ChildPath 'ClaudeCode') -ChildPath 'managed-settings.json'
}

function Get-PolicyDropInPath {
    # The installed drop-in: <policy directory>\managed-settings.d\50-local.json.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Join-Path -Path (Split-Path -Parent (Get-PolicyTargetPath)) -ChildPath 'managed-settings.d') -ChildPath '50-local.json'
}

function Get-PolicySuspendedPath {
    # Where a suspension moves the policy: <policy directory>\suspended.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Split-Path -Parent (Get-PolicyTargetPath)) -ChildPath 'suspended'
}

function Get-PolicyDropInSourcePath {
    # The only -DropInSource this script accepts: where Install-ClaudePolicy renders it. The
    # elevated process runs as the same (administrator) user, so LOCALAPPDATA is the caller's.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (-not $env:LOCALAPPDATA) { throw 'LOCALAPPDATA is not set; cannot locate the rendered drop-in.' }
    Join-Path -Path (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'setup-dev-win') -ChildPath '50-local.json'
}

function ConvertFrom-PolicyJson {
    # The parsed JSON object, or $null when the text is not valid JSON or not an object.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowEmptyString()][string]$Text)
    try {
        $parsed = ConvertFrom-Json -InputObject $Text -AsHashtable -NoEnumerate -DateKind String
    }
    catch {
        return $null
    }
    if ($parsed -isnot [hashtable]) { return $null }
    return $parsed
}

function ConvertTo-PolicyCanonicalJson {
    # Copy of ConvertTo-ClaudePolicyCanonicalJson in ClaudePolicy.psm1 (keep the two in step):
    # compact JSON with keys sorted (ordinal) at every depth and array order kept.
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
            (ConvertTo-Json -InputObject $key -Compress) + ':' + (ConvertTo-PolicyCanonicalJson -Value $Value[$key])
        }
        return '{' + (@($members) -join ',') + '}'
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        $items = foreach ($item in $Value) { ConvertTo-PolicyCanonicalJson -Value $item }
        return '[' + (@($items) -join ',') + ']'
    }
    return [string](ConvertTo-Json -InputObject $Value -Compress)
}

function ConvertTo-PolicyJsonString {
    # Copy of ConvertTo-McpJsonString in McpCatalogue.psm1. A JSON string exactly as Python's json.dumps writes it (ensure_ascii): quote and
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

function Get-PolicyProgramName {
    # Copy of the McpCatalogue.psm1 function. The program a command runs, as the resolver list names it: the last path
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

function Test-PolicyResolver {
    # Copy of the McpCatalogue.psm1 function. Does the command run a resolver? Compared without case: Windows runs NPX.CMD
    # as npx.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Program
    )
    return ($script:ElevatedResolvers -contains $Program)
}

function Get-PolicyResolverStart {
    # Copy of the McpCatalogue.psm1 function. Where a resolver's own arguments start in a command: 1 for npx pkg, after the
    # subcommand for npm exec pkg or uv tool run pkg, -1 when the command runs no resolver.
    # Label names the resolver in messages, Npm says it installs from the npm registry, and
    # Problem is set when a flag comes before a subcommand. Compared without case.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]]$Command
    )
    $program = Get-PolicyProgramName -Path $Command[0]
    $start = [pscustomobject]@{ Index = -1; Label = $program; Npm = ($script:ElevatedNpmResolvers -contains $program); Problem = '' }
    if ($script:ElevatedSubcommandResolvers.ContainsKey($program)) {
        foreach ($subcommand in $script:ElevatedSubcommandResolvers[$program]) {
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
    if (Test-PolicyResolver -Program $program) { $start.Index = 1 }
    return $start
}

function Get-PolicySpecProblem {
    # Copy of the McpCatalogue.psm1 function. What is wrong with a package spec, or '' when nothing is: whitespace, no
    # concrete version, or with -Npm a version that is not a full x.y.z. What names it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Spec,
        [Parameter(Mandatory)][string]$What,
        [switch]$Npm
    )
    if ([regex]::IsMatch($Spec, '\s')) { return "$What '$Spec' must not contain whitespace" }
    if (-not (Test-PolicySpecPinned -Spec $Spec)) { return "$What '$Spec' is unpinned; it needs an explicit version" }
    if ($Npm -and -not [regex]::IsMatch((Split-PolicySpec -Spec $Spec).Version, $script:ElevatedFullVersionPattern)) {
        return "$What '$Spec' needs a full version (x.y.z); npm reads a partial version as a range"
    }
    return ''
}

function Test-PolicySpecPinned {
    # Copy of the McpCatalogue.psm1 function. A package spec must carry an explicit, concrete version.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Spec
    )
    $ignoreCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if ([regex]::IsMatch($Spec, $script:ElevatedUnpinnedPattern, $ignoreCase)) { return $false }
    return [regex]::IsMatch($Spec, $script:ElevatedSpecPattern)
}

function Split-PolicySpec {
    # Copy of the McpCatalogue.psm1 function. '@scope/name@1.2' is package '@scope/name', version '1.2': the version follows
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

function Get-PolicyResolverScan {
    # Copy of the McpCatalogue.psm1 function. Walks a resolver command from -Start (Get-PolicyResolverStart) up to its package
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
        if ($script:ElevatedValueFlags -ccontains $flag) {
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
            $problem = Get-PolicySpecProblem -Spec $value -What "$Label $flag" -Npm:$Npm
            if ($problem) { $problems.Add($problem) }
        }
        elseif ($script:ElevatedNoValueFlags -cnotcontains $arg) {
            if ($arg.StartsWith('-', [System.StringComparison]::Ordinal)) {
                $problems.Add("$Label flag $flag is not allowed before the package spec; $script:ElevatedFlagRule")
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

function Get-PolicyUrlProblem {
    # Copy of Get-McpUrlProblem in McpCatalogue.psm1 (keep the two in step): the problems of
    # one server URL; -Local allows loopback http with an explicit port. A test runs the shared
    # cases in tests\McpCases.ps1 through both.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()]$Url,
        [switch]$Local
    )
    if ($Url -isnot [string] -or $Url.Length -eq 0) { return @('url must be a non-empty string') }
    if ([regex]::IsMatch($Url, '[^\x21-\x7E]')) {
        return @("url must not contain whitespace, control characters or non-ASCII characters, got $(ConvertTo-PolicyJsonString -Value $Url)")
    }
    $problems = [System.Collections.Generic.List[string]]::new()
    if ($Url.Contains($script:ElevatedExpansionMarker)) {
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
        if ($script:ElevatedLoopback -notcontains $hostName) {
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
    if (-not ([regex]::IsMatch($hostName, $script:ElevatedDnsHostPattern) -or [regex]::IsMatch($hostName, $script:ElevatedIpv6HostPattern))) {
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

function Get-PolicyCommandProblem {
    # Copy of Get-McpCommandProblem in McpCatalogue.psm1 (keep the two in step): the problems
    # of one server command; no ${ anywhere, no shell as the program, a resolver's package spec
    # pinned (a full x.y.z for an npm-registry resolver) and only the allowed flags before it.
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
        if ($item.Contains($script:ElevatedExpansionMarker)) {
            return @("command argument $(ConvertTo-PolicyJsonString -Value $item) must not contain `${: Claude Code expands `${VAR} before it matches the entry")
        }
    }
    $items = [string[]]@($Command)
    $program = Get-PolicyProgramName -Path $items[0]
    if ($script:ElevatedShells -contains $program) {
        return @("$program is a shell, which runs a string the policy cannot check; name the program directly")
    }
    $start = Get-PolicyResolverStart -Command $items
    if ($start.Problem) { return @($start.Problem) }
    if ($start.Index -lt 0) { return @() }
    $scan = Get-PolicyResolverScan -Command $items -Start $start.Index -Label $start.Label -Npm:$start.Npm
    if ($scan.Problems.Count -gt 0) { return $scan.Problems }
    if ($scan.Index -lt 0) { return @("$($start.Label) invocation names no package") }
    $problem = Get-PolicySpecProblem -Spec $items[$scan.Index] -What "$($start.Label) package" -Npm:$start.Npm
    if ($problem) { return @($problem) }
    return @()
}

function Get-PolicyDropInProblem {
    # The problems of a drop-in's text: exactly {"allowedMcpServers": [...]}, each entry one
    # key, serverCommand (Get-PolicyCommandProblem) or serverUrl (Get-PolicyUrlProblem -Local).
    # The same rules as Read-ClaudePolicyLocal's, applied to the rendered entries.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyString()][string]$Text)
    $parsed = ConvertFrom-PolicyJson -Text $Text
    if ($null -eq $parsed) { return @('is not valid JSON or not a JSON object') }
    $keys = [string[]]@($parsed.PSBase.Keys)
    if ($keys.Count -ne 1 -or $keys[0] -cne 'allowedMcpServers') {
        return @("must have exactly one key, allowedMcpServers (it has: $($keys -join ', '))")
    }
    $allowed = $parsed['allowedMcpServers']
    if ($null -eq $allowed -or $allowed -is [string] -or $allowed -isnot [System.Collections.IList]) {
        return @('allowedMcpServers must be a list (a JSON array)')
    }
    $problems = [System.Collections.Generic.List[string]]::new()
    $index = 0
    foreach ($entry in $allowed) {
        $where = "allowedMcpServers[$index]"
        $index++
        if ($entry -isnot [System.Collections.IDictionary]) {
            $problems.Add("$where is not an object")
            continue
        }
        $entryKeys = [string[]]@($entry.PSBase.Keys)
        if ($entryKeys.Count -ne 1) {
            $problems.Add("$where must have exactly one key, serverCommand or serverUrl; it has: $($entryKeys -join ', ')")
            continue
        }
        $key = $entryKeys[0]
        if ($key -ceq 'serverUrl') {
            foreach ($problem in @(Get-PolicyUrlProblem -Url $entry[$key] -Local)) { $problems.Add("$where serverUrl: $problem") }
        }
        elseif ($key -ceq 'serverCommand') {
            foreach ($problem in @(Get-PolicyCommandProblem -Command $entry[$key])) { $problems.Add("$where serverCommand: $problem") }
        }
        else {
            $problems.Add("$where has the unknown key $key; the only keys are serverCommand and serverUrl")
        }
    }
    return $problems.ToArray()
}

function Get-PolicySha256 {
    # The lowercase hex sha256 of some bytes, as ClaudePolicy.psm1 computes it.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Test-PolicyReparsePoint {
    # Is the path a reparse point (a symbolic link or junction)? A dangling link counts.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    return ($null -ne $item -and $item.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint))
}

function Get-PolicyPathSecurity {
    # The security descriptor of a directory, by path. Mockable.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    Add-Type -AssemblyName 'System.Security.AccessControl', 'System.IO.FileSystem.AccessControl', 'System.Security.Principal.Windows'
    [System.IO.FileSystemAclExtensions]::GetAccessControl([System.IO.DirectoryInfo]::new($Path))
}

function Format-PolicySid {
    # Copy of Format-ClaudePolicySid in ClaudePolicy.psm1: "NAME (SID)" when it translates.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Sid)
    if (-not $Sid) { return 'nobody' }
    try {
        $name = ([System.Security.Principal.SecurityIdentifier]::new($Sid)).Translate([System.Security.Principal.NTAccount]).Value
        return "$name ($Sid)"
    }
    catch {
        return $Sid
    }
}

function Get-PolicyForeignOwner {
    # Copy of Get-ClaudePolicyAclForeignOwner in ClaudePolicy.psm1 (keep the two in step): the
    # owner's SID when it is not one of -Allowed ('' when there is no owner), else nothing. An
    # owner holds WRITE_DAC without any ACE, so it could grant itself write.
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

function Get-PolicyWriter {
    # Copy of Get-ClaudePolicyAclWriter in ClaudePolicy.psm1 (keep the two in step): the
    # principals, other than -Allowed SIDs, that an Allow ACE applying to the object itself
    # gives write, modify or full control, sorted.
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
        if (([int]$rule.FileSystemRights -band $script:ElevatedWriteMask) -eq 0) { continue }
        $sid = [string]$rule.IdentityReference.Value
        if ($Allowed -contains $sid) { continue }
        [void]$found.Add($sid)
    }
    return [string[]]@($found)
}

function Get-PolicyIntegrityProblem {
    # Problems that stop any change: a policy directory that is a reparse point, that someone
    # other than SYSTEM, Administrators and TrustedInstaller owns (an owner can grant itself
    # write without any ACE) or may write (they could swap a staged file between its check and
    # its move, or add a drop-in), and an installed policy file that is a reparse
    # point. What does not exist is not checked. ClaudePolicy.psm1's
    # Get-ClaudePolicyIntegrityProblem reports the same for verify.
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $problems = [System.Collections.Generic.List[string]]::new()
    $target = Get-PolicyTargetPath
    $dropIn = Get-PolicyDropInPath
    foreach ($path in @((Split-Path -Parent $target), (Split-Path -Parent $dropIn))) {
        if ($null -eq (Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue)) { continue }
        if (Test-PolicyReparsePoint -Path $path) {
            $problems.Add("$path is a reparse point (a link); the policy directory must be a plain directory")
            continue
        }
        $security = Get-PolicyPathSecurity -Path $path
        foreach ($owner in @(Get-PolicyForeignOwner -Security $security -Allowed $script:ElevatedDirectoryWriters)) {
            $problems.Add("$path is owned by $(Format-PolicySid -Sid $owner); only SYSTEM, Administrators or TrustedInstaller may own a policy directory")
        }
        $writers = @(Get-PolicyWriter -Security $security -Allowed $script:ElevatedDirectoryWriters)
        if ($writers.Count -gt 0) {
            $names = @($writers | ForEach-Object { Format-PolicySid -Sid $_ })
            $problems.Add("$path grants write access to $($names -join ', '); only SYSTEM, Administrators and TrustedInstaller may write there")
        }
    }
    foreach ($path in @($target, $dropIn)) {
        if (Test-PolicyReparsePoint -Path $path) {
            $problems.Add("$path is a reparse point (a link); the policy must be a plain file")
        }
    }
    return $problems.ToArray()
}

function Get-PolicyBackupStamp {
    # UTC, to the millisecond, so two replacements in one second get different backups. Mockable.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-PolicySuspendStamp {
    # UTC, to the second: the stamp on both suspended files. Mockable.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    [datetime]::UtcNow.ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Move-PolicyFile {
    # The one replace of an installed file: a same-directory move, overwriting. Mockable.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Destination
    )
    [System.IO.File]::Move($Path, $Destination, $true)
}

function Write-PolicyStaged {
    # Writes the bytes to <Path>.new, created fresh: a leftover .new is deleted first (a link
    # left there is deleted, never written through). Returns the staged path. Mockable.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes
    )
    $staged = "$Path.new"
    if ($null -ne (Get-Item -LiteralPath $staged -Force -ErrorAction SilentlyContinue)) { [System.IO.File]::Delete($staged) }
    $stream = [System.IO.FileStream]::new($staged, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $stream.Write($Bytes, 0, $Bytes.Length)
    }
    finally {
        $stream.Dispose()
    }
    return $staged
}

function Get-PolicyStagedProblem {
    # The problems of a staged <file>.new, read back: a plain file, the sha256 the caller gave,
    # and the shape of its kind (managed: a JSON object; dropin: Get-PolicyDropInProblem).
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Sha256,
        [Parameter(Mandatory)][ValidateSet('managed', 'dropin')][string]$Kind
    )
    if (Test-PolicyReparsePoint -Path $Path) { return @('is a reparse point (a link), not a plain file') }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $problems = [System.Collections.Generic.List[string]]::new()
    if ((Get-PolicySha256 -Bytes $bytes) -cne $Sha256) {
        $problems.Add('is not what was validated before the UAC prompt (sha256 differs)')
    }
    $text = [System.Text.UTF8Encoding]::new($false).GetString($bytes)
    if ($Kind -eq 'managed') {
        if ($null -eq (ConvertFrom-PolicyJson -Text $text)) { $problems.Add('is not valid JSON or not a JSON object') }
    }
    else {
        foreach ($problem in @(Get-PolicyDropInProblem -Text $text)) { $problems.Add($problem) }
    }
    return $problems.ToArray()
}

function Copy-PolicyBackup {
    # Copies an installed file to <file>.backup.<stamp> beside it and returns the backup's path.
    # overwrite: $false, so an earlier backup is never replaced (that throws: exit 1).
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)
    $backup = "$Path.backup.$(Get-PolicyBackupStamp)"
    [System.IO.File]::Copy($Path, $backup, $false)
    return $backup
}

function Read-PolicyInput {
    # Reads a source file once and checks it: a plain file whose bytes hash to -Sha256.
    # Returns the bytes, or the refusal as a string.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Sha256,
        [Parameter(Mandatory)][string]$Label
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return "The $Label is missing: $Path." }
    # A link would install bytes from wherever it points; only a plain file is accepted.
    if (Test-PolicyReparsePoint -Path $Path) { return "Refusing the $Label $Path, which is a reparse point (a link), not a plain file." }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ((Get-PolicySha256 -Bytes $bytes) -cne $Sha256) {
        return "The $Label $Path is not what was validated before the UAC prompt (sha256 differs); nothing was installed."
    }
    return , $bytes
}

function Test-PolicySamePath {
    # Do two paths name the same file, compared as Windows does (full path, without case)?
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Other
    )
    return [string]::Equals([System.IO.Path]::GetFullPath($Path), [System.IO.Path]::GetFullPath($Other), [System.StringComparison]::OrdinalIgnoreCase)
}

function Invoke-PolicyRequest {
    # Validates the request, then installs. Returns 0 or 2; a failed step throws.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$Source = '',
        [string]$SourceSha256 = '',
        [string]$DropInSource = '',
        [string]$DropInSha256 = '',
        [switch]$RemoveDropIn,
        [switch]$Resume
    )
    if (-not $Source) {
        Write-ElevatedLine -Level fail -Message 'No -Source given.'
        return 2
    }
    # The managed policy: the declared file only, read once, the bytes the caller validated.
    $declared = Get-PolicyDeclaredPath
    if (-not (Test-PolicySamePath -Path $Source -Other $declared)) {
        Write-ElevatedLine -Level fail -Message "Refusing -Source '$Source'. Only the repository's declared policy is accepted: $declared."
        return 2
    }
    if ($SourceSha256 -cnotmatch $script:ElevatedShaPattern) {
        Write-ElevatedLine -Level fail -Message 'No valid -SourceSha256 given (64 lowercase hex digits): the sha256 of the policy the caller validated.'
        return 2
    }
    if ([bool]$DropInSource -ne [bool]$DropInSha256 -or ($DropInSha256 -and $DropInSha256 -cnotmatch $script:ElevatedShaPattern)) {
        Write-ElevatedLine -Level fail -Message '-DropInSource and -DropInSha256 (64 lowercase hex digits) go together.'
        return 2
    }
    if ($DropInSource -and $RemoveDropIn) {
        Write-ElevatedLine -Level fail -Message '-DropInSource and -RemoveDropIn cannot be combined.'
        return 2
    }

    $sourceBytes = Read-PolicyInput -Path $declared -Sha256 $SourceSha256 -Label 'declared policy'
    if ($sourceBytes -is [string]) {
        Write-ElevatedLine -Level fail -Message $sourceBytes
        return 2
    }
    $policy = ConvertFrom-PolicyJson -Text ([System.Text.UTF8Encoding]::new($false).GetString($sourceBytes))
    if ($null -eq $policy) {
        Write-ElevatedLine -Level fail -Message "The declared policy $declared is not valid JSON or not a JSON object."
        return 2
    }

    # The drop-in: the render Install-ClaudePolicy wrote, the bytes it showed, a plain allowlist.
    $dropInBytes = $null
    if ($DropInSource) {
        $rendered = Get-PolicyDropInSourcePath
        if (-not (Test-PolicySamePath -Path $DropInSource -Other $rendered)) {
            Write-ElevatedLine -Level fail -Message "Refusing -DropInSource '$DropInSource'. Only the rendered drop-in is accepted: $rendered."
            return 2
        }
        $dropInBytes = Read-PolicyInput -Path $rendered -Sha256 $DropInSha256 -Label 'rendered drop-in'
        if ($dropInBytes -is [string]) {
            Write-ElevatedLine -Level fail -Message $dropInBytes
            return 2
        }
        $problems = @(Get-PolicyDropInProblem -Text ([System.Text.UTF8Encoding]::new($false).GetString($dropInBytes)))
        if ($problems.Count -gt 0) {
            Write-ElevatedLine -Level fail -Message "Refusing the rendered drop-in ${rendered}: $($problems -join '; '). Nothing was installed."
            return 2
        }
    }

    $suspended = Get-PolicySuspendedPath
    if ($Resume -and -not (Test-Path -LiteralPath $suspended -PathType Container)) {
        Write-ElevatedLine -Level fail -Message 'The Claude Code MCP policy is not suspended; nothing to resume.'
        return 2
    }
    $problems = @(Get-PolicyIntegrityProblem)
    if ($problems.Count -gt 0) {
        foreach ($problem in $problems) { Write-ElevatedLine -Level fail -Message "Refusing to install: $problem." }
        return 2
    }

    # What this run changes, decided before anything is created.
    $target = Get-PolicyTargetPath
    $directory = Split-Path -Parent $target
    $dropIn = Get-PolicyDropInPath
    $needMain = $true
    if (Test-Path -LiteralPath $target -PathType Leaf) {
        $installed = ConvertFrom-PolicyJson -Text ([System.IO.File]::ReadAllText($target))
        $needMain = -not ($null -ne $installed -and (ConvertTo-PolicyCanonicalJson -Value $installed) -ceq (ConvertTo-PolicyCanonicalJson -Value $policy))
    }
    $needDropIn = $false
    if ($null -ne $dropInBytes) {
        $installedDropIn = if (Test-Path -LiteralPath $dropIn -PathType Leaf) { [Convert]::ToHexString([System.IO.File]::ReadAllBytes($dropIn)) } else { '' }
        $needDropIn = $installedDropIn -cne [Convert]::ToHexString($dropInBytes)
    }
    $removeDropIn = $RemoveDropIn -and (Test-Path -LiteralPath $dropIn -PathType Leaf)

    # Created with the ACL inherited from Program Files; no ACL is edited. Checked again once
    # created, before anything is staged.
    if ($needMain -or $needDropIn) { $null = [System.IO.Directory]::CreateDirectory($directory) }
    if ($needDropIn) { $null = [System.IO.Directory]::CreateDirectory((Split-Path -Parent $dropIn)) }
    $problems = @(Get-PolicyIntegrityProblem)
    if ($problems.Count -gt 0) {
        foreach ($problem in $problems) { Write-ElevatedLine -Level fail -Message "Refusing to install: $problem." }
        return 2
    }

    # Every file is staged and read back before any is moved, so a refused one changes nothing.
    $staged = [System.Collections.Generic.List[string]]::new()
    try {
        $plan = @()
        if ($needDropIn) { $plan += , @($dropIn, $dropInBytes, $DropInSha256, 'dropin') }
        if ($needMain) { $plan += , @($target, $sourceBytes, $SourceSha256, 'managed') }
        foreach ($step in $plan) {
            # Listed before it is written, so a write that fails part way is removed too.
            $staged.Add("$($step[0]).new")
            $file = Write-PolicyStaged -Path $step[0] -Bytes $step[1]
            $problems = @(Get-PolicyStagedProblem -Path $file -Sha256 $step[2] -Kind $step[3])
            if ($problems.Count -gt 0) {
                Write-ElevatedLine -Level fail -Message "The staged $file failed its check and was removed; nothing was installed: $($problems -join '; ')."
                return 2
            }
        }

        if ($needMain) {
            if (Test-Path -LiteralPath $target -PathType Leaf) {
                $backup = Copy-PolicyBackup -Path $target
                Write-ElevatedLine -Level warn -Message "Replacing $target; the previous file is kept as $backup."
            }
            Move-PolicyFile -Path "$target.new" -Destination $target
            $null = $staged.Remove("$target.new")
            Write-ElevatedLine -Level info -Message "Installed $target."
        }
        else {
            Write-ElevatedLine -Level info -Message "$target is already up to date."
        }
        if ($needDropIn) {
            if (Test-Path -LiteralPath $dropIn -PathType Leaf) {
                $backup = Copy-PolicyBackup -Path $dropIn
                Write-ElevatedLine -Level warn -Message "Replacing $dropIn; the previous file is kept as $backup."
            }
            Move-PolicyFile -Path "$dropIn.new" -Destination $dropIn
            $null = $staged.Remove("$dropIn.new")
            Write-ElevatedLine -Level info -Message "Installed $dropIn."
        }
        elseif ($removeDropIn) {
            $backup = Copy-PolicyBackup -Path $dropIn
            [System.IO.File]::Delete($dropIn)
            Write-ElevatedLine -Level warn -Message "Removed $dropIn (no local file declares machine-local servers); the previous file is kept as $backup."
        }
        if (Test-Path -LiteralPath $suspended -PathType Container) {
            Remove-Item -LiteralPath $suspended -Recurse -Force
            Write-ElevatedLine -Level info -Message "Removed $suspended; the Claude Code MCP policy is in force again."
        }
    }
    finally {
        foreach ($file in $staged) {
            if ($null -ne (Get-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue)) {
                try { [System.IO.File]::Delete($file) }
                catch { Write-ElevatedLine -Level warn -Message "Could not remove $file; remove it by hand: $($_.Exception.Message)" }
            }
        }
    }
    return 0
}

function Invoke-PolicySuspend {
    # Moves the drop-in, then the managed file, into suspended\ with one stamp. Returns 0 or 2;
    # a failed step throws after putting back what was moved.
    [CmdletBinding()]
    [OutputType([int])]
    param()
    $target = Get-PolicyTargetPath
    $dropIn = Get-PolicyDropInPath
    $suspended = Get-PolicySuspendedPath
    if ($null -ne (Get-Item -LiteralPath $suspended -Force -ErrorAction SilentlyContinue)) {
        Write-ElevatedLine -Level fail -Message "The Claude Code MCP policy is already suspended ($suspended exists)."
        return 2
    }
    $problems = @(Get-PolicyIntegrityProblem)
    if ($problems.Count -gt 0) {
        foreach ($problem in $problems) { Write-ElevatedLine -Level fail -Message "Refusing to suspend: $problem." }
        return 2
    }
    $hasMain = Test-Path -LiteralPath $target -PathType Leaf
    $hasDropIn = Test-Path -LiteralPath $dropIn -PathType Leaf
    if (-not ($hasMain -or $hasDropIn)) {
        Write-ElevatedLine -Level fail -Message 'No Claude Code MCP policy is installed; nothing to suspend.'
        return 2
    }
    $stamp = Get-PolicySuspendStamp
    $null = [System.IO.Directory]::CreateDirectory($suspended)
    $movedDropIn = ''
    try {
        if ($hasDropIn) {
            $movedDropIn = Join-Path -Path $suspended -ChildPath "50-local.json.$stamp"
            Move-PolicyFile -Path $dropIn -Destination $movedDropIn
        }
        if ($hasMain) {
            Move-PolicyFile -Path $target -Destination (Join-Path -Path $suspended -ChildPath "managed-settings.json.$stamp")
        }
    }
    catch {
        # Not half suspended: the drop-in goes back, and an empty suspended\ is removed.
        if ($movedDropIn -and (Test-Path -LiteralPath $movedDropIn -PathType Leaf)) {
            Move-PolicyFile -Path $movedDropIn -Destination $dropIn
        }
        if (@(Get-ChildItem -LiteralPath $suspended -Force).Count -eq 0) { Remove-Item -LiteralPath $suspended -Force }
        throw
    }
    Write-ElevatedLine -Level warn -Message "The Claude Code MCP policy is suspended (moved to $suspended): Claude Code now starts any MCP server, and Claude Code in WSL falls back to /etc/claude-code. Restore it with pwsh -File script\mcp.ps1 policy resume."
    return 0
}

function Invoke-ElevatedMain {
    # The script body: runs the request and turns a throw into exit code 1.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$Source = '',
        [string]$SourceSha256 = '',
        [string]$DropInSource = '',
        [string]$DropInSha256 = '',
        [switch]$RemoveDropIn,
        [switch]$Suspend,
        [switch]$Resume
    )
    try {
        if ($Suspend) {
            if ($Source -or $SourceSha256 -or $DropInSource -or $DropInSha256 -or $RemoveDropIn -or $Resume) {
                Write-ElevatedLine -Level fail -Message '-Suspend takes no other parameter.'
                return 2
            }
            return [int](Invoke-PolicySuspend)
        }
        return [int](Invoke-PolicyRequest -Source $Source -SourceSha256 $SourceSha256 -DropInSource $DropInSource -DropInSha256 $DropInSha256 -RemoveDropIn:$RemoveDropIn -Resume:$Resume)
    }
    catch {
        Write-ElevatedLine -Level fail -Message $_.Exception.Message
        return 1
    }
}

# SETUP_DEV_WIN_NO_MAIN=1 lets tests dot-source the functions without running.
if ($env:SETUP_DEV_WIN_NO_MAIN -ne '1') {
    exit (Invoke-ElevatedMain @PSBoundParameters)
}
