#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$libRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'lib'
Import-Module (Join-Path $libRoot 'Common.psm1') -Force
Import-Module (Join-Path $libRoot 'Detect.psm1') -Force
Import-Module (Join-Path $libRoot 'WindowsFeatures.psm1') -Force
Import-Module (Join-Path $libRoot 'WslConfig.psm1') -Force
Import-Module (Join-Path $libRoot 'Distro.psm1') -Force
Import-Module (Join-Path $libRoot 'Apps.psm1') -Force
Import-Module (Join-Path $libRoot 'Winget.psm1') -Force
Import-Module (Join-Path $libRoot 'Font.psm1') -Force
Import-Module (Join-Path $libRoot 'VSCode.psm1') -Force
Import-Module (Join-Path $libRoot 'TerminalSettings.psm1') -Force
Import-Module (Join-Path $libRoot 'PowerToys.psm1') -Force
Import-Module (Join-Path $libRoot 'ClaudePolicy.psm1') -Force
# No -Force: share the State instance the runner (or verify.ps1) loaded.
Import-Module (Join-Path $libRoot 'State.psm1')

function Write-CheckResult {
    # Internal. Prints one OK/FAIL line and returns the result object.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Ok,
        [string]$Reason = ''
    )
    if ($Ok) { Write-Host "OK $Name" -ForegroundColor Green }
    else { Write-Host "FAIL ${Name}: $Reason" -ForegroundColor Red }
    [pscustomobject]@{ Name = $Name; Ok = $Ok; Reason = $Reason }
}

function Invoke-VerifyCheck {
    # Internal. Runs one check script block; a throw becomes a FAIL so the
    # remaining checks still run. The block returns '' for pass, else the reason.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Check
    )
    try { $reason = [string](& $Check) }
    catch { $reason = $_.Exception.Message }
    Write-CheckResult -Name $Name -Ok ([string]::IsNullOrEmpty($reason)) -Reason $reason
}

function Invoke-VerifyChecks {
    <#
    .SYNOPSIS
        Runs the verification checks (OS, features, WSL, dotfiles, Terminal, distro, apps) and returns one result per check.
    .DESCRIPTION
        Shared by the verify stage and script/verify.ps1. Each check prints
        "OK <name>" or "FAIL <name>: <reason>"; a failure never stops the later
        checks. The informational block (Kernel DMA Protection, systemd state, app drift)
        only prints and returns nothing. Read-only: nothing is modified.
    .PARAMETER Context
        Run context: Profiles, DistroRoot, LinuxUser (derived when empty), Edition
        (seeded from Get-EditionInfo when absent).
    .OUTPUTS
        [pscustomobject] with Name, Ok, Reason, one per check.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'Runs the set of checks; the name is the interface the stage, script/verify.ps1 and tests use.')]
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param([Parameter(Mandatory)][hashtable]$Context)

    $pins = Import-PowerShellDataFile -LiteralPath (Join-Path $libRoot 'pins.psd1')
    $edition = if ($Context.ContainsKey('Edition') -and $Context.Edition) { $Context.Edition } else { Get-EditionInfo }
    $profiles = @($Context.Profiles)
    $root = [string]$Context.DistroRoot
    $linuxUser = if ($Context.ContainsKey('LinuxUser')) { [string]$Context.LinuxUser } else { '' }
    # With lab, the hint names every profile: setup.ps1 records what -Profiles names, so
    # -Profiles lab alone would drop the rest.
    $featuresHint = if ($profiles -contains 'lab') { "pwsh -File script\setup.ps1 -Stage features -Profiles $(Get-LabProfileText -Profiles ($profiles -join ','))" } else { 'pwsh -File script\setup.ps1 -Stage features' }
    $results = [System.Collections.Generic.List[pscustomobject]]::new()

    # 1. Build and edition.
    $results.Add((Invoke-VerifyCheck -Name 'Windows build' -Check {
                $build = Get-OsBuild
                Write-Host "     edition: $($edition.Edition), build $build"
                if ($build -lt $pins.MinOsBuild) { "build $build is below the minimum $($pins.MinOsBuild); update Windows." }
            }))

    # 2. Required features Enabled; Hyper-V only with lab.
    $results.Add((Invoke-VerifyCheck -Name 'Windows features' -Check {
                $problems = [System.Collections.Generic.List[string]]::new()
                $required = @(Get-RequiredFeatures -Profiles $profiles -Edition $edition)
                foreach ($feature in $required) {
                    $state = Get-FeatureState -Name $feature
                    if ($state -ne 'Enabled') { $problems.Add("$feature is $state (expected Enabled); run $featuresHint.") }
                }
                if ('Microsoft-Hyper-V-All' -notin $required) {
                    $hyperV = Get-FeatureState -Name 'Microsoft-Hyper-V-All'
                    if ($hyperV -notin 'Disabled', 'Absent', 'Unknown') {
                        $problems.Add("Hyper-V is $hyperV but the lab profile is not selected; disable it or select lab.")
                    }
                }
                $problems -join ' '
            }))

    # 2b. Hyper-V Administrators: the lab profile needs the user in it; without lab a
    # membership is as unexpected as Hyper-V itself. Neither lab nor member: no check.
    $hyperVAdmin = Test-HyperVAdminMember
    if ($profiles -contains 'lab' -or $hyperVAdmin) {
        $results.Add((Invoke-VerifyCheck -Name 'Hyper-V Administrators' -Check {
                    if ($profiles -contains 'lab') {
                        if (-not $hyperVAdmin) { "the current user is not in Hyper-V Administrators; run $featuresHint, then sign out and in." }
                    }
                    else { 'the current user is in Hyper-V Administrators but the lab profile is not selected; remove the membership or select lab.' }
                }))
    }

    # 3. WSL version.
    $results.Add((Invoke-VerifyCheck -Name 'WSL version' -Check {
                $version = Get-WslVersion
                if ($null -eq $version) { return 'wsl --version failed or WSL is not installed.' }
                if ($version -lt [version]$pins.MinWslVersion) { "WSL $version is below the minimum $($pins.MinWslVersion); run wsl --update." }
            }))

    # 4. The chezmoi-managed files (.wslconfig, the PowerShell profile) have no drift against the chezmoi source.
    $results.Add((Invoke-VerifyCheck -Name 'chezmoi verify (dotfiles)' -Check {
                $verify = Invoke-ChezmoiVerify
                if (-not $verify.Ok) { "chezmoi reports drift or an error: $((@($verify.Output) | Select-Object -First 5) -join '; ')" }
            }))

    # 4b. Windows Terminal carries the declared settings (skipped, with a note, before it is ever launched).
    $results.Add((Invoke-VerifyCheck -Name 'Terminal settings' -Check {
                if (-not (Test-TerminalLocalState)) {
                    Write-Host '     Windows Terminal is not set up for this user yet; nothing to check.'
                    return ''
                }
                Test-TerminalSettings
            }))

    # 4c. PowerShell telemetry stays off for this user.
    $results.Add((Invoke-VerifyCheck -Name 'PowerShell telemetry opt-out' -Check {
                if ((Get-UserEnvironmentVariable -Name 'POWERSHELL_TELEMETRY_OPTOUT') -ne '1') {
                    'POWERSHELL_TELEMETRY_OPTOUT is not 1 for this user; run pwsh -File script\setup.ps1 -Stage dotfiles.'
                }
            }))

    # 4d. The Claude Code managed policy is installed and equals the declared file (ADR-030), is
    # not suspended, and sits in a directory only SYSTEM, Administrators and TrustedInstaller
    # may write, as plain files.
    $results.Add((Invoke-VerifyCheck -Name 'Claude Code managed policy' -Check {
                $hint = 'pwsh -File script\setup.ps1 -Stage dotfiles.'
                $state = Get-ClaudePolicyState
                if ($state -eq 'suspended') { return (Get-ClaudePolicySuspendedMessage -Since (Get-ClaudePolicySuspendedSince)) }
                $problems = [System.Collections.Generic.List[string]]::new()
                switch ($state) {
                    'absent' { $problems.Add("not installed; run $hint") }
                    'differs' { $problems.Add("differs from mcp\managed-settings.json; run $hint") }
                    'unreadable' { $problems.Add("cannot be read or is not valid JSON; Claude Code may not start or may run without the policy; run $hint") }
                    default { }
                }
                foreach ($problem in @(Get-ClaudePolicyIntegrityProblem)) { $problems.Add("$problem.") }
                $problems -join ' '
            }))

    # 4e. The machine-local drop-in equals the render of the local file (or is absent when no
    # local file declares servers), and no other drop-in widens the policy.
    $results.Add((Invoke-VerifyCheck -Name 'Claude Code MCP drop-in' -Check {
                $hint = 'pwsh -File script\setup.ps1 -Stage dotfiles.'
                $problems = [System.Collections.Generic.List[string]]::new()
                # While suspended the drop-in was moved with the policy; the check above fails.
                if (-not (Test-ClaudePolicySuspended)) {
                    $local = Read-ClaudePolicyLocal
                    $installed = Get-ClaudePolicyDropInTargetPath
                    if (@($local.Problems).Count -gt 0) {
                        $problems.Add("the machine-local MCP file $($local.Path) is refused ($(@($local.Problems) -join '; ')); fix it, then run $hint")
                    }
                    else {
                        switch (Get-ClaudePolicyDropInState -Expected $local.DropInText) {
                            'absent' { if ($local.DropInText) { $problems.Add("$installed is not installed ($($local.Path) declares machine-local servers); run $hint") } }
                            'differs' { $problems.Add("$installed differs from the render of $($local.Path); run $hint") }
                            'stale' { $problems.Add("$installed is installed but no local file declares it ($($local.Path)); run $hint") }
                            default { }
                        }
                    }
                }
                $others = @(Get-ClaudePolicyOtherDropIn)
                if ($others.Count -gt 0) {
                    $problems.Add("unexpected drop-ins in $(Split-Path -Parent (Get-ClaudePolicyDropInTargetPath)): $($others -join ', '); each can widen the allowlist, so review and remove them.")
                }
                $problems -join ' '
            }))

    # 5. dev is registered, under the root, WSL 2, and starts as the right user.
    $record = Get-RegisteredDistro -Name 'dev'
    $results.Add((Invoke-VerifyCheck -Name 'dev distro' -Check {
                if ($null -eq $record) { return 'distro dev is not registered; run pwsh -File script\setup.ps1 -Stage wsl.' }
                Assert-DistroPlacement -Distro $record -Root $root
                $expectedUser = if ($linuxUser) { $linuxUser } else { Get-LinuxUserName }
                Assert-DefaultUser -UserName $expectedUser
                # Informational only: the registry value is unreliable for .wsl images (ADR-011).
                Write-Host "     registry DefaultUid: $($record.DefaultUid)"
            }))

    # 5b. Every package of the selected profiles is installed (winget exit code, never the table).
    $results.Add((Invoke-VerifyCheck -Name 'Apps' -Check {
                $missing = [System.Collections.Generic.List[string]]::new()
                foreach ($app in @(Get-AppPackages -Profiles $profiles)) {
                    $source = if ($app.ContainsKey('Source') -and $app.Source) { [string]$app.Source } else { 'winget' }
                    if (-not (Test-WingetPackage -Id $app.Id -Source $source)) { $missing.Add("$($app.Name) ($($app.Id))") }
                }
                $problems = [System.Collections.Generic.List[string]]::new()
                if ($missing.Count -gt 0) { $problems.Add("missing $($missing -join ', ')") }
                if ('core' -in $profiles -and -not (Test-NerdFontInstalled)) { $problems.Add('JetBrains Mono Nerd Font is not installed') }
                if ('dev' -in $profiles -and (Get-VSCodeCli)) {
                    try {
                        foreach ($id in @(Get-MissingVSCodeExtensions)) { $problems.Add("VS Code extension $id is not installed") }
                    }
                    catch { $problems.Add("could not list VS Code extensions: $($_.Exception.Message)") }
                }
                if ($problems.Count -gt 0) { "$($problems -join '; '); run pwsh -File script\setup.ps1 -Stage apps." }
            }))

    # 6. The Linux repository's own verify, run as the default user; output streams to the host.
    $results.Add((Invoke-VerifyCheck -Name 'Linux verify' -Check {
                if ($null -eq $record) { return 'distro dev is not registered.' }
                # $HOME, not ~: PowerShell 7.5+ expands a leading ~ in a native argument to
                # the Windows profile path (C:\Users\<name>), which bash then mangles. The
                # single quotes keep $HOME literal here; the shell inside dev expands it.
                $linuxVerify = '$HOME/workspace/setup-dev-linux-wsl/script/verify'
                $run = Invoke-Native -FilePath 'wsl.exe' -AllowExitCode (1..255) -ArgumentList @('-d', 'dev', '--', 'bash', '-lc', $linuxVerify)
                foreach ($line in $run.Output) { Write-Host "     $line" }
                if ($run.ExitCode -ne 0) { "setup-dev-linux-wsl verify failed (exit code $($run.ExitCode)); its output is above." }
            }))

    # 7. Informational: never fails.
    Write-Host "INFO Kernel DMA Protection: $(Get-KernelDmaProtectionState)"
    try {
        if ($null -eq $record) { throw 'dev is not registered' }
        $state = Invoke-Native -FilePath 'wsl.exe' -AllowExitCode (1..255) -ArgumentList @('-d', 'dev', '--', 'systemctl', 'is-system-running')
        $text = Get-LastResultLine -Line $state.Output
        if ($text -in 'running', 'degraded') { Write-Host "INFO systemd in dev: $text" }
        else { Write-Host "INFO systemd in dev: '$text' (reported, not a failure)" }
    }
    catch { Write-Host "INFO systemd in dev: unreadable ($($_.Exception.Message))" }

    # Drift: installed but declared in no profile (any profile, so an opt-in app is not undeclared)
    # and not Windows/winget infrastructure. Informational; nothing is uninstalled.
    try {
        $catalog = Get-AppCatalog
        # A Store entry's WingetId is the name winget export lists it under (ADR-023).
        $declared = @($catalog.Profiles.Values | ForEach-Object { $_ } | ForEach-Object {
                [string]$_.Id
                if ($_.ContainsKey('WingetId') -and $_.WingetId) { [string]$_.WingetId }
            })
        $allowPath = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'profiles/drift-allowlist.psd1'
        $patterns = @((Import-PowerShellDataFile -LiteralPath $allowPath).Patterns)
        $extra = @(Get-WingetInstalledIds | Where-Object {
                $id = $_
                ($id -notin $declared) -and -not ($patterns | Where-Object { $id -like $_ })
            } | Sort-Object -Unique)
        if ($extra.Count -eq 0) { Write-Host 'INFO apps not in any profile: none' }
        else { Write-Host "INFO apps not in any profile ($($extra.Count)): $($extra -join ', ')" }
    }
    catch { Write-Host "INFO apps not in any profile: unreadable ($($_.Exception.Message))" }

    # PowerToys' one-time setup (ADR-029): informational, never a failure.
    try {
        if ((Get-SetupSetting -Name 'powertoysSeeded') -eq 'true') { Write-Host 'INFO PowerToys one-time setup: done' }
        else { Write-Host 'INFO PowerToys one-time setup: not done yet (needs PowerToys and its Settings CLI, v0.102 or later; runs with the dotfiles stage once both are present)' }
        if (Test-PowerToysDiagnosticDataOn) { Write-Host 'INFO PowerToys diagnostic data: on (switch it off in PowerToys Settings > General)' }
    }
    catch { Write-Host "INFO PowerToys one-time setup: unreadable ($($_.Exception.Message))" }

    return $results.ToArray()
}

function Invoke-VerifyStage {
    <#
    .SYNOPSIS
        The Verify stage: read-only checks of the whole setup (host, WSL distro and apps).
    .PARAMETER Context
        Run context: Profiles, DistroRoot, LinuxRepoUrl, LinuxRef, Plan, Edition.
    .PARAMETER Plan
        Describe what would run; run nothing.
    .OUTPUTS
        done or failed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [switch]$Plan
    )
    if ($Plan) {
        Write-Info 'Would check: OS build, features, WSL version, chezmoi drift, Terminal settings, PowerShell telemetry opt-out, the Claude Code MCP policy and drop-in, installed apps, the dev distro, the Linux verify (read-only).'
        return 'done'
    }
    $results = @(Invoke-VerifyChecks -Context $Context)
    $failed = @($results | Where-Object { -not $_.Ok })
    if ($failed.Count -gt 0) {
        Write-Warn "$($failed.Count) of $($results.Count) verification checks failed."
        return 'failed'
    }
    return 'done'
}

function Invoke-VerifyCommand {
    <#
    .SYNOPSIS
        The body of script/verify.ps1: resolves the operator's choices, runs the checks, returns the exit code.
    .DESCRIPTION
        A flag given explicitly wins; otherwise the value persisted by setup.ps1
        is used (ADR-015); otherwise the default. Read-only: nothing is persisted.
    .PARAMETER DistroRoot
        Root directory for WSL distributions.
    .PARAMETER Profiles
        Comma-separated profiles; decides whether Hyper-V is expected.
    .PARAMETER LinuxUser
        The expected default user of dev.
    .OUTPUTS
        0 when every check passed, 1 otherwise.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$DistroRoot,
        [string]$Profiles,
        [string]$LinuxUser
    )
    $bound = $PSBoundParameters
    $profileText = Resolve-SetupSetting -Name 'profiles' -Value $Profiles -Explicit:($bound.ContainsKey('Profiles')) -Default (Get-DefaultProfileText)
    $profileList = @($profileText -split ',' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
    if ('core' -notin $profileList) { $profileList = @('core') + $profileList }
    $context = @{
        Profiles = $profileList
        DistroRoot = Resolve-SetupSetting -Name 'distroRoot' -Value $DistroRoot -Explicit:($bound.ContainsKey('DistroRoot')) -Default 'D:\WSL'
        LinuxUser = Resolve-SetupSetting -Name 'linuxUser' -Value $LinuxUser -Explicit:($bound.ContainsKey('LinuxUser'))
        Edition = Get-EditionInfo
    }
    $results = @(Invoke-VerifyChecks -Context $context)
    $failed = @($results | Where-Object { -not $_.Ok })
    if ($failed.Count -gt 0) {
        Write-Host "$($failed.Count) of $($results.Count) checks failed."
        return 1
    }
    Write-Host "All $($results.Count) checks passed."
    return 0
}

Export-ModuleMember -Function Invoke-VerifyStage, Invoke-VerifyChecks, Invoke-VerifyCommand
