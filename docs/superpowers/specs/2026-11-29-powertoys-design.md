# PowerToys: Awake, Hosts File Editor and FancyZones, set up once

Status: draft for operator approval, 2026-11-29. A small change (short design).

## Intent

The operator uses PowerToys mainly for **Awake**, and also wants **Hosts File Editor** and
**FancyZones**. Every other PowerToys utility starts disabled, Awake starts in its passive
mode (off until toggled from the tray), and PowerToys' diagnostic data is off. These are
**starting values**: once set, the operator's own changes in PowerToys are never reverted.

## Goals, non-goals, anti-goals

- Goal: `Microsoft.PowerToys` installs with the default `productivity` profile.
- Goal: on first setup, utilities other than Awake, Hosts File Editor and FancyZones are disabled, those three enabled, and diagnostic data is off.
- Non-goal: enforcing that state on later runs, or configuring individual utilities (shortcuts, FancyZones layouts, Awake timers).
- Anti-goal: Group Policy (`HKLM/HKCU\Software\Policies\PowerToys`). Its "Configure enabled state" policies lock the user out of changing a utility, the opposite of "my manual changes win".
- Anti-goal: writing PowerToys' JSON or registry values by guesswork.

## Facts (verified 2026-11-29 against Microsoft's docs and the PowerToys source)

- Winget id `Microsoft.PowerToys`; per-user install by default (`%LOCALAPPDATA%\PowerToys`); the installer puts `...\PowerToys\bin` on the user PATH.
- **Settings CLI** (`PowerToys.Settings.CLI.exe`, in `bin`, stable since v0.102): `list [--json]`, `status <module> [--json]`, `enable <module>`, `disable <module>`; exit 0 on success, 1 on failure. `list --json` prints a flat `{"<Module>": true|false}` map. `list`/`status` work while PowerToys runs; `enable`/`disable` require PowerToys to be exited first and apply at its next start.
- Module names are PowerToys' internal names (e.g. `FancyZones`, `AlwaysOnTop`, `PowerLauncher`); the exact names for Awake and Hosts File Editor are read from `list` on the machine (the settings source uses `Awake` and `Hosts`).
- **Diagnostic data** is the registry value `HKCU\Software\Classes\PowerToys\AllowDataDiagnostics` and has been **off by default since v0.86**. Its value type is not documented, and the PowerToys issue tracker records corrupted values written with the wrong type.
- **Awake** defaults to `mode: PASSIVE` (keeps the selected power plan), which is "off until I toggle it", so nothing is written for Awake.

## Approaches (operator chose A, then its refinement)

- **A. Set PowerToys up through its own tooling, once (chosen).** Close PowerToys, use the Settings CLI to disable every utility `list --json` reports except the three and enable those three, start PowerToys again. Diagnostic data is touched only if found on, set to 0 with its existing type. This refines the originally approved "edit settings.json once": the CLI is PowerToys' own interface for exactly this and avoids hand-editing its JSON.
- B. PowerToys' DSC resource: rejected; it means `winget configure`/`Invoke-DscResource` (ADR-020 moved away from those) and enforces state on every run.
- C. Group Policy: rejected; it locks the user out (anti-goal).

## Design

1. **Catalogue.** `profiles/apps.psd1` `productivity` gains `@{ Id = 'Microsoft.PowerToys'; Name = 'PowerToys' }` (default set 10 of 40). ADR-022's counts and README's table are updated.
2. **One-time setup step** in the dotfiles stage (non-elevated, after the Terminal merge, same "a problem warns, never stops the stage" rule as ADR-024):
   - Runs only when PowerToys is installed (the Settings CLI resolves) and the state file does not record it as done. Done is recorded per machine in the state file (a new setting key `powertoysSeeded`, written only after success). Once recorded, it never runs again, even if the operator re-enables or disables utilities.
   - Reads `list --json`. If any of the three keep-names is missing, it changes nothing, warns naming the missing module and the CLI's list, and does not record done (fail closed; a later PowerToys may rename them).
   - Backs up `%LOCALAPPDATA%\Microsoft\PowerToys\settings.json` (timestamped copy) when it exists.
   - Exits PowerToys if it is running (graceful close, then a bounded wait; a still-running PowerToys means warn and stop, record nothing), runs `disable` for each enabled module not in the keep set and `enable` for each keep module that is off, then starts PowerToys again if it was running.
   - Diagnostic data: reads `AllowDataDiagnostics`; if present and non-zero, writes 0 with the same registry value kind; if absent, writes nothing (absent means off).
   - `-Plan` describes all of this and changes nothing.
3. **Verify** (read-only): `PowerToys` counts in the existing Apps check like any catalogue app. Two INFO lines, never failures: whether the one-time setup is recorded, and `PowerToys diagnostic data: on` when `AllowDataDiagnostics` is non-zero.
4. **Records:** ADR-029 (this decision: starting values, not enforced; Settings CLI; no GPO; diagnostic data left alone unless found on), OPERATIONS (what is set, how to redo it by clearing `powertoysSeeded`, how to change utilities), README.

## Testing

Pester, as the repo's tests do, with the Settings CLI, process and registry calls mocked: first run disables exactly the non-keep modules and enables the keep ones, then records done; a second run does nothing; a missing keep-name changes nothing and records nothing; a running PowerToys is closed and restarted, and one that will not close stops the step; diagnostic data present-and-on is set to 0 with the same kind, absent is left absent; `-Plan` changes nothing; elevated refusal unchanged. On the machine: install, confirm in PowerToys that only the three utilities are on, toggle one, re-run setup, confirm it stayed.

## Left to the builder

Function names and file placement (a new `script/lib/PowerToys.psm1` beside `TerminalSettings.psm1` is the expected shape), the exact wait bound, and the message wording.
