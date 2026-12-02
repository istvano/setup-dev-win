#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# The first-boot NoCloud seed of the test VM (test-vm.ps1): cloud-config, meta-data, a
# per-run SSH key and the cidata ISO. The user-data is rendered from the template below
# by substituting validated values only, as wsl/user-data.template.yaml is. It carries no
# password and no secret: the public key is the only key material, and the seed is
# detached and deleted after first boot.
$script:RepoUrl = 'https://github.com/istvano/setup-dev-linux-wsl'
$script:CloneDir = '/home/tester/workspace/setup-dev-linux-wsl'
$script:RunIdPattern = '^[A-Za-z0-9][A-Za-z0-9-]{0,62}\z'
$script:RefPattern = '^[A-Za-z0-9._/][A-Za-z0-9._/-]*\z'
$script:ProfilesPattern = '^[a-z0-9,-]+\z'
$script:PublicKeyPattern = '^ssh-ed25519 [A-Za-z0-9+/]+={0,2}( [A-Za-z0-9@._-]+)?\z'
$script:KeyNamePattern = '^[A-Za-z0-9][A-Za-z0-9._-]*\z'

# cloud-init's `sudo:` writes "tester <value>" to /etc/sudoers.d. The runcmd entries are
# block scalars because they contain ": ". test-install starts through systemd-run as a
# transient unit, never directly: run from runcmd it would wait on cloud-final.service,
# the stage running it. systemd (root) opens /dev/ttyS0, which tester cannot. The console
# is set to 115200 baud first: at the default 9600 the install's output throttles itself.
# The guest name is the run id, which the Default Switch serves as <run-id>.mshome.net.
$script:UserDataTemplate = @'
#cloud-config
# Seed for a throwaway test machine. The only key material is the per-run public key;
# the account is locked and no secret is written here. Deleted with the seed ISO.
package_update: true
packages:
  - git
ssh_pwauth: false
users:
  - name: tester
    shell: /bin/bash
    groups: [sudo]
    lock_passwd: true
    sudo: "ALL=(ALL:ALL) NOPASSWD:ALL"
    ssh_authorized_keys:
      - __PUBLIC_KEY__
write_files:
  - path: /etc/setup-dev-test-machine
    permissions: "0644"
    content: |
      __RUN_ID__
runcmd:
  - |
    ip=''; for i in $(seq 1 30); do ip=$(hostname -I | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1); [ -n "$ip" ] && break; sleep 2; done; echo "setup-dev-test-install: ip=$ip" > /dev/ttyS0
  - |
    runuser -u tester -- mkdir -p /home/tester/workspace && runuser -u tester -- git clone __REPO_URL__ __CLONE_DIR__ && runuser -u tester -- git -C __CLONE_DIR__ checkout __REF__ -- && echo "setup-dev-test-install: ref=$(runuser -u tester -- git -C __CLONE_DIR__ rev-parse HEAD)" > /dev/ttyS0 || { echo "setup-dev-test-install: FAIL (clone)" > /dev/ttyS0; exit 1; }
  - |
    stty -F /dev/ttyS0 115200 || true; systemd-run --no-block --collect --unit=setup-dev-test-install --uid=tester --setenv=HOME=/home/tester --working-directory=__CLONE_DIR__ --property=StandardOutput=file:/dev/ttyS0 --property=StandardError=file:/dev/ttyS0 /bin/bash -o pipefail -c '__CLONE_DIR__/script/test-install__PROFILES_ARG__ 2>&1 | tee /home/tester/test-install.log' || { echo "setup-dev-test-install: FAIL (launch)" > /dev/ttyS0; exit 1; }
'@

function New-TestVmUserData {
    <#
    .SYNOPSIS
        Renders the cloud-config user-data of the test VM.
    .DESCRIPTION
        Substitutes only validated values: RunId (letters, digits, hyphen), Ref (git ref
        characters, no leading hyphen), Profiles (lowercase, digits, comma, hyphen) and an
        ed25519 public key. Anything else throws, so nothing reaches the guest's shell.
        The text is LF-terminated and contains no password.
    .PARAMETER RunId
        The run identifier; written to /etc/setup-dev-test-machine.
    .PARAMETER Ref
        Branch, tag or commit of the Linux repository to test.
    .PARAMETER Profiles
        Optional; passed to test-install as --profiles.
    .PARAMETER PublicKey
        The per-run SSH public key line.
    .OUTPUTS
        The user-data text.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Pure: returns a string and changes nothing.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$Ref,
        [string]$Profiles = '',
        [Parameter(Mandatory)][string]$PublicKey
    )

    if ($RunId -cnotmatch $script:RunIdPattern) { throw "RunId '$RunId' is not allowed (letters, digits and hyphen)." }
    if ($Ref -cnotmatch $script:RefPattern -or $Ref.Contains('..')) { throw "Ref '$Ref' is not allowed (letters, digits, . _ / - and no leading hyphen)." }
    if ($Profiles -ne '' -and $Profiles -cnotmatch $script:ProfilesPattern) { throw "Profiles '$Profiles' is not allowed (lowercase letters, digits, comma and hyphen)." }
    if ($PublicKey -cnotmatch $script:PublicKeyPattern) { throw 'PublicKey must be one ssh-ed25519 public key line.' }

    $profilesArg = ''
    if ($Profiles -ne '') { $profilesArg = " --profiles $Profiles" }
    $text = $script:UserDataTemplate.Replace("`r`n", "`n")
    $values = [ordered]@{
        '__PUBLIC_KEY__' = $PublicKey
        '__RUN_ID__' = $RunId
        '__REPO_URL__' = $script:RepoUrl
        '__CLONE_DIR__' = $script:CloneDir
        '__REF__' = $Ref
        '__PROFILES_ARG__' = $profilesArg
    }
    foreach ($placeholder in $values.Keys) { $text = $text.Replace($placeholder, [string]$values[$placeholder]) }
    $text + "`n"
}

function New-TestVmMetaData {
    <#
    .SYNOPSIS
        Renders the NoCloud meta-data: instance-id and local-hostname are the run id.
    .PARAMETER RunId
        The run identifier (letters, digits, hyphen), valid as a hostname.
    .OUTPUTS
        The meta-data text.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Pure: returns a string and changes nothing.')]
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$RunId)

    if ($RunId -cnotmatch $script:RunIdPattern) { throw "RunId '$RunId' is not allowed (letters, digits and hyphen)." }
    "instance-id: $RunId`nlocal-hostname: $RunId`n"
}

function Get-TestVmSshKeygenPath {
    <#
    .SYNOPSIS
        Path of ssh-keygen.exe (the OpenSSH Client), or $null. Looks on PATH, then in
        %SystemRoot%\System32\OpenSSH.
    .DESCRIPTION
        The OpenSSH Client is an inbox optional feature of Windows 11 that can be removed;
        the System32 location is checked too in case PATH does not list it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $command = Get-Command -Name 'ssh-keygen.exe' -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { return [string]@($command)[0].Source }
    if ($env:SystemRoot) {
        $inbox = Join-Path (Join-Path (Join-Path $env:SystemRoot 'System32') 'OpenSSH') 'ssh-keygen.exe'
        if (Test-Path -LiteralPath $inbox) { return $inbox }
    }
    $null
}

function Invoke-TestVmSshKeygen {
    # Internal (mockable). Inbox OpenSSH: an ed25519 key pair with an empty passphrase.
    param([Parameter(Mandatory)][string]$Path)
    $keygen = Get-TestVmSshKeygenPath
    if (-not $keygen) { throw 'ssh-keygen.exe (the OpenSSH Client) was not found. Add it: Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0 (elevated), or Settings > System > Optional features.' }
    & $keygen -q -t ed25519 -N '' -C 'setup-dev-test' -f $Path
}

function Set-TestVmPrivateKeyAcl {
    # Internal (mockable). Leaves the current user as the only principal with access.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Internal helper; the caller gates on ShouldProcess.')]
    param([Parameter(Mandatory)][string]$Path)

    if ($IsWindows) {
        # A fresh FileSecurity carrying only the access rules, written with
        # SetAccessControl, which persists only the sections that changed (the DACL).
        # Set-Acl writes the whole descriptor, SACL included, which needs
        # SeSecurityPrivilege: a non-elevated run failed with it on hardware (2026-12-02).
        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = [System.Security.AccessControl.FileSecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow'))
        [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.FileInfo]::new($Path), $acl)
    }
    else {
        [System.IO.File]::SetUnixFileMode($Path, [System.IO.UnixFileMode]'UserRead, UserWrite')
    }
}

function New-TestVmSshKey {
    <#
    .SYNOPSIS
        Creates a per-run ed25519 key pair with the inbox ssh-keygen.
    .DESCRIPTION
        The private key gets an ACL for the current user only. Refuses to overwrite an
        existing key. The public key is returned as text for New-TestVmUserData.
    .PARAMETER Directory
        Where the key pair is written (created when absent), typically <VmRoot>\logs.
    .PARAMETER Name
        File name of the private key; the public key is <Name>.pub.
    .OUTPUTS
        A hashtable: PrivateKey (path), PublicKey (the key line), PublicKeyPath.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Name
    )

    if ($Name -cnotmatch $script:KeyNamePattern) { throw "Key name '$Name' is not allowed." }
    $private = Join-Path $Directory $Name
    $public = "$private.pub"
    if ((Test-Path -LiteralPath $private) -or (Test-Path -LiteralPath $public)) { throw "A key already exists at $private; refusing to overwrite it." }
    if (-not $PSCmdlet.ShouldProcess($private, 'generate an ed25519 key pair')) { return }
    if (-not (Test-Path -LiteralPath $Directory)) { New-Item -ItemType Directory -Path $Directory -Force | Out-Null }

    Invoke-TestVmSshKeygen -Path $private
    if (-not (Test-Path -LiteralPath $private) -or -not (Test-Path -LiteralPath $public)) { throw "ssh-keygen did not create $private." }
    Set-TestVmPrivateKeyAcl -Path $private
    @{
        PrivateKey = $private
        PublicKey = ([System.IO.File]::ReadAllText($public)).Trim()
        PublicKeyPath = $public
    }
}

function Test-TestVmImapi2 {
    # Internal (mockable). True when the IMAPI2 file-system COM class instantiates here.
    try {
        $com = New-Object -ComObject 'IMAPI2FS.MsftFileSystemImage'
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($com)
        $true
    }
    catch { $false }
}

function Invoke-TestVmIsoBuilderScript {
    # Internal (mockable). The COM interaction, in this process.
    param([string]$Label, [string]$Path, [string]$FileList)
    & (Join-Path $PSScriptRoot 'TestVmIso.ps1') -Label $Label -Path $Path -Files $FileList
}

function Invoke-TestVmWindowsPowerShell {
    # Internal (mockable). Runs powershell.exe (5.1) with the given arguments.
    param([string[]]$Arguments)
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $exe @Arguments
}

function Invoke-TestVmIsoBuilder {
    # Internal (mockable). Builds an ISO9660 + Joliet image labelled Label from Files:
    # in this process when IMAPI2 instantiates, otherwise under Windows PowerShell 5.1.
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string[]]$Files,
        [Parameter(Mandatory)][string]$Path
    )
    $fileList = $Files -join '|'
    if (Test-TestVmImapi2) {
        Invoke-TestVmIsoBuilderScript -Label $Label -Path $Path -FileList $fileList
    }
    else {
        Write-Verbose 'IMAPI2FS is unavailable in this PowerShell; building the ISO under Windows PowerShell 5.1.'
        $builder = Join-Path $PSScriptRoot 'TestVmIso.ps1'
        Invoke-TestVmWindowsPowerShell -Arguments @(
            '-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
            '-File', $builder, '-Label', $Label, '-Path', $Path, '-Files', $fileList)
    }
    if (-not (Test-Path -LiteralPath $Path) -or (Get-Item -LiteralPath $Path).Length -eq 0) {
        throw "The seed ISO was not created at $Path."
    }
}

function New-TestVmSeedIso {
    <#
    .SYNOPSIS
        Builds the cidata seed ISO from user-data and meta-data in Directory.
    .DESCRIPTION
        Uses the inbox IMAPI2 file-system COM API (IMAPI2FS.MsftFileSystemImage), no
        extra tools and no elevation; falls back to Windows PowerShell 5.1 when the COM
        class cannot be created in pwsh. The image has ISO9660 and Joliet, volume name
        cidata, and contains exactly the two files.
    .PARAMETER Directory
        Holds the files user-data and meta-data.
    .PARAMETER Path
        The ISO to create; an existing file is replaced.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Path
    )

    $Directory = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Directory)
    $Path = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    $files = foreach ($name in 'user-data', 'meta-data') {
        $file = Join-Path $Directory $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Seed file $file is missing." }
        $file
    }
    if (-not $PSCmdlet.ShouldProcess($Path, 'build the cidata seed ISO')) { return }
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    Invoke-TestVmIsoBuilder -Label 'cidata' -Files @($files) -Path $Path
}

Export-ModuleMember -Function New-TestVmUserData, New-TestVmMetaData, New-TestVmSshKey, New-TestVmSeedIso, Get-TestVmSshKeygenPath
