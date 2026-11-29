#Requires -Version 7.6
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force
# No -Force: share the State instance the runner loaded, so a reload cannot orphan its mocks or state.
Import-Module (Join-Path $PSScriptRoot 'State.psm1')

# PowerToys, set up once (starting values, never enforced): Awake, Hosts File Editor and
# FancyZones on, every other utility off, diagnostic data off. Everything goes through
# PowerToys' own Settings CLI (list --json, enable, disable); its settings.json is never
# edited by hand and no Group Policy key (Software\Policies\PowerToys) is ever written,
# because those policies lock the operator out of changing a utility. Completion is
# recorded as the state-file setting powertoysSeeded, only after every step succeeded,
# and once recorded the step never runs again: the operator's later changes win.

# The Settings CLI's module names, matched case-insensitively.
$script:KeepModules = @('Awake', 'FancyZones', 'Hosts')
$script:CliName = 'PowerToys.Settings.CLI.exe'
# Off when absent (the default since v0.86). Its value kind is undocumented, so a value
# found on is set to 0 with the kind it already has, and an absent value is never created.
$script:DiagnosticKey = 'HKCU:\Software\Classes\PowerToys'
$script:DiagnosticValueName = 'AllowDataDiagnostics'

function Get-PowerToysInstallFolder {
    # Internal. The install folders, in order: per-user, then machine-wide.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    foreach ($root in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
        if ($root) { Join-Path -Path $root -ChildPath 'PowerToys' }
    }
}

function Get-PowerToysExePath {
    # Internal, mockable. PowerToys.exe from an install folder (per-user first), never from
    # wherever PATH finds the CLI: a shim, link or copy on PATH says nothing about where
    # PowerToys.exe is. $null when neither install folder holds it.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    foreach ($folder in @(Get-PowerToysInstallFolder)) {
        $exe = Join-Path -Path $folder -ChildPath 'PowerToys.exe'
        if (Test-Path -LiteralPath $exe -PathType Leaf) { return $exe }
    }
    return $null
}

function Get-PowerToysCliPath {
    # Internal, mockable. PowerToys.Settings.CLI.exe: the bin folder of the install that holds
    # PowerToys.exe first, then the per-user and machine-wide bin folders, and PATH last (right
    # after an install this session's PATH is stale). $null when PowerToys is not installed.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $folders = [System.Collections.Generic.List[string]]::new()
    $exe = Get-PowerToysExePath
    if ($exe) { $folders.Add((Split-Path -Parent $exe)) }
    foreach ($folder in @(Get-PowerToysInstallFolder)) { $folders.Add($folder) }
    foreach ($folder in $folders) {
        $candidate = Join-Path -Path $folder -ChildPath 'bin' -AdditionalChildPath $script:CliName
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $found = Get-Command -Name $script:CliName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return [string]$found.Source }
    return $null
}

function Get-PowerToysSettingsPath {
    # Internal, mockable. PowerToys' general settings file, backed up before the one-time setup.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Microsoft' -AdditionalChildPath 'PowerToys', 'settings.json')
}

function Get-PowerToysModuleState {
    # Internal. Module name -> enabled, from `list --json`. Throws (Invoke-Native does) on a non-zero
    # exit, on empty output and on anything but a flat JSON object of booleans (fail closed).
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$CliPath)
    $run = Invoke-Native -FilePath $CliPath -ArgumentList @('list', '--json')
    $text = (@($run.Output) -join "`n").Trim()
    if (-not $text) { throw 'The PowerToys Settings CLI printed nothing for list --json.' }
    try { $parsed = ConvertFrom-Json -InputObject $text -AsHashtable -NoEnumerate }
    catch { throw "The PowerToys Settings CLI printed something other than JSON for list --json: $($_.Exception.Message)" }
    if ($parsed -isnot [System.Collections.IDictionary]) { throw 'The PowerToys Settings CLI did not print a JSON object for list --json.' }
    # A fresh (case-insensitive) hashtable: ConvertFrom-Json -AsHashtable is case-sensitive.
    $state = @{}
    foreach ($key in $parsed.Keys) {
        $name = [string]$key
        $value = $parsed[$key]
        if ($value -isnot [bool]) { throw "The PowerToys Settings CLI reported '$value' for $name, not true or false." }
        if ($state.ContainsKey($name)) { throw "The PowerToys Settings CLI listed $name twice." }
        $state[$name] = $value
    }
    return $state
}

function Get-PowerToysModulePlan {
    <#
    .SYNOPSIS
        Decides which PowerToys modules to disable and enable so that only the keep set is on.
    .DESCRIPTION
        Pure. Names are compared case-insensitively; the names in Disable and Enable are
        spelled as State lists them, which is what the Settings CLI accepts.
    .PARAMETER State
        Module name -> enabled, as the Settings CLI's list --json reports it.
    .PARAMETER Keep
        The modules that stay on.
    .OUTPUTS
        @{ Disable = enabled modules not in Keep, sorted; Enable = Keep modules present but
        off, sorted; Missing = Keep names State does not list }
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][hashtable]$State,
        [Parameter(Mandatory)][string[]]$Keep
    )
    $names = @($State.Keys | ForEach-Object { [string]$_ })
    $disable = @($names | Where-Object { $State[$_] -and $_ -notin $Keep } | Sort-Object)
    $enable = [System.Collections.Generic.List[string]]::new()
    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($want in $Keep) {
        $match = @($names | Where-Object { $_ -ieq $want })
        if ($match.Count -eq 0) {
            $missing.Add($want)
        }
        elseif (-not $State[$match[0]]) {
            $enable.Add($match[0])
        }
    }
    return @{
        Disable = [string[]]$disable
        Enable = [string[]]@($enable | Sort-Object)
        Missing = [string[]]$missing.ToArray()
    }
}

function Get-PowerToysProcess {
    # Internal, mockable. The PowerToys runner processes of this logon session; another
    # user's PowerToys is not this setup's to close.
    [CmdletBinding()]
    [OutputType([System.Diagnostics.Process])]
    param()
    $session = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    Get-Process -Name 'PowerToys' -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }
}

function Stop-PowerToysForSettings {
    # Internal. The Settings CLI's enable and disable need PowerToys exited. Returns $true
    # when PowerToys was running and is now closed, $false when it was not running, and
    # throws when it is still running after TimeoutSeconds.
    #
    # The sequence, within one bound: CloseMainWindow first. The runner is a tray application
    # whose only window is hidden, so CloseMainWindow normally returns $false, and then
    # nothing was asked and waiting would be dead time: Stop-Process follows at once. If some
    # runner did accept the request, it gets half the bound to exit before Stop-Process ends
    # it. Stop-Process runs without -Force: these are this session's own processes, so -Force
    # would only skip a confirmation that is never asked. The bound's rest waits for the exit.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Internal; Initialize-PowerToys -Plan never calls it.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'PowerToys and its settings are names; the interface is fixed.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param([ValidateRange(1, 600)][int]$TimeoutSeconds = 20)
    $running = @(Get-PowerToysProcess)
    if ($running.Count -eq 0) { return $false }
    $asked = $false
    foreach ($runner in $running) { if ($runner.CloseMainWindow()) { $asked = $true } }
    $polls = $TimeoutSeconds * 4
    $stopAt = 0
    if ($asked) { $stopAt = [int]($polls / 2) }
    else { Stop-Process -Id @($running | ForEach-Object { $_.Id }) -ErrorAction SilentlyContinue }
    for ($i = 1; $i -le $polls; $i++) {
        Start-Sleep -Milliseconds 250
        $left = @(Get-PowerToysProcess)
        if ($left.Count -eq 0) { return $true }
        if ($i -eq $stopAt) {
            Stop-Process -Id @($left | ForEach-Object { $_.Id }) -ErrorAction SilentlyContinue
        }
    }
    # One last look: a runner that exited just after the final poll is closed, not running,
    # so the caller must know to start it again.
    if (@(Get-PowerToysProcess).Count -eq 0) { return $true }
    throw "PowerToys is still running $TimeoutSeconds seconds after it was asked to close. Quit it from its tray icon and run setup again."
}

function Get-PowerToysDiagnosticData {
    # Internal. @{ Present; Value; Kind } of AllowDataDiagnostics. Reads DWord, QWord and a
    # numeric String; throws on any other kind, which this setup does not interpret.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Diagnostic data is PowerToys'' own name for the setting.')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    $absent = @{ Present = $false; Value = [long]0; Kind = [Microsoft.Win32.RegistryValueKind]::Unknown }
    $key = Get-Item -LiteralPath $script:DiagnosticKey -ErrorAction SilentlyContinue
    if ($null -eq $key) { return $absent }
    try {
        if (@($key.GetValueNames()) -notcontains $script:DiagnosticValueName) { return $absent }
        $kind = [Microsoft.Win32.RegistryValueKind]$key.GetValueKind($script:DiagnosticValueName)
        $raw = $key.GetValue($script:DiagnosticValueName)
    }
    finally {
        if ($key -is [System.IDisposable]) { $key.Dispose() }
    }
    $number = [long]0
    if ($kind -in @([Microsoft.Win32.RegistryValueKind]::DWord, [Microsoft.Win32.RegistryValueKind]::QWord)) {
        $number = [long]$raw
    }
    elseif ($kind -in @([Microsoft.Win32.RegistryValueKind]::String, [Microsoft.Win32.RegistryValueKind]::ExpandString)) {
        if (-not [long]::TryParse([string]$raw, [ref]$number)) { throw "PowerToys diagnostic data ($($script:DiagnosticValueName)) holds '$raw', not a number; left unchanged." }
    }
    else {
        throw "PowerToys diagnostic data ($($script:DiagnosticValueName)) has the value kind $kind, which this setup does not interpret; left unchanged."
    }
    return @{ Present = $true; Value = $number; Kind = $kind }
}

function Test-PowerToysDiagnosticDataOn {
    <#
    .SYNOPSIS
        Whether PowerToys diagnostic data is on: AllowDataDiagnostics present and non-zero.
    .DESCRIPTION
        Read-only and never throws: an absent value, zero, or a value that cannot be read or
        interpreted is $false (off is the default since v0.86). Used by verify.
    .OUTPUTS
        [bool]
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Diagnostic data is PowerToys'' own name for the setting.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try {
        $data = Get-PowerToysDiagnosticData
        return [bool]($data.Present -and $data.Value -ne 0)
    }
    catch {
        return $false
    }
}

function Disable-PowerToysDiagnosticData {
    # Internal. Writes 0 with the existing value kind when the value is present and non-zero
    # and returns $true; otherwise writes nothing, creates nothing and returns $false. Data is
    # a Get-PowerToysDiagnosticData result already read (and so validated); read when omitted.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Diagnostic data is PowerToys'' own name for the setting.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param([hashtable]$Data)
    $current = if ($PSBoundParameters.ContainsKey('Data')) { $Data } else { Get-PowerToysDiagnosticData }
    if (-not $current.Present -or $current.Value -eq 0) { return $false }
    $zero = switch ($current.Kind) {
        ([Microsoft.Win32.RegistryValueKind]::DWord) { [int]0 }
        ([Microsoft.Win32.RegistryValueKind]::QWord) { [long]0 }
        default { '0' }
    }
    Set-ItemProperty -LiteralPath $script:DiagnosticKey -Name $script:DiagnosticValueName -Value $zero -Type $current.Kind
    return $true
}

function Backup-PowerToysSettingsFile {
    # Internal. Copies settings.json to settings.json.backup.<UTC stamp> beside it; $null when there is no file.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $path = Get-PowerToysSettingsPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $stamp = [DateTime]::UtcNow.ToString('yyyyMMdd\THHmmss\Z')
    $backup = "$path.backup.$stamp"
    Copy-Item -LiteralPath $path -Destination $backup
    Write-Info "PowerToys settings saved as $backup before the one-time setup."
    return $backup
}

function Initialize-PowerToys {
    <#
    .SYNOPSIS
        Sets PowerToys up once: Awake, Hosts File Editor and FancyZones on, every other utility off, diagnostic data off.
    .DESCRIPTION
        Never throws: every problem is a warning and a return value, and only 'seeded'
        records anything. In order:
        1. The state file is read; when it records powertoysSeeded the result is
           already-done, and an unreadable state file is failed with nothing changed.
        2. -Plan describes the step and returns planned.
        3. No Settings CLI: not-installed. No PowerToys.exe in an install folder (so
           PowerToys could not be started again once closed): failed, nothing changed.
        4. Everything is read and validated before any change: the CLI's list --json
           (a keep module it does not list is missing-modules, nothing changed) and the
           AllowDataDiagnostics value (unreadable or an unsupported kind is failed,
           nothing changed).
        5. AllowDataDiagnostics is set to 0, with its own kind, only when present and on,
           before any other change: each Settings CLI call sends a telemetry event while
           it is on.
        6. Only when some module must be disabled or enabled: settings.json is backed
           up, PowerToys is closed if running (one that will not close is failed),
           every enabled module outside the keep set is disabled and every keep module
           that is off is enabled; the first failing call stops the changes.
        7. PowerToys is started again if it was closed, whatever happened in 6.
        8. powertoysSeeded is recorded, and the result is seeded.
        Runs non-elevated; writes no Group Policy key.
    .PARAMETER Plan
        Describe what would happen and return planned (or already-done when recorded);
        call neither the Settings CLI, the process nor the registry.
    .OUTPUTS
        Exactly one of: already-done, planned, not-installed, missing-modules, failed, seeded.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'PowerToys is the product name.')]
    [CmdletBinding()]
    [OutputType([string])]
    param([switch]$Plan)

    try {
        $recorded = Get-SetupSetting -Name 'powertoysSeeded'
    }
    catch {
        Write-Warn "PowerToys setup skipped: the state file could not be read ($($_.Exception.Message)); PowerToys left unchanged."
        return 'failed'
    }
    if ($recorded -eq 'true') { return 'already-done' }
    if ($Plan) {
        Write-Info 'Would set PowerToys up once, when it is installed: back up its settings.json, close it, turn Awake, Hosts File Editor and FancyZones on and every other utility off through its Settings CLI, set diagnostic data to 0 only if it is on, start it again, then record powertoysSeeded.'
        return 'planned'
    }

    $wasRunning = $false
    $exe = $null
    $result = 'seeded'
    try {
        $cli = Get-PowerToysCliPath
        if (-not $cli) { return 'not-installed' }
        $exe = Get-PowerToysExePath
        if (-not $exe) {
            Write-Warn 'PowerToys.exe not found in its install folder; PowerToys left unchanged.'
            return 'failed'
        }
        $state = Get-PowerToysModuleState -CliPath $cli
        $changes = Get-PowerToysModulePlan -State $state -Keep $script:KeepModules
        if ($changes.Missing.Count -gt 0) {
            $listed = @($state.Keys | Sort-Object) -join ', '
            Write-Warn "PowerToys does not list $($changes.Missing -join ', '); left unchanged. Its modules: $listed"
            return 'missing-modules'
        }
        $diagnostic = Get-PowerToysDiagnosticData
        # Diagnostic data goes first: each Settings CLI call below sends a telemetry event while
        # it is on. Same kind, never created; a failure here changes nothing else.
        if (Disable-PowerToysDiagnosticData -Data $diagnostic) {
            Write-Info 'PowerToys diagnostic data was on; it is now off.'
        }
        $actions = [System.Collections.Generic.List[string[]]]::new()
        foreach ($module in $changes.Disable) { $actions.Add([string[]]@('disable', $module)) }
        foreach ($module in $changes.Enable) { $actions.Add([string[]]@('enable', $module)) }
        if ($actions.Count -gt 0) {
            $null = Backup-PowerToysSettingsFile
            $wasRunning = Stop-PowerToysForSettings
            foreach ($action in $actions) {
                try {
                    $null = Invoke-Native -FilePath $cli -ArgumentList $action
                }
                catch {
                    Write-Warn "PowerToys: could not $($action[0]) $($action[1]); nothing recorded, the next setup run retries."
                    $result = 'failed'
                    break
                }
            }
        }
    }
    catch {
        Write-Warn "PowerToys was not set up: $($_.Exception.Message) Nothing recorded, the next setup run retries."
        $result = 'failed'
    }

    if ($wasRunning) {
        try {
            Start-Process -FilePath $exe
        }
        catch {
            Write-Warn "PowerToys could not be started again: $($_.Exception.Message) Start it from the Start menu; nothing recorded."
            $result = 'failed'
        }
    }
    if ($result -ne 'seeded') { return 'failed' }

    try {
        Set-SetupSetting -Name 'powertoysSeeded' -Value 'true'
    }
    catch {
        Write-Warn "PowerToys is set up, but recording it failed: $($_.Exception.Message) The next setup run repeats it."
        return 'failed'
    }
    Write-Ok 'PowerToys set up: Awake, Hosts File Editor and FancyZones on, other utilities off, diagnostic data off. Later changes are yours.'
    return 'seeded'
}

Export-ModuleMember -Function Get-PowerToysModulePlan, Initialize-PowerToys, Test-PowerToysDiagnosticDataOn
