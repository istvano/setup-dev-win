#Requires -Version 7.6
<#
.SYNOPSIS
    Installs the repository's Claude Code managed policy as
    %ProgramFiles%\ClaudeCode\managed-settings.json.
.DESCRIPTION
    Launched by Invoke-ElevatedScript in a fresh pwsh from the dotfiles stage, only
    when the installed file is absent or differs. Like Enable-Features.ps1 it does
    not rely on the caller's module state and imports nothing, so the small JSON
    check and canonical comparison it needs are written here; they duplicate
    ClaudePolicy.psm1 on purpose, and a test asserts the two compare alike.

    -Source must resolve (case-insensitively) to this repository's
    mcp\managed-settings.json, found from this script's own location, must be a
    plain file (not a reparse point) and must parse as a JSON object; anything else
    is refused before the target is touched. These checks guard against caller
    mistakes; the trust boundary is the checkout's integrity plus UAC consent
    (ADR-030, ADR-004).
    The file's text is read once, checked, and those same bytes are written.

    An installed file whose parsed JSON equals the source is left alone. A different
    one (including one that is not valid JSON) is first copied to
    managed-settings.json.backup.<UTC yyyyMMddTHHmmssfffZ> beside it; an existing
    backup is never overwritten (that is a failure, exit 1). The directory is
    created when absent and keeps the ACL it inherits from Program Files; no ACL is
    edited. The write is atomic: a temp file in the same directory, then a move.

    Exit 0 = installed or already equal, 1 = a step failed, 2 = refused input.
    [warn] and [fail] lines are also appended, timestamped, to
    %LOCALAPPDATA%\setup-dev-win\elevated.log, as Enable-Features.ps1 does.
.PARAMETER Source
    The declared policy file: <repository>\mcp\managed-settings.json.
#>
[CmdletBinding()]
param(
    [string]$Source = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$script:RepositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$script:ElevatedLogPath = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA (Join-Path 'setup-dev-win' 'elevated.log') } else { $null }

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
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (-not $env:ProgramFiles) { throw 'ProgramFiles is not set; cannot locate the Claude Code managed settings.' }
    Join-Path -Path (Join-Path -Path $env:ProgramFiles -ChildPath 'ClaudeCode') -ChildPath 'managed-settings.json'
}

function ConvertFrom-PolicyJson {
    # The parsed JSON object, or $null when the text is not valid JSON or not an object.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowEmptyString()][string]$Text)
    try {
        $parsed = ConvertFrom-Json -InputObject $Text -AsHashtable -NoEnumerate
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

function Get-PolicyBackupStamp {
    # UTC, to the millisecond, so two replacements in one second get different backups. Mockable.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Move-PolicyFile {
    # The one replace of the target: a same-directory move, overwriting. Mockable.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Destination
    )
    [System.IO.File]::Move($Path, $Destination, $true)
}

function Write-PolicyFile {
    # Atomic write: the text goes to a temp file in the target's directory, which is then
    # moved over the target. The temp file is removed if anything fails.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Text
    )
    $directory = Split-Path -Parent $Path
    $temp = Join-Path -Path $directory -ChildPath ('{0}.{1}.tmp' -f (Split-Path -Leaf $Path), [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($temp, $Text, [System.Text.UTF8Encoding]::new($false))
        Move-PolicyFile -Path $temp -Destination $Path
    }
    finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-PolicyRequest {
    # Validates -Source, then installs it. Returns 0 or 2; a failed step throws.
    [CmdletBinding()]
    [OutputType([int])]
    param([string]$Source = '')
    if (-not $Source) {
        Write-ElevatedLine -Level fail -Message 'No -Source given.'
        return 2
    }
    $declared = Get-PolicyDeclaredPath
    if (-not [string]::Equals([System.IO.Path]::GetFullPath($Source), [System.IO.Path]::GetFullPath($declared), [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-ElevatedLine -Level fail -Message "Refusing -Source '$Source'. Only the repository's declared policy is accepted: $declared."
        return 2
    }
    if (-not (Test-Path -LiteralPath $declared -PathType Leaf)) {
        Write-ElevatedLine -Level fail -Message "The declared policy file is missing: $declared."
        return 2
    }
    # A link would install bytes from wherever it points, outside the checkout; only a plain file is accepted.
    if ((Get-Item -LiteralPath $declared -Force).Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint)) {
        Write-ElevatedLine -Level fail -Message "Refusing the declared policy $declared, which is a reparse point (a link), not a plain file."
        return 2
    }
    # Read once: the bytes that are checked are the bytes that are written.
    $text = [System.IO.File]::ReadAllText($declared)
    $policy = ConvertFrom-PolicyJson -Text $text
    if ($null -eq $policy) {
        Write-ElevatedLine -Level fail -Message "The declared policy $declared is not valid JSON or not a JSON object."
        return 2
    }

    $target = Get-PolicyTargetPath
    $directory = Split-Path -Parent $target
    if (Test-Path -LiteralPath $target -PathType Leaf) {
        $installed = ConvertFrom-PolicyJson -Text ([System.IO.File]::ReadAllText($target))
        if ($null -ne $installed -and (ConvertTo-PolicyCanonicalJson -Value $installed) -ceq (ConvertTo-PolicyCanonicalJson -Value $policy)) {
            Write-ElevatedLine -Level info -Message "$target is already up to date."
            return 0
        }
        $backup = "$target.backup.$(Get-PolicyBackupStamp)"
        # overwrite: $false, so an earlier backup is never replaced.
        [System.IO.File]::Copy($target, $backup, $false)
        Write-ElevatedLine -Level warn -Message "Replacing $target; the previous file is kept as $backup."
    }
    elseif (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        # Created with the ACL inherited from Program Files; no ACL is edited.
        $null = [System.IO.Directory]::CreateDirectory($directory)
    }
    Write-PolicyFile -Path $target -Text $text
    Write-ElevatedLine -Level info -Message "Installed $target."
    return 0
}

function Invoke-ElevatedMain {
    # The script body: runs the request and turns a throw into exit code 1.
    [CmdletBinding()]
    [OutputType([int])]
    param([string]$Source = '')
    try {
        return [int](Invoke-PolicyRequest -Source $Source)
    }
    catch {
        Write-ElevatedLine -Level fail -Message $_.Exception.Message
        return 1
    }
}

# SETUP_DEV_WIN_NO_MAIN=1 lets tests dot-source the functions without running.
if ($env:SETUP_DEV_WIN_NO_MAIN -ne '1') {
    exit (Invoke-ElevatedMain -Source $Source)
}
