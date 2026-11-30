# Builds the NoCloud seed ISO through the inbox IMAPI2 file-system COM API
# (IMAPI2FS.MsftFileSystemImage). ISO9660 + Joliet, no extra tools, no elevation.
#
# This file is read by BOTH PowerShell 7 and Windows PowerShell 5.1 (the fallback when
# the COM class will not instantiate inside packaged pwsh, ADR-017), so it stays ASCII
# and uses nothing newer than 5.1. Called by Invoke-TestVmIsoBuilder in TestVmSeed.psm1.
#
# -Files is a '|' separated list (a pipe cannot appear in a Windows file name, and
# powershell.exe -File cannot pass an array).
param(
    [Parameter(Mandatory)][string]$Label,
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$Files
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not ('TestVmIsoStream' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

public static class TestVmIsoStream
{
    public static void Save(object comStream, string path, int blockSize, int totalBlocks)
    {
        IStream stream = (IStream)comStream;
        byte[] buffer = new byte[blockSize];
        IntPtr readPtr = Marshal.AllocHGlobal(sizeof(int));
        try
        {
            using (FileStream file = File.Create(path))
            {
                for (int i = 0; i < totalBlocks; i++)
                {
                    stream.Read(buffer, blockSize, readPtr);
                    int read = Marshal.ReadInt32(readPtr);
                    if (read <= 0) { break; }
                    file.Write(buffer, 0, read);
                }
            }
        }
        finally
        {
            Marshal.FreeHGlobal(readPtr);
        }
    }
}
'@
}

$staging = Join-Path ([System.IO.Path]::GetTempPath()) ('cidata-' + [guid]::NewGuid().ToString('N'))
$image = $null
$result = $null
$stream = $null
try {
    New-Item -ItemType Directory -Path $staging | Out-Null
    foreach ($file in $Files.Split('|')) {
        Copy-Item -LiteralPath $file -Destination (Join-Path $staging (Split-Path -Leaf $file))
    }
    $image = New-Object -ComObject 'IMAPI2FS.MsftFileSystemImage'
    $image.FileSystemsToCreate = 3    # 1 = ISO9660, 2 = Joliet; Joliet keeps user-data / meta-data intact
    $image.VolumeName = $Label
    $image.Root.AddTree($staging, $false)
    $result = $image.CreateResultImage()
    $stream = $result.ImageStream
    [TestVmIsoStream]::Save($stream.psobject.BaseObject, $Path, [int]$result.BlockSize, [int]$result.TotalBlocks)
}
finally {
    # Release the COM objects first: the image holds the staged files open, and the staging
    # directory (it holds user-data) must really be deleted.
    foreach ($com in $stream, $result, $image) {
        if ($null -ne $com) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($com.psobject.BaseObject) }
    }
    if (Test-Path -LiteralPath $staging) {
        try { Remove-Item -LiteralPath $staging -Recurse -Force }
        catch { Write-Warning "Could not delete the seed staging directory $staging (it holds user-data): $($_.Exception.Message)" }
    }
}
