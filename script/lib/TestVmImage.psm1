#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Distro.psm1') -Force

# Ubuntu release number -> the codename cloud-images.ubuntu.com names its directory
# and image after. The lock (wsl/ubuntu.lock.psd1) names only the number.
$script:ReleaseCodenames = @{ '26.04' = 'resolute' }
$script:ImageHost = 'https://cloud-images.ubuntu.com/releases'

function Get-TestVmText {
    # Internal (mockable). The body of Uri as text.
    param([Parameter(Mandatory)][string]$Uri)
    $savedProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try { [string](Invoke-RestMethod -Uri $Uri -Headers @{ 'User-Agent' = 'setup-dev-win' }) }
    finally { $ProgressPreference = $savedProgress }
}

function Invoke-TestVmDownload {
    # Internal (mockable). Downloads Uri to OutFile; redirects are followed.
    param([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][string]$OutFile)
    $savedProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try { Invoke-WebRequest -Uri $Uri -UseBasicParsing -OutFile $OutFile -Headers @{ 'User-Agent' = 'setup-dev-win' } }
    finally { $ProgressPreference = $savedProgress }
}

function Get-TestVmSha256Sums {
    <#
    .SYNOPSIS
        Fetches and parses a SHA256SUMS file into a name -> lowercase hash table.
    .DESCRIPTION
        Accepts "<hash> *<name>" and "<hash>  <name>" lines. Throws when a name
        appears twice, so an ambiguous manifest never selects a hash by accident.
    .PARAMETER Uri
        https URL of the SHA256SUMS file.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'Named after the SHA256SUMS file it parses; the name is the interface the tests use.')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Uri)

    $sums = @{}
    foreach ($line in (Get-TestVmText -Uri $Uri) -split "`r?`n") {
        if ($line -match '^([0-9a-fA-F]{64}) [ *](.+)$') {
            $name = $Matches[2].Trim()
            if ($sums.ContainsKey($name)) { throw "SHA256SUMS at $Uri lists '$name' more than once." }
            $sums[$name] = $Matches[1].ToLowerInvariant()
        }
    }
    $sums
}

function Get-QemuImgPath {
    <#
    .SYNOPSIS
        Path of qemu-img.exe, or $null. Looks on PATH, then %ProgramFiles%\qemu.
    .DESCRIPTION
        PATH may not have refreshed in the session that installed QEMU (lab profile),
        so the default install directory is checked as well.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $command = Get-Command -Name 'qemu-img.exe' -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { return [string]@($command)[0].Source }
    $fallback = Join-Path (Join-Path $env:ProgramFiles 'qemu') 'qemu-img.exe'
    if (Test-Path -LiteralPath $fallback) { return $fallback }
    $null
}

function Convert-TestVmImage {
    # Internal (mockable). qemu-img convert Source to a dynamic VHDX at Destination.
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)
    $qemu = Get-QemuImgPath
    if (-not $qemu) { throw 'qemu-img.exe was not found. Install the lab profile (QEMU), then retry.' }
    & $qemu convert -O vhdx -o subformat=dynamic $Source $Destination
}

function Copy-TestVmDenseFile {
    # Internal (mockable). Hyper-V refuses a sparse VHDX as a differencing disk's parent
    # ("must not be sparse", 0xC03A001A), and qemu-img writes its output sparse on
    # Windows (seen on hardware, 2026-12-02). When Path is sparse, its bytes are streamed
    # into a new file, which is never sparse unless asked and gets every byte written,
    # and that file replaces Path. A file that is not sparse is left untouched.
    param([Parameter(Mandatory)][string]$Path)
    $attributes = (Get-Item -LiteralPath $Path).Attributes
    if (-not ($attributes -band [System.IO.FileAttributes]::SparseFile)) { return }
    Write-Info 'Writing a non-sparse copy of the base image (Hyper-V refuses a sparse parent disk)'
    $dense = "$Path.$([guid]::NewGuid().ToString('N')).dense"
    try {
        $source = [System.IO.File]::OpenRead($Path)
        try {
            $target = [System.IO.File]::Open($dense, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try { $source.CopyTo($target, 4MB) }
            finally { $target.Dispose() }
        }
        finally { $source.Dispose() }
        Move-Item -LiteralPath $dense -Destination $Path -Force
    }
    finally { Remove-Item -LiteralPath $dense -Force -ErrorAction SilentlyContinue }
}

function Get-TestVmBaseImage {
    <#
    .SYNOPSIS
        Returns the path of the cached base VHDX of the Ubuntu cloud image, building it if needed.
    .DESCRIPTION
        Reads the release from wsl/ubuntu.lock.psd1, fetches that release's SHA256SUMS,
        and looks for <CacheDir>\base-<sha256>.vhdx. When absent it downloads the generic
        server cloud image, requires its SHA-256 to match (a mismatch deletes the download
        and throws), converts it with qemu-img, deletes the .img and removes older bases,
        except those in KeepParents. An old base that cannot be deleted is a warning.
        The download and the conversion use per-run names (a GUID suffix), so a concurrent
        run never deletes another's file in progress; when another run finished the same
        base first, that base is kept and this run's conversion dropped.
        The listing is fetched on every run; the image only when its hash is new.
    .PARAMETER CacheDir
        Cache directory (<VmRoot>\cache). Created when absent.
    .PARAMETER KeepParents
        Full paths of bases that kept test VMs' differencing disks depend on; never deleted.
    .OUTPUTS
        The full path of the base .vhdx.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$CacheDir,
        [AllowEmptyCollection()][string[]]$KeepParents = @()
    )

    $lock = Get-DistroLock
    $number = ([string]$lock.Name) -replace '^Ubuntu-', ''
    if (-not $script:ReleaseCodenames.ContainsKey($number)) {
        throw "No Ubuntu codename is known for release $number (lock name '$($lock.Name)'). Add it to TestVmImage.psm1."
    }
    $release = $script:ReleaseCodenames[$number]
    $directoryUri = "$script:ImageHost/$release/release"
    # The releases/<codename>/release directory names its images by version number
    # (ubuntu-26.04-server-cloudimg-amd64.img); the codename form exists only under
    # <codename>/current, a different directory.
    $imageName = "ubuntu-$number-server-cloudimg-amd64.img"

    $sums = Get-TestVmSha256Sums -Uri "$directoryUri/SHA256SUMS"
    if (-not $sums.ContainsKey($imageName)) { throw "SHA256SUMS at $directoryUri has no entry for $imageName." }
    $expected = [string]$sums[$imageName]

    if (-not (Test-Path -LiteralPath $CacheDir)) { New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null }
    $CacheDir = [System.IO.Path]::GetFullPath($CacheDir)
    $base = Join-Path $CacheDir "base-$expected.vhdx"
    if (Test-Path -LiteralPath $base) {
        # A base cached before Copy-TestVmDenseFile existed may still be sparse.
        Copy-TestVmDenseFile -Path $base
        return $base
    }

    if (-not (Get-QemuImgPath)) { throw 'qemu-img.exe was not found. Install the lab profile (QEMU), then retry.' }

    # Per-run names: a fixed name would let one run delete another's file in progress.
    $token = [guid]::NewGuid().ToString('N')
    $image = Join-Path $CacheDir "$imageName.$token"
    $partial = "$base.$token.partial"

    Write-Info "Downloading $imageName"
    try {
        Invoke-TestVmDownload -Uri "$directoryUri/$imageName" -OutFile $image
        $actual = (Get-FileHash -LiteralPath $image -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) { throw "SHA256 mismatch for ${imageName}: expected $expected, got $actual" }
        Write-Info 'Converting the image to VHDX'
        Convert-TestVmImage -Source $image -Destination $partial
        Copy-TestVmDenseFile -Path $partial
        # Another run may have finished the same base meanwhile, and its VM may hold it open.
        if (-not (Test-Path -LiteralPath $base)) { Move-Item -LiteralPath $partial -Destination $base }
    }
    finally {
        foreach ($leftover in $image, $partial) { Remove-Item -LiteralPath $leftover -Force -ErrorAction SilentlyContinue }
    }

    # A kept VM's differencing disk needs its parent: deleting it would destroy the evidence
    # of a FAIL, and a running -Keep VM holds it open.
    $keep = @(foreach ($parent in $KeepParents) { if ($parent) { [System.IO.Path]::GetFullPath($parent) } })
    foreach ($old in @(Get-ChildItem -LiteralPath $CacheDir -File -Filter 'base-*.vhdx' | Where-Object Name -NE (Split-Path -Leaf $base))) {
        if ($keep -contains $old.FullName) {
            Write-Verbose "Keeping $($old.Name): a kept test VM's disk depends on it."
            continue
        }
        try { Remove-Item -LiteralPath $old.FullName -Force }
        catch { Write-Warning "Could not delete the old base $($old.FullName): $($_.Exception.Message)" }
    }
    $base
}

Export-ModuleMember -Function Get-TestVmBaseImage, Get-TestVmSha256Sums, Get-QemuImgPath
