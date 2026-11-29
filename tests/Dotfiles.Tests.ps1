Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The dotfiles stage's PowerToys wiring. Everything the stage calls is mocked in its module.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Initialize-WindowsStub
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/stages/Dotfiles.psm1') -Force
    function script:New-Ctx { @{ Profiles = @('core'); DistroRoot = 'D:\WSL'; LinuxRepoUrl = 'x'; LinuxRef = 'main'; Plan = $false } }
}

Describe 'Invoke-DotfilesStage PowerToys step' {
    BeforeEach {
        $script:Infos = [System.Collections.Generic.List[string]]::new()
        $script:Warns = [System.Collections.Generic.List[string]]::new()
        $script:Result = 'seeded'
        Mock -ModuleName Dotfiles Test-IsElevated { $false }
        Mock -ModuleName Dotfiles Install-Chezmoi { }
        Mock -ModuleName Dotfiles Invoke-ChezmoiApply { @{ Changed = $false } }
        Mock -ModuleName Dotfiles Request-WslRestart { }
        Mock -ModuleName Dotfiles Get-UserEnvironmentVariable { '1' }
        Mock -ModuleName Dotfiles Update-TerminalSettings { 'unchanged' }
        Mock -ModuleName Dotfiles Initialize-PowerToys { $script:Result }
        Mock -ModuleName Dotfiles Get-ClaudePolicyState { 'matches' }
        Mock -ModuleName Dotfiles Invoke-ElevatedScript { 0 }
        Mock -ModuleName Dotfiles Write-Ok { }
        Mock -ModuleName Dotfiles Write-Info { $script:Infos.Add($Message) }
        Mock -ModuleName Dotfiles Write-Warn { $script:Warns.Add($Message) }
    }

    It 'calls Initialize-PowerToys exactly once, after the Terminal merge' {
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        Should-Invoke -ModuleName Dotfiles -CommandName Initialize-PowerToys -Times 1 -Exactly
        Should-Invoke -ModuleName Dotfiles -CommandName Update-TerminalSettings -Times 1 -Exactly
    }

    It 'never calls it in -Plan, and prints the one Info line' {
        Invoke-DotfilesStage -Context (New-Ctx) -Plan | Should-Be 'done'
        Should-NotInvoke -ModuleName Dotfiles -CommandName Initialize-PowerToys
        @($script:Infos | Where-Object { $_ -eq 'Would set PowerToys up once (only Awake, Hosts File Editor and FancyZones on; diagnostic data off) if it is installed and not set up yet.' }).Count | Should-Be 1
    }

    It 'says so when PowerToys or its Settings CLI is not found' {
        $script:Result = 'not-installed'
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        @($script:Infos | Where-Object { $_ -eq 'PowerToys or its Settings CLI (v0.102 or later) not found; its one-time setup runs once both are present.' }).Count | Should-Be 1
    }

    It 'prints nothing more for already-done, seeded and failed' {
        foreach ($r in 'already-done', 'seeded', 'failed', 'missing-modules') {
            $script:Result = $r
            $script:Infos.Clear()
            Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
            @($script:Infos | Where-Object { $_ -like '*PowerToys*' }).Count | Should-Be 0
        }
    }

    It 'warns and still returns done when Initialize-PowerToys throws' {
        Mock -ModuleName Dotfiles Initialize-PowerToys { throw 'boom' }
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        @($script:Warns | Where-Object { $_ -like '*PowerToys*boom*' }).Count | Should-Be 1
    }
}

Describe 'Invoke-DotfilesStage Claude Code policy step' {
    BeforeEach {
        $script:Infos = [System.Collections.Generic.List[string]]::new()
        $script:Warns = [System.Collections.Generic.List[string]]::new()
        $script:Oks = [System.Collections.Generic.List[string]]::new()
        $script:State = 'matches'
        $script:Problems = @()
        $script:ElevExit = 0
        $script:Events = [System.Collections.Generic.List[string]]::new()
        # Get-ClaudePolicyLatestBackup answers from this queue: before the prompt, then after it.
        $script:Backups = [System.Collections.Generic.Queue[string]]::new()
        Mock -ModuleName Dotfiles Test-IsElevated { $false }
        Mock -ModuleName Dotfiles Install-Chezmoi { }
        Mock -ModuleName Dotfiles Invoke-ChezmoiApply { @{ Changed = $false } }
        Mock -ModuleName Dotfiles Request-WslRestart { }
        Mock -ModuleName Dotfiles Get-UserEnvironmentVariable { '1' }
        Mock -ModuleName Dotfiles Update-TerminalSettings { 'unchanged' }
        Mock -ModuleName Dotfiles Initialize-PowerToys { 'already-done' }
        Mock -ModuleName Dotfiles Get-ClaudePolicyDeclaredPath { 'C:\repo\mcp\managed-settings.json' }
        Mock -ModuleName Dotfiles Read-ClaudePolicy { @{} }
        Mock -ModuleName Dotfiles Test-ClaudePolicyCatalogue { $script:Problems }
        Mock -ModuleName Dotfiles Get-ClaudePolicyState { $script:State }
        Mock -ModuleName Dotfiles Invoke-ElevatedScript { $script:Events.Add('elevate'); $script:ElevExit }
        Mock -ModuleName Dotfiles Get-ClaudePolicyLatestBackup { if ($script:Backups.Count -gt 0) { $script:Backups.Dequeue() } else { '' } }
        Mock -ModuleName Dotfiles Write-Ok { $script:Oks.Add($Message); $script:Events.Add("ok:$Message") }
        Mock -ModuleName Dotfiles Write-Info { $script:Infos.Add($Message); $script:Events.Add("info:$Message") }
        Mock -ModuleName Dotfiles Write-Warn { $script:Warns.Add($Message); $script:Events.Add("warn:$Message") }
        $script:ReplaceDiffers = 'The installed Claude Code policy differs and will be replaced; the previous file is kept beside it as managed-settings.json.backup.<UTC stamp>.'
        $script:ReplaceUnreadable = 'The installed Claude Code policy cannot be read or is not valid JSON (Claude Code may not start or may run without the policy); it will be replaced and the previous file kept beside it as managed-settings.json.backup.<UTC stamp>.'
        $script:OldBackup = 'C:\Program Files\ClaudeCode\managed-settings.json.backup.20261128T100000000Z'
        $script:NewBackup = 'C:\Program Files\ClaudeCode\managed-settings.json.backup.20261129T120000123Z'
    }

    It 'warns before the prompt that a <State> policy will be replaced, then names the new backup' -ForEach @(
        @{ State = 'differs'; Warning = 'differs' }
        @{ State = 'unreadable'; Warning = 'unreadable' }
    ) {
        $script:State = $State
        $expected = if ($Warning -eq 'differs') { $script:ReplaceDiffers } else { $script:ReplaceUnreadable }
        $script:Backups.Enqueue($script:OldBackup)
        $script:Backups.Enqueue($script:NewBackup)
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        $script:Warns | Should-BeCollection @($expected)
        $kept = "The previous Claude Code policy is kept as $($script:NewBackup)."
        @($script:Infos | Where-Object { $_ -eq $kept }).Count | Should-Be 1
        $warnAt = $script:Events.IndexOf("warn:$expected")
        $elevateAt = $script:Events.IndexOf('elevate')
        $keptAt = $script:Events.IndexOf("info:$kept")
        ($warnAt -ge 0 -and $warnAt -lt $elevateAt) | Should-BeTrue -Because 'the warning comes before the UAC prompt'
        ($keptAt -gt $elevateAt) | Should-BeTrue -Because 'the backup is named after the elevated script ran'
    }

    It 'names no backup when the elevated script made none (the newest is the one from before)' {
        $script:State = 'differs'
        $script:Backups.Enqueue($script:OldBackup)
        $script:Backups.Enqueue($script:OldBackup)
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        @($script:Infos | Where-Object { $_ -like 'The previous Claude Code policy is kept as*' }) | Should-BeCollection @()
        @($script:Oks | Where-Object { $_ -eq 'Claude Code managed policy installed.' }).Count | Should-Be 1
    }

    It 'names no backup when the elevated script fails' {
        $script:State = 'differs'
        $script:ElevExit = 1
        $script:Backups.Enqueue('')
        $script:Backups.Enqueue($script:NewBackup)
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        @($script:Infos | Where-Object { $_ -like 'The previous Claude Code policy is kept as*' }) | Should-BeCollection @()
    }

    It 'neither warns about a replacement nor looks for a backup when the policy is absent' {
        $script:State = 'absent'
        $script:Backups.Enqueue($script:NewBackup)
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        $script:Warns | Should-BeCollection @()
        Should-NotInvoke -ModuleName Dotfiles -CommandName Get-ClaudePolicyLatestBackup
        @($script:Infos | Where-Object { $_ -like 'The previous Claude Code policy is kept as*' }) | Should-BeCollection @()
    }

    It 'does not elevate when the policy matches, and says so' {
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        Should-NotInvoke -ModuleName Dotfiles -CommandName Invoke-ElevatedScript
        @($script:Oks | Where-Object { $_ -eq 'Claude Code managed policy is up to date.' }).Count | Should-Be 1
    }

    It 'elevates exactly once with the declared file when the policy differs' {
        $script:State = 'differs'
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        Should-Invoke -ModuleName Dotfiles -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Set-ClaudePolicy' -and $ArgumentList[0] -eq '-Source' -and $ArgumentList[1] -eq 'C:\repo\mcp\managed-settings.json' -and $ArgumentList.Count -eq 2
        }
        @($script:Infos | Where-Object { $_ -eq 'Installing the Claude Code managed policy (approve the UAC prompt).' }).Count | Should-Be 1
        @($script:Oks | Where-Object { $_ -eq 'Claude Code managed policy installed.' }).Count | Should-Be 1
    }

    It 'elevates when the policy is absent or unreadable' {
        foreach ($s in 'absent', 'unreadable') {
            $script:State = $s
            Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        }
        Should-Invoke -ModuleName Dotfiles -CommandName Invoke-ElevatedScript -Times 2 -Exactly
    }

    It 'warns and stays done when the elevated script fails or is refused' {
        $script:State = 'absent'
        foreach ($code in 1, 2) {
            $script:ElevExit = $code
            $script:Warns.Clear()
            Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
            @($script:Warns | Where-Object { $_ -like '*Claude Code managed policy*setup.ps1 -Stage dotfiles*elevated.log*' }).Count | Should-Be 1
        }
    }

    It 'warns and stays done when the elevated call throws (UAC declined)' {
        $script:State = 'absent'
        Mock -ModuleName Dotfiles Invoke-ElevatedScript { throw 'The operation was canceled by the user.' }
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        @($script:Warns | Where-Object { $_ -like '*Claude Code managed policy*canceled*setup.ps1 -Stage dotfiles*' }).Count | Should-Be 1
    }

    It 'warns and stays done when the state check throws (broken declared file)' {
        Mock -ModuleName Dotfiles Get-ClaudePolicyState { throw 'declared file is broken' }
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        Should-NotInvoke -ModuleName Dotfiles -CommandName Invoke-ElevatedScript
        @($script:Warns | Where-Object { $_ -like '*Claude Code managed policy*declared file is broken*' }).Count | Should-Be 1
    }

    It 'does not elevate when the declared catalogue has problems, and names them' {
        $script:State = 'differs'
        $script:Problems = @('entry 2 has no version', 'entry 4 uses serverName')
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        Should-NotInvoke -ModuleName Dotfiles -CommandName Invoke-ElevatedScript
        @($script:Warns | Where-Object { $_ -like '*Claude Code managed policy*entry 2 has no version*entry 4 uses serverName*' }).Count | Should-Be 1
    }

    It 'in -Plan prints one Info line and calls nothing' {
        $script:State = 'differs'
        Invoke-DotfilesStage -Context (New-Ctx) -Plan | Should-Be 'done'
        Should-NotInvoke -ModuleName Dotfiles -CommandName Invoke-ElevatedScript
        Should-NotInvoke -ModuleName Dotfiles -CommandName Get-ClaudePolicyState
        @($script:Infos | Where-Object { $_ -like 'Would install the Claude Code managed policy*' }).Count | Should-Be 1
    }
}
