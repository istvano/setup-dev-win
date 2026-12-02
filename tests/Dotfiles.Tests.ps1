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
        Mock -ModuleName Dotfiles Install-ClaudePolicy { 0 }
        Mock -ModuleName Dotfiles Invoke-ElevatedScript { throw 'unexpected elevation in a test' }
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
    # The policy logic is Install-ClaudePolicy's (tests\ClaudePolicy.Tests.ps1); the stage calls
    # it once and turns a failure into a warning that never fails the stage.
    BeforeEach {
        $script:Infos = [System.Collections.Generic.List[string]]::new()
        $script:Warns = [System.Collections.Generic.List[string]]::new()
        $script:InstallExit = 0
        Mock -ModuleName Dotfiles Test-IsElevated { $false }
        Mock -ModuleName Dotfiles Install-Chezmoi { }
        Mock -ModuleName Dotfiles Invoke-ChezmoiApply { @{ Changed = $false } }
        Mock -ModuleName Dotfiles Request-WslRestart { }
        Mock -ModuleName Dotfiles Get-UserEnvironmentVariable { '1' }
        Mock -ModuleName Dotfiles Update-TerminalSettings { 'unchanged' }
        Mock -ModuleName Dotfiles Initialize-PowerToys { 'already-done' }
        Mock -ModuleName Dotfiles Install-ClaudePolicy { $script:InstallExit }
        Mock -ModuleName Dotfiles Invoke-ElevatedScript { throw 'unexpected elevation in a test' }
        Mock -ModuleName Dotfiles Write-Ok { }
        Mock -ModuleName Dotfiles Write-Info { $script:Infos.Add($Message) }
        Mock -ModuleName Dotfiles Write-Warn { $script:Warns.Add($Message) }
    }

    It 'calls Install-ClaudePolicy exactly once, without -Resume, and stays quiet when it succeeds' {
        Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
        Should-Invoke -ModuleName Dotfiles -CommandName Install-ClaudePolicy -Times 1 -Exactly -ParameterFilter { -not $Resume }
        $script:Warns | Should-BeCollection @()
    }

    It 'warns and stays done when the elevated script fails or is refused' {
        foreach ($code in 1, 2) {
            $script:InstallExit = $code
            $script:Warns.Clear()
            Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
            $script:Warns | Should-BeCollection @("Claude Code managed policy was not installed (exit $code); run pwsh -File script\setup.ps1 -Stage dotfiles to retry; the elevated log is %LOCALAPPDATA%\setup-dev-win\elevated.log.")
        }
    }

    It 'warns and stays done when Install-ClaudePolicy throws (UAC declined, invalid declared file)' {
        foreach ($message in 'The operation was canceled by the user.', 'mcp\managed-settings.json is invalid (entry 2 has no version; entry 4 uses serverName).') {
            Mock -ModuleName Dotfiles Install-ClaudePolicy ({ throw $message }.GetNewClosure())
            $script:Warns.Clear()
            Invoke-DotfilesStage -Context (New-Ctx) | Should-Be 'done'
            $script:Warns | Should-BeCollection @("Claude Code managed policy was not installed: $message; run pwsh -File script\setup.ps1 -Stage dotfiles to retry; the elevated log is %LOCALAPPDATA%\setup-dev-win\elevated.log.")
        }
    }

    It 'in -Plan prints one Info line naming the drop-in and calls nothing' {
        Invoke-DotfilesStage -Context (New-Ctx) -Plan | Should-Be 'done'
        Should-NotInvoke -ModuleName Dotfiles -CommandName Install-ClaudePolicy
        $plan = @($script:Infos | Where-Object { $_ -like 'Would install the Claude Code managed policy*' })
        $plan.Count | Should-Be 1
        $plan[0] | Should-BeLikeString '*mcp-local.json*managed-settings.d\50-local.json*'
    }
}
