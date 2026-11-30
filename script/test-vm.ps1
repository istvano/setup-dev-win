#Requires -Version 7.6
<#
.SYNOPSIS
    Runs setup-dev-linux-wsl's test-install in a throwaway Hyper-V VM and prints PASS or FAIL.
.DESCRIPTION
    Creates a fresh Ubuntu VM from the verified cloud image (Generation 2, Secure Boot,
    4 vCPU, 8 GB, Default Switch), seeds it with cloud-init (user tester, a per-run SSH
    key), and reads the guest's serial console into <VmRoot>\logs\<vm>.log until
    "setup-dev-test-install: PASS" or "FAIL (<step>)", or until -Timeout. Never elevates
    and never prompts: it needs the lab profile (Hyper-V, QEMU) and Hyper-V Administrators
    in this session's token, and refuses with the fix otherwise. A PASS deletes the VM; a
    FAIL, a timeout or an error turns it off and keeps it, and the log ends with the ssh
    command. Only VMs named setup-dev-test-<yyyyMMdd-HHmmss> are ever touched.
    Exit code: 0 PASS (or -Remove done), 1 FAIL, timeout or error, 2 refused.
.PARAMETER Ref
    Branch, tag or commit of setup-dev-linux-wsl to test (default main). It must be pushed:
    the guest clones it from GitHub.
.PARAMETER Profiles
    setup-dev-linux-wsl profiles (comma-separated), passed to test-install as --profiles.
    Default: that repository's defaults.
.PARAMETER VmRoot
    VMs in <VmRoot>\<vm>, the image cache in <VmRoot>\cache, logs and per-run keys in
    <VmRoot>\logs (default D:\Hyper-V\setup-dev-test).
.PARAMETER Timeout
    Minutes to wait for the guest's result (default 60).
.PARAMETER Keep
    Keep the VM after a PASS too (left running, for ssh).
.PARAMETER Remove
    Delete every kept setup-dev-test-* VM and its files, then exit.
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(ParameterSetName = 'Run')][string]$Ref = 'main',
    [Parameter(ParameterSetName = 'Run')][string]$Profiles = '',
    [Parameter(ParameterSetName = 'Run')]
    [Parameter(ParameterSetName = 'Remove')]
    [string]$VmRoot = 'D:\Hyper-V\setup-dev-test',
    [Parameter(ParameterSetName = 'Run')][ValidateRange(1, 1440)][int]$Timeout = 60,
    [Parameter(ParameterSetName = 'Run')][switch]$Keep,
    [Parameter(ParameterSetName = 'Remove', Mandatory)][switch]$Remove
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

Import-Module (Join-Path $PSScriptRoot 'lib/TestVm.psm1') -Force

if ($env:SETUP_DEV_WIN_NO_MAIN -ne '1') {
    if ($Remove) { exit (Invoke-TestVmCommand -Remove -VmRoot $VmRoot) }
    exit (Invoke-TestVmCommand -Ref $Ref -Profiles $Profiles -VmRoot $VmRoot -Timeout $Timeout -Keep:$Keep)
}
