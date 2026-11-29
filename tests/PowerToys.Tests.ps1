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
        $script:Throw = $false
        Mock -ModuleName PowerToys Invoke-Native {
            if ($script:Throw) { throw 'PowerToys.Settings.CLI.exe exited with code 1.' }
            [pscustomobject]@{ ExitCode = 0; Output = [string[]]$script:Output }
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
        $script:UserExe = Join-Path -Path $env:LOCALAPPDATA -ChildPath 'PowerToys' -AdditionalChildPath 'PowerToys.exe'
        $script:MachineExe = Join-Path -Path $env:ProgramFiles -ChildPath 'PowerToys' -AdditionalChildPath 'PowerToys.exe'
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

    It 'prefers the CLI in the install folder that holds PowerToys.exe' {
        Add-FakeFile -Path $script:UserCli
        Add-FakeFile -Path $script:MachineCli
        Add-FakeFile -Path $script:MachineExe
        InModuleScope PowerToys { Get-PowerToysCliPath } | Should-Be $script:MachineCli
    }

    It 'finds PowerToys.exe in the per-user install folder' {
        Add-FakeFile -Path $script:UserExe
        Add-FakeFile -Path $script:MachineExe
        InModuleScope PowerToys { Get-PowerToysExePath } | Should-Be $script:UserExe
    }

    It 'finds PowerToys.exe in the machine-wide install folder' {
        Add-FakeFile -Path $script:MachineExe
        InModuleScope PowerToys { Get-PowerToysExePath } | Should-Be $script:MachineExe
    }

    It 'returns null for PowerToys.exe when no install folder holds it, even with a CLI' {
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
        $script:CloseResult = $true
        $script:Runner | Add-Member -MemberType ScriptMethod -Name CloseMainWindow -Value { $script:Closed++; $script:CloseResult }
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

    It 'goes straight to Stop-Process, with no half-bound wait, when there is no window to close' {
        # The runner's only window is hidden, so CloseMainWindow returns false.
        $script:CloseResult = $false
        $script:RunningFor = 1
        InModuleScope PowerToys { Stop-PowerToysForSettings -TimeoutSeconds 1 } | Should-BeTrue
        $script:Closed | Should-Be 1
        Should-Invoke -ModuleName PowerToys -CommandName Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -contains 4242 }
        Should-Invoke -ModuleName PowerToys -CommandName Start-Sleep -Times 1 -Exactly
    }

    It 'returns true when PowerToys exits just after the last poll' {
        # The initial check and all four polls see it; the final look does not.
        $script:RunningFor = 5
        InModuleScope PowerToys { Stop-PowerToysForSettings -TimeoutSeconds 1 } | Should-BeTrue
        Should-Invoke -ModuleName PowerToys -CommandName Stop-Process -Times 1 -Exactly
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
            ($LiteralPath -join '') -eq $script:DiagnosticKey -and $Name -eq 'AllowDataDiagnostics' -and $Value -is [int] -and $Value -eq 0 -and $Type -eq [Microsoft.Win32.RegistryValueKind]::DWord
        }
    }

    It 'writes 0 as a QWord over a QWord 1' {
        $script:Data = @{ Present = $true; Value = [long]1; Kind = [Microsoft.Win32.RegistryValueKind]::QWord }
        InModuleScope PowerToys { Disable-PowerToysDiagnosticData } | Should-BeTrue
        Should-Invoke -ModuleName PowerToys -CommandName Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
            ($LiteralPath -join '') -eq $script:DiagnosticKey -and $Name -eq 'AllowDataDiagnostics' -and $Value -is [long] -and $Value -eq 0 -and $Type -eq [Microsoft.Win32.RegistryValueKind]::QWord
        }
    }

    It 'writes the string 0 as a String over a String 1' {
        $script:Data = @{ Present = $true; Value = [long]1; Kind = [Microsoft.Win32.RegistryValueKind]::String }
        InModuleScope PowerToys { Disable-PowerToysDiagnosticData } | Should-BeTrue
        Should-Invoke -ModuleName PowerToys -CommandName Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
            ($LiteralPath -join '') -eq $script:DiagnosticKey -and $Name -eq 'AllowDataDiagnostics' -and $Value -is [string] -and $Value -eq '0' -and $Type -eq [Microsoft.Win32.RegistryValueKind]::String
        }
    }

    It 'uses the data it is given instead of reading the registry again' {
        InModuleScope PowerToys {
            Disable-PowerToysDiagnosticData -Data @{ Present = $true; Value = [long]1; Kind = [Microsoft.Win32.RegistryValueKind]::DWord }
        } | Should-BeTrue
        Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysDiagnosticData
        Should-Invoke -ModuleName PowerToys -CommandName Set-ItemProperty -Times 1 -Exactly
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
        $script:StateThrows = $false
        $script:CliFound = $script:Cli
        $script:ExeFound = $script:Exe
        $script:ModuleState = Get-SampleState
        $script:FailOn = ''
        $script:Diagnostic = @{ Present = $false; Value = [long]0; Kind = [Microsoft.Win32.RegistryValueKind]::Unknown }
        $script:DiagReadThrows = $false
        $script:DiagWriteThrows = $false
        $script:StartThrows = $false
        $script:RecordThrows = $false
        # Every step, in the order it happened.
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:SettingsDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:SettingsDir
        $script:SettingsFile = Join-Path $script:SettingsDir 'settings.json'
        Set-Content -LiteralPath $script:SettingsFile -Value '{"enabled":{"Awake":true}}'
        $script:Original = Get-Content -LiteralPath $script:SettingsFile -Raw

        Mock -ModuleName PowerToys Get-SetupSetting {
            if ($script:StateThrows) { throw 'State file is not valid JSON.' }
            $script:Recorded
        }
        Mock -ModuleName PowerToys Set-SetupSetting {
            $script:Calls.Add('record')
            if ($script:RecordThrows) { throw 'The state file is locked.' }
        }
        Mock -ModuleName PowerToys Get-PowerToysCliPath { $script:CliFound }
        Mock -ModuleName PowerToys Get-PowerToysExePath { $script:ExeFound }
        Mock -ModuleName PowerToys Get-PowerToysSettingsPath { $script:SettingsFile }
        Mock -ModuleName PowerToys Copy-Item {
            $script:Calls.Add('backup')
            Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination
        }
        Mock -ModuleName PowerToys Invoke-Native {
            $line = $ArgumentList -join ' '
            $script:Calls.Add($line)
            if ($line -eq $script:FailOn) { throw "$FilePath exited with code 1." }
            if ($line -eq 'list --json') { return [pscustomobject]@{ ExitCode = 0; Output = [string[]]@(ConvertTo-Json -InputObject $script:ModuleState -Compress) } }
            [pscustomobject]@{ ExitCode = 0; Output = [string[]]@() }
        }
        Mock -ModuleName PowerToys Get-PowerToysDiagnosticData {
            $script:Calls.Add('read diagnostic')
            if ($script:DiagReadThrows) { throw 'PowerToys diagnostic data has the value kind Binary; left unchanged.' }
            $script:Diagnostic
        }
        Mock -ModuleName PowerToys Disable-PowerToysDiagnosticData {
            $script:Calls.Add('write diagnostic')
            if ($script:DiagWriteThrows) { throw 'Requested registry access is not allowed.' }
            $false
        }
        Mock -ModuleName PowerToys Start-Process {
            $script:Calls.Add('start')
            if ($script:StartThrows) { throw 'The system cannot find the file specified.' }
        }
        Mock -ModuleName PowerToys Set-ItemProperty { }
        Mock -ModuleName PowerToys Write-Info { }
        Mock -ModuleName PowerToys Write-Ok { }
        Mock -ModuleName PowerToys Write-Warn { }
        function script:Get-Backup { @(Get-ChildItem -LiteralPath $script:SettingsDir -Filter 'settings.json.backup.*') }
    }

    Context 'with the close mocked' {
        BeforeEach {
            $script:WasRunning = $true
            $script:StopThrows = $false
            Mock -ModuleName PowerToys Stop-PowerToysForSettings {
                $script:Calls.Add('close')
                if ($script:StopThrows) { throw 'PowerToys is still running 20 seconds after it was asked to close.' }
                $script:WasRunning
            }
            Mock -ModuleName PowerToys Get-PowerToysProcess { }
        }

        It 'returns already-done when the state file records it, and calls nothing else' {
            $script:Recorded = 'true'
            Initialize-PowerToys | Should-Be 'already-done'
            Should-Invoke -ModuleName PowerToys -CommandName Get-SetupSetting -Times 1 -Exactly -ParameterFilter { $Name -eq 'powertoysSeeded' }
            Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysCliPath
            @($script:Calls).Count | Should-Be 0
            @(Get-Backup).Count | Should-Be 0
        }

        It 'returns failed with nothing changed when the state file cannot be read' {
            $script:StateThrows = $true
            Initialize-PowerToys | Should-Be 'failed'
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*State file is not valid JSON*' }
            Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysCliPath
            @($script:Calls).Count | Should-Be 0
        }

        It '-Plan returns planned and calls neither the CLI, the process nor the registry' {
            Initialize-PowerToys -Plan | Should-Be 'planned'
            @($script:Calls).Count | Should-Be 0
            Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysCliPath
            Should-NotInvoke -ModuleName PowerToys -CommandName Get-PowerToysProcess
            Should-NotInvoke -ModuleName PowerToys -CommandName Set-ItemProperty
            Should-Invoke -ModuleName PowerToys -CommandName Write-Info
            @(Get-Backup).Count | Should-Be 0
        }

        It 'returns not-installed when the Settings CLI is not found' {
            $script:CliFound = $null
            Initialize-PowerToys | Should-Be 'not-installed'
            @($script:Calls).Count | Should-Be 0
        }

        It 'returns failed with nothing changed when PowerToys.exe is not in an install folder' {
            $script:ExeFound = $null
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls).Count | Should-Be 0
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter {
                $Message -eq 'PowerToys.exe not found in its install folder; PowerToys left unchanged.'
            }
            @(Get-Backup).Count | Should-Be 0
        }

        It 'returns failed and records nothing when list fails' {
            $script:FailOn = 'list --json'
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls) | Should-BeCollection @('list --json')
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly
        }

        It 'changes nothing and records nothing when a keep name is missing' {
            $script:ModuleState.Remove('Hosts')
            Initialize-PowerToys | Should-Be 'missing-modules'
            @($script:Calls) | Should-BeCollection @('list --json')
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter {
                $Message -eq 'PowerToys does not list Hosts; left unchanged. Its modules: Awake, ColorPicker, FancyZones, Peek, PowerLauncher'
            }
            @(Get-Backup).Count | Should-Be 0
        }

        It 'returns failed with nothing changed when the diagnostic value cannot be interpreted' {
            $script:DiagReadThrows = $true
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls) | Should-BeCollection @('list --json', 'read diagnostic')
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*value kind Binary*' }
            @(Get-Backup).Count | Should-Be 0
        }

        It 'sets PowerToys up when it was running, every step in order' {
            Initialize-PowerToys | Should-Be 'seeded'
            @($script:Calls) | Should-BeCollection @(
                'list --json', 'read diagnostic', 'write diagnostic', 'backup', 'close',
                'disable ColorPicker', 'disable Peek', 'enable FancyZones', 'enable Hosts',
                'start', 'record'
            )
            # Should-BeCollection ignores order; the diagnostic write must come before the first backup, close or CLI change.
            (@($script:Calls) -join '|') | Should-Be 'list --json|read diagnostic|write diagnostic|backup|close|disable ColorPicker|disable Peek|enable FancyZones|enable Hosts|start|record'
            $backups = @(Get-Backup)
            $backups.Count | Should-Be 1
            $backups[0].Name | Should-MatchString '^settings\.json\.backup\.\d{8}T\d{6}Z$'
            (Get-Content -LiteralPath $backups[0].FullName -Raw) | Should-Be $script:Original
            Should-Invoke -ModuleName PowerToys -CommandName Invoke-Native -Times 5 -Exactly -ParameterFilter { $FilePath -eq $script:Cli }
            Should-Invoke -ModuleName PowerToys -CommandName Disable-PowerToysDiagnosticData -Times 1 -Exactly -ParameterFilter { $null -ne $Data -and -not $Data.Present }
            Should-Invoke -ModuleName PowerToys -CommandName Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -eq $script:Exe }
            Should-Invoke -ModuleName PowerToys -CommandName Set-SetupSetting -Times 1 -Exactly -ParameterFilter { $Name -eq 'powertoysSeeded' -and $Value -eq 'true' }
            Should-Invoke -ModuleName PowerToys -CommandName Write-Ok -Times 1 -Exactly -ParameterFilter {
                $Message -eq 'PowerToys set up: Awake, Hosts File Editor and FancyZones on, other utilities off, diagnostic data off. Later changes are yours.'
            }
            Should-NotInvoke -ModuleName PowerToys -CommandName Write-Warn
        }

        It 'does not start PowerToys afterwards when it was not running, and skips the backup without a settings file' {
            $script:WasRunning = $false
            Remove-Item -LiteralPath $script:SettingsFile
            Initialize-PowerToys | Should-Be 'seeded'
            @($script:Calls) | Should-BeCollection @(
                'list --json', 'read diagnostic', 'write diagnostic', 'close',
                'disable ColorPicker', 'disable Peek', 'enable FancyZones', 'enable Hosts',
                'record'
            )
            @(Get-Backup).Count | Should-Be 0
        }

        It 'neither backs up nor closes PowerToys when no module needs a change' {
            $script:ModuleState = @{ Awake = $true; FancyZones = $true; Hosts = $true; ColorPicker = $false }
            Initialize-PowerToys | Should-Be 'seeded'
            @($script:Calls) | Should-BeCollection @('list --json', 'read diagnostic', 'write diagnostic', 'record')
            @(Get-Backup).Count | Should-Be 0
        }

        It 'returns failed without enabling, disabling, starting or recording when PowerToys will not close' {
            $script:StopThrows = $true
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls) | Should-BeCollection @('list --json', 'read diagnostic', 'write diagnostic', 'backup', 'close')
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly
        }

        It 'stops at the first failing CLI call, restarts PowerToys and records nothing' {
            $script:FailOn = 'disable Peek'
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls) | Should-BeCollection @('list --json', 'read diagnostic', 'write diagnostic', 'backup', 'close', 'disable ColorPicker', 'disable Peek', 'start')
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter {
                $Message -eq 'PowerToys: could not disable Peek; nothing recorded, the next setup run retries.'
            }
        }

        It 'returns failed before any backup or close when the diagnostic write fails' {
            $script:DiagWriteThrows = $true
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls) | Should-BeCollection @('list --json', 'read diagnostic', 'write diagnostic')
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*registry access is not allowed*' }
            @(Get-Backup).Count | Should-Be 0
        }

        It 'returns failed and records nothing when PowerToys cannot be started again' {
            $script:StartThrows = $true
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls)[-1] | Should-Be 'start'
            Should-NotInvoke -ModuleName PowerToys -CommandName Set-SetupSetting
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*could not be started again*' }
        }

        It 'returns failed when recording the result fails' {
            $script:RecordThrows = $true
            Initialize-PowerToys | Should-Be 'failed'
            @($script:Calls)[-1] | Should-Be 'record'
            Should-NotInvoke -ModuleName PowerToys -CommandName Write-Ok
            Should-Invoke -ModuleName PowerToys -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*recording it failed*' }
        }
    }

    Context 'with the real close' {
        BeforeEach {
            $script:Seen = 0
            $script:Runner = [pscustomobject]@{ Id = 4242 }
            $script:Runner | Add-Member -MemberType ScriptMethod -Name CloseMainWindow -Value { $true }
            Mock -ModuleName PowerToys Get-PowerToysProcess {
                $script:Seen++
                if ($script:Seen -le $script:RunningFor) { $script:Runner }
            }
            Mock -ModuleName PowerToys Stop-Process { }
            Mock -ModuleName PowerToys Start-Sleep { }
        }

        It 'treats a PowerToys that exits just after the last poll as closed, and starts it again' {
            # The default bound is 80 polls: the initial check and every poll see it, the final look does not.
            $script:RunningFor = 81
            Initialize-PowerToys | Should-Be 'seeded'
            Should-Invoke -ModuleName PowerToys -CommandName Stop-Process -Times 1 -Exactly
            Should-Invoke -ModuleName PowerToys -CommandName Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -eq $script:Exe }
            @($script:Calls)[-1] | Should-Be 'record'
        }
    }
}

Describe 'Test-PowerToysDiagnosticDataOn' {
    BeforeEach {
        $script:Data = @{ Present = $true; Value = [long]1; Kind = [Microsoft.Win32.RegistryValueKind]::DWord }
        $script:ReadThrows = $false
        Mock -ModuleName PowerToys Get-PowerToysDiagnosticData {
            if ($script:ReadThrows) { throw 'unreadable' }
            $script:Data
        }
    }

    It 'is true for a non-zero value' {
        Test-PowerToysDiagnosticDataOn | Should-BeTrue
    }

    It 'is false for zero' {
        $script:Data.Value = [long]0
        Test-PowerToysDiagnosticDataOn | Should-BeFalse
    }

    It 'is false when absent' {
        $script:Data = @{ Present = $false; Value = [long]0; Kind = [Microsoft.Win32.RegistryValueKind]::Unknown }
        Test-PowerToysDiagnosticDataOn | Should-BeFalse
    }

    It 'is false, and does not throw, when the value is unreadable' {
        $script:ReadThrows = $true
        Test-PowerToysDiagnosticDataOn | Should-BeFalse
    }
}
