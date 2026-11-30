#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'State.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WindowsFeatures.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'TestVmImage.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'TestVmSeed.psm1') -Force

# The throwaway Hyper-V VM behind script/test-vm.ps1 (docs/superpowers/specs/
# 2026-11-30-test-vm-design.md): prerequisites, the VM, its serial console, removal.
# Every function that names a VM or its pipe checks the name against NamePattern first,
# so nothing else in Hyper-V is read, stopped or removed. [0-9], not \d (which matches
# any Unicode digit), and \z, not $ (which also matches before a final newline).
$script:NamePattern = '^setup-dev-test-[0-9]{8}-[0-9]{6}\z'
$script:HyperVAdministratorsSid = 'S-1-5-32-578'
# Hyper-V's Default Switch has this fixed Id; its name is localised.
$script:SwitchName = 'Default Switch'
$script:SwitchId = 'c08cb7b8-9b3c-408e-8e30-5e16a3aeb444'
# A VM must stay off this long (pipe gone) before the read ends as FAIL (powered off).
$script:PowerOffGraceSeconds = 5
# Only these are turned off first; Off and Saved go straight to Remove-VM.
$script:StoppableStates = @('Running', 'Paused')
# New-VM puts the disk at SCSI 0:0; the seed DVD goes next to it.
$script:DvdController = 0
$script:DvdLocation = 1
# The result when this account may not open the COM1 pipe: the VM is left running with its
# seed attached, so cloud-init can still create tester and the guest log can be read over SSH.
$script:SerialDeniedResult = 'FAIL (serial access denied)'
# Hyper-V's Default Switch runs DNS for its guests under <hostname>.mshome.net.
$script:GuestDnsSuffix = 'mshome.net'
# Only used to validate -Ref and -Profiles through New-TestVmUserData before anything
# is created; it never reaches a file.
$script:ValidationKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIValidationOnlyNotAKey setup-dev-test'

function Test-TestVmName {
    <#
    .SYNOPSIS
        True when Name is a test VM name: setup-dev-test-<yyyyMMdd-HHmmss>.
    .PARAMETER Name
        The name to check. Case-sensitive; ASCII digits only.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)
    return [bool]($Name -cmatch $script:NamePattern)
}

function Assert-TestVmName {
    # Internal. Throws unless Name is a test VM name.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)
    if (-not (Test-TestVmName -Name $Name)) {
        throw "Refusing '$Name': only VMs named setup-dev-test-<yyyyMMdd-HHmmss> are touched."
    }
}

function New-TestVmName {
    <#
    .SYNOPSIS
        The name of a new test VM, setup-dev-test-<yyyyMMdd-HHmmss> in local time.
    .DESCRIPTION
        The name is also the run id: the seed's marker file and hostname, the key's file
        name and the log's base name.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Pure: returns a string and changes nothing.')]
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return 'setup-dev-test-' + (Get-Date).ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Test-TestVmHyperV {
    # Internal (mockable). True when the Hyper-V PowerShell module and the vmms service exist.
    $module = Get-Module -ListAvailable -Name 'Hyper-V'
    $service = Get-Service -Name 'vmms' -ErrorAction SilentlyContinue
    [bool]$module -and [bool]$service
}

function Get-TestVmTokenGroupSid {
    # Internal (mockable). The group SIDs in this process's token. Group membership can
    # change before the token does: a member added since sign-in is not in it yet.
    @(Get-CurrentTokenGroupSid)
}

function Test-TestVmHyperVToken {
    # Internal. Elevated, or Hyper-V Administrators is in the token, matched by SID.
    if (Test-IsElevated) { return $true }
    @(Get-TestVmTokenGroupSid) -contains $script:HyperVAdministratorsSid
}

function Test-TestVmDrive {
    # Internal (mockable). True when Path is absolute and its drive exists.
    param([Parameter(Mandatory)][string]$Path)
    if (-not [System.IO.Path]::IsPathFullyQualified($Path)) { return $false }
    Test-Path -LiteralPath ([System.IO.Path]::GetPathRoot($Path)) -PathType Container
}

function Get-TestVmSwitch {
    # Internal. Hyper-V's Default Switch, found by its fixed Id, or $null.
    Get-VMSwitch -Id $script:SwitchId -ErrorAction SilentlyContinue
}

function Get-TestVmLabProfileText {
    # Internal. The -Profiles value to suggest: the profiles setup.ps1 recorded, plus lab.
    $recorded = $null
    try { $recorded = Get-SetupSetting -Name 'profiles' }
    catch { Write-Verbose "No recorded profiles: $($_.Exception.Message)" }
    Get-LabProfileText -Profiles ([string]$recorded)
}

function Assert-TestVmPrerequisite {
    <#
    .SYNOPSIS
        Throws, naming the fix, when this machine cannot run the test VM.
    .DESCRIPTION
        Checks, in order: the Hyper-V module and vmms service; that the session is
        elevated or carries Hyper-V Administrators (S-1-5-32-578) in its token, matched by
        SID; the Default Switch; the drive of -VmRoot; qemu-img.exe; ssh-keygen.exe (the
        OpenSSH Client, which Windows may lack when the optional feature was removed). A user added to the
        group since sign-in is told to sign out and back in. Never elevates, never prompts.
    .PARAMETER VmRoot
        Where the VMs, cache and logs live.
    .PARAMETER ForRemove
        Only the Hyper-V and token checks (what -Remove needs).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmRoot,
        [switch]$ForRemove
    )

    $profiles = Get-TestVmLabProfileText
    if (-not (Test-TestVmHyperV)) {
        throw "Hyper-V is not available: the Hyper-V module or the vmms service is missing. Enable it with the lab profile (Windows Pro): pwsh -File script\setup.ps1 -Stage features -Profiles $profiles"
    }
    if (-not (Test-TestVmHyperVToken)) {
        if (Test-HyperVAdminMember) {
            throw 'You are in Hyper-V Administrators, but this session started before you were added: sign out and back in so the Hyper-V Administrators membership takes effect.'
        }
        throw "You are neither elevated nor in Hyper-V Administrators ($script:HyperVAdministratorsSid). The lab profile adds you: pwsh -File script\setup.ps1 -Stage features -Profiles $profiles, then sign out and back in. test-vm.ps1 never elevates."
    }
    if ($ForRemove) { return }
    if (-not (Get-TestVmSwitch)) {
        throw "Hyper-V's '$script:SwitchName' is absent. Windows creates it at boot when Hyper-V is enabled: restart Windows; if it is still missing, re-run pwsh -File script\setup.ps1 -Stage features -Profiles $profiles"
    }
    if (-not (Test-TestVmDrive -Path $VmRoot)) {
        throw "-VmRoot '$VmRoot' is not an absolute path on a drive that exists. Pass -VmRoot with a folder on an existing drive."
    }
    if (-not (Get-QemuImgPath)) {
        throw "qemu-img.exe was not found (PATH or %ProgramFiles%\qemu). It comes with the lab profile: pwsh -File script\setup.ps1 -Stage apps -Profiles $profiles"
    }
    if (-not (Get-TestVmSshKeygenPath)) {
        throw 'ssh-keygen.exe (the OpenSSH Client) was not found (PATH or %SystemRoot%\System32\OpenSSH). Add the Windows capability from an elevated terminal: Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0, or in Settings > System > Optional features > Add a feature > OpenSSH Client. test-vm.ps1 never elevates.'
    }
}

function New-TestVm {
    <#
    .SYNOPSIS
        Creates the test VM (not started) and returns it.
    .DESCRIPTION
        Generation 2, Secure Boot with the MicrosoftUEFICertificateAuthority template,
        4 vCPU, 8 GB static memory, checkpoints disabled, network the Default Switch
        (found by its fixed Id, so a localised name does not matter), boot from disk, COM1 on
        the named pipe \\.\pipe\<Name>-com1. The disk is a differencing disk on BaseImage,
        grown to 64 GB, in <VmRoot>\<Name>; the seed ISO is the DVD.
    .PARAMETER Name
        setup-dev-test-<yyyyMMdd-HHmmss>; anything else is refused.
    .PARAMETER VmRoot
        The VM is created in <VmRoot>\<Name>.
    .PARAMETER BaseImage
        The cached base VHDX (Get-TestVmBaseImage).
    .PARAMETER SeedIso
        The cidata seed ISO (New-TestVmSeedIso).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$VmRoot,
        [Parameter(Mandatory)][string]$BaseImage,
        [Parameter(Mandatory)][string]$SeedIso
    )

    Assert-TestVmName -Name $Name
    if (-not $PSCmdlet.ShouldProcess($Name, 'create the test VM')) { return }
    $switch = Get-TestVmSwitch
    if (-not $switch) { throw "Hyper-V's '$script:SwitchName' is absent." }
    $directory = Join-Path $VmRoot $Name
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
    $disk = Join-Path $directory "$Name.vhdx"

    New-VHD -Path $disk -ParentPath $BaseImage -Differencing | Out-Null
    Resize-VHD -Path $disk -SizeBytes 64GB
    New-VM -Name $Name -Path $VmRoot -Generation 2 -MemoryStartupBytes 8GB -VHDPath $disk -SwitchName ([string]$switch.Name) -BootDevice 'VHD' | Out-Null
    Set-VM -Name $Name -ProcessorCount 4 -StaticMemory -CheckpointType 'Disabled'
    Set-VMFirmware -VMName $Name -EnableSecureBoot 'On' -SecureBootTemplate 'MicrosoftUEFICertificateAuthority'
    Set-VMComPort -VMName $Name -Number 1 -Path "\\.\pipe\$Name-com1"
    Add-VMDvdDrive -VMName $Name -ControllerNumber $script:DvdController -ControllerLocation $script:DvdLocation -Path $SeedIso
    Get-VM -Name $Name
}

function Get-TestVmKept {
    <#
    .SYNOPSIS
        Names of the test VMs that exist: setup-dev-test-<yyyyMMdd-HHmmss> only.
    .DESCRIPTION
        Asks Hyper-V for setup-dev-test-* only, then keeps the names matching the full
        pattern; no other VM is listed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    foreach ($vm in @(Get-VM -Name 'setup-dev-test-*' -ErrorAction SilentlyContinue)) {
        $vmName = [string]$vm.Name
        if (Test-TestVmName -Name $vmName) { $vmName }
    }
}

function Remove-TestVm {
    <#
    .SYNOPSIS
        Turns off and removes a test VM, its directory and its key pair.
    .DESCRIPTION
        Refuses any name but setup-dev-test-<yyyyMMdd-HHmmss>. Deletes the VM's own
        directory only when its last segment is the VM name, and <VmRoot>\<Name> when
        VmRoot is given; the key pair <VmRoot>\logs\<Name>[.pub] too. The log is kept.
        Also works when the VM itself is already gone (a run that failed half way).
    .PARAMETER Name
        setup-dev-test-<yyyyMMdd-HHmmss>.
    .PARAMETER VmRoot
        Optional; where the run's directory and key pair live.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Name,
        [string]$VmRoot
    )

    Assert-TestVmName -Name $Name
    if (-not $PSCmdlet.ShouldProcess($Name, 'turn off and remove the test VM and its files')) { return }
    $directories = [System.Collections.Generic.List[string]]::new()
    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if ($vm) {
        if ([string]$vm.State -in $script:StoppableStates) { Stop-VM -Name $Name -TurnOff -Confirm:$false }
        $vmPath = ([string]$vm.Path).TrimEnd('\', '/')
        if ($vmPath -and (Split-Path -Leaf $vmPath) -eq $Name) { $directories.Add($vmPath) }
        Remove-VM -Name $Name -Force -Confirm:$false
    }
    if ($VmRoot) { $directories.Add((Join-Path $VmRoot $Name)) }
    foreach ($directory in $directories) { Remove-TestVmPath -Path $directory }
    if ($VmRoot) {
        $key = Join-Path (Join-Path $VmRoot 'logs') $Name
        foreach ($file in $key, "$key.pub") {
            if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
        }
    }
}

function Stop-TestVm {
    # Internal. Turns the test VM off when it runs; returns whether it exists.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Internal; part of the run the operator started.')]
    param([Parameter(Mandatory)][string]$Name)
    Assert-TestVmName -Name $Name
    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if (-not $vm) { return $false }
    if ([string]$vm.State -in $script:StoppableStates) { Stop-VM -Name $Name -TurnOff -Confirm:$false }
    $true
}

function Remove-TestVmPath {
    # Internal. Deletes a file or directory (recursively), retrying for a moment: Hyper-V can
    # hold a file briefly after an eject or Remove-VM. Absent is success; throws after 5 tries.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Internal; the callers gate on ShouldProcess or are part of the run the operator started.')]
    param([Parameter(Mandatory)][string]$Path)
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        if (-not (Test-Path -LiteralPath $Path)) { return }
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force
            return
        }
        catch {
            if ($attempt -eq 5) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

function Dismount-TestVmSeed {
    # Internal. Ejects the seed ISO from the VM's DVD drive and deletes the file.
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$SeedIso)
    Assert-TestVmName -Name $Name
    Set-VMDvdDrive -VMName $Name -ControllerNumber $script:DvdController -ControllerLocation $script:DvdLocation -Path $null
    Remove-TestVmPath -Path $SeedIso
}

function Get-TestVmMacText {
    # Internal. The VM's MAC as Get-NetNeighbor prints it (00-15-5D-0A-1B-2C), or $null when
    # it cannot be read. Hyper-V assigns a dynamic MAC at the first start.
    param([Parameter(Mandatory)][string]$Name)
    Assert-TestVmName -Name $Name
    try { $mac = [string](@(Get-VMNetworkAdapter -VMName $Name)[0].MacAddress) }
    catch {
        Write-Verbose "The MAC of $Name could not be read: $($_.Exception.Message)"
        return $null
    }
    if ($mac -cnotmatch '\A[0-9A-Fa-f]{12}\z' -or $mac -match '\A0{12}\z') { return $null }
    $mac.ToUpperInvariant() -creplace '([0-9A-F]{2})(?!$)', '$1-'
}

function Get-TestVmReachLine {
    # Internal. The log lines that find a kept VM on the Default Switch: its MAC with the
    # Get-NetNeighbor command that maps it to an IP, and the guest's DNS name. The guest
    # runs no KVP daemon, so Hyper-V Manager shows no IP, and the switch's subnet can change
    # at every host boot.
    param([Parameter(Mandatory)][string]$Name)
    $mac = Get-TestVmMacText -Name $Name
    if ($mac) {
        "setup-dev-test-vm: VM $Name has MAC $mac; find its current IP with Get-NetNeighbor -LinkLayerAddress $mac (on vEthernet (Default Switch)), or reach it by name as $Name.$script:GuestDnsSuffix"
    }
    else {
        "setup-dev-test-vm: the MAC could not be read (Get-VMNetworkAdapter -VMName $Name shows it; Get-NetNeighbor -LinkLayerAddress <mac> on vEthernet (Default Switch) maps it to an IP); reach VM $Name by name as $Name.$script:GuestDnsSuffix"
    }
}

function Get-TestVmUtcNow {
    # Internal (mockable). The clock the serial reader's deadline is measured on.
    [datetime]::UtcNow
}

function Connect-TestVmPipe {
    # Internal (mockable). A client stream connected to PipeName for reading; throws what
    # NamedPipeClientStream.Connect throws. Nothing is sent to the guest.
    param([Parameter(Mandatory)][string]$PipeName, [int]$TimeoutMilliseconds = 1000)
    $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', $PipeName, [System.IO.Pipes.PipeDirection]::In, [System.IO.Pipes.PipeOptions]::Asynchronous)
    try { $pipe.Connect($TimeoutMilliseconds) }
    catch {
        $pipe.Dispose()
        # The .NET exception itself (not PowerShell's MethodInvocationException wrapper),
        # so the caller's typed catch matches it.
        throw $_.Exception.GetBaseException()
    }
    $pipe
}

function Open-TestVmSerial {
    # Internal (mockable). Connects to the named pipe Hyper-V serves for COM1, waiting up
    # to TimeoutMilliseconds. Returns a session @{ Stream; Reader; Pending }, or $null
    # when the pipe is not there (yet). Access denied throws UnauthorizedAccessException
    # naming the pipe, which Read-TestVmSerial turns into FAIL (serial access denied).
    param([Parameter(Mandatory)][string]$PipeName, [int]$TimeoutMilliseconds = 1000)
    try { $pipe = Connect-TestVmPipe -PipeName $PipeName -TimeoutMilliseconds $TimeoutMilliseconds }
    catch {
        # Classified by the underlying .NET exception, however PowerShell wrapped it.
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [System.TimeoutException] -or $cause -is [System.IO.IOException]) { return $null }
        if ($cause -isnot [System.UnauthorizedAccessException]) { throw }
        throw [System.UnauthorizedAccessException]::new("Access to the serial pipe \\.\pipe\$PipeName was denied: this account could not open the VM's COM1 pipe.", $cause)
    }
    @{ Stream = $pipe; Reader = [System.IO.StreamReader]::new($pipe, [System.Text.UTF8Encoding]::new($false)); Pending = $null }
}

function Read-TestVmSerialLine {
    # Internal (mockable). Waits up to TimeoutMilliseconds for the session's next line.
    # Kind is Line (with Text), Idle (nothing yet) or Closed (end of stream, broken pipe).
    # A read still pending stays in the session for the next call: StreamReader allows
    # one read at a time, and the wait is sliced so Ctrl+C and the deadline are honoured.
    param([Parameter(Mandatory)][hashtable]$Session, [int]$TimeoutMilliseconds = 1000)
    if ($null -eq $Session.Pending) { $Session.Pending = $Session.Reader.ReadLineAsync() }
    $task = $Session.Pending
    try {
        if (-not $task.Wait($TimeoutMilliseconds)) { return [pscustomobject]@{ Kind = 'Idle'; Text = $null } }
        $line = $task.GetAwaiter().GetResult()
    }
    catch {
        $Session.Pending = $null
        Write-Verbose "The serial pipe ended: $($_.Exception.Message)"
        return [pscustomobject]@{ Kind = 'Closed'; Text = $null }
    }
    $Session.Pending = $null
    if ($null -eq $line) { return [pscustomobject]@{ Kind = 'Closed'; Text = $null } }
    [pscustomobject]@{ Kind = 'Line'; Text = [string]$line }
}

function Close-TestVmSerial {
    # Internal. Disposes the session's reader and pipe.
    param([Parameter(Mandatory)][hashtable]$Session)
    foreach ($disposable in @($Session.Reader, $Session.Stream)) {
        if ($null -ne $disposable) {
            try { $disposable.Dispose() }
            catch { Write-Verbose "Closing the serial pipe: $($_.Exception.Message)" }
        }
    }
}

function Read-TestVmSerial {
    <#
    .SYNOPSIS
        Reads the test VM's COM1 pipe into a log until the guest's result or the timeout.
    .DESCRIPTION
        Connects to \\.\pipe\<PipeName> (reconnecting while it is absent or after it
        closes) and appends every line to LogPath, without CR or NUL. Markers are matched
        anywhere in a line, so console noise around them does not matter:
        "setup-dev-test-install: ip=<address>" calls OnIp once with the address (empty
        when the guest saw none), "ref=<sha>" is reported, and "PASS" or "FAIL (<step>)"
        ends the read. A VM that stays off for 5 s while its pipe is gone ends it as
        FAIL (powered off). A pipe this account may not open ends it at once as
        FAIL (serial access denied). Every wait is at most a second, so the whole read is
        bounded by Timeout and Ctrl+C is honoured.
    .PARAMETER PipeName
        <vm-name>-com1 of a setup-dev-test-<yyyyMMdd-HHmmss> VM; anything else is refused.
    .PARAMETER LogPath
        The log; appended to, created with its directory when absent.
    .PARAMETER Timeout
        Minutes to wait for a result (1-1440).
    .PARAMETER OnIp
        Called once with the guest's address when its ip= line arrives.
    .OUTPUTS
        'PASS', 'FAIL (<step>)', 'FAIL (powered off)', 'FAIL (serial access denied)' or
        'FAIL (timed out)'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$PipeName,
        [Parameter(Mandatory)][string]$LogPath,
        [ValidateRange(1, 1440)][int]$Timeout = 60,
        [scriptblock]$OnIp
    )

    if ($PipeName -cnotmatch '-com1\z' -or -not (Test-TestVmName -Name ($PipeName -creplace '-com1\z', ''))) {
        throw "Refusing pipe '$PipeName': only setup-dev-test-<yyyyMMdd-HHmmss>-com1 is read."
    }
    $LogPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($LogPath)
    $parent = Split-Path -Parent $LogPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $writer = [System.IO.StreamWriter]::new($LogPath, $true, [System.Text.UTF8Encoding]::new($false))
    $writer.NewLine = "`n"
    $writer.AutoFlush = $true
    $vmName = $PipeName -creplace '-com1\z', ''
    $session = $null
    $ipSeen = $false
    $offSince = $null
    try {
        $deadline = (Get-TestVmUtcNow).AddMinutes($Timeout)
        while ((Get-TestVmUtcNow) -lt $deadline) {
            if ($null -eq $session) {
                try { $session = Open-TestVmSerial -PipeName $PipeName -TimeoutMilliseconds 1000 }
                catch [System.UnauthorizedAccessException] {
                    Write-Warn $_.Exception.Message
                    return $script:SerialDeniedResult
                }
            }
            if ($null -ne $session) {
                $read = Read-TestVmSerialLine -Session $session -TimeoutMilliseconds 1000
                if ($read.Kind -eq 'Idle') { continue }
                if ($read.Kind -eq 'Line') {
                    $offSince = $null
                    $text = $read.Text -replace '[\x00\r]', ''
                    $writer.WriteLine($text)
                    if (-not $ipSeen -and $text -match 'setup-dev-test-install: ip=((?:[0-9]{1,3}\.){3}[0-9]{1,3})?') {
                        $ipSeen = $true
                        $address = [string]$Matches[1]
                        if ($OnIp) { $null = & $OnIp $address }
                    }
                    elseif ($text -match 'setup-dev-test-install: ref=([0-9a-f]{7,64})') {
                        Write-Info "The guest is testing commit $($Matches[1])."
                    }
                    elseif ($text -match 'setup-dev-test-install: PASS\b') {
                        return 'PASS'
                    }
                    elseif ($text -match 'setup-dev-test-install: FAIL \(([^)]{1,80})\)') {
                        return "FAIL ($($Matches[1]))"
                    }
                    continue
                }
                # Closed: the VM stopped or reset its COM port.
                Close-TestVmSerial -Session $session
                $session = $null
            }
            # The pipe is absent or just closed. A VM that stays off will print no marker.
            $vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
            if ($vm -and [string]$vm.State -eq 'Off') {
                $now = Get-TestVmUtcNow
                if ($null -eq $offSince) { $offSince = $now }
                elseif (($now - $offSince).TotalSeconds -ge $script:PowerOffGraceSeconds) { return 'FAIL (powered off)' }
            }
            else { $offSince = $null }
            Start-Sleep -Milliseconds 500
        }
        return 'FAIL (timed out)'
    }
    finally {
        if ($null -ne $session) { Close-TestVmSerial -Session $session }
        $writer.Dispose()
    }
}

function Write-TestVmSeedFile {
    # Internal. Writes Text as LF-only ASCII without a BOM (what cloud-init reads).
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $Text = $Text.Replace("`r`n", "`n")
    if ($Text -match '[^\x00-\x7F]') { throw "Seed file $Path would not be ASCII." }
    [System.IO.File]::WriteAllBytes($Path, [System.Text.Encoding]::ASCII.GetBytes($Text))
}

function Write-TestVmSeed {
    # Internal. Renders user-data and meta-data into Directory, builds the cidata ISO at
    # IsoPath, then deletes Directory: the user-data lives on only inside the ISO, which
    # is detached and deleted after first boot.
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$IsoPath,
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$Ref,
        [AllowEmptyString()][string]$Profiles = '',
        [Parameter(Mandatory)][string]$PublicKey
    )
    New-Item -ItemType Directory -Path $Directory -Force | Out-Null
    try {
        Write-TestVmSeedFile -Path (Join-Path $Directory 'user-data') -Text (New-TestVmUserData -RunId $RunId -Ref $Ref -Profiles $Profiles -PublicKey $PublicKey)
        Write-TestVmSeedFile -Path (Join-Path $Directory 'meta-data') -Text (New-TestVmMetaData -RunId $RunId)
        New-TestVmSeedIso -Directory $Directory -Path $IsoPath
    }
    finally {
        try { Remove-Item -LiteralPath $Directory -Recurse -Force }
        catch { Write-Warn "The seed files in $Directory could not be deleted: $($_.Exception.Message)" }
    }
}

function Receive-TestVmIp {
    # Internal. Read-TestVmSerial's OnIp: records the guest's address and, first boot being
    # over, detaches and deletes the seed ISO. A failure here is a warning, not a FAIL.
    param([Parameter(Mandatory)][hashtable]$Run, [Parameter(Mandatory)][AllowEmptyString()][string]$Address)
    $Run.Ip = $Address
    if ($Address) { Write-Info "The guest's IP is $Address." }
    else { Write-Warn 'The guest reported no IP address.' }
    try {
        Dismount-TestVmSeed -Name $Run.Name -SeedIso $Run.SeedIso
        $Run.SeedDetached = $true
        Write-Info 'First boot is over: the seed ISO is detached and deleted.'
    }
    catch { Write-Warn "The seed ISO could not be detached or deleted: $($_.Exception.Message)" }
}

function Add-TestVmLogLine {
    # Internal. Appends one LF-terminated line to the log.
    param([Parameter(Mandatory)][string]$LogPath, [Parameter(Mandatory)][string]$Line)
    [System.IO.File]::AppendAllText($LogPath, "$Line`n", [System.Text.UTF8Encoding]::new($false))
}

function Complete-TestVmRun {
    # Internal. Runs from Invoke-TestVmCommand's finally block, so also after an exception
    # or Ctrl+C. A PASS removes the VM (unless -Keep, which leaves it running); a serial
    # pipe this account may not open leaves it running with its seed attached (cloud-init
    # has not created tester yet); anything else turns the VM off and keeps it. Without a
    # VM nothing is worth keeping, so the run's directory and key are removed. Each step is
    # guarded so one failure does not skip the rest; the log ends with the ssh command
    # when a VM is kept.
    param([Parameter(Mandatory)][hashtable]$Run, [Parameter(Mandatory)][string]$VmRoot, [switch]$Keep)

    $name = $Run.Name
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($Run.Error) {
        $lines.Add("setup-dev-test-vm: error: $($Run.Error)")
        $Run.Result = 'FAIL (error)'
    }
    elseif (-not $Run.Result) {
        $lines.Add('setup-dev-test-vm: interrupted before a result')
        $Run.Result = 'FAIL (interrupted)'
    }
    $result = $Run.Result

    $kept = $false
    $denied = $result -eq $script:SerialDeniedResult
    if ($result -eq 'PASS' -and $Keep) {
        $kept = $true
        $lines.Add("setup-dev-test-vm: result: PASS; VM $name kept running (-Keep)")
    }
    elseif ($denied -and $Run.VmMayExist) {
        # Not turned off and the seed not ejected: first boot is still running, and the
        # guest's own log is the only way left to the result.
        $kept = $true
        $lines.Add("setup-dev-test-vm: result: $result; this account could not open \\.\pipe\$name-com1, so VM $name is left running with its seed attached for cloud-init to finish")
    }
    elseif ($result -ne 'PASS' -and $Run.VmMayExist) {
        try { $kept = Stop-TestVm -Name $name }
        catch {
            $kept = $true
            $lines.Add("setup-dev-test-vm: turning VM $name off failed: $($_.Exception.Message)")
        }
        if ($kept) { $lines.Add("setup-dev-test-vm: result: $result; VM $name is turned off and kept: Start-VM -Name $name to inspect it, pwsh -File script\test-vm.ps1 -Remove to delete it") }
    }
    if ($kept -and -not $denied -and -not $Run.SeedDetached) {
        # No ip= line was read: the seed ISO is still attached. Eject and delete it now.
        try {
            Dismount-TestVmSeed -Name $name -SeedIso $Run.SeedIso
            $Run.SeedDetached = $true
        }
        catch { $lines.Add("setup-dev-test-vm: the seed ISO could not be detached or deleted: $($_.Exception.Message)") }
    }
    if (-not $kept -and $result -eq 'PASS') {
        try {
            Remove-TestVm -Name $name -VmRoot $VmRoot
            $lines.Add("setup-dev-test-vm: result: PASS; VM $name and its files removed")
        }
        catch { $lines.Add("setup-dev-test-vm: result: PASS; removing VM $name failed: $($_.Exception.Message)") }
    }
    elseif (-not $kept) {
        # No VM to keep: delete only what this run created (the up-front check refused a
        # run whose paths already existed).
        try {
            $created = @($Run.Created)
            [array]::Reverse($created)
            foreach ($path in $created) {
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
            }
            $lines.Add("setup-dev-test-vm: result: $result; no VM was kept; the files this run created are removed")
        }
        catch { $lines.Add("setup-dev-test-vm: result: $result; removing this run's files failed: $($_.Exception.Message)") }
    }
    if ($kept -and $Run.Key) {
        if (-not $Run.Ip) { $lines.Add('setup-dev-test-vm: the guest''s IP was not seen.') }
        $lines.Add((Get-TestVmReachLine -Name $name))
        if ($denied) {
            $lines.Add("setup-dev-test-vm: give the guest a few minutes to install, then read its result over SSH with cat ~/test-install.log (the run continues there), or re-run from an elevated terminal. pwsh -File script\test-vm.ps1 -Remove deletes the VM and its seed.")
        }
        $target = if ($Run.Ip) { $Run.Ip } else { "$name.$script:GuestDnsSuffix" }
        $lines.Add(('ssh -i "{0}" tester@{1}' -f $Run.Key, $target))
    }

    try {
        foreach ($line in $lines) { Add-TestVmLogLine -LogPath $Run.Log -Line $line }
    }
    catch { Write-Warn "The log $($Run.Log) could not be written: $($_.Exception.Message)" }
    foreach ($line in $lines) { Write-Info $line }
    if ($result -eq 'PASS') { Write-Ok "PASS. Log: $($Run.Log)" }
    else { Write-Warn "$result. Log: $($Run.Log)" }
}

function Get-TestVmKeptParent {
    # Internal. Full paths of the base images the kept test VMs' differencing disks hang
    # from, so a new base does not delete them. A VM whose disks cannot be read keeps
    # every base in CacheDir (fail closed).
    param([Parameter(Mandatory)][string]$CacheDir)
    $parents = [System.Collections.Generic.List[string]]::new()
    foreach ($vmName in @(Get-TestVmKept)) {
        try {
            foreach ($drive in @(Get-VMHardDiskDrive -VMName $vmName)) {
                $diskPath = [string]$drive.Path
                if (-not $diskPath) { continue }
                $parent = [string](Get-VHD -Path $diskPath).ParentPath
                if ($parent) { $parents.Add([System.IO.Path]::GetFullPath($parent)) }
            }
        }
        catch {
            Write-Warn "The disks of $vmName could not be read ($($_.Exception.Message)); every cached base is kept."
            if (Test-Path -LiteralPath $CacheDir) {
                foreach ($cached in @(Get-ChildItem -LiteralPath $CacheDir -File -Filter 'base-*.vhdx')) { $parents.Add($cached.FullName) }
            }
        }
    }
    $parents.ToArray()
}

function Invoke-TestVmRemoval {
    # Internal. -Remove: every kept test VM, and run directories left without a VM.
    param([Parameter(Mandatory)][string]$VmRoot)
    $names = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($vmName in @(Get-TestVmKept)) { [void]$names.Add($vmName) }
    if (Test-Path -LiteralPath $VmRoot -PathType Container) {
        foreach ($directory in @(Get-ChildItem -LiteralPath $VmRoot -Directory -Filter 'setup-dev-test-*')) {
            if (Test-TestVmName -Name $directory.Name) { [void]$names.Add($directory.Name) }
        }
    }
    if ($names.Count -eq 0) {
        Write-Info 'No kept test VMs.'
        return 0
    }
    $failed = 0
    foreach ($vmName in $names) {
        try {
            Remove-TestVm -Name $vmName -VmRoot $VmRoot
            Write-Ok "Removed $vmName."
        }
        catch {
            $failed++
            Write-Warn "Could not remove ${vmName}: $($_.Exception.Message)"
        }
    }
    if ($failed -gt 0) { return 1 }
    return 0
}

function Invoke-TestVmCommand {
    <#
    .SYNOPSIS
        The body of script/test-vm.ps1: one throwaway VM run, or -Remove. Returns the exit code.
    .DESCRIPTION
        Refuses (2) when a prerequisite is missing or -Ref/-Profiles is invalid. Otherwise
        fetches the base image, makes a per-run SSH key and seed, creates and starts the
        VM, and reads its serial console. The outcome is settled in a finally block, so an
        exception or Ctrl+C still turns the VM off and keeps it.
    .PARAMETER Ref
        Branch, tag or commit of setup-dev-linux-wsl to test.
    .PARAMETER Profiles
        setup-dev-linux-wsl profiles, passed to test-install as --profiles.
    .PARAMETER VmRoot
        VMs in <VmRoot>\<vm>, the image cache in <VmRoot>\cache, logs and keys in <VmRoot>\logs.
    .PARAMETER Timeout
        Minutes to wait for the guest's result.
    .PARAMETER Keep
        Keep the VM after a PASS too.
    .PARAMETER Remove
        Remove every kept test VM and its files instead of running.
    .OUTPUTS
        0 PASS (or removal done), 1 FAIL, timeout or error, 2 refused.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$Ref = 'main',
        [AllowEmptyString()][string]$Profiles = '',
        [string]$VmRoot = 'D:\Hyper-V\setup-dev-test',
        [ValidateRange(1, 1440)][int]$Timeout = 60,
        [switch]$Keep,
        [switch]$Remove
    )

    try { Assert-TestVmPrerequisite -VmRoot $VmRoot -ForRemove:$Remove }
    catch {
        Write-Warn $_.Exception.Message
        return 2
    }
    if ($Remove) { return (Invoke-TestVmRemoval -VmRoot $VmRoot) }
    try { [void](New-TestVmUserData -RunId 'setup-dev-test-validation' -Ref $Ref -Profiles $Profiles -PublicKey $script:ValidationKey) }
    catch {
        Write-Warn $_.Exception.Message
        return 2
    }

    # Read-TestVmSerial calls $onIp from its own scope; the block finds $testVmRun there
    # through PowerShell's dynamic scoping (the name is unique to this function).
    $testVmRun = @{
        Name = (New-TestVmName); Log = $null; Key = $null; Ip = $null; SeedIso = $null; SeedDetached = $false
        Result = $null; Error = $null; VmMayExist = $false; Created = [System.Collections.Generic.List[string]]::new()
    }
    $logs = Join-Path $VmRoot 'logs'
    $cache = Join-Path $VmRoot 'cache'
    $vmDirectory = Join-Path $VmRoot $testVmRun.Name
    $keyPath = Join-Path $logs $testVmRun.Name
    $testVmRun.Log = Join-Path $logs "$($testVmRun.Name).log"
    $testVmRun.SeedIso = Join-Path $vmDirectory 'seed.iso'
    $onIp = { param([string]$Address) Receive-TestVmIp -Run $testVmRun -Address $Address }

    # Two runs in the same second share a name: refuse before touching anything, so the
    # cleanup below can never delete another run's VM or files.
    $taken = @($vmDirectory, $keyPath, "$keyPath.pub" | Where-Object { Test-Path -LiteralPath $_ })
    if ((Get-VM -Name $testVmRun.Name -ErrorAction SilentlyContinue) -or $taken.Count -gt 0) {
        Write-Warn "A VM or files named $($testVmRun.Name) already exist (another run started in the same second?). Nothing was changed; run again."
        return 2
    }

    try {
        New-Item -ItemType Directory -Path $logs -Force | Out-Null
        Write-Info "Test VM $($testVmRun.Name); log: $($testVmRun.Log)"
        $base = Get-TestVmBaseImage -CacheDir $cache -KeepParents @(Get-TestVmKeptParent -CacheDir $cache)
        $testVmRun.Created.Add($keyPath)
        $testVmRun.Created.Add("$keyPath.pub")
        $key = New-TestVmSshKey -Directory $logs -Name $testVmRun.Name
        $testVmRun.Key = $key.PrivateKey
        $testVmRun.Created.Add($vmDirectory)
        $null = Write-TestVmSeed -Directory (Join-Path $vmDirectory 'seed') -IsoPath $testVmRun.SeedIso -RunId $testVmRun.Name -Ref $Ref -Profiles $Profiles -PublicKey $key.PublicKey
        $testVmRun.VmMayExist = $true
        New-TestVm -Name $testVmRun.Name -VmRoot $VmRoot -BaseImage $base -SeedIso $testVmRun.SeedIso | Out-Null
        Start-VM -Name $testVmRun.Name
        Write-Info "Started. Reading the guest's serial console for up to $Timeout minutes."
        $testVmRun.Result = Read-TestVmSerial -PipeName "$($testVmRun.Name)-com1" -LogPath $testVmRun.Log -Timeout $Timeout -OnIp $onIp
    }
    catch { $testVmRun.Error = $_.Exception.Message }
    finally { $null = Complete-TestVmRun -Run $testVmRun -VmRoot $VmRoot -Keep:$Keep }

    if ($testVmRun.Result -eq 'PASS') { return 0 }
    return 1
}

Export-ModuleMember -Function Test-TestVmName, New-TestVmName, Assert-TestVmPrerequisite, New-TestVm, Get-TestVmKept,
Remove-TestVm, Read-TestVmSerial, Invoke-TestVmCommand
