# PowerToys — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** PowerToys installs with the default profiles, and on first setup only Awake, Hosts File Editor and FancyZones are left enabled and diagnostic data is off; later runs never revert the operator's own changes.

**Architecture:** A catalogue entry in `profiles/apps.psd1`; a new `script/lib/PowerToys.psm1` that drives PowerToys' own Settings CLI (`list --json`, `enable`, `disable`) with PowerToys closed, records completion once in the state file, and touches the diagnostic-data registry value only when it is on; a call from the dotfiles stage; two INFO lines in verify.

**Tech Stack:** PowerShell 7.6, Pester 6.2.0, PSScriptAnalyzer 1.25.0, winget.

**Spec:** `docs/superpowers/specs/2026-11-29-powertoys-design.md`

## Global Constraints

- Every `.psm1`/`.ps1` starts as the repo's do: `#Requires -Version 7.6`, `Set-StrictMode -Version Latest`, `$ErrorActionPreference = 'Stop'`, `$PSNativeCommandUseErrorActionPreference = $true`; comment-based help on every exported function; `[CmdletBinding()]`, `[OutputType()]`.
- Gate: `pwsh -NoLogo -NoProfile -File script/test.ps1 -RequireLinters` (PSScriptAnalyzer, formatting check, Pester) must pass. CI runs it on `windows-2025`.
- Keep set, exactly: `Awake`, `FancyZones`, `Hosts` (the Settings CLI's module names, matched case-insensitively).
- Settings CLI: `PowerToys.Settings.CLI.exe` — `list --json` prints a flat `{"<Module>": true|false}` object; `enable <module>` / `disable <module>` require PowerToys to be exited; exit 0 success, 1 failure.
- Install folders: per-user `$env:LOCALAPPDATA\PowerToys`, machine-wide `$env:ProgramFiles\PowerToys`; the CLI is in their `bin` subfolder; the tray app is `PowerToys.exe` in the install folder.
- Settings file to back up: `$env:LOCALAPPDATA\Microsoft\PowerToys\settings.json`.
- Diagnostic data: `HKCU:\Software\Classes\PowerToys`, value `AllowDataDiagnostics`; off when absent; when present and non-zero, write `0` with the SAME value kind; never create it.
- No Group Policy keys (`Software\Policies\PowerToys`) are ever written.
- The state-file setting that records completion is named `powertoysSeeded`, value `'true'`, written only after every step succeeded.
- The step runs non-elevated (the dotfiles stage already refuses elevation).
- Never put credentials, private addresses or machine-specific absolute paths in tracked files.
- Commit after each task; messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **PowerToys installed but never started**: the Settings CLI may find no settings yet. `list --json` failing or printing nothing must change nothing, warn, and not record `powertoysSeeded` (so the next run retries). Test in Task 2.
2. **Re-running after the operator re-enabled a utility**: with `powertoysSeeded` recorded, no CLI `enable`/`disable` is ever called, even if the state differs. Test in Task 2.
3. **PowerToys running elevated or refusing to close**: the bounded close times out → no `enable`/`disable` call, a warning, nothing recorded, and PowerToys is not started a second time. Test in Task 2.
4. **One `disable` call fails mid-way**: stop at that module, warn naming it, restart PowerToys if it was running, do not record `powertoysSeeded`. Test in Task 2.
5. **`-Plan` on a machine without PowerToys**: describes the step, calls nothing. Test in Task 3.

---

### Task 1: Catalogue entry and its records

**Files:**
- Modify: `profiles/apps.psd1` (`productivity`)
- Modify: `tests/Apps.Tests.ps1` (~line 50, the `productivity` expectation)
- Modify: `docs/DECISIONS.md` ADR-022 (~line 449: "9 packages today: … productivity 1" → 10, productivity 2) and README.md profile table row `productivity`

**Interfaces:** Produces the catalogue id `Microsoft.PowerToys`, name `PowerToys`, in `productivity`, after Obsidian.

- [ ] **Step 1: Test first.** In `tests/Apps.Tests.ps1`, the `productivity` row becomes `@('Obsidian.Obsidian', 'Microsoft.PowerToys')`.
- [ ] **Step 2:** Run the gate (or `Invoke-Pester tests/Apps.Tests.ps1`) — expected FAIL on the productivity row.
- [ ] **Step 3: Implement.** Add `@{ Id = 'Microsoft.PowerToys'; Name = 'PowerToys' }` to `productivity` (no `Scope`, no `Source`: winget source, its default per-user install). Update ADR-022's count sentence to `10 packages today: core 4, dev 2, security 2, productivity 2, plus the font` and README's row to `Obsidian, PowerToys`. Check `tests/Repo.Tests.ps1` or any other test asserting the default count or README table and update it to match.
- [ ] **Step 4:** Gate — PASS.
- [ ] **Step 5: Commit** `feat: PowerToys in the default productivity profile`.

### Task 2: `script/lib/PowerToys.psm1`

**Files:**
- Create: `script/lib/PowerToys.psm1`
- Modify: `script/lib/State.psm1` (`ValidateSet` of `Get-SetupSetting`, `Set-SetupSetting`, `Resolve-SetupSetting` gains `'powertoysSeeded'`; its header comment lists it)
- Create: `tests/PowerToys.Tests.ps1`
- Modify: `tests/State.Tests.ps1` if it asserts the setting names

**Interfaces (all in PowerToys.psm1; internal ones are separate functions so Pester can mock them):**
- `Get-PowerToysCliPath` → `[string]` full path of `PowerToys.Settings.CLI.exe` (via `Get-Command`, else the two `bin` folders), or `$null`. Internal.
- `Get-PowerToysExePath` → `[string]` path of `PowerToys.exe` (the CLI's parent of `bin`), or `$null`. Internal.
- `Get-PowerToysModuleState -CliPath [string]` → `[hashtable]` module name → `[bool]`, from `list --json` through `Invoke-Native` (Common.psm1); throws on a non-zero exit, empty output or JSON that is not an object of booleans. Internal.
- `Get-PowerToysModulePlan -State [hashtable] -Keep [string[]]` → `[hashtable]` with `Disable` (enabled modules not in Keep, sorted), `Enable` (Keep modules present but off), `Missing` (Keep names absent from State); case-insensitive. Exported (pure; tested directly).
- `Stop-PowerToysForSettings -TimeoutSeconds [int] = 20` → `[bool]` `$true` when PowerToys was running and is now closed, `$false` when it was not running; throws when it is still running after the timeout. Uses `Get-Process -Name PowerToys`, `CloseMainWindow()`/`Stop-Process` (no `-Force` on the first attempt; the brief's choice of a graceful-then-forced sequence within the bound is the implementer's, documented in a comment). Internal.
- `Get-PowerToysDiagnosticData` → `[hashtable]` `@{ Present = [bool]; Value = [long]; Kind = [Microsoft.Win32.RegistryValueKind] }`. Internal.
- `Disable-PowerToysDiagnosticData` → `[bool]` `$true` when it wrote 0 (present and non-zero), else `$false`; writes with the existing kind via `Set-ItemProperty -Type`. Internal.
- `Initialize-PowerToys [-Plan]` → `[string]` one of `already-done`, `not-installed`, `seeded`, `missing-modules`, `failed`. Exported. Order: (1) `Get-SetupSetting -Name powertoysSeeded` is `'true'` → `already-done`, nothing else called. (2) no CLI → `not-installed`. (3) read state; `Missing` non-empty → warn `PowerToys does not list <names>; left unchanged. Its modules: <sorted list>` → `missing-modules`. (4) back up the settings file if present (timestamped copy beside it, `settings.json.backup.<yyyyMMddTHHmmssZ>` UTC). (5) `Stop-PowerToysForSettings`. (6) `disable` each of `Disable`, then `enable` each of `Enable`, through `Invoke-Native`; the first failure warns `PowerToys: could not <enable|disable> <module>; nothing recorded, the next setup run retries.` and → `failed` (after step 8). (7) `Disable-PowerToysDiagnosticData`. (8) if it was running, start `PowerToys.exe` again. (9) on full success `Set-SetupSetting -Name powertoysSeeded -Value 'true'`, `Write-Ok 'PowerToys set up: Awake, Hosts File Editor and FancyZones on, other utilities off, diagnostic data off. Later changes are yours.'` → `seeded`. Any exception in 3–8 → warn with its message → `failed` (PowerToys restarted if it had been closed). `-Plan` prints what it would do and returns without calling the CLI, the process or the registry.

- [ ] **Step 1: Write `tests/PowerToys.Tests.ps1`** (mocks follow `tests/TerminalSettings.Tests.ps1` / `-ModuleName PowerToys`; no real PowerToys, registry or process). Cases:
  - `Get-PowerToysModulePlan`: state `@{ Awake=$true; FancyZones=$false; Hosts=$false; ColorPicker=$true; PowerLauncher=$false; Peek=$true }`, keep `Awake,FancyZones,Hosts` → Disable `ColorPicker,Peek`, Enable `FancyZones,Hosts`, Missing empty; keep names in another case still match; state without `Hosts` → Missing `Hosts`.
  - `Get-PowerToysModuleState`: valid JSON → hashtable of bools; empty output, non-object JSON, a non-boolean value, and a non-zero exit each throw.
  - `Initialize-PowerToys`: already recorded → `already-done` and no CLI call (Review Focus 2); no CLI → `not-installed`; `list` throws → `failed`, nothing recorded (Review Focus 1); missing keep name → `missing-modules`, no enable/disable, nothing recorded; happy path with PowerToys running → backup made, process stopped, exactly `disable ColorPicker`, `disable Peek`, `enable FancyZones`, `enable Hosts` invoked, PowerToys started once, `Set-SetupSetting powertoysSeeded true` called once, returns `seeded`; not running → not started afterwards; close timeout → `failed`, no enable/disable, no start, nothing recorded (Review Focus 3); a failing `disable Peek` → no further CLI calls, PowerToys restarted, nothing recorded, `failed` (Review Focus 4); diagnostic data present `1` as DWord → written `0` as DWord; present `1` as QWord → written `0` as QWord; absent → not written, not created; `-Plan` → no CLI, process or registry call.
- [ ] **Step 2:** `Invoke-Pester tests/PowerToys.Tests.ps1` (or the gate) — expected FAIL (module missing).
- [ ] **Step 3: Implement** the module and the `State.psm1` ValidateSet change.
- [ ] **Step 4:** Gate — PASS (PSScriptAnalyzer clean, formatting clean, all Pester green).
- [ ] **Step 5: Commit** `feat: set PowerToys up once through its Settings CLI`.

### Task 3: Wire into the dotfiles stage and verify; records

**Files:**
- Modify: `script/stages/Dotfiles.psm1` (import PowerToys.psm1; call after the Terminal merge; `-Plan` text; help text)
- Modify: `script/stages/Verify.psm1` (informational block)
- Test: `tests/Setup.Tests.ps1` or a new `Describe` in `tests/PowerToys.Tests.ps1` for the stage wiring; `tests/Verify.Tests.ps1` for the INFO lines
- Modify: `docs/DECISIONS.md` (new ADR-029), `docs/OPERATIONS.md` (new "PowerToys" subsection under "Manual settings"), README (one line if it lists what the dotfiles stage does)

**Interfaces:** Consumes `Initialize-PowerToys [-Plan]` (Task 2), `Get-SetupSetting -Name powertoysSeeded`. Verify reads diagnostic data through an exported read-only `Test-PowerToysDiagnosticDataOn` → `[bool]` (add it to PowerToys.psm1 here, tested here).

Behaviour:
- Dotfiles stage: after the Terminal block, in its own `try/catch` (a PowerToys problem warns, never fails the stage — same rule as ADR-024): `switch (Initialize-PowerToys)`; `not-installed` → `Write-Info 'PowerToys is not installed yet; its one-time setup runs on a later setup run.'`; `already-done` → nothing printed; other results already printed their own line. `-Plan`: one `Write-Info` line: `Would set PowerToys up once (only Awake, Hosts File Editor and FancyZones on; diagnostic data off) if it is installed and not set up yet.` added to the existing `-Plan` branch, which returns before any PowerToys call.
- Verify (informational block, never counted as a failure): `INFO PowerToys one-time setup: done` or `not done yet (runs with the dotfiles stage once PowerToys is installed)`; and only when `Test-PowerToysDiagnosticDataOn` is `$true`: `INFO PowerToys diagnostic data: on (switch it off in PowerToys Settings > General)`.
- ADR-029 "PowerToys: three utilities on, set up once" (status accepted, 2026-11-29): operator decisions (Awake mainly, plus Hosts File Editor and FancyZones; other utilities off; Awake passive; diagnostic data off; later manual changes never reverted); the Settings CLI chosen over editing `settings.json`, DSC and Group Policy, with reasons; the diagnostic-data rule (only when found on, same kind; off by default since v0.86); how to redo the setup (remove `powertoysSeeded` from `settings` in the state file, path from `Get-StatePath`).
- OPERATIONS: what the first run sets, that nothing is enforced later, how to redo it, and an on-machine acceptance list: PowerToys installs; Settings shows only the three utilities on; Awake off in the tray; toggling another utility on survives a second `script\setup.ps1` run; verify shows the INFO line.

- [ ] **Step 1: Tests first** (stage calls `Initialize-PowerToys` exactly once outside `-Plan` and never in `-Plan`; a throw from it leaves the stage result `done` with a warning; verify prints the two INFO variants and the diagnostic line only when on; `Test-PowerToysDiagnosticDataOn` true for a non-zero value, false when absent or zero).
- [ ] **Step 2:** Gate — expected FAIL.
- [ ] **Step 3: Implement** the wiring, the verify lines and the docs.
- [ ] **Step 4:** Gate — PASS.
- [ ] **Step 5: Commit** `feat: dotfiles stage sets PowerToys up once; verify reports it` and `docs: ADR-029, PowerToys set up once`.
