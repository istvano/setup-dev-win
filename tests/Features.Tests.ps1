Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Initialize-WindowsStub
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/Common.psm1') -Force
    Import-Module (Join-Path $script:Root 'script/lib/WindowsFeatures.psm1') -Force
    $script:ElevatedScript = Join-Path $script:Root 'script/elevated/Enable-Features.ps1'
    $script:MinWsl = (Import-PowerShellDataFile (Join-Path $script:Root 'script/lib/pins.psd1')).MinWslVersion
}

Describe 'Get-RequiredFeatures' {
    It 'Home without lab requires only VirtualMachinePlatform' {
        Get-RequiredFeatures -Profiles @('core') -Edition @{ IsHome = $true; IsPro = $false } | Should-BeCollection @('VirtualMachinePlatform')
    }
    It 'Pro with lab adds Hyper-V' {
        Get-RequiredFeatures -Profiles @('core', 'lab') -Edition @{ IsHome = $false; IsPro = $true } | Should-BeCollection @('VirtualMachinePlatform', 'Microsoft-Hyper-V-All')
    }
    It 'Pro without lab does not add Hyper-V' {
        Get-RequiredFeatures -Profiles @('core') -Edition @{ IsHome = $false; IsPro = $true } | Should-BeCollection @('VirtualMachinePlatform')
    }
    It 'Home with lab does not add Hyper-V' {
        Get-RequiredFeatures -Profiles @('lab') -Edition @{ IsHome = $true; IsPro = $false } | Should-BeCollection @('VirtualMachinePlatform')
    }
}

Describe 'Get-FeatureState' {
    It 'maps InstallState <State> to <Expected>' -ForEach @(
        @{ State = 1; Expected = 'Enabled' }
        @{ State = 2; Expected = 'Disabled' }
        @{ State = 3; Expected = 'Absent' }
        @{ State = 7; Expected = 'Unknown' }
    ) {
        $value = $State
        Mock -ModuleName WindowsFeatures Get-CimInstance ({ [pscustomobject]@{ InstallState = $value } }.GetNewClosure())
        Get-FeatureState -Name 'VirtualMachinePlatform' | Should-Be $Expected
    }

    It 'returns Unknown when there is no instance' {
        Mock -ModuleName WindowsFeatures Get-CimInstance { $null }
        Get-FeatureState -Name 'VirtualMachinePlatform' | Should-Be 'Unknown'
    }

    It 'queries Win32_OptionalFeature by name and never elevates' {
        Mock -ModuleName WindowsFeatures Get-CimInstance { [pscustomobject]@{ InstallState = 1 } }
        Mock -ModuleName WindowsFeatures Invoke-ElevatedScript { 0 }
        Get-FeatureState -Name 'VirtualMachinePlatform' | Out-Null
        Should-Invoke -ModuleName WindowsFeatures -CommandName Get-CimInstance -ParameterFilter {
            $ClassName -eq 'Win32_OptionalFeature' -and $Filter -eq "Name='VirtualMachinePlatform'"
        }
        Should-NotInvoke -ModuleName WindowsFeatures -CommandName Invoke-ElevatedScript
    }

    It 'doubles a single quote in the name' {
        Mock -ModuleName WindowsFeatures Get-CimInstance { $null }
        Get-FeatureState -Name "a'b" | Out-Null
        Should-Invoke -ModuleName WindowsFeatures -CommandName Get-CimInstance -ParameterFilter { $Filter -eq "Name='a''b'" }
    }
}

Describe 'Test-HyperVAdminMember' {
    BeforeEach {
        Mock -ModuleName WindowsFeatures Get-CurrentUserSid { 'S-1-5-21-1-2-3-1001' }
        Mock -ModuleName WindowsFeatures Get-CurrentTokenGroupSid { @('S-1-5-32-545') }
    }
    It 'is true when the token already holds S-1-5-32-578, without reading the group' {
        Mock -ModuleName WindowsFeatures Get-CurrentTokenGroupSid { @('S-1-5-32-545', 'S-1-5-32-578') }
        # Get-LocalGroupMember fails on a group with an orphaned or Entra member.
        Mock -ModuleName WindowsFeatures Get-LocalGroupMember { throw 'Failed to compare two elements in the array.' }
        Test-HyperVAdminMember | Should-BeTrue
        Should-NotInvoke -ModuleName WindowsFeatures -CommandName Get-LocalGroupMember
    }
    It 'reads the group when the token cannot be read' {
        Mock -ModuleName WindowsFeatures Get-CurrentTokenGroupSid { throw 'no token' }
        Mock -ModuleName WindowsFeatures Get-LocalGroupMember { @([pscustomobject]@{ SID = [pscustomobject]@{ Value = 'S-1-5-21-1-2-3-1001' } }) }
        Test-HyperVAdminMember | Should-BeTrue
    }
    It 'is true when the current user SID is a member of S-1-5-32-578' {
        Mock -ModuleName WindowsFeatures Get-LocalGroupMember {
            @([pscustomobject]@{ SID = [pscustomobject]@{ Value = 'S-1-5-21-9-9-9-500' } }, [pscustomobject]@{ SID = [pscustomobject]@{ Value = 'S-1-5-21-1-2-3-1001' } })
        } -ParameterFilter { $SID -and $SID.ToString() -eq 'S-1-5-32-578' }
        Test-HyperVAdminMember | Should-BeTrue
    }
    It 'is false when the group does not list the user' {
        Mock -ModuleName WindowsFeatures Get-LocalGroupMember { @([pscustomobject]@{ SID = [pscustomobject]@{ Value = 'S-1-5-21-9-9-9-500' } }) }
        Test-HyperVAdminMember | Should-BeFalse
    }
    It 'is false for an empty group' {
        Mock -ModuleName WindowsFeatures Get-LocalGroupMember { @() }
        Test-HyperVAdminMember | Should-BeFalse
    }
    It 'is false when the group cannot be read (for example Hyper-V was never enabled)' {
        Mock -ModuleName WindowsFeatures Get-LocalGroupMember { throw 'Group not found' }
        Test-HyperVAdminMember | Should-BeFalse
    }
}

Describe 'Get-LabProfileText' {
    It 'keeps the given profiles and adds lab: <Profiles> -> <Expected>' -ForEach @(
        @{ Profiles = 'core,dev'; Expected = 'core,dev,lab' }
        @{ Profiles = 'core,lab,dev'; Expected = 'core,lab,dev' }
        @{ Profiles = ' core , dev ,'; Expected = 'core,dev,lab' }
        @{ Profiles = ''; Expected = '<your profiles>,lab' }
    ) {
        Get-LabProfileText -Profiles $Profiles | Should-Be $Expected
    }
}

Describe 'Get-WslVersion' {
    It 'parses the first version from wsl --version' {
        Mock -ModuleName WindowsFeatures Invoke-Native { [pscustomobject]@{ ExitCode = 0; Output = [string[]]@('WSL version: 2.6.1.0', 'Kernel version: 6.6.87.2-1') } }
        Get-WslVersion | Should-Be ([version]'2.6.1.0')
    }
    It 'returns null when wsl fails or is missing' {
        Mock -ModuleName WindowsFeatures Invoke-Native { throw 'wsl.exe exited with code 1.' }
        Get-WslVersion | Should-BeNull
    }
    It 'returns null when no version is found' {
        Mock -ModuleName WindowsFeatures Invoke-Native { [pscustomobject]@{ ExitCode = 0; Output = [string[]]@('usage: wsl') } }
        Get-WslVersion | Should-BeNull
    }
}

Describe 'Enable-Features.ps1' {
    BeforeAll {
        $env:SETUP_DEV_WIN_NO_MAIN = '1'
        . $script:ElevatedScript
    }
    AfterAll { Remove-Item Env:\SETUP_DEV_WIN_NO_MAIN -ErrorAction SilentlyContinue }
    BeforeEach {
        # The dot-sourced script reads this; point it at a fresh file per test.
        $script:ElevatedLogPath = Join-Path $TestDrive "elevated-$([guid]::NewGuid().ToString('N')).log"
    }

    BeforeEach {
        function script:Initialize-Dism {
            param([hashtable]$Results = @{})
            $script:DismResults = $Results
            $script:DismCalls = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-Dism {
                $script:DismCalls.Add($FeatureName)
                if ($script:DismResults.ContainsKey($FeatureName)) { $script:DismResults[$FeatureName] } else { @{ ExitCode = 0; Output = 'ok' } }
            }
            Mock Write-Host {}
        }
        function script:Initialize-Wsl {
            param([hashtable]$Results = @{})
            $script:WslResults = $Results
            $script:WslCalls = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-WslExe {
                $key = $ArgumentList -join ' '
                $script:WslCalls.Add($key)
                if ($script:WslResults.ContainsKey($key)) { $script:WslResults[$key] } else { @{ ExitCode = 0; Output = 'ok' } }
            }
        }
    }

    Context 'AddHyperVAdminSid' {
        BeforeEach {
            Mock Write-Host {}
            Mock Invoke-Dism { @{ ExitCode = 0; Output = 'ok' } }
            Mock Invoke-WslExe { @{ ExitCode = 0; Output = 'ok' } }
            $script:AddCalls = [System.Collections.Generic.List[string]]::new()
            Mock Add-HyperVAdminMember { $script:AddCalls.Add($Sid) }
        }
        It 'adds an Entra ID user SID (S-1-12-1-...)' {
            Invoke-FeatureRequest -AddHyperVAdminSid 'S-1-12-1-1111-2222-3333-4444' | Should-Be 0
            @($script:AddCalls) | Should-BeCollection @('S-1-12-1-1111-2222-3333-4444')
        }
        It 'adds a valid SID to Hyper-V Administrators and runs no dism' {
            Invoke-FeatureRequest -AddHyperVAdminSid 'S-1-5-21-1111-2222-3333-1001' | Should-Be 0
            @($script:AddCalls) | Should-BeCollection @('S-1-5-21-1111-2222-3333-1001')
            Should-NotInvoke Invoke-Dism
            Should-NotInvoke Invoke-WslExe
        }
        It 'enables features and adds the SID in one run' {
            Invoke-FeatureRequest -Name @('Microsoft-Hyper-V-All') -AddHyperVAdminSid 'S-1-5-21-1-2-3-1001' | Should-Be 0
            @($script:AddCalls).Count | Should-Be 1
            Should-Invoke Invoke-Dism -Times 1 -Exactly
        }
        It 'refuses <Value> with exit 2 and calls nothing' -ForEach @(
            @{ Value = 'Administrators' }
            @{ Value = 'S-1-5-32-544;x' }
            @{ Value = 'S-1-5-32-544 ' }
            @{ Value = "S-1-5-21-1-2-3-1001`nS-1-5-32-544" }
            @{ Value = 'S-1' }
            @{ Value = '' }
            # SID strings, but not one user account: Everyone, Authenticated Users, Users,
            # Administrators, LocalSystem, a domain SID without a RID, lowercase, and
            # non-ASCII digits (which \d would match).
            @{ Value = 'S-1-1-0' }
            @{ Value = 'S-1-5-11' }
            @{ Value = 'S-1-5-32-545' }
            @{ Value = 'S-1-5-32-544' }
            @{ Value = 'S-1-5-18' }
            @{ Value = 'S-1-5-21-1-2-3' }
            @{ Value = 's-1-5-21-1-2-3-1001' }
            @{ Value = 'S-1-12-1-1-2-3' }
            @{ Value = "S-1-5-21-1-2-3-$([char]0x0661)001" }
        ) {
            Invoke-FeatureRequest -AddHyperVAdminSid $Value | Should-Be 2
            Invoke-FeatureRequest -Name @('Microsoft-Hyper-V-All') -AddHyperVAdminSid $Value | Should-Be 2
            @($script:AddCalls).Count | Should-Be 0
            Should-NotInvoke Invoke-Dism
        }
        It 'Add-HyperVAdminMember targets the group by its well-known SID' {
            $script:Src = Get-Content -LiteralPath $script:ElevatedScript -Raw
            $script:Src | Should-MatchString 'Add-LocalGroupMember\s+-SID\s+''S-1-5-32-578'''
        }
        It 'exits 1 and logs when the add fails' {
            Mock Add-HyperVAdminMember { throw 'access denied' }
            Invoke-FeatureRequest -AddHyperVAdminSid 'S-1-5-21-1-2-3-1001' | Should-Be 1
            (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-MatchString 'access denied'
        }
    }

    # Outside the AddHyperVAdminSid context, whose BeforeEach mocks Add-HyperVAdminMember itself.
    Context 'Add-HyperVAdminMember' {
        It 'Add-HyperVAdminMember passes the member SID as a string, not a SecurityIdentifier' {
            # A global function shadows the real cmdlet, so LocalAccounts is never loaded. It
            # records its own arguments through a closure: no Pester Mock is needed.
            $bound = [System.Collections.Generic.List[object]]::new()
            $stub = { param($SID, $Member) $bound.Add([pscustomobject]@{ SID = $SID; Member = $Member }) }.GetNewClosure()
            Set-Item -LiteralPath Function:\global:Add-LocalGroupMember -Value $stub
            try {
                Add-HyperVAdminMember -Sid 'S-1-5-21-1-2-3-1001'
                $bound.Count | Should-Be 1
                $bound[0].SID | Should-Be 'S-1-5-32-578'
                $bound[0].Member | Should-HaveType ([string])
                $bound[0].Member | Should-Be 'S-1-5-21-1-2-3-1001'
            }
            finally { Remove-Item -LiteralPath Function:\global:Add-LocalGroupMember -ErrorAction SilentlyContinue }
        }
        It 'Add-HyperVAdminMember treats an existing membership as success and rethrows anything else' {
            $calls = [System.Collections.Generic.List[string]]::new()
            $stub = {
                param($SID, $Member)
                $calls.Add($Member)
                $id = if ($Member -eq 'S-1-5-21-1-2-3-1001') { 'MemberExists,Microsoft.PowerShell.Commands.AddLocalGroupMemberCommand' } else { 'PrincipalNotFound,Microsoft.PowerShell.Commands.AddLocalGroupMemberCommand' }
                throw [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new($id), $id, [System.Management.Automation.ErrorCategory]::ResourceExists, $null)
            }.GetNewClosure()
            Set-Item -LiteralPath Function:\global:Add-LocalGroupMember -Value $stub
            try {
                Add-HyperVAdminMember -Sid 'S-1-5-21-1-2-3-1001' | Should-BeNull
                { Add-HyperVAdminMember -Sid 'S-1-5-21-1-2-3-1002' } | Should-Throw -ExceptionMessage '*PrincipalNotFound*'
                $calls.Count | Should-Be 2
            }
            finally { Remove-Item -LiteralPath Function:\global:Add-LocalGroupMember -ErrorAction SilentlyContinue }
        }
    }

    It 'refuses an empty request without -InstallWsl' {
        Initialize-Dism
        Initialize-Wsl
        Invoke-FeatureRequest -Name @() | Should-Be 2
        Should-NotInvoke Invoke-Dism
        Should-NotInvoke Invoke-WslExe
    }

    It '-InstallWsl alone installs then updates WSL and runs no dism' {
        Initialize-Dism
        Initialize-Wsl
        Invoke-FeatureRequest -InstallWsl | Should-Be 0
        Should-NotInvoke Invoke-Dism
        @($script:WslCalls) | Should-BeCollection @('--install --no-distribution', '--update')
    }

    It 'enables features before installing WSL' {
        Initialize-Dism
        Initialize-Wsl
        $script:Order = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-Dism { $script:Order.Add('dism'); @{ ExitCode = 3010; Output = 'restart' } }
        Mock Invoke-WslExe { $script:Order.Add('wsl'); @{ ExitCode = 0; Output = 'ok' } }
        Invoke-FeatureRequest -Name @('VirtualMachinePlatform') -InstallWsl | Should-Be 3010
        @($script:Order) | Should-BeCollection @('dism', 'wsl', 'wsl')
    }

    It 'does not install WSL when a feature fails' {
        Initialize-Dism -Results @{ VirtualMachinePlatform = @{ ExitCode = 50; Output = 'nope' } }
        Initialize-Wsl
        Invoke-FeatureRequest -Name @('VirtualMachinePlatform') -InstallWsl | Should-Be 1
        Should-NotInvoke Invoke-WslExe
    }

    It 'exits 3010 when wsl --update exits 3010' {
        Initialize-Dism
        Initialize-Wsl -Results @{ '--update' = @{ ExitCode = 3010; Output = 'restart' } }
        Invoke-FeatureRequest -InstallWsl | Should-Be 3010
    }

    It 'exits 1, skips --update and logs wsl output when wsl --install fails' {
        Initialize-Dism
        Initialize-Wsl -Results @{ '--install --no-distribution' = @{ ExitCode = 1; Output = "Catastrophic failure`nThe requested operation requires elevation." } }
        Invoke-ElevatedMain -Name @('VirtualMachinePlatform') -InstallWsl | Should-Be 1
        @($script:WslCalls) | Should-BeCollection @('--install --no-distribution')
        (Get-Content -LiteralPath $script:ElevatedLogPath -Raw) | Should-BeLikeString '* `[fail`] wsl.exe --install --no-distribution failed with exit code 1*Catastrophic failure*requires elevation*'
    }

    It 'a WSL failure after a feature 3010 exits 1 and names the owed restart' {
        Initialize-Dism -Results @{ VirtualMachinePlatform = @{ ExitCode = 3010; Output = 'restart' } }
        Initialize-Wsl -Results @{ '--install --no-distribution' = @{ ExitCode = 5; Output = 'denied' } }
        Invoke-ElevatedMain -Name @('VirtualMachinePlatform') -InstallWsl | Should-Be 1
        $lines = @(Get-Content -LiteralPath $script:ElevatedLogPath)
        $lines[0] | Should-BeLikeString '* `[fail`] wsl.exe --install --no-distribution failed with exit code 5*denied*'
        $lines[1] | Should-BeLikeString '* `[warn`] *need a restart even though the WSL install failed*'
    }

    It 'Invoke-WslExe runs wsl.exe by absolute System32 path' {
        $text = Get-Content -LiteralPath $script:ElevatedScript -Raw
        $text | Should-MatchString ([regex]::Escape("Join-Path `$env:SystemRoot 'System32\wsl.exe'"))
        $text | Should-MatchString ([regex]::Escape("& `$wslPath @ArgumentList"))
    }

    It 'Invoke-WslExe fails clearly when wsl.exe is missing' {
        $saved = $env:SystemRoot
        try {
            $env:SystemRoot = Join-Path $TestDrive 'no-windows'
            { Invoke-WslExe -ArgumentList @('--update') } | Should-Throw -ExceptionMessage '*wsl.exe not found*'
        }
        finally { if ($null -ne $saved) { $env:SystemRoot = $saved } else { Remove-Item Env:\SystemRoot -ErrorAction SilentlyContinue } }
    }

    It 'refuses Containers-DisposableClientVM without calling dism' {
        Initialize-Dism
        Invoke-FeatureRequest -Name @('Containers-DisposableClientVM') | Should-Be 2
        Should-NotInvoke Invoke-Dism
    }

    It 'refuses the whole request when any one name is not allowed' {
        Initialize-Dism
        Invoke-FeatureRequest -Name @('VirtualMachinePlatform,Containers-DisposableClientVM') | Should-Be 2
        Should-NotInvoke Invoke-Dism
    }

    It 'refuses a name that differs only in case' {
        Initialize-Dism
        Invoke-FeatureRequest -Name @('virtualmachineplatform') | Should-Be 2
        Should-NotInvoke Invoke-Dism
    }

    It 'exits 0 when dism exits 0' {
        Initialize-Dism
        Invoke-FeatureRequest -Name @('VirtualMachinePlatform') | Should-Be 0
        Should-Invoke Invoke-Dism -Times 1 -Exactly -ParameterFilter { $FeatureName -eq 'VirtualMachinePlatform' }
    }

    It 'exits 3010 when dism exits 3010' {
        Initialize-Dism -Results @{ 'Microsoft-Hyper-V-All' = @{ ExitCode = 3010; Output = 'restart' } }
        Invoke-FeatureRequest -Name @('VirtualMachinePlatform,Microsoft-Hyper-V-All') | Should-Be 3010
        Should-Invoke Invoke-Dism -Times 2 -Exactly
    }

    It 'exits 1 and logs the exit code and output when dism fails with <Code>' -ForEach @(
        @{ Code = 50 }, @{ Code = 87 }
    ) {
        Initialize-Dism -Results @{ VirtualMachinePlatform = @{ ExitCode = $Code; Output = "Error: $Code the parameter is incorrect" } }
        Invoke-ElevatedMain -Name @('VirtualMachinePlatform') | Should-Be 1
        $lines = @(Get-Content -LiteralPath $script:ElevatedLogPath)
        $lines.Count | Should-Be 1
        $lines[0] | Should-BeLikeString "* ``[fail``] *VirtualMachinePlatform*exit code ${Code}*Error: ${Code} the parameter is incorrect*"
    }

    It 'a failure after a 3010 exits 1 and names the owed restart, in the log too' {
        Set-Content -LiteralPath $script:ElevatedLogPath -Value 'earlier line'
        Initialize-Dism -Results @{
            VirtualMachinePlatform = @{ ExitCode = 3010; Output = 'restart' }
            'Microsoft-Hyper-V-All' = @{ ExitCode = 50; Output = 'nope' }
        }
        Invoke-ElevatedMain -Name @('VirtualMachinePlatform,Microsoft-Hyper-V-All') | Should-Be 1
        $lines = @(Get-Content -LiteralPath $script:ElevatedLogPath)
        $lines[0] | Should-Be 'earlier line'
        $lines[1] | Should-BeLikeString '* `[warn`] *needs a restart*'
        $lines[2] | Should-BeLikeString '* `[fail`] *Microsoft-Hyper-V-All*exit code 50*nope*'
    }

    It 'writes [fail] lines to elevated.log with a timestamp, and not [info] lines' {
        Initialize-Dism
        Invoke-ElevatedMain -Name @('Containers-DisposableClientVM') | Should-Be 2
        Invoke-ElevatedMain -Name @('VirtualMachinePlatform') | Should-Be 0
        $lines = @(Get-Content -LiteralPath $script:ElevatedLogPath)
        $lines.Count | Should-Be 1
        $lines[0] | Should-MatchString '^\d{4}-\d\d-\d\dT\S+ \[fail\] Refusing feature .Containers-DisposableClientVM.'
    }

    It 'Invoke-Dism passes exactly the documented dism.exe arguments' {
        $text = Get-Content -LiteralPath $script:ElevatedScript -Raw
        $text | Should-MatchString ([regex]::Escape("@('/online', '/enable-feature', ""/featurename:`$FeatureName"", '/all', '/norestart')"))
        $text | Should-MatchString ([regex]::Escape("& `$dismPath @arguments"))
    }

    It 'Invoke-Dism fails clearly when SystemRoot is empty' {
        $saved = $env:SystemRoot
        try {
            Remove-Item Env:\SystemRoot -ErrorAction SilentlyContinue
            { Invoke-Dism -FeatureName 'VirtualMachinePlatform' } | Should-Throw -ExceptionMessage '*SystemRoot*'
        }
        finally { if ($null -ne $saved) { $env:SystemRoot = $saved } }
    }

    It 'Invoke-Dism fails clearly when dism.exe is missing' {
        $saved = $env:SystemRoot
        try {
            $env:SystemRoot = Join-Path $TestDrive 'no-windows'
            { Invoke-Dism -FeatureName 'VirtualMachinePlatform' } | Should-Throw -ExceptionMessage '*dism.exe not found*'
        }
        finally { if ($null -ne $saved) { $env:SystemRoot = $saved } else { Remove-Item Env:\SystemRoot -ErrorAction SilentlyContinue } }
    }

    It 'run as a script, exits non-zero for a refused name and logs it under LOCALAPPDATA' {
        $pwsh = [Environment]::ProcessPath
        $local = Join-Path $TestDrive 'child-local'
        $savedLocal = $env:LOCALAPPDATA
        # The child must run main, so the NO_MAIN guard set for dot-sourcing is cleared for it.
        Remove-Item Env:\SETUP_DEV_WIN_NO_MAIN
        $env:LOCALAPPDATA = $local
        $PSNativeCommandUseErrorActionPreference = $false
        try { $output = & $pwsh -NoLogo -NoProfile -File $script:ElevatedScript -Name 'Containers-DisposableClientVM' 2>&1 }
        finally { $env:SETUP_DEV_WIN_NO_MAIN = '1'; $env:LOCALAPPDATA = $savedLocal }
        $LASTEXITCODE | Should-Be 2
        ($output -join ' ') | Should-BeLikeString '*Refusing feature*'
        (Get-Content -LiteralPath (Join-Path $local 'setup-dev-win/elevated.log') -Raw) | Should-BeLikeString '*`[fail`] Refusing feature*'
    }
}

Describe 'Invoke-FeaturesStage' {
    BeforeAll {
        Import-Module (Join-Path $script:Root 'script/stages/Features.psm1') -Force
        function Initialize-Stage {
            param([string[]]$States = @('Enabled'), $Wsl = [version]'2.6.1.0', [int]$ElevatedExit = 0, [bool]$RebootPending = $false, [bool]$HyperVAdmin = $true)
            $map = @{ VirtualMachinePlatform = $States[0] }
            if ($States.Count -gt 1) { $map['Microsoft-Hyper-V-All'] = $States[1] }
            # A closure cannot read the mock's own parameters, so each name gets a filtered mock.
            foreach ($key in $map.Keys) {
                $value = $map[$key]
                Mock -ModuleName Features Get-FeatureState ({ $value }.GetNewClosure()) -ParameterFilter ([scriptblock]::Create("`$Name -eq '$key'"))
            }
            Mock -ModuleName Features Get-WslVersion { $Wsl }.GetNewClosure()
            Mock -ModuleName Features Invoke-ElevatedScript { $ElevatedExit }.GetNewClosure()
            Mock -ModuleName Features Test-RebootPending { $RebootPending }.GetNewClosure()
            Mock -ModuleName Features Test-HyperVAdminMember { $HyperVAdmin }.GetNewClosure()
            Mock -ModuleName Features Get-CurrentUserSid { 'S-1-5-21-1-2-3-1001' }
            Mock -ModuleName Features Get-ElevatedLogPath { $null }
            Mock -ModuleName Features Write-Info {}
            Mock -ModuleName Features Write-Ok {}
            Mock -ModuleName Features Write-Warn {}
        }
        function Get-Ctx { @{ Profiles = @('core'); Plan = $false; Edition = @{ Edition = 'Professional'; IsHome = $false; IsPro = $true } } }
    }

    It 'returns done when everything is enabled and WSL is at least the minimum' {
        Initialize-Stage
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'done'
        Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript
    }

    It 'returns reboot-required without elevating when Windows reports a pending restart' {
        Initialize-Stage -RebootPending $true
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'reboot-required'
        Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript
    }

    It 'enables missing features through the elevated script' {
        Initialize-Stage -States @('Disabled')
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'done'
        Should-Invoke -ModuleName Features -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Enable-Features' -and $ArgumentList -contains 'VirtualMachinePlatform' -and $ArgumentList -notcontains '-InstallWsl'
        }
        # Other prompts (the wsl.exe installer) are not this repo's; the wording says so.
        Should-Invoke -ModuleName Features -CommandName Write-Info -ParameterFilter { $Message -like '*(one UAC prompt from this repo)' }
    }

    It 'returns reboot-required when the elevated script exits 3010' {
        Initialize-Stage -States @('Disabled') -ElevatedExit 3010
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'reboot-required'
    }

    It 'fails when the elevated script fails' {
        Initialize-Stage -States @('Disabled') -ElevatedExit 1
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'failed'
    }

    It 'a refusal (exit 2) names both causes: a feature name not allowlisted or a SID that is not a user account' {
        Initialize-Stage -States @('Disabled') -ElevatedExit 2
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'failed'
        Should-Invoke -ModuleName Features -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*refused*feature name*not allowlisted*SID*not a user account*' }
    }

    It 'after a failed elevated run prints only the new elevated.log lines' {
        Initialize-Stage -States @('Disabled')
        $log = Join-Path $TestDrive "stage-elevated-$([guid]::NewGuid().ToString('N')).log"
        Set-Content -LiteralPath $log -Value '2026-01-01T00:00:00Z [fail] old failure'
        Mock -ModuleName Features Get-ElevatedLogPath { $log }.GetNewClosure()
        Mock -ModuleName Features Invoke-ElevatedScript { Add-Content -LiteralPath $log -Value '2026-11-24T00:00:00Z [fail] new failure'; 1 }.GetNewClosure()
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'failed'
        Should-Invoke -ModuleName Features -CommandName Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like '*new failure*' }
        Should-NotInvoke -ModuleName Features -CommandName Write-Warn -ParameterFilter { $Message -like '*old failure*' }
        Should-Invoke -ModuleName Features -CommandName Write-Warn -ParameterFilter { $Message -like "*elevated script failed*log: $log*" }
    }

    It 'fails with a warning when UAC is declined' {
        Initialize-Stage -States @('Disabled')
        Mock -ModuleName Features Invoke-ElevatedScript { throw 'The operation was canceled by the user.' }
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'failed'
        Should-Invoke -ModuleName Features -CommandName Write-Warn -ParameterFilter { $Message -like '*UAC*' }
    }

    It 'installs WSL through the elevated script, not wsl.exe directly, when wsl --version fails' {
        Initialize-Stage -Wsl $null
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'done'
        Should-Invoke -ModuleName Features -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Enable-Features' -and $ArgumentList -contains '-InstallWsl' -and $ArgumentList -notcontains '-Name'
        }
    }

    It 'installs WSL when it is below the minimum version' {
        Initialize-Stage -Wsl ([version]'2.0.0.0')
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'done'
        Should-Invoke -ModuleName Features -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter { $ArgumentList -contains '-InstallWsl' }
    }

    It 'enables features and installs WSL under one UAC prompt' {
        Initialize-Stage -States @('Disabled') -Wsl $null
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'done'
        Should-Invoke -ModuleName Features -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join ' ') -eq '-Name VirtualMachinePlatform -InstallWsl'
        }
    }

    It 'fails when the elevated WSL install fails' {
        Initialize-Stage -Wsl $null -ElevatedExit 1
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'failed'
        Should-Invoke -ModuleName Features -CommandName Write-Warn -ParameterFilter { $Message -like '*elevated script failed*' }
    }

    It 'elevates exactly once for several missing features' {
        Initialize-Stage -States @('Disabled', 'Disabled')
        Invoke-FeaturesStage -Context @{ Profiles = @('core', 'lab'); Plan = $false; Edition = @{ Edition = 'Professional'; IsHome = $false; IsPro = $true } } | Should-Be 'done'
        Should-Invoke -ModuleName Features -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -contains 'VirtualMachinePlatform,Microsoft-Hyper-V-All'
        }
    }

    It 'maps exit code <Code> to failed with a message' -ForEach @(@{ Code = 1 }, @{ Code = 2 }, @{ Code = 5 }) {
        Initialize-Stage -States @('Disabled') -ElevatedExit $Code
        Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'failed'
        Should-Invoke -ModuleName Features -CommandName Write-Warn
    }

    It 'fails for lab on Home, even with -Plan, without elevating' {
        Initialize-Stage -States @('Disabled')
        $homeCtx = @{ Profiles = @('core', 'lab'); Plan = $false; Edition = @{ Edition = 'Core'; IsHome = $true; IsPro = $false } }
        Invoke-FeaturesStage -Context $homeCtx | Should-Be 'failed'
        Invoke-FeaturesStage -Context $homeCtx -Plan | Should-Be 'failed'
        Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript
        Should-Invoke -ModuleName Features -CommandName Write-Warn -ParameterFilter { $Message -like '*lab profile needs Windows 11 Pro*' }
    }

    It 'plan prints what it would do and neither elevates nor installs' {
        Initialize-Stage -States @('Disabled') -Wsl $null
        Invoke-FeaturesStage -Context (Get-Ctx) -Plan | Should-Be 'done'
        Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript
        Should-Invoke -ModuleName Features -CommandName Write-Info -ParameterFilter { $Message -like 'Would enable*VirtualMachinePlatform*' }
    }

    Context 'lab and Hyper-V Administrators' {
        BeforeAll {
            function Get-LabCtx { @{ Profiles = @('core', 'lab'); Plan = $false; Edition = @{ Edition = 'Professional'; IsHome = $false; IsPro = $true } } }
        }
        It 'not a member, lab on Pro: one elevated call carrying -AddHyperVAdminSid, then says to sign out' {
            Initialize-Stage -States @('Enabled', 'Enabled') -HyperVAdmin $false
            Invoke-FeaturesStage -Context (Get-LabCtx) | Should-Be 'done'
            Should-Invoke -ModuleName Features -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
                $Name -eq 'Enable-Features' -and ($ArgumentList -join ' ') -eq '-AddHyperVAdminSid S-1-5-21-1-2-3-1001'
            }
            Should-Invoke -ModuleName Features -CommandName Write-Info -ParameterFilter { $Message -like '*sign out*' }
        }
        It 'not a member and a feature missing: still exactly one elevated call' {
            Initialize-Stage -States @('Enabled', 'Disabled') -HyperVAdmin $false
            Invoke-FeaturesStage -Context (Get-LabCtx) | Should-Be 'done'
            Should-Invoke -ModuleName Features -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
                ($ArgumentList -join ' ') -eq '-Name Microsoft-Hyper-V-All -AddHyperVAdminSid S-1-5-21-1-2-3-1001'
            }
        }
        It 'already a member and features present: no elevated call' {
            Initialize-Stage -States @('Enabled', 'Enabled') -HyperVAdmin $true
            Invoke-FeaturesStage -Context (Get-LabCtx) | Should-Be 'done'
            Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript
            Should-NotInvoke -ModuleName Features -CommandName Write-Info -ParameterFilter { $Message -like '*sign out*' }
        }
        It 'without lab, never passes -AddHyperVAdminSid' {
            Initialize-Stage -States @('Disabled') -HyperVAdmin $false
            Invoke-FeaturesStage -Context (Get-Ctx) | Should-Be 'done'
            Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript -ParameterFilter { $ArgumentList -contains '-AddHyperVAdminSid' }
        }
        It 'Home with lab: refused, no call' {
            Initialize-Stage -States @('Enabled', 'Enabled') -HyperVAdmin $false
            $homeCtx = @{ Profiles = @('core', 'lab'); Plan = $false; Edition = @{ Edition = 'Core'; IsHome = $true; IsPro = $false } }
            Invoke-FeaturesStage -Context $homeCtx | Should-Be 'failed'
            Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript
        }
        It 'a failed elevated run does not claim a sign-out is needed' {
            Initialize-Stage -States @('Enabled', 'Enabled') -HyperVAdmin $false -ElevatedExit 1
            Invoke-FeaturesStage -Context (Get-LabCtx) | Should-Be 'failed'
            Should-NotInvoke -ModuleName Features -CommandName Write-Info -ParameterFilter { $Message -like '*sign out*' }
        }
        It 'plan says it would add the user and does not elevate' {
            Initialize-Stage -States @('Enabled', 'Enabled') -HyperVAdmin $false
            Invoke-FeaturesStage -Context (Get-LabCtx) -Plan | Should-Be 'done'
            Should-NotInvoke -ModuleName Features -CommandName Invoke-ElevatedScript
            Should-Invoke -ModuleName Features -CommandName Write-Info -ParameterFilter { $Message -like 'Would add*Hyper-V Administrators*' }
        }
    }
}
