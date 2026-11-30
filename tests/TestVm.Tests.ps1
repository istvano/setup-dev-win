Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    # Pester's Mock needs each Hyper-V cmdlet to exist. Where the Hyper-V module is absent
    # (the CI runner), a global stub with the parameters TestVm uses stands in and throws if
    # it is ever reached unmocked. The root BeforeEach below mocks every Hyper-V cmdlet the
    # module can reach, so no test creates a VM, a disk or a switch.
    $stubs = @{
        'Get-VM' = { [CmdletBinding()] param([string[]]$Name) throw 'stub: mock Get-VM' }
        'New-VM' = { [CmdletBinding()] param([string]$Name, [string]$Path, [int16]$Generation, [int64]$MemoryStartupBytes, [string]$VHDPath, [string]$SwitchName, [string]$BootDevice) throw 'stub: mock New-VM' }
        'Set-VM' = { [CmdletBinding()] param([string[]]$Name, [int64]$ProcessorCount, [switch]$StaticMemory, [string]$CheckpointType) throw 'stub: mock Set-VM' }
        'Set-VMFirmware' = { [CmdletBinding()] param([string[]]$VMName, [string]$EnableSecureBoot, [string]$SecureBootTemplate) throw 'stub: mock Set-VMFirmware' }
        'Set-VMComPort' = { [CmdletBinding()] param([string[]]$VMName, [int]$Number, [string]$Path) throw 'stub: mock Set-VMComPort' }
        'Add-VMDvdDrive' = { [CmdletBinding()] param([string[]]$VMName, [int]$ControllerNumber, [int]$ControllerLocation, [string]$Path) throw 'stub: mock Add-VMDvdDrive' }
        'Set-VMDvdDrive' = { [CmdletBinding()] param([string[]]$VMName, [int]$ControllerNumber, [int]$ControllerLocation, [AllowNull()][AllowEmptyString()][string]$Path) throw 'stub: mock Set-VMDvdDrive' }
        'New-VHD' = { [CmdletBinding()] param([string[]]$Path, [string]$ParentPath, [switch]$Differencing) throw 'stub: mock New-VHD' }
        'Resize-VHD' = { [CmdletBinding()] param([string[]]$Path, [uint64]$SizeBytes) throw 'stub: mock Resize-VHD' }
        'Start-VM' = { [CmdletBinding()] param([string[]]$Name) throw 'stub: mock Start-VM' }
        'Stop-VM' = { [CmdletBinding()] param([string[]]$Name, [switch]$TurnOff, [switch]$Confirm) throw 'stub: mock Stop-VM' }
        'Remove-VM' = { [CmdletBinding()] param([string[]]$Name, [switch]$Force, [switch]$Confirm) throw 'stub: mock Remove-VM' }
        'Get-VMSwitch' = { [CmdletBinding()] param([string[]]$Name, [string]$Id) throw 'stub: mock Get-VMSwitch' }
        'Get-VMHardDiskDrive' = { [CmdletBinding()] param([string[]]$VMName) throw 'stub: mock Get-VMHardDiskDrive' }
        'Get-VHD' = { [CmdletBinding()] param([string[]]$Path) throw 'stub: mock Get-VHD' }
        'Get-VMNetworkAdapter' = { [CmdletBinding()] param([string[]]$VMName) throw 'stub: mock Get-VMNetworkAdapter' }
    }
    foreach ($command in $stubs.Keys) {
        if (-not (Get-Command -Name $command -ErrorAction SilentlyContinue)) {
            Set-Item -Path "Function:\global:$command" -Value $stubs[$command]
        }
    }
    Import-Module (Join-Path $script:Root 'script/lib/TestVm.psm1') -Force

    $script:Name = 'setup-dev-test-20261130-101500'
    $script:Key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFixtureNotARealKeyxxxxxxxxxxxxxxxxxxxxxxxx setup-dev-test'
    $script:HyperVWrites = @('New-VM', 'Set-VM', 'Set-VMFirmware', 'Set-VMComPort', 'Add-VMDvdDrive', 'Set-VMDvdDrive', 'New-VHD', 'Resize-VHD', 'Start-VM', 'Stop-VM', 'Remove-VM')
    # 192.0.2.0/24 is TEST-NET-1 (RFC 5737): documentation only, never a real host.
    $script:PassText = "[    0.000000] Linux version 7.0.0`r`n`e[0;32m[  OK  ]`e[0m Started cloud-init.`r`nprogress 10%`rprogress 100%`r`n[   42.1] setup-dev-test-install: ip=192.0.2.10`r`nsetup-dev-test-install: ref=0123456789abcdef0123456789abcdef01234567`r`n== bootstrap`r`n`e[0m[ 1200.5] setup-dev-test-install: PASS`e[K`r`n"
    $script:FailVerifyText = "setup-dev-test-install: ip=192.0.2.10`nsetup-dev-test-install: ref=0123456`n== verify`nsetup-dev-test-install: FAIL (verify)`n"
    function script:New-Dir { Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')) }
}

Describe 'TestVm' {
    BeforeEach {
        foreach ($command in $script:HyperVWrites) {
            Mock -ModuleName TestVm -CommandName $command -MockWith { }
        }
        Mock -ModuleName TestVm Get-VM { }
        Mock -ModuleName TestVm Get-VMSwitch { [pscustomobject]@{ Name = 'Default Switch' } }
        Mock -ModuleName TestVm Get-VMHardDiskDrive { }
        Mock -ModuleName TestVm Get-VHD { }
        # Hyper-V reports the MAC as 12 hex digits without separators.
        Mock -ModuleName TestVm Get-VMNetworkAdapter { [pscustomobject]@{ MacAddress = '00155D0A1B2C' } }
        Mock -ModuleName TestVm Start-Sleep { }
        Mock -ModuleName TestVm Write-Info { }
        Mock -ModuleName TestVm Write-Ok { }
        Mock -ModuleName TestVm Write-Warn { }
    }

    Describe 'Test-TestVmName' {
        It 'accepts setup-dev-test-yyyyMMdd-HHmmss' {
            Test-TestVmName -Name 'setup-dev-test-20261130-101500' | Should -BeTrue
        }
        It 'refuses <_>' -ForEach @('prod', 'setup-dev-test-old', 'setup-dev-test-20261130-101500x', "setup-dev-test-20261130-101500`n", 'Setup-Dev-Test-20261130-101500', 'setup-dev-test-20261130-1015', 'xsetup-dev-test-20261130-101500', '') {
            Test-TestVmName -Name $_ | Should -BeFalse
        }
        It 'refuses digits outside 0-9 (\d would match them)' {
            $arabicIndic = ([string][char]0x0662) * 8
            Test-TestVmName -Name "setup-dev-test-$arabicIndic-101500" | Should -BeFalse
        }
    }

    Describe 'New-TestVmName' {
        It 'is setup-dev-test- and the local time as yyyyMMdd-HHmmss' {
            Mock -ModuleName TestVm Get-Date { [datetime]::new(2026, 11, 30, 10, 15, 0) }
            New-TestVmName | Should -BeExactly 'setup-dev-test-20261130-101500'
        }
    }

    Describe 'Assert-TestVmPrerequisite' {
        BeforeEach {
            Mock -ModuleName TestVm Test-TestVmHyperV { $true }
            Mock -ModuleName TestVm Test-IsElevated { $false }
            Mock -ModuleName TestVm Get-TestVmTokenGroupSid { @('S-1-5-32-545', 'S-1-5-32-578') }
            Mock -ModuleName TestVm Test-HyperVAdminMember { $true }
            Mock -ModuleName TestVm Test-TestVmDrive { $true }
            Mock -ModuleName TestVm Get-QemuImgPath { 'C:\fake\qemu-img.exe' }
            Mock -ModuleName TestVm Get-TestVmSshKeygenPath { 'C:\fake\ssh-keygen.exe' }
            Mock -ModuleName TestVm Get-SetupSetting { 'core,dev' }
        }

        It 'passes when every prerequisite is met, finding the Default Switch by its fixed Id' {
            { Assert-TestVmPrerequisite -VmRoot 'Q:\Hyper-V\setup-dev-test' } | Should -Not -Throw
            Should -Invoke -ModuleName TestVm Get-VMSwitch -Times 1 -Exactly -ParameterFilter { "$Id" -eq 'c08cb7b8-9b3c-408e-8e30-5e16a3aeb444' }
        }
        It 'passes an elevated session without the group in its token' {
            Mock -ModuleName TestVm Test-IsElevated { $true }
            Mock -ModuleName TestVm Get-TestVmTokenGroupSid { @('S-1-5-32-545') }
            { Assert-TestVmPrerequisite -VmRoot 'Q:\Hyper-V\setup-dev-test' } | Should -Not -Throw
        }
        It 'reads the group from the token by SID: a member whose token lacks it is told to sign out' {
            Mock -ModuleName TestVm Get-TestVmTokenGroupSid { @('S-1-5-32-545') }
            { Assert-TestVmPrerequisite -VmRoot 'Q:\Hyper-V\setup-dev-test' } | Should -Throw '*sign out and back in so the Hyper-V Administrators membership takes effect*'
        }
        It 'refuses a user who is neither elevated nor a member, naming the lab profile' {
            Mock -ModuleName TestVm Get-TestVmTokenGroupSid { @('S-1-5-32-545') }
            Mock -ModuleName TestVm Test-HyperVAdminMember { $false }
            { Assert-TestVmPrerequisite -VmRoot 'Q:\Hyper-V\setup-dev-test' } | Should -Throw '*neither elevated nor in Hyper-V Administrators (S-1-5-32-578)*-Stage features -Profiles core,dev,lab*sign out*'
        }
        It 'suggests the recorded profiles with lab added once' {
            Mock -ModuleName TestVm Test-TestVmHyperV { $false }
            Mock -ModuleName TestVm Get-SetupSetting { 'core,lab' }
            $message = try { Assert-TestVmPrerequisite -VmRoot 'Q:\x'; '' } catch { $_.Exception.Message }
            $message | Should -BeLike '*-Profiles core,lab*'
            $message | Should -Not -BeLike '*lab,lab*'
        }
        It 'suggests a placeholder when no profiles are recorded' {
            Mock -ModuleName TestVm Test-TestVmHyperV { $false }
            Mock -ModuleName TestVm Get-SetupSetting { $null }
            { Assert-TestVmPrerequisite -VmRoot 'Q:\x' } | Should -Throw '*-Profiles <your profiles>,lab*'
        }
        It 'refuses when ssh-keygen (OpenSSH Client) is missing, naming the capability and Settings' {
            Mock -ModuleName TestVm Get-TestVmSshKeygenPath { $null }
            { Assert-TestVmPrerequisite -VmRoot 'Q:\x' } | Should -Throw '*ssh-keygen*OpenSSH Client*Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0*Optional features*'
        }
        It '-ForRemove checks only Hyper-V and the token' {
            Mock -ModuleName TestVm Get-VMSwitch { $null }
            Mock -ModuleName TestVm Test-TestVmDrive { $false }
            Mock -ModuleName TestVm Get-QemuImgPath { $null }
            Mock -ModuleName TestVm Get-TestVmSshKeygenPath { $null }
            { Assert-TestVmPrerequisite -VmRoot 'Q:\x' -ForRemove } | Should -Not -Throw
            Mock -ModuleName TestVm Test-TestVmHyperV { $false }
            { Assert-TestVmPrerequisite -VmRoot 'Q:\x' -ForRemove } | Should -Throw '*Hyper-V is not available*'
        }
    }

    Describe 'Invoke-TestVmCommand refusals' {
        BeforeEach {
            Mock -ModuleName TestVm Test-TestVmHyperV { $true }
            Mock -ModuleName TestVm Test-IsElevated { $false }
            Mock -ModuleName TestVm Get-TestVmTokenGroupSid { @('S-1-5-32-545', 'S-1-5-32-578') }
            Mock -ModuleName TestVm Test-HyperVAdminMember { $true }
            Mock -ModuleName TestVm Test-TestVmDrive { $true }
            Mock -ModuleName TestVm Get-QemuImgPath { 'C:\fake\qemu-img.exe' }
            Mock -ModuleName TestVm Get-TestVmSshKeygenPath { 'C:\fake\ssh-keygen.exe' }
            Mock -ModuleName TestVm Get-SetupSetting { 'core,dev' }
            Mock -ModuleName TestVm Get-TestVmBaseImage { throw 'must not be reached' }
            Mock -ModuleName TestVm New-TestVmSshKey { throw 'must not be reached' }
        }

        It 'exits 2 when <Case>, names the fix, and calls no Hyper-V write' -ForEach @(
            @{ Case = 'the Hyper-V module or the vmms service is absent'; Break = 'HyperV'; Expected = '*Hyper-V is not available*pwsh -File script\setup.ps1 -Stage features -Profiles core,dev,lab*' }
            @{ Case = 'the user is neither elevated nor in Hyper-V Administrators'; Break = 'NotMember'; Expected = '*neither elevated nor in Hyper-V Administrators (S-1-5-32-578)*-Stage features -Profiles core,dev,lab*' }
            @{ Case = 'the membership is not in the token yet'; Break = 'NotInToken'; Expected = '*sign out and back in so the Hyper-V Administrators membership takes effect*' }
            @{ Case = 'the Default Switch is absent'; Break = 'Switch'; Expected = '*''Default Switch'' is absent*' }
            @{ Case = 'the -VmRoot drive is absent'; Break = 'Drive'; Expected = '*-VmRoot*Q:\Hyper-V\setup-dev-test*' }
            @{ Case = 'qemu-img.exe is not found'; Break = 'Qemu'; Expected = '*qemu-img.exe was not found*-Profiles core,dev,lab*' }
            @{ Case = 'ssh-keygen (OpenSSH Client) is not found'; Break = 'SshKeygen'; Expected = '*ssh-keygen*Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0*' }
        ) {
            switch ($Break) {
                'HyperV' { Mock -ModuleName TestVm Test-TestVmHyperV { $false } }
                'NotMember' {
                    Mock -ModuleName TestVm Get-TestVmTokenGroupSid { @('S-1-5-32-545') }
                    Mock -ModuleName TestVm Test-HyperVAdminMember { $false }
                }
                'NotInToken' { Mock -ModuleName TestVm Get-TestVmTokenGroupSid { @('S-1-5-32-545') } }
                'Switch' { Mock -ModuleName TestVm Get-VMSwitch { $null } }
                'Drive' { Mock -ModuleName TestVm Test-TestVmDrive { $false } }
                'Qemu' { Mock -ModuleName TestVm Get-QemuImgPath { $null } }
                'SshKeygen' { Mock -ModuleName TestVm Get-TestVmSshKeygenPath { $null } }
            }
            Invoke-TestVmCommand -VmRoot 'Q:\Hyper-V\setup-dev-test' | Should -Be 2
            Should -Invoke -ModuleName TestVm Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like $Expected }
            foreach ($command in $script:HyperVWrites) {
                Should -Invoke -ModuleName TestVm -CommandName $command -Times 0 -Exactly
            }
            Should -Invoke -ModuleName TestVm Get-TestVmBaseImage -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm New-TestVmSshKey -Times 0 -Exactly
        }
    }

    Describe 'New-TestVm' {
        BeforeEach {
            $script:F = @{ Root = New-Dir }
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Off' } }
        }

        It 'creates a Generation 2 VM: 8 GB static, 4 vCPU, Secure Boot (UEFI CA), no checkpoints, Default Switch, COM1 pipe, seed DVD' {
            $root = $script:F.Root
            $base = Join-Path (Join-Path $root 'cache') 'base-fixture.vhdx'
            $iso = Join-Path (Join-Path $root $script:Name) 'seed.iso'
            $disk = Join-Path (Join-Path $root $script:Name) "$script:Name.vhdx"
            $vm = New-TestVm -Name $script:Name -VmRoot $root -BaseImage $base -SeedIso $iso
            $vm.Name | Should -BeExactly $script:Name
            Should -Invoke -ModuleName TestVm New-VHD -Times 1 -Exactly -ParameterFilter { "$Path" -eq $disk -and $ParentPath -eq $base -and $Differencing }
            Should -Invoke -ModuleName TestVm Resize-VHD -Times 1 -Exactly -ParameterFilter { "$Path" -eq $disk -and $SizeBytes -eq 64GB }
            Should -Invoke -ModuleName TestVm New-VM -Times 1 -Exactly -ParameterFilter {
                $Name -eq 'setup-dev-test-20261130-101500' -and $Path -eq $root -and $Generation -eq 2 -and $MemoryStartupBytes -eq 8GB -and $VHDPath -eq $disk -and $SwitchName -eq 'Default Switch' -and "$BootDevice" -eq 'VHD'
            }
            Should -Invoke -ModuleName TestVm Set-VM -Times 1 -Exactly -ParameterFilter {
                "$Name" -eq 'setup-dev-test-20261130-101500' -and $ProcessorCount -eq 4 -and $StaticMemory -and "$CheckpointType" -eq 'Disabled'
            }
            Should -Invoke -ModuleName TestVm Set-VMFirmware -Times 1 -Exactly -ParameterFilter {
                "$VMName" -eq 'setup-dev-test-20261130-101500' -and "$EnableSecureBoot" -eq 'On' -and $SecureBootTemplate -eq 'MicrosoftUEFICertificateAuthority'
            }
            Should -Invoke -ModuleName TestVm Set-VMComPort -Times 1 -Exactly -ParameterFilter {
                "$VMName" -eq 'setup-dev-test-20261130-101500' -and $Number -eq 1 -and $Path -eq '\\.\pipe\setup-dev-test-20261130-101500-com1'
            }
            Should -Invoke -ModuleName TestVm Add-VMDvdDrive -Times 1 -Exactly -ParameterFilter {
                "$VMName" -eq 'setup-dev-test-20261130-101500' -and $ControllerNumber -eq 0 -and $ControllerLocation -eq 1 -and $Path -eq $iso
            }
        }
        It 'attaches the switch found by Id under its own (localised) name' {
            Mock -ModuleName TestVm Get-VMSwitch { [pscustomobject]@{ Name = 'Standardswitch'; Id = 'c08cb7b8-9b3c-408e-8e30-5e16a3aeb444' } }
            New-TestVm -Name $script:Name -VmRoot $script:F.Root -BaseImage 'b.vhdx' -SeedIso 's.iso' | Out-Null
            Should -Invoke -ModuleName TestVm Get-VMSwitch -Times 1 -Exactly -ParameterFilter { "$Id" -eq 'c08cb7b8-9b3c-408e-8e30-5e16a3aeb444' }
            Should -Invoke -ModuleName TestVm New-VM -Times 1 -Exactly -ParameterFilter { $SwitchName -eq 'Standardswitch' }
        }
        It 'throws before creating a disk when the Default Switch is gone' {
            Mock -ModuleName TestVm Get-VMSwitch { $null }
            { New-TestVm -Name $script:Name -VmRoot $script:F.Root -BaseImage 'b.vhdx' -SeedIso 's.iso' } | Should -Throw '*Default Switch*'
            Should -Invoke -ModuleName TestVm New-VHD -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm New-VM -Times 0 -Exactly
        }
        It 'refuses <_> and calls no Hyper-V cmdlet' -ForEach @('prod', 'setup-dev-test-old') {
            $name = $_
            { New-TestVm -Name $name -VmRoot $script:F.Root -BaseImage 'b.vhdx' -SeedIso 's.iso' } | Should -Throw '*Refusing*'
            foreach ($command in $script:HyperVWrites) {
                Should -Invoke -ModuleName TestVm -CommandName $command -Times 0 -Exactly
            }
        }
    }

    Describe 'Get-TestVmKept and Remove-TestVm' {
        It 'Get-TestVmKept asks Hyper-V only for setup-dev-test-* and returns only names matching the full pattern' {
            Mock -ModuleName TestVm Get-VM {
                foreach ($vmName in 'prod', 'setup-dev-test-old', 'setup-dev-test-20261130-101500', 'setup-dev-test-20261130-101500x') {
                    [pscustomobject]@{ Name = $vmName; State = 'Off' }
                }
            }
            (@(Get-TestVmKept) -join ',') | Should -BeExactly 'setup-dev-test-20261130-101500'
            Should -Invoke -ModuleName TestVm Get-VM -Times 1 -Exactly
            Should -Invoke -ModuleName TestVm Get-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-*' }
        }
        It 'Remove-TestVm refuses <_> without reading Hyper-V' -ForEach @('prod', 'setup-dev-test-old', "setup-dev-test-20261130-101500`n", 'setup-dev-test-20261130-1015') {
            $name = $_
            { Remove-TestVm -Name $name } | Should -Throw '*Refusing*'
            Should -Invoke -ModuleName TestVm Get-VM -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
        }
        It 'Remove-TestVm turns a running VM off, removes it, its directory and its key, and keeps the log' {
            $root = New-Dir
            $script:F = @{ Dir = Join-Path $root $script:Name }
            $null = New-Item -ItemType Directory -Path $script:F.Dir -Force
            $logs = New-Item -ItemType Directory -Path (Join-Path $root 'logs') -Force
            foreach ($file in $script:Name, "$script:Name.pub", "$script:Name.log") { Set-Content -LiteralPath (Join-Path $logs.FullName $file) -Value 'x' }
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Running'; Path = $script:F.Dir } }
            Remove-TestVm -Name $script:Name -VmRoot $root
            Should -Invoke -ModuleName TestVm Stop-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' -and $TurnOff }
            Should -Invoke -ModuleName TestVm Remove-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' -and $Force }
            Test-Path -LiteralPath $script:F.Dir | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $logs.FullName $script:Name) | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $logs.FullName "$script:Name.pub") | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $logs.FullName "$script:Name.log") | Should -BeTrue
        }
        It 'Remove-TestVm turns off a <State> VM first: <Stops>' -ForEach @(
            @{ State = 'Running'; Stops = $true }
            @{ State = 'Paused'; Stops = $true }
            @{ State = 'Saved'; Stops = $false }
            @{ State = 'Off'; Stops = $false }
        ) {
            $script:F = @{ State = $State }
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = $script:F.State; Path = '' } }
            Remove-TestVm -Name $script:Name
            Should -Invoke -ModuleName TestVm Stop-VM -Times ([int]$Stops) -Exactly
            Should -Invoke -ModuleName TestVm Remove-VM -Times 1 -Exactly
        }
        It 'Remove-TestVm retries the directory delete while Hyper-V still holds a file in it' {
            $root = New-Dir
            $script:F = @{ Dir = Join-Path $root $script:Name; Attempts = 0 }
            $null = New-Item -ItemType Directory -Path $script:F.Dir -Force
            Set-Content -LiteralPath (Join-Path $script:F.Dir "$script:Name.vhdx") -Value 'disk'
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Off'; Path = $script:F.Dir } }
            Mock -ModuleName TestVm Remove-Item {
                $script:F.Attempts++
                if ($script:F.Attempts -lt 3) { throw 'The process cannot access the file because it is being used by another process.' }
                [System.IO.Directory]::Delete("$LiteralPath", $true)
            } -ParameterFilter { "$LiteralPath" -eq $script:F.Dir }
            Remove-TestVm -Name $script:Name
            Should -Invoke -ModuleName TestVm Remove-Item -Times 3 -Exactly -ParameterFilter { "$LiteralPath" -eq $script:F.Dir }
            Test-Path -LiteralPath $script:F.Dir | Should -BeFalse
        }
        It 'Remove-TestVm gives up on the directory after five attempts and says so' {
            $root = New-Dir
            $script:F = @{ Dir = Join-Path $root $script:Name }
            $null = New-Item -ItemType Directory -Path $script:F.Dir -Force
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Off'; Path = $script:F.Dir } }
            Mock -ModuleName TestVm Remove-Item { throw 'still in use' } -ParameterFilter { "$LiteralPath" -eq $script:F.Dir }
            { Remove-TestVm -Name $script:Name } | Should -Throw '*still in use*'
            Should -Invoke -ModuleName TestVm Remove-Item -Times 5 -Exactly -ParameterFilter { "$LiteralPath" -eq $script:F.Dir }
        }
        It 'Remove-TestVm leaves a VM path alone when its last segment is not the VM name' {
            $script:F = @{ Shared = New-Dir }
            $null = New-Item -ItemType Directory -Path $script:F.Shared -Force
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Off'; Path = $script:F.Shared } }
            Remove-TestVm -Name $script:Name
            Should -Invoke -ModuleName TestVm Remove-VM -Times 1 -Exactly
            Test-Path -LiteralPath $script:F.Shared | Should -BeTrue
        }
    }

    Describe 'Read-TestVmSerial' {
        BeforeEach {
            $script:F = @{
                Serial = [System.Collections.Generic.List[string]]::new()
                Connections = 0
                Now = [datetime]::new(2026, 11, 30, 10, 15, 0, [System.DateTimeKind]::Utc)
            }
            $script:Log = Join-Path (Join-Path (New-Dir) 'logs') 'serial.log'
            $script:Seen = [System.Collections.Generic.List[string]]::new()
            $script:OnIp = { param($Address) $script:Seen.Add($Address) }
            # A fake clock (10 s per reading) also where no test needs it: a missed marker
            # then ends the read after a few hundred loops instead of hanging for an hour.
            Mock -ModuleName TestVm Get-TestVmUtcNow { $script:F.Now = $script:F.Now.AddSeconds(10); $script:F.Now }
            # The pipe stream: each connection serves the next text, then the pipe is gone.
            Mock -ModuleName TestVm Open-TestVmSerial {
                if ($script:F.Connections -ge $script:F.Serial.Count) { return $null }
                $text = $script:F.Serial[$script:F.Connections]
                $script:F.Connections++
                @{ Stream = $null; Reader = [System.IO.StringReader]::new($text); Pending = $null }
            }
        }

        It 'returns PASS on the marker amid console noise, logs every line without CR, and reports the IP once' {
            $script:F.Serial.Add($script:PassText)
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 -OnIp $script:OnIp | Should -BeExactly 'PASS'
            $log = Get-Content -LiteralPath $script:Log -Raw
            $log | Should -Not -Match "`r"
            $log | Should -Match 'Started cloud-init'
            $log | Should -Match 'setup-dev-test-install: PASS'
            $script:Seen.Count | Should -Be 1
            $script:Seen[0] | Should -BeExactly '192.0.2.10'
        }
        It 'returns FAIL (<_>) for the guest''s FAIL marker, with NUL and escape noise around it' -ForEach @('bootstrap', 'idempotency', 'verify', 'smoke', 'clone', 'launch') {
            $script:F.Serial.Add("noise`n`0`0[  9.9] setup-dev-test-install: FAIL ($_)`e[K`r`nafter`n")
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 | Should -BeExactly "FAIL ($_)"
            Get-Content -LiteralPath $script:Log -Raw | Should -Not -Match "`0"
        }
        It 'reports an empty ip= line as an empty address' {
            $script:F.Serial.Add("setup-dev-test-install: ip=`r`nsetup-dev-test-install: PASS`n")
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 -OnIp $script:OnIp | Should -BeExactly 'PASS'
            $script:Seen.Count | Should -Be 1
            $script:Seen[0] | Should -BeExactly ''
        }
        It 'calls -OnIp only for the first ip= line' {
            $script:F.Serial.Add("setup-dev-test-install: ip=192.0.2.10`nsetup-dev-test-install: ip=192.0.2.11`nsetup-dev-test-install: PASS`n")
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 -OnIp $script:OnIp | Out-Null
            $script:Seen.Count | Should -Be 1
            $script:Seen[0] | Should -BeExactly '192.0.2.10'
        }
        It 'reads a last line that has no newline' {
            $script:F.Serial.Add("x`nsetup-dev-test-install: FAIL (smoke)")
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 | Should -BeExactly 'FAIL (smoke)'
        }
        It 'reconnects when the pipe closes before a marker' {
            $script:F.Serial.Add("boot noise only`n")
            $script:F.Serial.Add($script:PassText)
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 | Should -BeExactly 'PASS'
            Should -Invoke -ModuleName TestVm Open-TestVmSerial -Times 2 -Exactly
        }
        It 'returns FAIL (timed out) when the pipe never connects, bounded by -Timeout' {
            Mock -ModuleName TestVm Get-TestVmUtcNow { $script:F.Now = $script:F.Now.AddMinutes(1); $script:F.Now }
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 5 | Should -BeExactly 'FAIL (timed out)'
            Should -Invoke -ModuleName TestVm Open-TestVmSerial -Times 2
        }
        It 'returns FAIL (timed out) when the pipe connects but never sends a marker' {
            $script:F.Serial.Add('')
            Mock -ModuleName TestVm Get-TestVmUtcNow { $script:F.Now = $script:F.Now.AddMinutes(1); $script:F.Now }
            Mock -ModuleName TestVm Read-TestVmSerialLine { [pscustomobject]@{ Kind = 'Idle'; Text = $null } }
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 5 | Should -BeExactly 'FAIL (timed out)'
            Should -Invoke -ModuleName TestVm Open-TestVmSerial -Times 1 -Exactly
        }
        It 'returns FAIL (powered off) when the pipe is gone and the VM stays off' {
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Off' } }
            $script:F.Serial.Add("boot noise, then the guest powers off`n")
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 | Should -BeExactly 'FAIL (powered off)'
            Should -Invoke -ModuleName TestVm Get-VM -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' }
            Should -Invoke -ModuleName TestVm Get-VM -Times 0 -Exactly -ParameterFilter { "$Name" -ne 'setup-dev-test-20261130-101500' }
        }
        It 'keeps waiting while the VM is running (a reboot), until the deadline' {
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Running' } }
            Mock -ModuleName TestVm Get-TestVmUtcNow { $script:F.Now = $script:F.Now.AddMinutes(1); $script:F.Now }
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 5 | Should -BeExactly 'FAIL (timed out)'
        }
        It 'returns FAIL (serial access denied) when this account may not open the pipe, without retrying' {
            Mock -ModuleName TestVm Open-TestVmSerial { throw [System.UnauthorizedAccessException]::new('Access to the serial pipe was denied.') }
            Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 | Should -BeExactly 'FAIL (serial access denied)'
            Should -Invoke -ModuleName TestVm Open-TestVmSerial -Times 1 -Exactly
        }
        It 'returns only the result even when -OnIp writes output' {
            $script:F.Serial.Add($script:PassText)
            $result = @(Read-TestVmSerial -PipeName "$script:Name-com1" -LogPath $script:Log -Timeout 60 -OnIp { param($Address) "stray $Address" })
            $result.Count | Should -Be 1
            $result[0] | Should -BeExactly 'PASS'
        }
        It 'refuses to read pipe <_>' -ForEach @('prod-com1', 'setup-dev-test-old-com1', 'setup-dev-test-20261130-101500', 'setup-dev-test-20261130-101500-com2') {
            $pipe = $_
            { Read-TestVmSerial -PipeName $pipe -LogPath $script:Log -Timeout 1 } | Should -Throw '*Refusing*'
            Should -Invoke -ModuleName TestVm Open-TestVmSerial -Times 0 -Exactly
        }
    }

    Describe 'Dismount-TestVmSeed' {
        It 'ejects the DVD and retries the delete while Hyper-V still holds the ISO' {
            $iso = Join-Path (New-Dir) 'seed.iso'
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $iso) -Force
            Set-Content -LiteralPath $iso -Value 'fixture iso'
            $script:F = @{ Attempts = 0 }
            Mock -ModuleName TestVm Remove-Item {
                $script:F.Attempts++
                if ($script:F.Attempts -lt 3) { throw 'The process cannot access the file because it is being used by another process.' }
                [System.IO.File]::Delete("$LiteralPath")
            } -ParameterFilter { "$LiteralPath" -like '*seed.iso' }
            InModuleScope TestVm -Parameters @{ Iso = $iso } { param($Iso) Dismount-TestVmSeed -Name 'setup-dev-test-20261130-101500' -SeedIso $Iso }
            Should -Invoke -ModuleName TestVm Set-VMDvdDrive -Times 1 -Exactly -ParameterFilter { $ControllerNumber -eq 0 -and $ControllerLocation -eq 1 -and [string]::IsNullOrEmpty($Path) }
            Should -Invoke -ModuleName TestVm Remove-Item -Times 3 -Exactly -ParameterFilter { "$LiteralPath" -like '*seed.iso' }
            Test-Path -LiteralPath $iso | Should -BeFalse
        }
    }

    Describe 'Open-TestVmSerial' {
        It 'Open-TestVmSerial names the cause when access to the pipe is denied' {
            Mock -ModuleName TestVm Connect-TestVmPipe { throw [System.UnauthorizedAccessException]::new('Access to the path is denied.') }
            { InModuleScope TestVm { Open-TestVmSerial -PipeName 'setup-dev-test-20261130-101500-com1' } } | Should -Throw -ExceptionType ([System.UnauthorizedAccessException]) '*setup-dev-test-20261130-101500-com1 was denied*'
        }
        It 'Open-TestVmSerial returns $null while the pipe is not there' {
            Mock -ModuleName TestVm Connect-TestVmPipe { throw [System.TimeoutException]::new('The operation has timed out.') }
            InModuleScope TestVm { Open-TestVmSerial -PipeName 'setup-dev-test-20261130-101500-com1' } | Should -BeNullOrEmpty
        }
        It 'Open-TestVmSerial lets any other failure through' {
            Mock -ModuleName TestVm Connect-TestVmPipe { throw [System.InvalidOperationException]::new('unexpected pipe state') }
            { InModuleScope TestVm { Open-TestVmSerial -PipeName 'setup-dev-test-20261130-101500-com1' } } | Should -Throw '*unexpected pipe state*'
        }
    }

    Describe 'The serial pipe reader against a real named pipe' {
        It 'Open-TestVmSerial returns $null when the pipe does not exist' -Skip:(-not $IsWindows) {
            $pipe = "setup-dev-test-absent-$([guid]::NewGuid().ToString('N'))"
            InModuleScope TestVm -Parameters @{ Pipe = $pipe } { param($Pipe) Open-TestVmSerial -PipeName $Pipe -TimeoutMilliseconds 200 } | Should -BeNullOrEmpty
        }
        It 'reads lines from a named pipe server and reports Closed at its end' -Skip:(-not $IsWindows) {
            $pipe = "setup-dev-test-pipe-$([guid]::NewGuid().ToString('N'))"
            $server = [System.IO.Pipes.NamedPipeServerStream]::new($pipe, [System.IO.Pipes.PipeDirection]::Out, 1, [System.IO.Pipes.PipeTransmissionMode]::Byte, [System.IO.Pipes.PipeOptions]::Asynchronous, 4096, 4096)
            $session = $null
            try {
                $waiting = $server.WaitForConnectionAsync()
                $session = InModuleScope TestVm -Parameters @{ Pipe = $pipe } { param($Pipe) Open-TestVmSerial -PipeName $Pipe -TimeoutMilliseconds 5000 }
                $session | Should -Not -BeNullOrEmpty
                $waiting.Wait(5000) | Should -BeTrue
                $bytes = [System.Text.Encoding]::ASCII.GetBytes("noise`r`nsetup-dev-test-install: PASS`r`n")
                # Written asynchronously and never flushed: a pipe write or Flush (FlushFileBuffers)
                # may wait for the reader, and the reader runs on this same thread below.
                $writing = $server.WriteAsync($bytes, 0, $bytes.Length)
                $first = InModuleScope TestVm -Parameters @{ Session = $session } { param($Session) Read-TestVmSerialLine -Session $Session -TimeoutMilliseconds 5000 }
                $second = InModuleScope TestVm -Parameters @{ Session = $session } { param($Session) Read-TestVmSerialLine -Session $Session -TimeoutMilliseconds 5000 }
                $idle = InModuleScope TestVm -Parameters @{ Session = $session } { param($Session) Read-TestVmSerialLine -Session $Session -TimeoutMilliseconds 100 }
                $writing.Wait(5000) | Should -BeTrue
                $server.Dispose()
                $closed = InModuleScope TestVm -Parameters @{ Session = $session } { param($Session) Read-TestVmSerialLine -Session $Session -TimeoutMilliseconds 5000 }
                $first.Kind | Should -Be 'Line'
                $first.Text | Should -BeExactly 'noise'
                $second.Text | Should -BeExactly 'setup-dev-test-install: PASS'
                $idle.Kind | Should -Be 'Idle'
                $closed.Kind | Should -Be 'Closed'
            }
            finally {
                if ($null -ne $session) { InModuleScope TestVm -Parameters @{ Session = $session } { param($Session) Close-TestVmSerial -Session $Session } }
                $server.Dispose()
            }
        }
    }

    Describe 'Invoke-TestVmCommand' {
        BeforeEach {
            $root = New-Dir
            $null = New-Item -ItemType Directory -Path $root
            $script:F = @{
                Root = $root
                Vm = $null
                Serial = [System.Collections.Generic.List[string]]::new()
                Connections = 0
                Seed = @{}
                LogAtDetach = $null
                Log = Join-Path (Join-Path $root 'logs') "$script:Name.log"
                KeyPath = Join-Path (Join-Path $root 'logs') $script:Name
                VmDir = Join-Path $root $script:Name
                Now = [datetime]::new(2026, 11, 30, 10, 15, 0, [System.DateTimeKind]::Utc)
            }
            Mock -ModuleName TestVm Assert-TestVmPrerequisite { }
            # A fake clock (10 s per reading) also where no test needs it: a missed marker
            # then ends the read after a few hundred loops instead of hanging for an hour.
            Mock -ModuleName TestVm Get-TestVmUtcNow { $script:F.Now = $script:F.Now.AddSeconds(10); $script:F.Now }
            Mock -ModuleName TestVm Get-Date { [datetime]::new(2026, 11, 30, 10, 15, 0) }
            Mock -ModuleName TestVm Get-TestVmBaseImage { Join-Path $CacheDir 'base-fixture.vhdx' }
            Mock -ModuleName TestVm New-TestVmSshKey {
                $private = Join-Path $Directory $Name
                Set-Content -LiteralPath $private -Value 'fixture private key'
                Set-Content -LiteralPath "$private.pub" -Value $script:Key
                @{ PrivateKey = $private; PublicKey = $script:Key; PublicKeyPath = "$private.pub" }
            }
            Mock -ModuleName TestVm New-TestVmSeedIso {
                foreach ($file in 'user-data', 'meta-data') {
                    $script:F.Seed[$file] = [System.IO.File]::ReadAllBytes((Join-Path $Directory $file))
                }
                Set-Content -LiteralPath $Path -Value 'fixture iso'
            }
            Mock -ModuleName TestVm New-VHD { Set-Content -LiteralPath "$Path" -Value 'fixture disk' }
            Mock -ModuleName TestVm New-VM {
                $script:F.Vm = @{ State = 'Off' }
                $null = New-Item -ItemType Directory -Path (Join-Path (Join-Path $Path $Name) 'Virtual Machines') -Force
            }
            Mock -ModuleName TestVm Get-VM {
                if ($null -ne $script:F.Vm -and "$Name" -eq 'setup-dev-test-20261130-101500') {
                    [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = $script:F.Vm.State; Path = $script:F.VmDir }
                }
            }
            Mock -ModuleName TestVm Start-VM { $script:F.Vm.State = 'Running' }
            Mock -ModuleName TestVm Stop-VM { $script:F.Vm.State = 'Off' }
            Mock -ModuleName TestVm Remove-VM { $script:F.Vm = $null }
            Mock -ModuleName TestVm Set-VMDvdDrive { if (Test-Path -LiteralPath $script:F.Log) { $script:F.LogAtDetach = Get-Content -LiteralPath $script:F.Log -Raw } }
            Mock -ModuleName TestVm Open-TestVmSerial {
                if ($script:F.Connections -ge $script:F.Serial.Count) { return $null }
                $text = $script:F.Serial[$script:F.Connections]
                $script:F.Connections++
                @{ Stream = $null; Reader = [System.IO.StringReader]::new($text); Pending = $null }
            }
        }

        It 'checks the prerequisites for a run' {
            $script:F.Serial.Add($script:PassText)
            Invoke-TestVmCommand -VmRoot $script:F.Root | Out-Null
            Should -Invoke -ModuleName TestVm Assert-TestVmPrerequisite -Times 1 -Exactly -ParameterFilter { $VmRoot -eq $script:F.Root -and -not $ForRemove }
        }
        It 'builds the VM on a differencing disk of the cached base, with the seed ISO, and starts it' {
            $script:F.Serial.Add($script:PassText)
            Invoke-TestVmCommand -VmRoot $script:F.Root -Keep | Should -Be 0
            $disk = Join-Path $script:F.VmDir "$script:Name.vhdx"
            $base = Join-Path (Join-Path $script:F.Root 'cache') 'base-fixture.vhdx'
            $iso = Join-Path $script:F.VmDir 'seed.iso'
            Should -Invoke -ModuleName TestVm Get-TestVmBaseImage -Times 1 -Exactly -ParameterFilter { $CacheDir -eq (Join-Path $script:F.Root 'cache') }
            Should -Invoke -ModuleName TestVm New-VHD -Times 1 -Exactly -ParameterFilter { "$Path" -eq $disk -and $ParentPath -eq $base -and $Differencing }
            Should -Invoke -ModuleName TestVm New-VM -Times 1 -Exactly -ParameterFilter { $Name -eq 'setup-dev-test-20261130-101500' -and $Generation -eq 2 -and $VHDPath -eq $disk }
            Should -Invoke -ModuleName TestVm Add-VMDvdDrive -Times 1 -Exactly -ParameterFilter { $Path -eq $iso }
            Should -Invoke -ModuleName TestVm Start-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' }
            Should -Invoke -ModuleName TestVm New-TestVmSshKey -Times 1 -Exactly -ParameterFilter { $Directory -eq (Join-Path $script:F.Root 'logs') -and $Name -eq 'setup-dev-test-20261130-101500' }
        }
        It 'PASS removes the VM, its files and its key, keeps the log, and exits 0' {
            $script:F.Serial.Add($script:PassText)
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 0
            Should -Invoke -ModuleName TestVm Remove-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' }
            Test-Path -LiteralPath $script:F.VmDir | Should -BeFalse
            Test-Path -LiteralPath $script:F.KeyPath | Should -BeFalse
            Test-Path -LiteralPath "$($script:F.KeyPath).pub" | Should -BeFalse
            $log = Get-Content -LiteralPath $script:F.Log -Raw
            $log | Should -Match 'setup-dev-test-install: PASS'
            $log | Should -Match 'setup-dev-test-vm: result: PASS'
        }
        It '-Keep keeps the VM, its files and its key after a PASS, and exits 0' {
            $script:F.Serial.Add($script:PassText)
            Invoke-TestVmCommand -VmRoot $script:F.Root -Keep | Should -Be 0
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
            Test-Path -LiteralPath $script:F.VmDir | Should -BeTrue
            Test-Path -LiteralPath $script:F.KeyPath | Should -BeTrue
            @(Get-Content -LiteralPath $script:F.Log)[-1] | Should -BeExactly ('ssh -i "{0}" tester@192.0.2.10' -f $script:F.KeyPath)
        }
        It 'FAIL (verify) turns the VM off and keeps it, exits 1, and the log ends with the ssh line' {
            $script:F.Serial.Add($script:FailVerifyText)
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 1
            Should -Invoke -ModuleName TestVm Stop-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' -and $TurnOff }
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
            Test-Path -LiteralPath $script:F.VmDir | Should -BeTrue
            Test-Path -LiteralPath $script:F.KeyPath | Should -BeTrue
            $lines = @(Get-Content -LiteralPath $script:F.Log)
            ($lines -join "`n") | Should -Match 'setup-dev-test-vm: result: FAIL \(verify\)'
            # The IP may change when the kept VM is started again: the MAC finds it.
            ($lines -join "`n") | Should -Match ([regex]::Escape('Get-NetNeighbor -LinkLayerAddress 00-15-5D-0A-1B-2C'))
            $lines[-1] | Should -BeExactly ('ssh -i "{0}" tester@192.0.2.10' -f $script:F.KeyPath)
        }
        It 'no marker before -Timeout: FAIL (timed out), the VM is turned off and kept, exit 1' {
            Mock -ModuleName TestVm Get-TestVmUtcNow { $script:F.Now = $script:F.Now.AddMinutes(1); $script:F.Now }
            Invoke-TestVmCommand -VmRoot $script:F.Root -Timeout 5 | Should -Be 1
            Should -Invoke -ModuleName TestVm Stop-VM -Times 1 -Exactly -ParameterFilter { $TurnOff }
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
            Test-Path -LiteralPath $script:F.VmDir | Should -BeTrue
            $lines = @(Get-Content -LiteralPath $script:F.Log)
            ($lines -join "`n") | Should -Match 'setup-dev-test-vm: result: FAIL \(timed out\)'
            $lines[-1] | Should -BeExactly ('ssh -i "{0}" tester@setup-dev-test-20261130-101500.mshome.net' -f $script:F.KeyPath)
            $text = $lines -join "`n"
            $text | Should -Match 'IP was not seen'
            $text | Should -Match 'MAC 00-15-5D-0A-1B-2C'
            $text | Should -Match ([regex]::Escape('Get-NetNeighbor -LinkLayerAddress 00-15-5D-0A-1B-2C'))
            $text | Should -Match ([regex]::Escape('vEthernet (Default Switch)'))
            $text | Should -Not -Match 'Hyper-V Manager'
            # No ip= line was read, so the kept VM's seed ISO is ejected and deleted at the end.
            Should -Invoke -ModuleName TestVm Set-VMDvdDrive -Times 1 -Exactly -ParameterFilter { [string]::IsNullOrEmpty($Path) }
            Test-Path -LiteralPath (Join-Path $script:F.VmDir 'seed.iso') | Should -BeFalse
        }
        It 'a guest that powers off without a marker: FAIL (powered off), the VM is kept, exit 1' {
            Mock -ModuleName TestVm Start-VM { }
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 1
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm Stop-VM -Times 0 -Exactly
            Test-Path -LiteralPath $script:F.VmDir | Should -BeTrue
            Get-Content -LiteralPath $script:F.Log -Raw | Should -Match 'setup-dev-test-vm: result: FAIL \(powered off\)'
        }
        It 'serial access denied: the VM is left running with its seed attached, exit 1, and the log says how to reach it' {
            Mock -ModuleName TestVm Open-TestVmSerial { throw [System.UnauthorizedAccessException]::new('Access to the serial pipe was denied.') }
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 1
            Should -Invoke -ModuleName TestVm Stop-VM -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm Set-VMDvdDrive -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
            $script:F.Vm.State | Should -Be 'Running'
            Test-Path -LiteralPath (Join-Path $script:F.VmDir 'seed.iso') | Should -BeTrue
            Test-Path -LiteralPath $script:F.KeyPath | Should -BeTrue
            $lines = @(Get-Content -LiteralPath $script:F.Log)
            $text = $lines -join "`n"
            $text | Should -Match 'setup-dev-test-vm: result: FAIL \(serial access denied\)'
            $text | Should -Match 'left running'
            $text | Should -Match ([regex]::Escape('Get-NetNeighbor -LinkLayerAddress 00-15-5D-0A-1B-2C'))
            $text | Should -Match ([regex]::Escape('cat ~/test-install.log'))
            $text | Should -Match 'or re-run from an elevated terminal'
            $text | Should -Not -Match 'setup-dev-test-vm: error:'
            $lines[-1] | Should -BeExactly ('ssh -i "{0}" tester@setup-dev-test-20261130-101500.mshome.net' -f $script:F.KeyPath)
            Should -Invoke -ModuleName TestVm Write-Warn -ParameterFilter { $Message -like 'FAIL (serial access denied)*' }
        }
        It 'a MAC that cannot be read still ends the log with the ssh line to the VM''s mshome.net name' {
            Mock -ModuleName TestVm Get-VMNetworkAdapter { throw 'adapter unreadable' }
            Mock -ModuleName TestVm Get-TestVmUtcNow { $script:F.Now = $script:F.Now.AddMinutes(1); $script:F.Now }
            Invoke-TestVmCommand -VmRoot $script:F.Root -Timeout 5 | Should -Be 1
            $lines = @(Get-Content -LiteralPath $script:F.Log)
            ($lines -join "`n") | Should -Match 'MAC could not be read'
            $lines[-1] | Should -BeExactly ('ssh -i "{0}" tester@setup-dev-test-20261130-101500.mshome.net' -f $script:F.KeyPath)
        }
        It 'exits exactly 0 on PASS even when the seed writer emits output' {
            Mock -ModuleName TestVm New-TestVmSeedIso {
                Set-Content -LiteralPath $Path -Value 'fixture iso'
                'WARNING: stray output from the ISO builder'
            }
            $script:F.Serial.Add($script:PassText)
            $exit = @(Invoke-TestVmCommand -VmRoot $script:F.Root)
            $exit.Count | Should -Be 1
            $exit[0] | Should -Be 0
        }
        It 'refuses with exit 2, changing nothing, when a VM of the same name exists' {
            Mock -ModuleName TestVm Get-VM { [pscustomobject]@{ Name = 'setup-dev-test-20261130-101500'; State = 'Running'; Path = $script:F.VmDir } } -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' }
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 2
            Should -Invoke -ModuleName TestVm Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*already exist*' }
            Should -Invoke -ModuleName TestVm Get-TestVmBaseImage -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm New-TestVmSshKey -Times 0 -Exactly
            foreach ($command in $script:HyperVWrites) {
                Should -Invoke -ModuleName TestVm -CommandName $command -Times 0 -Exactly
            }
        }
        It 'refuses with exit 2 and leaves an existing run directory of the same name alone' {
            $null = New-Item -ItemType Directory -Path $script:F.VmDir -Force
            Set-Content -LiteralPath (Join-Path $script:F.VmDir 'other-run.vhdx') -Value 'not ours'
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 2
            Test-Path -LiteralPath (Join-Path $script:F.VmDir 'other-run.vhdx') | Should -BeTrue
            Should -Invoke -ModuleName TestVm Get-TestVmBaseImage -Times 0 -Exactly
        }
        It 'passes the parent base of every kept VM''s disk to Get-TestVmBaseImage' {
            $parent = Join-Path (Join-Path $script:F.Root 'cache') 'base-old.vhdx'
            $script:F.Parent = $parent
            Mock -ModuleName TestVm Get-VM {
                if ("$Name" -eq 'setup-dev-test-*') { [pscustomobject]@{ Name = 'setup-dev-test-20261129-090000'; State = 'Off' } }
            } -ParameterFilter { "$Name" -eq 'setup-dev-test-*' }
            Mock -ModuleName TestVm Get-VMHardDiskDrive { [pscustomobject]@{ Path = 'X:\vm\setup-dev-test-20261129-090000.vhdx' } }
            Mock -ModuleName TestVm Get-VHD { [pscustomobject]@{ ParentPath = ($script:F.Parent -replace '\\', '/') } }
            $script:F.Serial.Add($script:PassText)
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 0
            Should -Invoke -ModuleName TestVm Get-VMHardDiskDrive -Times 1 -Exactly -ParameterFilter { "$VMName" -eq 'setup-dev-test-20261129-090000' }
            Should -Invoke -ModuleName TestVm Get-TestVmBaseImage -Times 1 -Exactly -ParameterFilter { @($KeepParents) -contains [System.IO.Path]::GetFullPath($parent) }
        }
        It 'keeps every cached base when a kept VM''s disks cannot be read' {
            $cache = New-Item -ItemType Directory -Path (Join-Path $script:F.Root 'cache') -Force
            $cached = Join-Path $cache.FullName 'base-cached.vhdx'
            Set-Content -LiteralPath $cached -Value 'base'
            Mock -ModuleName TestVm Get-VM {
                [pscustomobject]@{ Name = 'setup-dev-test-20261129-090000'; State = 'Off' }
            } -ParameterFilter { "$Name" -eq 'setup-dev-test-*' }
            Mock -ModuleName TestVm Get-VMHardDiskDrive { throw 'access denied' }
            $script:F.Serial.Add($script:PassText)
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 0
            Should -Invoke -ModuleName TestVm Get-TestVmBaseImage -Times 1 -Exactly -ParameterFilter { @($KeepParents) -contains $cached }
            Should -Invoke -ModuleName TestVm Write-Warn -ParameterFilter { $Message -like '*could not be read*every cached base is kept*' }
        }
        It 'an exception mid-run: the finally block turns the VM off, keeps it and logs the error, exit 1' {
            Mock -ModuleName TestVm Read-TestVmSerial { throw 'pipe exploded' }
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 1
            Should -Invoke -ModuleName TestVm Stop-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' -and $TurnOff }
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
            Test-Path -LiteralPath $script:F.VmDir | Should -BeTrue
            $log = Get-Content -LiteralPath $script:F.Log -Raw
            $log | Should -Match 'setup-dev-test-vm: error: pipe exploded'
            $log | Should -Match 'setup-dev-test-vm: result: FAIL \(error\)'
        }
        It 'an exception before the VM exists: nothing to turn off, the run''s files are removed, exit 1' {
            Mock -ModuleName TestVm Get-TestVmBaseImage { throw 'SHA256 mismatch for the fixture' }
            Invoke-TestVmCommand -VmRoot $script:F.Root | Should -Be 1
            Should -Invoke -ModuleName TestVm New-VM -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm Stop-VM -Times 0 -Exactly
            Test-Path -LiteralPath $script:F.VmDir | Should -BeFalse
            Get-Content -LiteralPath $script:F.Log -Raw | Should -Match 'setup-dev-test-vm: error: SHA256 mismatch for the fixture'
        }
        It 'detaches and deletes the seed ISO once the guest''s ip= line is read' {
            $script:F.Serial.Add($script:FailVerifyText)
            Invoke-TestVmCommand -VmRoot $script:F.Root | Out-Null
            Should -Invoke -ModuleName TestVm Set-VMDvdDrive -Times 1 -Exactly -ParameterFilter {
                "$VMName" -eq 'setup-dev-test-20261130-101500' -and $ControllerNumber -eq 0 -and $ControllerLocation -eq 1 -and [string]::IsNullOrEmpty($Path)
            }
            $script:F.LogAtDetach | Should -Match 'ip=192\.0\.2\.10'
            $script:F.LogAtDetach | Should -Not -Match 'FAIL'
            Test-Path -LiteralPath (Join-Path $script:F.VmDir 'seed.iso') | Should -BeFalse
            Test-Path -LiteralPath $script:F.VmDir | Should -BeTrue
        }
        It 'writes user-data and meta-data as LF-only ASCII without a BOM, and deletes them once the ISO is built' {
            $script:F.Serial.Add($script:PassText)
            Invoke-TestVmCommand -VmRoot $script:F.Root -Ref 'feature/x' -Profiles 'core,dev' -Keep | Should -Be 0
            foreach ($file in 'user-data', 'meta-data') {
                $bytes = $script:F.Seed[$file]
                $bytes.Count | Should -BeGreaterThan 3
                ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
                ($bytes -contains 13) | Should -BeFalse
                @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
            }
            $userData = [System.Text.Encoding]::ASCII.GetString($script:F.Seed['user-data'])
            $userData | Should -BeLike '#cloud-config*'
            $userData | Should -Match '(?m)^      setup-dev-test-20261130-101500$'
            $userData | Should -Match 'checkout feature/x -- '
            $userData | Should -Match '--profiles core,dev'
            $userData | Should -Match ([regex]::Escape($script:Key))
            [System.Text.Encoding]::ASCII.GetString($script:F.Seed['meta-data']) | Should -BeExactly "instance-id: setup-dev-test-20261130-101500`nlocal-hostname: setup-dev-test-20261130-101500`n"
            Test-Path -LiteralPath (Join-Path $script:F.VmDir 'seed') | Should -BeFalse
        }
        It 'refuses an invalid -<Parameter> with exit 2 before anything is created' -ForEach @(
            @{ Parameter = 'Ref'; Value = '-bad' }
            @{ Parameter = 'Profiles'; Value = 'core;reboot' }
        ) {
            $arguments = @{ VmRoot = $script:F.Root; $Parameter = $Value }
            Invoke-TestVmCommand @arguments | Should -Be 2
            Should -Invoke -ModuleName TestVm Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like "*$Parameter*" }
            Should -Invoke -ModuleName TestVm Get-TestVmBaseImage -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm New-TestVmSshKey -Times 0 -Exactly
            Should -Invoke -ModuleName TestVm New-VM -Times 0 -Exactly
        }
    }

    Describe 'Invoke-TestVmCommand -Remove' {
        BeforeEach {
            $root = New-Dir
            foreach ($directory in 'setup-dev-test-20261130-101500', 'setup-dev-test-20261130-090000', 'setup-dev-test-old', 'prod', 'logs') {
                $null = New-Item -ItemType Directory -Path (Join-Path $root $directory) -Force
            }
            foreach ($file in 'setup-dev-test-20261130-101500', 'setup-dev-test-20261130-101500.pub', 'setup-dev-test-20261130-101500.log') {
                Set-Content -LiteralPath (Join-Path (Join-Path $root 'logs') $file) -Value 'x'
            }
            $script:F = @{ Root = $root }
            Mock -ModuleName TestVm Assert-TestVmPrerequisite { }
            Mock -ModuleName TestVm Get-VM {
                # The fake ignores the wildcard on purpose: the module must filter by its own pattern.
                $all = foreach ($vmName in 'prod', 'setup-dev-test-old', 'setup-dev-test-20261130-101500') {
                    [pscustomobject]@{ Name = $vmName; State = 'Off'; Path = Join-Path $script:F.Root $vmName }
                }
                if ("$Name" -eq 'setup-dev-test-*') { return $all }
                $all | Where-Object { $_.Name -eq "$Name" }
            }
        }

        It 'removes setup-dev-test-20261130-101500 (and an orphaned run directory), never setup-dev-test-old or prod' {
            Invoke-TestVmCommand -Remove -VmRoot $script:F.Root | Should -Be 0
            Should -Invoke -ModuleName TestVm Assert-TestVmPrerequisite -Times 1 -Exactly -ParameterFilter { $ForRemove }
            Should -Invoke -ModuleName TestVm Remove-VM -Times 1 -Exactly
            Should -Invoke -ModuleName TestVm Remove-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-20261130-101500' }
            Should -Invoke -ModuleName TestVm Stop-VM -Times 0 -Exactly
            # Read: the wildcard listing once, then each removable name; never prod or setup-dev-test-old.
            Should -Invoke -ModuleName TestVm Get-VM -Times 3 -Exactly
            Should -Invoke -ModuleName TestVm Get-VM -Times 1 -Exactly -ParameterFilter { "$Name" -eq 'setup-dev-test-*' }
            Should -Invoke -ModuleName TestVm Get-VM -Times 0 -Exactly -ParameterFilter { "$Name" -eq 'prod' -or "$Name" -eq 'setup-dev-test-old' }
            Test-Path -LiteralPath (Join-Path $script:F.Root 'setup-dev-test-20261130-101500') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $script:F.Root 'setup-dev-test-20261130-090000') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $script:F.Root 'setup-dev-test-old') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $script:F.Root 'prod') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path (Join-Path $script:F.Root 'logs') 'setup-dev-test-20261130-101500') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path (Join-Path $script:F.Root 'logs') 'setup-dev-test-20261130-101500.log') | Should -BeTrue
        }
        It 'refuses with exit 2 when a prerequisite is missing' {
            Mock -ModuleName TestVm Assert-TestVmPrerequisite { throw 'Hyper-V is not available' }
            Invoke-TestVmCommand -Remove -VmRoot $script:F.Root | Should -Be 2
            Should -Invoke -ModuleName TestVm Remove-VM -Times 0 -Exactly
        }
    }

    Describe 'script/test-vm.ps1' {
        BeforeAll {
            $script:Script = Join-Path $script:Root 'script/test-vm.ps1'
        }

        It 'has a Run parameter set and a separate Remove set' {
            $command = Get-Command -Name $script:Script
            (@($command.ParameterSets.Name | Sort-Object) -join ',') | Should -BeExactly 'Remove,Run'
            @($command.ParameterSets | Where-Object IsDefault)[0].Name | Should -BeExactly 'Run'
            $remove = @($command.ParameterSets | Where-Object Name -EQ 'Remove')[0]
            $removeNames = @($remove.Parameters.Name)
            $removeNames | Should -Contain 'Remove'
            $removeNames | Should -Contain 'VmRoot'
            foreach ($name in 'Ref', 'Profiles', 'Timeout', 'Keep') { $removeNames | Should -Not -Contain $name }
        }
        It 'defaults to -Ref main, -VmRoot D:\Hyper-V\setup-dev-test and -Timeout 60, as Invoke-TestVmCommand does' {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
            $functionAst = (Get-Command -Name Invoke-TestVmCommand).ScriptBlock.Ast
            if ($functionAst -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $functionAst = $functionAst.Body }
            foreach ($paramBlock in $ast.ParamBlock, $functionAst.ParamBlock) {
                $defaults = @{}
                foreach ($parameter in $paramBlock.Parameters) {
                    if ($parameter.DefaultValue) { $defaults[$parameter.Name.VariablePath.UserPath] = $parameter.DefaultValue.SafeGetValue() }
                }
                $defaults['Ref'] | Should -BeExactly 'main'
                $defaults['VmRoot'] | Should -BeExactly 'D:\Hyper-V\setup-dev-test'
                $defaults['Timeout'] | Should -Be 60
            }
        }
        It 'refuses -Remove together with -Ref' {
            $env:SETUP_DEV_WIN_NO_MAIN = '1'
            try {
                { & $script:Script -Remove -Ref 'main' } | Should -Throw
            }
            finally { Remove-Item -Path Env:\SETUP_DEV_WIN_NO_MAIN -ErrorAction SilentlyContinue }
        }
    }
}
