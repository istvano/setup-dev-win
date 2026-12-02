#Requires -Version 7.6
<#
.SYNOPSIS
    The only script in this repository that runs elevated: enables Windows optional
    features and installs the WSL package.
.DESCRIPTION
    Launched by Invoke-ElevatedScript in a fresh pwsh; it does not rely on the
    caller's module state and imports nothing. -Name is checked against an exact
    allowlist before anything else happens. Features are enabled first; with
    -InstallWsl the WSL package is then installed and updated by wsl.exe, which
    no longer elevates itself (ADR-018). With -AddHyperVAdminSid the given SID is
    added to the Hyper-V Administrators group (S-1-5-32-578), so the lab profile's
    test machine can be driven without elevation; the argument must be one user
    account's SID (S-1-5-21-... or Entra ID S-1-12-1-...). Exit 0 = done, 3010 = restart needed,
    1 = a step failed, 2 = refused input. It changes only; it never reads state.
    Its window closes when it exits, so every [warn] and [fail] line is also
    appended, timestamped, to %LOCALAPPDATA%\setup-dev-win\elevated.log, which
    the features stage prints after a failed run. The elevated process runs as
    the same (administrator) user, so LOCALAPPDATA is the caller's.
.PARAMETER Name
    Feature names; a comma-separated token is split (-File passes one string per
    parameter, so the caller sends 'A,B' as a single token). May be empty only
    with -InstallWsl.
.PARAMETER InstallWsl
    Also run `wsl.exe --install --no-distribution` then `wsl.exe --update`.
.PARAMETER AddHyperVAdminSid
    A user account's SID to add to the group with SID S-1-5-32-578: a local or
    domain account (S-1-5-21-<a>-<b>-<c>-<rid>) or an Entra ID account
    (S-1-12-1-<a>-<b>-<c>-<d>). Anything else, including well-known group SIDs
    such as Everyone (S-1-1-0), Authenticated Users (S-1-5-11) or Users
    (S-1-5-32-545), is refused with exit 2. May be given without -Name.
#>
[CmdletBinding()]
param(
    [string[]]$Name = @(),
    [switch]$InstallWsl,
    [string]$AddHyperVAdminSid
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$script:AllowedFeatures = @('VirtualMachinePlatform', 'Microsoft-Hyper-V-All')
# One user account's SID only, matched case-sensitively with ASCII digits ([0-9], not \d,
# which matches any Unicode digit) and \z (not $, which also matches before a final
# newline): a local or domain account, or an Entra ID account. A group SID would hand
# Hyper-V (and with it the host) to everyone in that group.
$script:AllowedSidPatterns = @(
    '^S-1-5-21-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z'
    '^S-1-12-1-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z'
)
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

function Add-HyperVAdminMember {
    # The one place the Hyper-V Administrators group changes. The group is named by
    # its well-known SID, never by a localised name. Already a member is success.
    # -Member gets the SID as a string: Add-LocalGroupMember resolves a SID string, but
    # cannot bind a SecurityIdentifier object (seen on hardware, 2026-12-02: "Cannot
    # convert ... SecurityIdentifier ... to type LocalPrincipal").
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Sid)
    try {
        Add-LocalGroupMember -SID 'S-1-5-32-578' -Member $Sid
    }
    catch {
        if ($_.FullyQualifiedErrorId -like 'MemberExists*') { return }
        throw
    }
}

function Invoke-Dism {
    # The one place dism.exe runs. The DISM PowerShell module cannot activate its
    # COM class inside packaged (MSIX) pwsh, so the native CLI is used (ADR-017).
    # Returns @{ ExitCode; Output }; it never throws on a non-zero exit.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FeatureName)
    if (-not $env:SystemRoot) { throw 'SystemRoot is not set; cannot locate dism.exe.' }
    $dismPath = Join-Path $env:SystemRoot 'System32\dism.exe'
    if (-not (Test-Path -LiteralPath $dismPath -PathType Leaf)) { throw "dism.exe not found at $dismPath." }
    $arguments = @('/online', '/enable-feature', "/featurename:$FeatureName", '/all', '/norestart')
    $PSNativeCommandUseErrorActionPreference = $false
    $output = & $dismPath @arguments 2>&1 | Out-String
    return @{ ExitCode = $LASTEXITCODE; Output = $output }
}

function Invoke-WslExe {
    # The one place wsl.exe runs elevated (ADR-018). Output streams to this window
    # (the download is long) and is also captured for the log. Absolute path, so a
    # wsl.exe planted on PATH is never run elevated. Returns @{ ExitCode; Output };
    # it never throws on a non-zero exit.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$ArgumentList)
    if (-not $env:SystemRoot) { throw 'SystemRoot is not set; cannot locate wsl.exe.' }
    $wslPath = Join-Path $env:SystemRoot 'System32\wsl.exe'
    if (-not (Test-Path -LiteralPath $wslPath -PathType Leaf)) { throw "wsl.exe not found at $wslPath." }
    $env:WSL_UTF8 = '1'
    $PSNativeCommandUseErrorActionPreference = $false
    $captured = $null
    & $wslPath @ArgumentList 2>&1 | Tee-Object -Variable captured | Out-Host
    return @{ ExitCode = $LASTEXITCODE; Output = (@($captured) | Out-String) }
}

function Invoke-WslRequest {
    # Installs, then updates, the WSL package. Returns 0, 3010 or 1.
    [CmdletBinding()]
    [OutputType([int])]
    param()
    $restart = $false
    foreach ($arguments in @(@('--install', '--no-distribution'), @('--update'))) {
        $label = "wsl.exe $($arguments -join ' ')"
        Write-ElevatedLine -Level info -Message "Running $label"
        $result = Invoke-WslExe -ArgumentList $arguments
        $exitCode = [int]$result.ExitCode
        if ($exitCode -eq 3010) { $restart = $true; continue }
        if ($exitCode -ne 0) {
            Write-ElevatedLine -Level fail -Message "$label failed with exit code ${exitCode}: $(([string]$result.Output).Trim())"
            return 1
        }
    }
    if ($restart) { return 3010 }
    return 0
}

function Invoke-FeatureRequest {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string[]]$Name = @(),
        [switch]$InstallWsl,
        [string]$AddHyperVAdminSid
    )
    # A user account's SID only, checked before anything runs. A name such as
    # 'Administrators' and a group SID such as S-1-1-0 are refused.
    $addSid = $PSBoundParameters.ContainsKey('AddHyperVAdminSid')
    if ($addSid -and -not @($script:AllowedSidPatterns | Where-Object { $AddHyperVAdminSid -cmatch $_ })) {
        Write-ElevatedLine -Level fail -Message "Refusing '$($AddHyperVAdminSid.Trim())': -AddHyperVAdminSid takes one user account's SID (S-1-5-21-... or S-1-12-1-...)."
        return 2
    }
    $names = @($Name | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($names.Count -eq 0 -and -not $InstallWsl -and -not $addSid) {
        Write-ElevatedLine -Level fail -Message 'No feature name given.'
        return 2
    }
    # Exact, case-sensitive allowlist, checked before dism.exe runs. A name that
    # is not listed (for example the Windows Sandbox feature) is refused outright.
    foreach ($n in $names) {
        if ($n -cnotin $script:AllowedFeatures) {
            Write-ElevatedLine -Level fail -Message "Refusing feature '$n'. Allowed: $($script:AllowedFeatures -join ', ')."
            return 2
        }
    }

    $restart = $false
    foreach ($n in $names) {
        Write-ElevatedLine -Level info -Message "Enabling $n"
        $dism = Invoke-Dism -FeatureName $n
        $exitCode = [int]$dism.ExitCode
        if ($exitCode -eq 3010) { $restart = $true; continue }
        if ($exitCode -ne 0) {
            # Failure wins over a pending restart, but say that the restart is owed.
            if ($restart) { Write-ElevatedLine -Level warn -Message 'An earlier feature was enabled and needs a restart even though this run failed.' }
            Write-ElevatedLine -Level fail -Message "dism.exe failed for $n with exit code ${exitCode}: $(([string]$dism.Output).Trim())"
            return 1
        }
    }
    if ($addSid) {
        Write-ElevatedLine -Level info -Message "Adding $AddHyperVAdminSid to Hyper-V Administrators"
        try { Add-HyperVAdminMember -Sid $AddHyperVAdminSid }
        catch {
            if ($restart) { Write-ElevatedLine -Level warn -Message 'The features were enabled and need a restart even though adding the group member failed.' }
            Write-ElevatedLine -Level fail -Message "Could not add $AddHyperVAdminSid to Hyper-V Administrators: $($_.Exception.Message)"
            return 1
        }
    }
    if ($InstallWsl) {
        $wsl = Invoke-WslRequest
        if ($wsl -eq 1) {
            if ($restart) { Write-ElevatedLine -Level warn -Message 'The features were enabled and need a restart even though the WSL install failed.' }
            return 1
        }
        if ($wsl -eq 3010) { $restart = $true }
    }
    if ($restart) { return 3010 }
    return 0
}

function Invoke-ElevatedMain {
    # The script body: runs the request and turns a throw into exit code 1.
    [CmdletBinding()]
    [OutputType([int])]
    param([string[]]$Name = @(), [switch]$InstallWsl, [string]$AddHyperVAdminSid)
    try {
        $request = @{ Name = $Name; InstallWsl = $InstallWsl }
        if ($PSBoundParameters.ContainsKey('AddHyperVAdminSid')) { $request.AddHyperVAdminSid = $AddHyperVAdminSid }
        return [int](Invoke-FeatureRequest @request)
    }
    catch {
        Write-ElevatedLine -Level fail -Message $_.Exception.Message
        return 1
    }
}

# SETUP_DEV_WIN_NO_MAIN=1 lets tests dot-source the functions without running.
if ($env:SETUP_DEV_WIN_NO_MAIN -ne '1') {
    $main = @{ Name = $Name; InstallWsl = $InstallWsl }
    if ($PSBoundParameters.ContainsKey('AddHyperVAdminSid')) { $main.AddHyperVAdminSid = $AddHyperVAdminSid }
    exit (Invoke-ElevatedMain @main)
}
