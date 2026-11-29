#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Write-Info {
    <#
    .SYNOPSIS
        Writes an informational progress line.
    .PARAMETER Message
        The text to show.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message)
    Write-Host "[info] $Message"
}

function Write-Ok {
    <#
    .SYNOPSIS
        Writes a success line.
    .PARAMETER Message
        The text to show.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message)
    Write-Host "[ ok ] $Message" -ForegroundColor Green
}

function Write-Warn {
    <#
    .SYNOPSIS
        Writes a warning line.
    .PARAMETER Message
        The text to show.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message)
    Write-Host "[warn] $Message" -ForegroundColor Yellow
}

function Stop-Fatal {
    <#
    .SYNOPSIS
        Throws a terminating error carrying the message.
    .PARAMETER Message
        Why the run cannot continue.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Stop- here ends the run; it changes no system state.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message)
    throw $Message
}

function Get-RepoRoot {
    <#
    .SYNOPSIS
        Returns the repository root (the parent of script/).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}

function Test-IsElevated {
    <#
    .SYNOPSIS
        True when the current process runs as a Windows administrator.
    .DESCRIPTION
        Returns $false on any non-Windows host rather than throwing.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if (-not $IsWindows) { return $false }
    $principal = [System.Security.Principal.WindowsPrincipal]::new(
        [System.Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Native {
    <#
    .SYNOPSIS
        Runs a native command and returns its exit code and combined output.
    .DESCRIPTION
        Reads the exit code itself, so PSNativeCommandUseErrorActionPreference is
        switched off around the call. Throws when the exit code is not 0 and not
        in AllowExitCode. Sets WSL_UTF8=1 when the command is wsl or wsl.exe.
    .PARAMETER FilePath
        The executable to run.
    .PARAMETER ArgumentList
        Arguments, passed as separate tokens (never joined into one string).
    .PARAMETER AllowExitCode
        Exit codes other than 0 that are not errors.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int[]]$AllowExitCode = @()
    )
    $leaf = (Split-Path -Leaf $FilePath).ToLowerInvariant()
    if ($leaf -in 'wsl', 'wsl.exe') { $env:WSL_UTF8 = '1' }

    $previous = $PSNativeCommandUseErrorActionPreference
    $PSNativeCommandUseErrorActionPreference = $false
    try {
        $raw = & $FilePath @ArgumentList 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $PSNativeCommandUseErrorActionPreference = $previous
    }
    $output = @($raw | ForEach-Object { "$_" })
    if ($exitCode -ne 0 -and $exitCode -notin $AllowExitCode) {
        $tail = ($output | Select-Object -Last 5) -join '; '
        throw "$FilePath exited with code $exitCode. $tail"
    }
    [pscustomobject]@{ ExitCode = [int]$exitCode; Output = [string[]]$output }
}

function Resolve-ElevatedScriptPath {
    # Internal. Maps a bare script name to a full path that must lie inside the
    # elevated directory, compared as normalised full paths.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [string]$ElevatedRoot = (Join-Path (Get-RepoRoot) (Join-Path 'script' 'elevated'))
    )
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        throw "Refusing elevated script name '$Name': a bare name under script/elevated is required."
    }
    $rootFull = [System.IO.Path]::GetFullPath($ElevatedRoot).TrimEnd('\', '/')
    $full = [System.IO.Path]::GetFullPath((Join-Path $rootFull "$Name.ps1"))
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $inside = $full.StartsWith($rootFull + [System.IO.Path]::DirectorySeparatorChar, $comparison)
    if (-not $inside -or -not $full.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing '$Name': it resolves outside script/elevated."
    }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Elevated script not found: script/elevated/$Name.ps1"
    }
    return $full
}

function ConvertTo-CommandLineArgument {
    # Internal. Quotes one token per CommandLineToArgvW rules: wrap in double
    # quotes, double backslashes that precede a quote (or the closing quote),
    # escape embedded quotes. Start-Process -ArgumentList does no quoting itself.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    $escaped = [regex]::Replace($Value, '(\\*)"', { param($m) $m.Groups[1].Value + $m.Groups[1].Value + '\"' })
    $escaped = [regex]::Replace($escaped, '(\\+)$', { param($m) $m.Value + $m.Value })
    return '"' + $escaped + '"'
}

function Get-CurrentProcessPath {
    # Internal, mockable. The executable of the running pwsh.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [string][Environment]::ProcessPath
}

function Get-ElevationHostPath {
    # Internal. The pwsh.exe to elevate: the running one, except when it is the
    # MSIX package under C:\Program Files\WindowsApps, whose files are locked down
    # and not meant to be started by path; then its app execution alias in the
    # user's WindowsApps directory (W21). Verified on the acceptance machine (ADR-019).
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $processPath = Get-CurrentProcessPath
    if ($processPath -notlike '*\WindowsApps\*') { return $processPath }
    $alias = "$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe"
    if (-not $env:LOCALAPPDATA -or -not (Test-Path -LiteralPath $alias)) {
        throw ("PowerShell runs from its MSIX package ($processPath), but its app execution alias $alias " +
            'was not found, so no elevated pwsh can be started. Turn the pwsh.exe alias on in Settings > Apps > ' +
            'Advanced app settings > App execution aliases, or reinstall with: ' +
            'winget install --id Microsoft.PowerShell --source winget --exact')
    }
    return $alias
}

function Invoke-ElevatedScript {
    <#
    .SYNOPSIS
        Runs script/elevated/<Name>.ps1 in a new elevated pwsh and returns its exit code.
    .PARAMETER Name
        Bare script name, without directory or extension.
    .PARAMETER ArgumentList
        Arguments passed to the script after -File <path>.
    .NOTES
        Every token is quoted into one argument string (Start-Process would join an
        array with bare spaces). The running pwsh is elevated by absolute path, so
        a pwsh planted on PATH is never used; for the MSIX package that path is
        its app execution alias under %LOCALAPPDATA%\Microsoft\WindowsApps, which
        must exist (verified on the acceptance machine, ADR-019). A declined UAC prompt makes
        Start-Process throw; the error is not caught here and the caller must
        handle it. While SETUP_DEV_WIN_NO_ELEVATION is 1 (script/test.ps1 and CI set
        it for the test suite) it throws before anything else, so a test that forgets
        to mock this function never raises UAC or writes a system path.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [string[]]$ArgumentList = @()
    )
    if ($env:SETUP_DEV_WIN_NO_ELEVATION -eq '1') {
        throw 'Elevation is disabled while the test suite runs (SETUP_DEV_WIN_NO_ELEVATION).'
    }
    $path = Resolve-ElevatedScriptPath -Name $Name
    $hostPath = Get-ElevationHostPath
    $tokens = @('-NoProfile', '-File', $path) + $ArgumentList
    $arguments = ($tokens | ForEach-Object { ConvertTo-CommandLineArgument -Value $_ }) -join ' '
    $process = Start-Process -FilePath $hostPath -Verb RunAs -Wait -PassThru -ArgumentList $arguments
    return [int]$process.ExitCode
}

function Get-UserEnvironmentVariable {
    # Mockable. A user-scope (HKCU) environment variable; empty string when unset.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)
    $value = [Environment]::GetEnvironmentVariable($Name, 'User')
    if ($null -eq $value) { return '' }
    return [string]$value
}

function Set-UserEnvironmentVariable {
    # Mockable. Writes a user-scope (HKCU) environment variable; never machine scope.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'A thin mockable wrapper; callers decide whether to write.')]
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Value
    )
    [Environment]::SetEnvironmentVariable($Name, $Value, 'User')
}

Export-ModuleMember -Function Write-Info, Write-Ok, Write-Warn, Stop-Fatal, Get-RepoRoot,
Test-IsElevated, Invoke-Native, Invoke-ElevatedScript,
Get-UserEnvironmentVariable, Set-UserEnvironmentVariable
