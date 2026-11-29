#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/Common.psm1') -Force
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/WslConfig.psm1') -Force
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/TerminalSettings.psm1') -Force
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/PowerToys.psm1') -Force
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/ClaudePolicy.psm1') -Force

function Invoke-DotfilesStage {
    <#
    .SYNOPSIS
        The Dotfiles stage: chezmoi owns .wslconfig and the PowerShell profile; Terminal settings and the telemetry opt-out.
    .DESCRIPTION
        Installs chezmoi when absent (latest stable), applies the repository's chezmoi source and
        offers to restart WSL when .wslconfig changed, sets POWERSHELL_TELEMETRY_OPTOUT=1 for the user and
        merges the declared Windows Terminal settings and sets PowerToys up once (ADR-029; later changes
        are the operator's), and installs the Claude Code managed policy when it is absent or differs
        (ADR-030; the stage's only UAC prompt, from script/elevated/Set-ClaudePolicy.ps1). Runs every
        pass, so a declared setting changed in the Terminal UI is restored. Runs non-elevated.
    .PARAMETER Context
        Run context: Profiles, DistroRoot, LinuxRepoUrl, LinuxRef, Plan, Edition.
    .PARAMETER Plan
        Describe what would change; change nothing.
    .OUTPUTS
        done, reboot-required or failed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [switch]$Plan
    )
    if (Test-IsElevated) {
        Write-Warn 'The dotfiles stage must run non-elevated: .wslconfig belongs to your user profile.'
        return 'failed'
    }
    if ($Plan) {
        Write-Info 'Would install the latest stable chezmoi when absent and apply .wslconfig and the PowerShell profile from the chezmoi source (existing files that differ are backed up first).'
        Write-Info 'Would set the user environment variable POWERSHELL_TELEMETRY_OPTOUT to 1 when it is not already.'
        Write-Info 'Would merge the declared Windows Terminal settings into settings.json (backup first when it changes).'
        Write-Info 'Would install the Claude Code managed policy (mcp\managed-settings.json) into C:\Program Files\ClaudeCode when it is absent or differs (one UAC prompt; an existing different file is backed up first).'
        Write-Info 'Would set PowerToys up once (only Awake, Hosts File Editor and FancyZones on; diagnostic data off) if it is installed and not set up yet.'
        return 'done'
    }
    try {
        Install-Chezmoi
        $distroRoot = if ($Context.ContainsKey('DistroRoot')) { [string]$Context.DistroRoot } else { '' }
        $apply = Invoke-ChezmoiApply -DistroRoot $distroRoot
        if ($apply.Changed) { Write-Ok '.wslconfig updated.' } else { Write-Ok '.wslconfig is up to date.' }
        Request-WslRestart -Changed $apply.Changed
        if ((Get-UserEnvironmentVariable -Name 'POWERSHELL_TELEMETRY_OPTOUT') -ne '1') {
            Set-UserEnvironmentVariable -Name 'POWERSHELL_TELEMETRY_OPTOUT' -Value '1'
            Write-Ok 'PowerShell telemetry opt-out set for this user (POWERSHELL_TELEMETRY_OPTOUT=1).'
        }
        # A Terminal settings problem (unparseable file, sharing violation, access denied) must
        # not stop the wsl stage behind this one; verify keeps reporting it (ADR-024).
        try {
            switch (Update-TerminalSettings) {
                'updated' { Write-Ok 'Windows Terminal settings updated.' }
                'unchanged' { Write-Ok 'Windows Terminal settings are up to date.' }
                default { Write-Info 'Windows Terminal is not set up for this user yet; skipped.' }
            }
        }
        catch {
            Write-Warn "Windows Terminal settings were not changed: $($_.Exception.Message)"
        }
        # PowerToys is set up once and never fails the stage either (ADR-029). Initialize-PowerToys
        # warns for its own problems and returns failed; the catch is belt and braces.
        try {
            switch (Initialize-PowerToys) {
                'not-installed' { Write-Info 'PowerToys or its Settings CLI (v0.102 or later) not found; its one-time setup runs once both are present.' }
                default { }
            }
        }
        catch {
            Write-Warn "PowerToys was not set up: $($_.Exception.Message)"
        }
        # The Claude Code managed policy (ADR-030): the only part of this stage that elevates, and only
        # when the installed file differs. A problem warns and never fails the stage (ADR-024).
        $policyHint = 'run pwsh -File script\setup.ps1 -Stage dotfiles to retry; the elevated log is %LOCALAPPDATA%\setup-dev-win\elevated.log'
        try {
            $declared = Get-ClaudePolicyDeclaredPath
            $problems = @(Test-ClaudePolicyCatalogue -Policy (Read-ClaudePolicy -Path $declared))
            if ($problems.Count -gt 0) {
                Write-Warn "Claude Code managed policy was not installed: mcp\managed-settings.json is invalid ($($problems -join '; '))."
            }
            else {
                $state = Get-ClaudePolicyState
                if ($state -eq 'matches') {
                    Write-Ok 'Claude Code managed policy is up to date.'
                }
                else {
                    # The elevated window closes when it is done, so the operator hears about a
                    # replacement here: before the prompt, and the backup's name after it.
                    $replacing = $state -in 'differs', 'unreadable'
                    if ($state -eq 'differs') {
                        Write-Warn 'The installed Claude Code policy differs and will be replaced; the previous file is kept beside it as managed-settings.json.backup.<UTC stamp>.'
                    }
                    elseif ($state -eq 'unreadable') {
                        Write-Warn 'The installed Claude Code policy cannot be read or is not valid JSON (Claude Code may not start or may run without the policy); it will be replaced and the previous file kept beside it as managed-settings.json.backup.<UTC stamp>.'
                    }
                    $backupBefore = if ($replacing) { Get-ClaudePolicyLatestBackup } else { '' }
                    Write-Info 'Installing the Claude Code managed policy (approve the UAC prompt).'
                    $code = Invoke-ElevatedScript -Name 'Set-ClaudePolicy' -ArgumentList @('-Source', $declared)
                    if ($code -eq 0) {
                        Write-Ok 'Claude Code managed policy installed.'
                        if ($replacing) {
                            # Only a backup this run made: the newest one, if it is not the one from before.
                            $backupAfter = Get-ClaudePolicyLatestBackup
                            if ($backupAfter -and $backupAfter -ne $backupBefore) {
                                Write-Info "The previous Claude Code policy is kept as $backupAfter."
                            }
                        }
                    }
                    else { Write-Warn "Claude Code managed policy was not installed (exit $code); $policyHint." }
                }
            }
        }
        catch {
            Write-Warn "Claude Code managed policy was not installed: $($_.Exception.Message); $policyHint."
        }
    }
    catch {
        Write-Warn "Dotfiles stage failed: $($_.Exception.Message)"
        return 'failed'
    }
    return 'done'
}

Export-ModuleMember -Function Invoke-DotfilesStage
