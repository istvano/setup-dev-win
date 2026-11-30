#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

function Get-RequiredFeatures {
    <#
    .SYNOPSIS
        The Windows optional features this run needs.
    .DESCRIPTION
        Always VirtualMachinePlatform. Microsoft-Hyper-V-All only for the lab
        profile on Pro (Home cannot have it; preflight already refused that).
    .PARAMETER Profiles
        Selected profile names.
    .PARAMETER Edition
        The Get-EditionInfo result (needs IsPro).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'Returns the set of features; the name is the interface the stage and tests use.')]
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [string[]]$Profiles = @(),
        [Parameter(Mandatory)][hashtable]$Edition
    )
    $features = [System.Collections.Generic.List[string]]::new()
    $features.Add('VirtualMachinePlatform')
    if ('lab' -in $Profiles -and $Edition.IsPro) { $features.Add('Microsoft-Hyper-V-All') }
    return [string[]]$features
}

function Get-FeatureState {
    <#
    .SYNOPSIS
        Returns a feature's state: Enabled, Disabled, Absent or Unknown.
    .DESCRIPTION
        Reads Win32_OptionalFeature through CIM, which needs no elevation
        (the DISM feature cmdlet does, and may appear only under script/elevated).
        EnablePending cannot be seen here; a pending restart is reported by the
        elevated script's exit code 3010 instead.
    .PARAMETER Name
        The feature name.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)
    $escaped = $Name.Replace("'", "''")
    $feature = Get-CimInstance -ClassName Win32_OptionalFeature -Filter "Name='$escaped'" | Select-Object -First 1
    if ($null -eq $feature) { return 'Unknown' }
    # InstallState: 1 Enabled, 2 Disabled, 3 Absent. 1 seen as a standard user on the
    # acceptance machine (ADR-019); 2 and 3 are Microsoft's documented values.
    switch ([int]$feature.InstallState) {
        1 { return 'Enabled' }
        2 { return 'Disabled' }
        3 { return 'Absent' }
        default { return 'Unknown' }
    }
}

function Get-WslVersion {
    <#
    .SYNOPSIS
        The installed WSL version as [version], or $null when wsl is missing or fails.
    .DESCRIPTION
        Parses the first dotted version in `wsl --version`. Invoke-Native sets
        WSL_UTF8=1, so the bytes are UTF-8; PowerShell decodes with the console
        encoding, but the version line is ASCII in both, so the regex is robust.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param()
    try {
        $result = Invoke-Native -FilePath 'wsl.exe' -ArgumentList @('--version')
    }
    catch {
        return $null
    }
    foreach ($line in $result.Output) {
        if ($line -match '\d+\.\d+\.\d+(\.\d+)?') { return [version]$Matches[0] }
    }
    return $null
}

function Test-RebootPending {
    <#
    .SYNOPSIS
        True when Windows servicing reports a pending restart.
    .DESCRIPTION
        Reads the Component Based Servicing RebootPending key, which a feature
        enable or package install sets until the next boot. Readable without
        elevation. It catches a restart owed by an earlier run that failed after
        enabling a feature, so the WSL stage never runs on a half-enabled platform.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return [bool](Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
}

function Get-CurrentUserSid {
    <#
    .SYNOPSIS
        The current user's SID string.
    .DESCRIPTION
        Internal and mockable. Read from the process identity; needs no elevation.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function Get-CurrentTokenGroupSid {
    <#
    .SYNOPSIS
        The group SID strings in this process's token.
    .DESCRIPTION
        Internal and mockable. Needs no elevation. Group membership can change before
        the token does: a member added since sign-in is not in it yet.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    return @([System.Security.Principal.WindowsIdentity]::GetCurrent().Groups | ForEach-Object { $_.Value })
}

function Test-HyperVAdminMember {
    <#
    .SYNOPSIS
        True when the current user is a member of Hyper-V Administrators (S-1-5-32-578).
    .DESCRIPTION
        Matched by SID, never by the localised group name. True at once when the
        token already holds the group. Otherwise reads the group's membership, which
        a standard user may do, so it turns true as soon as the elevated script has
        added the user, before the sign-out that puts the group into the user's
        token. Get-LocalGroupMember fails on a group with an orphaned or Entra ID
        member, hence the token first. An unreadable group (for example before
        Hyper-V is enabled) is false.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try {
        if (@(Get-CurrentTokenGroupSid) -contains 'S-1-5-32-578') { return $true }
    }
    catch {
        Write-Verbose "The token's groups could not be read: $($_.Exception.Message)"
    }
    $sid = Get-CurrentUserSid
    try {
        $members = @(Get-LocalGroupMember -SID 'S-1-5-32-578')
    }
    catch {
        return $false
    }
    return [bool]($members | Where-Object { $_.SID.Value -eq $sid })
}

function Get-LabProfileText {
    <#
    .SYNOPSIS
        The -Profiles value to suggest for a lab step: the given profiles with lab added once.
    .DESCRIPTION
        Shared by test-vm's refusals and verify's hints, so a suggested command keeps
        every recorded profile: setup.ps1 records what -Profiles names, and
        -Profiles lab alone would drop the rest. An empty list gives the placeholder
        '<your profiles>,lab'.
    .PARAMETER Profiles
        Comma-separated profiles (the recorded or selected ones); may be empty.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Profiles = '')
    $list = @($Profiles -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($list.Count -eq 0) { return '<your profiles>,lab' }
    if ($list -notcontains 'lab') { $list += 'lab' }
    return ($list -join ',')
}

Export-ModuleMember -Function Get-RequiredFeatures, Get-FeatureState, Get-WslVersion, Test-RebootPending, Get-CurrentUserSid,
Get-CurrentTokenGroupSid, Test-HyperVAdminMember, Get-LabProfileText
