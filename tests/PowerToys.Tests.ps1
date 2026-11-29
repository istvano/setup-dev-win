Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# No real PowerToys, registry or process: the Settings CLI (through Invoke-Native), the
# process functions and the registry cmdlets are mocked in the PowerToys module.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/PowerToys.psm1') -Force
    $script:Keep = @('Awake', 'FancyZones', 'Hosts')
    function script:Get-SampleState {
        @{ Awake = $true; FancyZones = $false; Hosts = $false; ColorPicker = $true; PowerLauncher = $false; Peek = $true }
    }
    $script:Cli = 'C:\PT\bin\PowerToys.Settings.CLI.exe'
    $script:Exe = 'C:\PT\PowerToys.exe'
    $script:DiagnosticKey = 'HKCU:\Software\Classes\PowerToys'
}

Describe 'Get-PowerToysModulePlan' {
    It 'disables the enabled utilities outside the keep set and enables the keep set' {
        $plan = Get-PowerToysModulePlan -State (Get-SampleState) -Keep $script:Keep
        @($plan.Disable) | Should-BeCollection @('ColorPicker', 'Peek')
        @($plan.Enable) | Should-BeCollection @('FancyZones', 'Hosts')
        $plan.Missing.Count | Should-Be 0
    }

    It 'matches keep names in another case and uses the names the CLI listed' {
        $plan = Get-PowerToysModulePlan -State (Get-SampleState) -Keep @('awake', 'FANCYZONES', 'hosts')
        @($plan.Disable) | Should-BeCollection @('ColorPicker', 'Peek')
        @($plan.Enable) | Should-BeCollection @('FancyZones', 'Hosts')
        $plan.Missing.Count | Should-Be 0
    }

    It 'reports a keep name the state does not list as missing' {
        $state = Get-SampleState
        $state.Remove('Hosts')
        $plan = Get-PowerToysModulePlan -State $state -Keep $script:Keep
        @($plan.Missing) | Should-BeCollection @('Hosts')
    }
}

Describe 'Get-PowerToysModuleState' {
    BeforeEach {
        $script:Output = @()
        $script:ExitCode = 0
        $script:Throw = $false
        Mock -ModuleName PowerToys Invoke-Native {
            if ($script:Throw) { throw 'PowerToys.Settings.CLI.exe exited with code 1.' }
            [pscustomobject]@{ ExitCode = $script:ExitCode; Output = [string[]]$script:Output }
        }
    }

    It 'reads list --json into a hashtable of booleans' {
        $script:Output = @('{', '  "Awake": true,', '  "FancyZones": false', '}')
        $state = InModuleScope PowerToys -Parameters @{ Cli = $script:Cli } { param($Cli) Get-PowerToysModuleState -CliPath $Cli }
        ($state -is [hashtable]) | Should-BeTrue
        $state.Count | Should-Be 2
        ($state['Awake'] -is [bool]) | Should-BeTrue
        $state['Awake'] | Should-BeTrue
        $state['FancyZones'] | Should-BeFalse
        Should-Invoke -ModuleName PowerToys -CommandName Invoke-Native -Times 1 -Exactly -ParameterFilter { $FilePath -eq $script:Cli -and ($ArgumentList -join ' ') -eq 'list --json' }
    }

    It 'throws on empty output' {
        $script:Output = @()
        { InModuleScope PowerToys -Parameters @{ Cli = $script:Cli } { param($Cli) Get-PowerToysModuleState -CliPath $Cli } } | Should-Throw
    }

    It 'throws on JSON that is not an object' {
        $script:Output = @('[true, false]')
        { InModuleScope PowerToys -Parameters @{ Cli = $script:Cli } { param($Cli) Get-PowerToysModuleState -CliPath $Cli } } | Should-Throw
    }

    It 'throws on output that is not JSON' {
        $script:Output = @('Awake: enabled')
        { InModuleScope PowerToys -Parameters @{ Cli = $script:Cli } { param($Cli) Get-PowerToysModuleState -CliPath $Cli } } | Should-Throw
    }

    It 'throws on a value that is not a boolean' {
        $script:Output = @('{"Awake": "yes", "FancyZones": false}')
        { InModuleScope PowerToys -Parameters @{ Cli = $script:Cli } { param($Cli) Get-PowerToysModuleState -CliPath $Cli } } | Should-Throw
    }

    It 'throws on a non-zero exit' {
        $script:Output = @('{"Awake": true}')
        $script:ExitCode = 1
        { InModuleScope PowerToys -Parameters @{ Cli = $script:Cli } { param($Cli) Get-PowerToysModuleState -CliPath $Cli } } | Should-Throw
    }

    It 'lets a failing Settings CLI call throw' {
        $script:Throw = $true
        { InModuleScope PowerToys -Parameters @{ Cli = $script:Cli } { param($Cli) Get-PowerToysModuleState -CliPath $Cli } } | Should-Throw -ExceptionMessage '*exited with code 1*'
    }
}

Describe 'Get-PowerToysCliPath and Get-PowerToysExePath' {
    BeforeEach {
        $script:SavedLocal = $env:LOCALAPPDATA
        $script:SavedProgramFiles = $env:ProgramFiles
        $script:Base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:LOCALAPPDATA = Join-Path $script:Base 'local'
        $env:ProgramFiles = Join-Path $script:Base 'programs'
        $script:UserCli = Join-Path -Path $env:LOCALAPPDATA -ChildPath 'PowerToys' -AdditionalChildPath 'bin', 'PowerToys.Settings.CLI.exe'
        $script:MachineCli = Join-Path -Path $env:ProgramFiles -ChildPath 'PowerToys' -AdditionalChildPath 'bin', 'PowerToys.Settings.CLI.exe'
        function script:Add-FakeFile {
            param([string]$Path)
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force
            Set-Content -LiteralPath $Path -Value 'fake'
        }
    }
    AfterEach {
        $env:LOCALAPPDATA = $script:SavedLocal
        $env:ProgramFiles = $script:SavedProgramFiles
    }

    It 'finds the per-user install' {
        Add-FakeFile -Path $script:UserCli
        InModuleScope PowerToys { Get-PowerToysCliPath } | Should-Be $script:UserCli
    }

    It 'finds the machine-wide install' {
        Add-FakeFile -Path $script:MachineCli
        InModuleScope PowerToys { Get-PowerToysCliPath } | Should-Be $script:MachineCli
    }

    It 'prefers the per-user install over the machine-wide one' {
        Add-FakeFile -Path $script:UserCli
        Add-FakeFile -Path $script:MachineCli
        InModuleScope PowerToys { Get-PowerToysCliPath } | Should-Be $script:UserCli
    }

    It 'returns null when PowerToys is not installed' {
        InModuleScope PowerToys { Get-PowerToysCliPath } | Should-BeNull
    }

    It 'finds PowerToys.exe in the folder above bin' {
        Add-FakeFile -Path $script:UserCli
        $exe = Join-Path -Path $env:LOCALAPPDATA -ChildPath 'PowerToys' -AdditionalChildPath 'PowerToys.exe'
        Add-FakeFile -Path $exe
        InModuleScope PowerToys { Get-PowerToysExePath } | Should-Be $exe
    }

    It 'returns null for PowerToys.exe when it is absent' {
        Add-FakeFile -Path $script:UserCli
        InModuleScope PowerToys { Get-PowerToysExePath } | Should-BeNull
    }
}

Describe 'Stop-PowerToysForSettings' {
    BeforeEach {
        $script:Seen = 0
        $script:RunningFor = 0
        $script:Closed = 0
        $script:Runner = [pscustomobject]@{ Id = 4242 }
        $script:Runner | Add-Member -MemberType ScriptMethod -Name CloseMainWindow -Value { $script:Closed++; $true }
        # The first call is the "is it running" check; each later one is a poll.
        Mock -ModuleName PowerToys Get-PowerToysProcess {
            $script:Seen++
            if ($script:Seen -le $script:RunningFor) { $script:Runner }
        }
        Mock -ModuleName PowerToys Stop-Process { }
        Mock -ModuleName PowerToys Start-Sleep { }
    }

    It 'returns false and stops nothing when PowerToys is not running' {
        InModuleScope PowerToys { Stop-PowerToysForSettings -TimeoutSeconds 1 } | Should-BeFalse
        $script:Closed | Should-Be 0
        Should-NotInvoke -ModuleName PowerToys -CommandName Stop-Process
    }

    It 'returns true when PowerToys closes on request' {
        $script:RunningFor = 1
        InModuleScope PowerToys { Stop-PowerToysForSettings -TimeoutSeconds 1 } | Should-BeTrue
        $script:Closed | Should-Be 1
        Should-NotInvoke -ModuleName PowerToys -CommandName Stop-Process
    }

    It 'stops PowerToys once when it ignores the close request, then returns true' {
        # TimeoutSeconds 1 is four polls; Stop-Process follows the second.
        $script:RunningFor = 3
        InModuleScope PowerToys { Stop-PowerToysForSettings -TimeoutSeconds 1 } | Should-BeTrue
        Should-Invoke -ModuleName PowerToys -CommandName Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -contains 4242 }
    }

    It 'throws when PowerToys is still running after the timeout' {
        $script:RunningFor = 1000
        { InModuleScope PowerToys { Stop-PowerToysForSettings -TimeoutSeconds 1 } } | Should-Throw -ExceptionMessage '*still running*'
        Should-Invoke -ModuleName PowerToys -CommandName Stop-Process -Times 1 -Exactly
    }
}

Describe 'Get-PowerToysDiagnosticData' {
    BeforeEach {
        $script:Key = [pscustomobject]@{ Names = @('AllowDataDiagnostics'); Kind = [Microsoft.Win32.RegistryValueKind]::DWord; Raw = [object]1 }
        $script:Key | Add-Member -MemberType ScriptMethod -Name GetValueNames -Value { , [string[]]$this.Names }
        $script:Key | Add-Member -MemberType ScriptMethod -Name GetValueKind -Value { param($Name) $this.Kind }
        $script:Key | Add-Member -MemberType ScriptMethod -Name GetValue -Value { param($Name) $this.Raw }
        Mock -ModuleName PowerToys Get-Item { $script:Key }
    }

    It 'reads a present DWord value with its kind' {
        $data = InModuleScope PowerToys { Get-PowerToysDiagnosticData }
        $data.Present | Should-BeTrue
        $data.Value | Should-Be ([long]1)
        $data.Kind | Should-Be ([Microsoft.Win32.RegistryValueKind]::DWord)
    }

    It 'reports absent when the key does not exist' {
        $script:Key = $null
        (InModuleScope PowerToys { Get-PowerToysDiagnosticData }).Present | Should-BeFalse
    }

    It 'reports absent when the key has no such value' {
        $script:Key.Names = @('Other')
        (InModuleScope PowerToys { Get-PowerToysDiagnosticData }).Present | Should-BeFalse
    }

    It 'throws on a value kind it does not interpret' {
        $script:Key.Kind = [Microsoft.Win32.RegistryValueKind]::Binary
        { InModuleScope PowerToys { Get-PowerToysDiagnosticData } } | Should-Throw
    }
}

Describe 'Disable-PowerToysDiagnosticData' {
    BeforeEach {
        $script:Data = @{ Present = $false; Value = [long]0; Kind = [Microsoft.Win32.RegistryValueKind]::Unknown }
        Mock -ModuleName PowerToys Get-PowerToysDiagnosticData { $script:Data }
        Mock -ModuleName PowerToys Set-ItemProperty { }
        Mock -ModuleName PowerToys New-ItemProperty { }
        Mock -ModuleName PowerToys New-Item { }
    }

    It 'writes 0 as a DWord over a DWord 1' {
        $script:Data = @{ Present = $true; Value = [long]1; Kind = [Microsoft.Win32.RegistryValueKind]::DWord }
        InModuleScope PowerToys { Disable-PowerToysDiagnosticData } | Should-BeTrue
        Should-Invoke -ModuleName PowerToys -CommandName Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
            ($LiteralPath -join '') -eq $script:DiagnosticKey -and $Name -eq 'AllowDataDiagnostics' -and $Value -eq 0 -and $Type -eq [Microsoft.Win32.RegistryValueKind]::DWord
        }
    }

    It 'writes 0 as a QWord over a QWord 1' {
        $script:Data = @{ Present = $true; Value = [long]1; Kind = [Microsoft.Win32.RegistryValueKind]::QWord }
        InModuleScope PowerToys { Disable-PowerToysDiagnosticData } | Should-BeTrue
        Should-Invoke -ModuleName PowerToys -CommandName Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
            ($LiteralPath -join '') -eq $script:DiagnosticKey -and $Name -eq 'AllowDataDiagnostics' -and $Value -eq 0 -and $Type -eq [Microsoft.Win32.RegistryValueKind]::QWord
        }
    }

    It 'neither writes nor creates the value when it is absent' {
        InModuleScope PowerToys { Disable-PowerToysDiagnosticData } | Should-BeFalse
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-ItemProperty
        Should-NotInvoke -ModuleName PowerToys -CommandName New-ItemProperty
        Should-NotInvoke -ModuleName PowerToys -CommandName New-Item
    }

    It 'leaves a value that is already 0 alone' {
        $script:Data = @{ Present = $true; Value = [long]0; Kind = [Microsoft.Win32.RegistryValueKind]::DWord }
        InModuleScope PowerToys { Disable-PowerToysDiagnosticData } | Should-BeFalse
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-ItemProperty
    }
}

Describe 'Initialize-PowerToys' {
    BeforeEach {
        $script:Recorded = $null
        $script:CliFound = $script:Cli
        $script:ModuleState = Get-SampleState
        $script:FailOn = ''
        $script:WasRunning = $true
        $script:StopThrows = $false
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:SettingsDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:SettingsDir
        $script:SettingsFile = Join-Path $script:SettingsDir 'settings.json'
        Set-Content -LiteralPath $script:SettingsFile -Value '{"enabled":{"Awake":true}}'
        $script:Original = Get-Content -LiteralPath $script:SettingsFile -Raw

        Mock -ModuleName PowerToys Get-SetupSetting { $script:Recorded }
        Mock -ModuleName PowerToys Set-SetupSetting { }
        Mock -ModuleName PowerToys Get-PowerToysCliPath { $script:CliFound }
        Mock -ModuleName PowerToys Get-PowerToysExePath { $script:Exe }
        Mock -ModuleName PowerToys Get-PowerToysSettingsPath { $script:SettingsFile }
        Mock -ModuleName PowerToys Invoke-Native {
            $line = $ArgumentList -join ' '
            $script:Calls.Add($line)
            if ($line -eq $script:FailOn) { throw "$FilePath exited with code 1." }
            if ($line -eq 'list --json') { return [pscustomobject]@{ ExitCode = 0; Output = [string[]]@(ConvertTo-Json -InputObject $script:ModuleState -Compress) } }
            [pscustomobject]@{ ExitCode = 0; Output = [string[]]@() }
        }
        Mock -ModuleName PowerToys Stop-PowerToysForSettings {
            if ($script:StopThrows) { throw 'PowerToys is still running 20 seconds after it was asked to close.' }
            $script:WasRunning
        }
        Mock -ModuleName PowerToys Get-PowerToysProcess { }
        Mock -ModuleName PowerToys Start-Process { }
        Mock -ModuleName PowerToys Get-PowerToysDiagnosticData { @{ Present = $false; Value = [long]0; Kind = [Microsoft.Win32.RegistryValueKind]::Unknown } }
        Mock -ModuleName PowerToys Disable-PowerToysDiagnosticData { $false }
        Mock -ModuleName PowerToys Set-ItemProperty { }
        Mock -ModuleName PowerToys Write-Info { }
        Mock -ModuleName PowerToys Write-Ok { }
        Mock -ModuleName PowerToys Write-Warn { }
        function script:Get-Backup { @(Get-ChildItem -LiteralPath $script:SettingsDir -Filter 'settings.json.backup.*') }
    }

    It 'returns already-done when the state file records it, and calls nothing else' {
        $script:Recorded = 'true'
        Initialize-PowerToys | Should-Be 'already-done'
        Should-Invoke -ModuleName PowerToys -CommandName Get-SetupSetting -Times 1 -Exactly -ParameterFilter { $Name -eq 'powertoysSeeded' }
        Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysCliPath
        Should-NotInvoke -ModuleName PowerToys -CommandName Invoke-Native
        Should-NotInvoke -ModuleName PowerToys -CommandName Stop-PowerToysForSettings
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
        @(Get-Backup).Count | Should-Be 0
    }

    It 'returns not-installed when the Settings CLI is not found' {
        $script:CliFound = $null
        Initialize-PowerToys | Should-Be 'not-installed'
        Should-NotInvoke -ModuleName PowerToys -CommandName Invoke-Native
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
    }

    It 'returns failed and records nothing when list fails' {
        $script:FailOn = 'list --json'
        Initialize-PowerToys | Should-Be 'failed'
        Should-NotInvoke -ModuleName PowerToys -CommandName Stop-PowerToysForSettings
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
        Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly
    }

    It 'changes nothing and records nothing when a keep name is missing' {
        $script:ModuleState.Remove('Hosts')
        Initialize-PowerToys | Should-Be 'missing-modules'
        @($script:Calls) | Should-BeCollection @('list --json')
        Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter {
            $Message -eq 'PowerToys does not list Hosts; left unchanged. Its modules: Awake, ColorPicker, FancyZones, Peek, PowerLauncher'
        }
        Should-NotInvoke -ModuleName PowerToys -CommandName Stop-PowerToysForSettings
        Should-NotInvoke -ModuleName PowerToys -CommandName Disable-PowerToysDiagnosticData
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
        @(Get-Backup).Count | Should-Be 0
    }

    It 'sets PowerToys up when it was running: backup, close, exact CLI calls, restart, record' {
        Initialize-PowerToys | Should-Be 'seeded'
        $backups = @(Get-Backup)
        $backups.Count | Should-Be 1
        $backups[0].Name | Should-MatchString '^settings\.json\.backup\.\d{8}T\d{6}Z$'
        (Get-Content -LiteralPath $backups[0].FullName -Raw) | Should-Be $script:Original
        Should-Invoke -ModuleName PowerToys -CommandName Stop-PowerToysForSettings -Times 1 -Exactly
        @($script:Calls) | Should-BeCollection @('list --json', 'disable ColorPicker', 'disable Peek', 'enable FancyZones', 'enable Hosts')
        Should-Invoke -ModuleName PowerToys -CommandName Invoke-Native -Times 5 -Exactly -ParameterFilter { $FilePath -eq $script:Cli }
        Should-Invoke -ModuleName PowerToys -CommandName Disable-PowerToysDiagnosticData -Times 1 -Exactly
        Should-Invoke -ModuleName PowerToys -CommandName Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -eq $script:Exe }
        Should-Invoke -ModuleName PowerToys -CommandName Set-SetupSetting -Times 1 -Exactly -ParameterFilter { $Name -eq 'powertoysSeeded' -and $Value -eq 'true' }
        Should-Invoke -ModuleName PowerToys -CommandName Set-SetupSetting -Times 1 -Exactly
        Should-Invoke -ModuleName PowerToys -CommandName Write-Ok -Times 1 -Exactly -ParameterFilter {
            $Message -eq 'PowerToys set up: Awake, Hosts File Editor and FancyZones on, other utilities off, diagnostic data off. Later changes are yours.'
        }
        Should-NotInvoke -ModuleName PowerToys -CommandName Write-Warn
    }

    It 'does not start PowerToys afterwards when it was not running, and skips the backup without a settings file' {
        $script:WasRunning = $false
        Remove-Item -LiteralPath $script:SettingsFile
        Initialize-PowerToys | Should-Be 'seeded'
        @(Get-Backup).Count | Should-Be 0
        Should-NotInvoke -ModuleName PowerToys -CommandName Start-Process
        Should-Invoke -ModuleName PowerToys -CommandName Set-SetupSetting -Times 1 -Exactly -ParameterFilter { $Name -eq 'powertoysSeeded' -and $Value -eq 'true' }
    }

    It 'returns failed without enabling, disabling, starting or recording when PowerToys will not close' {
        $script:StopThrows = $true
        Initialize-PowerToys | Should-Be 'failed'
        @($script:Calls) | Should-BeCollection @('list --json')
        Should-NotInvoke -ModuleName PowerToys -CommandName Start-Process
        Should-NotInvoke -ModuleName PowerToys -CommandName Disable-PowerToysDiagnosticData
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
        Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly
    }

    It 'stops at the first failing CLI call, restarts PowerToys and records nothing' {
        $script:FailOn = 'disable Peek'
        Initialize-PowerToys | Should-Be 'failed'
        @($script:Calls) | Should-BeCollection @('list --json', 'disable ColorPicker', 'disable Peek')
        Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter {
            $Message -eq 'PowerToys: could not disable Peek; nothing recorded, the next setup run retries.'
        }
        Should-Invoke -ModuleName PowerToys -CommandName Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -eq $script:Exe }
        Should-NotInvoke -ModuleName PowerToys -CommandName Disable-PowerToysDiagnosticData
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
    }

    It '-Plan calls neither the CLI, the process nor the registry' {
        $null = Initialize-PowerToys -Plan
        Should-NotInvoke -ModuleName PowerToys -CommandName Invoke-Native
        Should-NotInvoke -ModuleName PowerToys -CommandName Stop-PowerToysForSettings
        Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysProcess
        Should-NotInvoke -ModuleName PowerToys -CommandName Start-Process
        Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysDiagnosticData
        Should-NotInvoke -ModuleName PowerToys -CommandName Disable-PowerToysDiagnosticData
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-ItemProperty
        Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
        Should-Invoke -ModuleName PowerToys -CommandName Write-Info
        @(Get-Backup).Count | Should-Be 0
    }
}
