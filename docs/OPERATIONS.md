# Operations

Runbook for milestone 1: from a fresh Windows 11 x64 machine to a working WSL2 distro
`dev`. State lives in `%LOCALAPPDATA%\setup-dev-win\state.json`. Exit codes of
`script\setup.ps1`: 0 done, 3010 reboot required, 1 failure.

With the MSIX PowerShell these files may be virtualised under `%LOCALAPPDATA%\Packages\Microsoft.PowerShell_8wekyb3d8bbwe\LocalCache\Local\setup-dev-win\`. To find where they landed: `Get-ChildItem $env:LOCALAPPDATA -Recurse -Filter state.json -ErrorAction SilentlyContinue | Select-Object FullName`. The same applies to
`elevated.log` (`-Filter elevated.log`).

## New machine

1. Sign in once; winget registers only after the first interactive login.
2. `winget install --id Git.Git -e --source winget`, then open a new terminal: the
   installer changes PATH for new processes only, so `git` is not found in the old one.
3. `git clone` this repository to a path of your choice.
4. `powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1` from a normal (not
   elevated) terminal (Windows PowerShell 5.1, process-scope bypass only;
   `Set-ExecutionPolicy` is never called). An elevated launch is refused. On a machine
   without a `D:` drive, pick the distro root on this first run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1 -DistroRoot C:\WSL
   ```

Stage-0 checks the OS, runs `winget source update`, installs the latest stable
PowerShell 7 through winget when no pwsh 7.6 or later is present (ADR-016) and hands off
to `script\setup.ps1`, which runs `preflight`, `features`, `apps`, `dotfiles`, `wsl`
and `verify`; `apps`, `dotfiles` and `verify` run on every pass, the others only until
recorded `done`. `bootstrap.ps1` takes `-Profiles`, `-DistroRoot` and `-LinuxUser` and passes
each on only when given. `setup.ps1` options: `-Profiles core,dev,lab`, `-DistroRoot D:\WSL`,
`-LinuxUser <name>`, `-LinuxRef <ref>`, `-Plan` (show what would change, change
nothing), `-Stage <name>` (run one stage). If preflight reports that the distro drive
was not found, re-run with `-DistroRoot <drive>:\WSL`.

`-Profiles`, `-DistroRoot` and `-LinuxUser` are remembered in `state.json` (ADR-015): a
flag you pass wins and is kept; a later run without it uses the kept value; the first
run without it uses the default (`core,dev,security,productivity,backup`, `D:\WSL`, and your Windows user name lowercased
with invalid characters removed, printed as `Linux user: <name>` before the distro is
installed). Pass the flag again to change a choice. `-Plan` changes nothing, including
the kept choices.

### UAC prompts

The repository elevates only through `script/elevated/` (ADR-004). Expect these
prompts on a first run, each from the source named:

| Prompt | Source |
|---|---|
| Git installer | README step 2 (`winget install Git.Git`), before this repository runs |
| PowerShell 7 | stage-0 installs the latest stable package, which is MSIX: a per-user install that normally raises no prompt (ADR-016) |
| Enable Windows features and install WSL | this repository: `script/elevated/Enable-Features.ps1`, one prompt for all missing features plus `wsl --install --no-distribution` and `wsl --update` when WSL is missing or too old (ADR-018); with `lab` it also adds you to Hyper-V Administrators (`-AddHyperVAdminSid`, one user account's SID only: `S-1-5-21-...` or Entra ID `S-1-12-1-...`) and asks you to sign out and in |
| Claude Code managed policy | this repository: `script/elevated/Set-ClaudePolicy.ps1`, only when `C:\Program Files\ClaudeCode\managed-settings.json` or the machine-local `managed-settings.d\50-local.json` is absent or differs, and for `mcp.ps1 policy suspend` and `resume` (ADR-030, ADR-033) |
| App installers that need admin | winget, per package (the apps stage never elevates); a declined prompt fails only that app; the run continues (ADR-022) |

A re-run with everything in place raises none of them.

Things to expect:

- `features` enables `VirtualMachinePlatform` (and Hyper-V with `lab` on Pro) from one
  elevated pwsh: one UAC prompt from this repository. Feature state is read through
  CIM without elevation. The elevated window closes when it ends, so its `[warn]` and
  `[fail]` lines are also appended to `%LOCALAPPDATA%\setup-dev-win\elevated.log`, and
  the stage prints the new ones after a failure. If a restart is needed the run exits
  3010; see "After a reboot".
- `apps` prints `Profiles: ...` first, then installs what is missing with winget and
  the `JetBrainsMono Nerd Font Mono` font (per user, SHA256-verified, no prompt). It runs on every
  setup run, so a profile added later installs. An app already installed by hand is
  adopted, never duplicated. With `dev` selected it then installs the Windows-side VS Code
  extensions in `vscode/extensions.list` that are missing (latest version, never
  uninstalled; a skip when VS Code is absent). One failed package does not stop the other packages: the
  stage fails naming each Id and reason. A failed `apps` stage does not stop the run
  either: it is recorded failed, `dotfiles`, `wsl` and `verify` still run, and the run
  exits 1 (or 3010 if a later stage needs a restart). Every other stage still stops the
  run on failure. `pwsh -File script\setup.ps1 -Stage apps` retries only what is missing.
  The first line shows the profiles in use, the default and the available profiles.
- `dotfiles` installs the latest stable chezmoi when none is present and applies
  `.wslconfig` (sections `[wsl2]`, `[general]`, `[experimental]`) and the PowerShell
  profile. Any existing, different managed file is backed up to
  `<file>.backup.<timestamp>` first. It sets `POWERSHELL_TELEMETRY_OPTOUT=1` for the user
  when it is not already, and merges the declared Windows Terminal settings (ADR-024;
  `settings.json.backup.<UTC timestamp>` before a change, nothing written when it is
  already current, a skip when Terminal has never launched). It runs on every setup run,
  so a declared Terminal setting changed in its UI is restored. A Terminal settings
  failure (unparseable `settings.json`, file locked) is a warning, not a stage failure,
  so `wsl` still runs; `verify` keeps reporting it. On a first install Terminal generates
  its own `dev` profile only after the `wsl` stage, so the second setup run is the one
  that hides it; until the distro exists, a new Terminal window opening `dev` shows an
  error. Last, it installs the Claude Code managed policy (`mcp\managed-settings.json` as
  `C:\Program Files\ClaudeCode\managed-settings.json`, ADR-030) when the installed file is
  absent or differs: the stage's only UAC prompt, from `script/elevated/Set-ClaudePolicy.ps1`. A
  declined prompt or a failure warns and the stage still finishes; see "Claude Code managed
  policy". Run non-elevated.
- `wsl` reads the newest `Ubuntu-26.04` image URL and SHA256 from Microsoft's
  `DistributionInfo.json` (it stops if that cannot be read), downloads the image to
  `<DistroRoot>\cache`, verifies its SHA256, installs it as `dev` under
  `<DistroRoot>\dev`, then hands off to `setup-dev-linux-wsl` inside it. The handoff
  is interactive: the Linux bootstrap asks for your git identity. The cached image is
  reused on a rebuild; delete `<DistroRoot>\cache` to free the space.
- `verify` always runs last and prints `OK <check>` or `FAIL <check>: <reason>`.

### Profiles

`-Profiles` takes a comma-separated list; `core` is always included. The default is
`core,dev,security,productivity,backup` (ADR-022, ADR-034).

| Profile | Default | Packages (winget Id) |
|---|---|---|
| core | yes | `Microsoft.WindowsTerminal`, `Microsoft.PowerShell`, `Git.Git`, `twpayne.chezmoi`, plus the font |
| dev | yes | `Microsoft.VisualStudioCode`, `ZedIndustries.Zed` |
| security | yes | `Bitwarden.Bitwarden`, `Henry++.simplewall` |
| productivity | yes | `Obsidian.Obsidian`, `Microsoft.PowerToys` |
| backup | yes | `restic.restic`, `Rclone.Rclone` |
| productivity-extra | no | `Google.Chrome`, `Mozilla.Firefox`, `SlackTechnologies.Slack`, `Anthropic.Claude`, ChatGPT `9PLM9XGG6VKS` (Microsoft Store source, ADR-023), `OBSProject.OBSStudio`, `mpv.net`, `Tailscale.Tailscale`, `OpenVPNTechnologies.OpenVPN` |
| local-llm | no | `ElementLabs.LMStudio` |
| local-media | no | `Comfy.ComfyUI-Desktop` |
| lab | no | `SoftwareFreedomConservancy.QEMU` (plus Hyper-V, Pro only) |

To opt in to everything:

```powershell
pwsh -File script\setup.ps1 -Profiles core,dev,security,productivity,backup,productivity-extra,local-llm,local-media
```

A machine whose `state.json` already holds `profiles` (for example `core` from
milestone 1) keeps it: the apps stage prints the profiles in use and how to change them.
Pass `-Profiles core,dev,security,productivity,backup` once to adopt the new default. Nothing
is ever uninstalled; `verify` lists installed apps that no profile declares as drift.

### After the first successful run: two steps inside WSL

Neither repository changes your login shell or uploads a key, so finish these once,
inside `wsl -d dev`:

1. **Make zsh your login shell:** `chsh -s /usr/bin/zsh` (it asks for your Linux
   password). Ubuntu starts you in bash, which the Linux repository does not
   configure: until you switch, `wsl -d dev` opens without Homebrew on `PATH` and
   `chezmoi`, `mise` and the rest are "command not found". Do not install the snap
   Ubuntu suggests; type `zsh` for the current session. For fish, use the lines the
   Linux bootstrap printed.
2. **Enrol the SSH key** it printed (`cat ~/.ssh/id_ed25519.pub`) at
   https://github.com/settings/ssh/new twice: once as an Authentication Key, once as a
   Signing Key.

## After a reboot

When a run ends with `Reboot, then run pwsh -File script\setup.ps1 again ...` (exit
3010), restart Windows and run, from the repository root in a normal terminal:

```powershell
pwsh -File script\setup.ps1
```

`pwsh -File` matters: the default Windows shell is Windows PowerShell 5.1, which cannot
run `script\setup.ps1`. Re-running `powershell -ExecutionPolicy Bypass -File
.\bootstrap.ps1` also works; it skips the PowerShell install and hands off again.
Nothing resumes automatically (ADR-005). The runner skips stages recorded as done,
resumes the one that asked for the reboot only once the machine has actually rebooted
since, and always re-runs `verify`. The same command resumes after a failure.

## Verify

`pwsh -File script\verify.ps1 [-DistroRoot D:\WSL] [-Profiles core] [-LinuxUser <name>]`
runs the same checks as the verify stage without the runner; exit 0 when all pass, 1
otherwise. Without a flag it uses the choice `setup.ps1` kept in `state.json`, else the
default; it never writes. Every failure is shown, not just the first.

1. Windows build is at least `MinOsBuild`; the edition is reported.
2. Required features are `Enabled`; Hyper-V is `Disabled` or `Absent` unless `lab`. With `lab` you are in Hyper-V Administrators; without it you are not.
3. WSL version is at least `MinWslVersion`.
4. `chezmoi verify` reports no drift for the chezmoi-managed files (`.wslconfig`, the
   PowerShell profile).
   `Terminal settings` and `PowerShell telemetry opt-out` follow check 4: Terminal carries the
   declared settings (a pass with a note before Terminal has ever launched), and
   `POWERSHELL_TELEMETRY_OPTOUT` is `1` for the user.
   The `Claude Code managed policy` check follows: the installed
   `C:\Program Files\ClaudeCode\managed-settings.json` exists, is valid JSON and equals
   `mcp\managed-settings.json` (parsed comparison), the policy directories pass the owner and
   ACL checks, and no policy is suspended. The `Claude Code MCP drop-in` check follows: the
   installed `50-local.json` matches the render of the machine-local file, and no other drop-in
   is present (ADR-033).
5. Distro `dev` is registered, under the root, WSL 2, and starts as the configured user
   with uid >= 1000.
   The `Apps` check runs after check 5 and before check 6: every package of the selected
   profiles is installed, and the font when `core` is selected; a failure names what is
   missing, including VS Code extensions from `vscode/extensions.list`, and the retry
   command (`pwsh -File script\setup.ps1 -Stage apps`).
6. `~/workspace/setup-dev-linux-wsl/script/verify` exits 0 inside `dev` (its output is
   shown). If it says chezmoi is not initialised, the Linux bootstrap never completed:
   re-run `pwsh -File script\setup.ps1 -Stage wsl`.
7. Informational only: Kernel DMA Protection state and `systemctl is-system-running`
   in `dev` (`running` and `degraded` are normal), and `apps not in any profile`: winget
   packages installed but declared in no profile, minus the Windows and winget
   infrastructure in `profiles/drift-allowlist.psd1`. Nothing is uninstalled.

## Re-provision dev

Back up, remove and rebuild the distro (this destroys its filesystem):

```powershell
wsl --export dev <root>\backup\dev.tar
wsl --unregister dev
pwsh -File script\setup.ps1 -Stage wsl
```

`<root>` is the distro root (default `D:\WSL`); create `<root>\backup` first. Restore
the backup instead with `wsl --import dev <root>\dev <root>\backup\dev.tar`.

## Backup

The `backup` profile (default, ADR-034) installs `restic` and `rclone`. Nothing is configured
or scheduled: this section is the whole workflow. It covers the Windows profile and the `D:`
data; the distro's own state is backed up from inside WSL (setup-dev-linux-wsl's runbook), and
the occasional `wsl --export` above is the disaster image.

Store the repository password in Bitwarden before creating the repository. Losing it makes
every backup unrecoverable. Backend credentials stay in rclone's own config, never in this
repository.

```powershell
rclone config                                    # configure the off-site backend
$env:RESTIC_REPOSITORY = 'rclone:remote:windows'
restic init
```

Back up from an elevated terminal, so `--use-fs-snapshot` can take a VSS snapshot and open
files are read consistently. Elevate under your own account: rclone reads its config from your
profile (if elevation uses another account, set `RCLONE_CONFIG` to your `rclone.conf`).

```powershell
restic backup $env:USERPROFILE D:\ --use-fs-snapshot --exclude-caches `
  --exclude 'D:\WSL' `
  --exclude "$env:USERPROFILE\AppData\Local\Temp" `
  --exclude "$env:USERPROFILE\.lmstudio" `
  --exclude "$env:USERPROFILE\.cache" `
  --exclude '**\node_modules' --exclude '**\.venv' --exclude '**\target'
restic check --read-data-subset=5%
```

`D:\WSL` holds the distro's virtual disk, which changes whenever the distro runs; back it up
with `wsl --export` instead. Run a restore drill into a scratch directory before relying on
the repository, and repeat it periodically. An untested backup is not a backup.

```powershell
restic restore latest --target $env:TEMP\restore-drill
```

Schedule it (Task Scheduler) only after the manual workflow is proven, and keep the task under
your own control rather than adding it to this repository.

## dev is on C:

`verify` (and the `wsl` stage) fail with `dev is at C:\..., not under D:\WSL`. Move the
distro, then re-run verify:

```powershell
wsl --shutdown
wsl --manage dev --move D:\WSL\dev
```

Use your own `-DistroRoot` in place of `D:\WSL`.

## winget not found

winget (App Installer) registers only after the first interactive sign-in. If stage-0
cannot find `winget.exe`, sign in once, wait a minute, or run:

```powershell
Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe
```

Then re-run `bootstrap.ps1`. Nothing downloads winget for you.

## winget source errors (0x80070005)

Stage-0 runs `winget source update` before installing. If it or an install fails with
`0x80070005` (Access is denied) or `Failed to open the predefined source`, stage-0 stops
and prints these steps:

1. In an administrator terminal: `winget source reset --force`
2. In a normal terminal: `winget source update`
3. If it still fails, update App Installer from the Microsoft Store (Library > Get
   updates).

Then re-run `bootstrap.ps1`.

## Password / sudo

cloud-init creates the Linux user with a locked password, and `sudo` needs one. On every
run the `wsl` stage reads `passwd -S <user>` as root: status `L` (locked) or `NP` (none)
starts an interactive `passwd` (typed into passwd, never through this script); `P` skips
it. A non-interactive run only warns and prints the command to run later:
`wsl -d dev -u root -- passwd <user>`.

Be clear about what this password protects. WSL interop is on, so any process in the
distro can run `wsl.exe -u root` and become root without it: `sudo` inside WSL is not a
security boundary (spec 6.9, ADR-012). The password exists for parity with a normal
Linux machine and to stop accidents. Hostile work belongs in a Hyper-V VM.

## Wrong Linux user

If your Windows user name does not make a valid Linux name, the wsl stage stops and
asks for one: `pwsh -File script\setup.ps1 -LinuxUser <name>`. If `dev` already exists
with another user, the default-user check fails with `dev starts as '<x>', expected
'<y>'`; either pass `-LinuxUser <x>` or rebuild with `wsl --unregister dev`, then
`pwsh -File script\setup.ps1 -Stage wsl` (this destroys the distro's filesystem).

## Handoff failures

The `wsl` stage clones `setup-dev-linux-wsl` into `~/workspace/setup-dev-linux-wsl`
inside `dev` and runs its bootstrap at the requested ref (ADR-013). It never runs stale
or foreign code silently; instead it stops with one of these:

- `existing clone points at <url>, expected <url>`: the clone's `remote.origin.url` is
  another repository. Inspect it (`wsl -d dev -- git -C ~/workspace/setup-dev-linux-wsl
  remote -v`); if it is not yours, move it aside or delete it, then re-run
  `pwsh -File script\setup.ps1 -Stage wsl`. If it is a fork you mean to use, pass
  `-LinuxRepoUrl <its https URL>`.
- `unknown ref <ref>`: neither `origin/<ref>` nor a tag or commit `<ref>` exists after
  fetching. Check the spelling of `-LinuxRef` (default `main`).
- git's own `Your local changes ... would be overwritten by checkout`: you edited files
  in the clone. Commit, stash or discard them inside `dev`, then re-run.
- `git is still missing in dev after installing it`: `apt-get install git` as root
  failed; its output is above. Fix the distro's network or apt sources and re-run.

A non-zero exit from the Linux bootstrap itself is reported with its exit code; fix the
cause it printed and re-run `pwsh -File script\setup.ps1 -Stage wsl`.

## Milestone 1 acceptance

Task 13: the operator's run on the real machine. **Accepted 2026-11-26** on a Minisforum
MS-02 Ultra (Intel Core Ultra 9 285HX), Windows 11 Home (`Core`) build 26300,
unactivated, fresh install, with a `D:` drive (default `-DistroRoot D:\WSL`). The full
bring-up finished with every stage done and `script\verify.ps1` passing all 6 checks
(exit 0). Results are recorded below and in ADR-019; `[x]` was observed on that
machine, `[ci]` is covered by CI and the unit tests but was not exercised on hardware.

Stage-0 and elevation:

- [x] winget source health: the first run failed with `0x80070005` ("Failed to open the
      predefined source"); `winget source update` first fixed it, and stage-0 now runs
      it and prints the reset steps on that failure.
- [x] PowerShell: winget installed the MSIX package 7.7.0 with no UAC prompt;
      `pwsh` resolves to `%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe`, the package
      lives in `C:\Program Files\WindowsApps\Microsoft.PowerShell_7.7.0.0_x64__8wekyb3d8bbwe`.
- [ci] Version floor: an installed pwsh 7.6 or later is kept with no install.
- [x] Elevation under the MSIX pwsh: the elevated pwsh starts from the alias and runs
      `Enable-Features.ps1`. The DISM cmdlets failed there with "Class not
      registered"; `dism.exe` works (ADR-017). `wsl.exe --install --no-distribution`
      does not elevate itself ("The requested operation requires elevation"), so it
      moved into the elevated script (ADR-018).
- [x] Re-run with `dev` registered: no `Distro image:` line, every finished stage
      skipped.
- [ci] `-DistroRoot` given to `bootstrap.ps1` reaches `setup.ps1` and is kept. On the
      acceptance machine the default `D:\WSL` was used and kept in `state.json`.
- [x] UAC prompts: Git's installer, and one prompt from this repository for the
      elevated step. The PowerShell MSIX install raised none.
- [x] Stage-0 returns promptly once `setup.ps1` exits.
- [ci] An elevated launch of `bootstrap.ps1` and of `script\setup.ps1` is refused with
      `Run from a normal (non-elevated) terminal; elevation is requested per step.`
- [x] `state.json` lands in the real `%LOCALAPPDATA%\setup-dev-win\` under the MSIX
      pwsh; the `Packages\Microsoft.PowerShell_8wekyb3d8bbwe\LocalCache` copy stays
      empty.
- [x] `elevated.log` gets timestamped `[fail]` lines on a real failure, and the
      features stage printed them in the normal window (the "Class not registered" and
      wsl.exe failures). The forced `-Name Bogus` refusal is `[ci]`.

Windows features and WSL:

- [ci] `wsl --version` on the inbox stub returns without waiting for a keypress (the
      stage treated the stub as "found: none" and went on).
- [x] `wsl --install --no-distribution`: exit 1 non-elevated ("requires elevation");
      elevated, WSL 3.0.5 then also failed with "Catastrophic failure" before the
      restart owed by enabling `VirtualMachinePlatform`. After a fresh install with a
      newer BIOS, WSL 3.0.5.0 was present and current. See ADR-019 for the black screen
      that followed the first restart.
- [ci] After a run that enabled a feature but failed later, the re-run returns
      reboot-required (CBS `RebootPending`).
- [x] `Win32_OptionalFeature` `InstallState` read as a standard user: `1` for an
      enabled `VirtualMachinePlatform`. Disabled and pending states are `[ci]`.
- [x] `EditionID` for Home is `Core`. Pro (`Professional`) is `[ci]`.

The dev distro:

- [x] The image resolved from `DistributionInfo.json` was downloaded to
      `<DistroRoot>\cache`, verified and installed with `wsl --install --from-file`.
- [x] Lxss value names: `DistributionName`, `BasePath` (`D:\WSL\dev`), `Version` (2),
      `DefaultUid` (1000); also `Flags` (15).
- [x] `wsl --manage <distro> --set-default-user` exists in WSL 3.0.5; registry
      `DefaultUid` reads 1000 afterwards.
- [ci] `cloud-init status --wait` exit codes. After install `cloud-init status` reports
      `disabled`, expected once the user-data file is deleted.
- [x] systemd runs in `dev` (`systemctl is-system-running`: `running`).
- [x] `passwd -S <user>` prints the status in the second field: `<user> P <date> 0
      99999 7 -1` after the password was set.
- [x] git is in the image (2.53.0) before the handoff.
- [x] The handoff quoting holds: the Linux bootstrap ran from `wsl -d dev --cd ~ -- bash
      -c '...' handoff <url> <ref>` and completed.

Dotfiles and verify:

- [x] `script\verify.ps1` checks `.wslconfig` through chezmoi with the repository's
      source and passes after setup.
- [x] `pwsh -File script\verify.ps1` passes with no flags after setup (exit 0, 6 of 6),
      after the fix for PowerShell's `~` expansion in native arguments (ADR-019).

## W3 acceptance

To run on a machine where Chrome and Firefox were installed by hand. Mark each `[x]`
with the date when observed on hardware. First run: 2026-11-26 on the milestone-1
acceptance machine (Windows 11 Home), profiles
`core,dev,security,productivity,productivity-extra,local-llm`.

- [x] 2026-11-26: the default profiles and the opt-in extras installed with no elevated
      run; the only failure was ChatGPT from the winget source (see below).
- [x] 2026-11-26: Chrome and Firefox installed by hand end up as one copy each. Firefox
      was reported `already installed`; Chrome was not matched by `winget list`, so its
      installer ran (`Installed Google Chrome`) and updated the existing copy in place:
      Settings > Apps shows a single Chrome.
- [x] 2026-11-26: Windows Terminal (inbox) is reported already installed.
- [x] 2026-11-26: a failed app fails only that app: the stage named it, the run continued
      through `dotfiles`, `wsl` and `verify` and exited 1 (seen with ChatGPT rather than a
      declined UAC prompt). Still to see: a re-run of `-Stage apps` installs just that one.
- [x] 2026-11-26: `verify` printed `apps not in any profile (4): Microsoft.365Copilot,
      Microsoft.Outlook, Microsoft.Teams, Nvidia.PhysX`; all four are inbox or OEM and are
      now in `profiles/drift-allowlist.psd1`.
- [ ] Close every Windows Terminal window (sign out if it is still missing), then
      `JetBrainsMono Nerd Font Mono` is in Terminal's font list.
- [x] 2026-11-26: a second `pwsh -File script\setup.ps1` run reported all 19 apps and the
      font already installed, installed nothing, raised no UAC prompt, passed `OK Apps`
      and exited 0. Its drift line showed `OpenAI.ChatGPT`, the Store ChatGPT under its
      winget-source name; the catalogue's `WingetId` now covers it.
- [x] 2026-11-26: `Anthropic.Claude` installed from the non-elevated run.
      `OpenAI.ChatGPT` from the winget source failed with `0x80073d28` (administrator
      privileges required: the MSIX declares services); `winget install --id
      9PLM9XGG6VKS --source msstore` installed it with no UAC prompt and exit 0. The
      catalogue now uses the Store entry (ADR-023). The next run reported ChatGPT
      `already installed` through `winget list --source msstore`.
- [ ] A machine with `profiles = core` kept from milestone 1 prints the profiles line and
      the `-Profiles` hint.

## Manual settings

The repository never edits the `settings.json` of VS Code or Zed (ADR-025). Set these
once; they are not verified.

VS Code (Command Palette, "Preferences: Open User Settings (JSON)"):

- `"telemetry.telemetryLevel": "off"`
- `"update.mode": "manual"` (winget updates it)

Zed (`zed: open settings`, the `settings.json` it opens):

- `"auto_update": false` (winget updates it)
- `"telemetry": { "diagnostics": false, "metrics": false }`

The applications below are also set by hand and not verified by the repository. Names
come from the Mac's `docs/MANUAL-SECURITY.md` and the spec; where a name could not be
checked against the vendor's current documentation the line says "verify".

### Claude desktop app

`Anthropic.Claude`, `productivity-extra`.

- Its MCP servers and connectors are not governed by this repository. Open Settings,
  review the connectors and extensions, and leave them off unless you turn one on
  deliberately: each is code with tool access to this machine, running as you.
- Telemetry has no documented opt-out for the desktop app. Check Settings > Privacy once
  and turn off any option to use your conversations to improve the model (verify the
  current name); record what you find.

### ChatGPT desktop app

`9PLM9XGG6VKS` (Microsoft Store), `productivity-extra`.

- Settings > Data Controls: turn off "Improve the model for everyone" (verify the
  current name). It is an account setting and syncs to every device, so confirm it once
  rather than assume it.
- Keep any feature that reads other applications' content (the Mac's "Work with Apps")
  off, and do not connect a terminal as a context source: terminal scrollback holds
  secrets.
- Developer Mode connectors are not governed from here; treat them like MCP servers.

### Tailscale

`Tailscale.Tailscale`, `productivity-extra`; host only, WSL reaches the tailnet through it.

- Opt out of Tailscale's support logging: put `TS_NO_LOGS_NO_SUPPORT=true` on a line in
  `%ProgramData%\Tailscale\tailscaled-env.txt` (create the file if absent), then restart
  the Tailscale service (verify against Tailscale's environment-variable documentation).
- `tailscale set --auto-update=false` (winget updates it).

### OpenVPN

`OpenVPNTechnologies.OpenVPN`, `productivity-extra`.

- Set `OpenVPNService` (display name "OpenVPN Service") to Manual in `services.msc`, so no
  VPN runs until you start it (verify the service name on the installed version). Leave
  `OpenVPNServiceInteractive` ("OpenVPN Interactive Service") as installed: it is what lets
  the OpenVPN GUI connect without administrator rights, and Manual can stop a non-admin
  connection working. Limiting MSI components is not available through winget; skip.

### Firefox

`Mozilla.Firefox`, `productivity-extra`.

- Settings > Privacy & Security: turn off "Allow Firefox to send technical and
  interaction data to Mozilla" and the data-collection and crash-report options.
- A `policies.json` is the stronger option, applied by hand: create
  `distribution\policies.json` next to `firefox.exe` with `{ "policies": {
  "DisableTelemetry": true, "DisableAppUpdate": true } }` (verify the keys against
  Mozilla's policy templates). Writing under Program Files needs an administrator, which
  is why the repository does not do it. It applies to every profile of that install,
  including the isolated `personal` and `work` ones. `DisableAppUpdate` suits a
  winget-managed copy. A Firefox update may replace the folder, so re-check it afterwards.
- Isolated `personal` and `work` profiles: see "Browser profiles" below. Decide
  deliberately about sync; signing both into one account merges them.

### Bitwarden

`Bitwarden.Bitwarden`, `security`.

- Set a vault timeout with an action of Lock or Log out, enable two-step login on the
  account, and check the desktop options for requiring a password or biometric unlock on restart
  (verify the current setting name). Store the account recovery code offline, not on this machine.

### simplewall

`Henry++.simplewall`, `security`.

- It starts with no filtering. Open it, enable filtering, and allow-list the programs you
  use (Windows Terminal, browsers, the WSL network, Tailscale). It is useful only after a
  few days of answering prompts. It is the one outbound firewall here (the Mac's LuLu
  role); do not run another beside it.

### PowerToys

`Microsoft.PowerToys`, `productivity` (ADR-029).

The first dotfiles-stage run after PowerToys is installed sets it up once: Awake, Hosts
File Editor and FancyZones on, every other utility off, diagnostic data off if it was on.
It backs up `%LOCALAPPDATA%\Microsoft\PowerToys\settings.json`, closes PowerToys, uses its
Settings CLI and starts it again if it was running. Awake is enabled and left at its own
default (passive); setup does not set an Awake mode. Until PowerToys and its Settings CLI
(v0.102 or later) are both found the stage says so and tries again on the next run.

Until the first success is recorded a retry re-applies the starting values, so a utility
you switched on again before then may be switched off again. A utility controlled by Group
Policy makes the setup fail on every run: remove the policy, or record `powertoysSeeded`
in the state file by hand.

Nothing is enforced afterwards: switch any utility on or off in PowerToys Settings and
later runs leave it alone. To redo the setup, remove `powertoysSeeded` from `settings` in
the state file (the path `Get-StatePath` prints) and run `script\setup.ps1`.

Acceptance, on a machine with PowerToys installed (mark `[x]` with the date when observed):

- [ ] PowerToys installs from the `productivity` profile.
- [ ] After the first run, PowerToys Settings shows only Awake, Hosts File Editor and
      FancyZones on, and Awake is off (passive) in the tray.
- [ ] Switching another utility on, then running `script\setup.ps1` again, leaves it on.
- [ ] `script\verify.ps1` prints `INFO PowerToys one-time setup: done`.
- [ ] PowerToys is closed cleanly enough: it exits, or is ended by `Stop-Process` (at
      once when the runner has no window to close, after about 10 seconds when it ignores
      the request), and starts again afterwards if it was running.
- [ ] No Settings CLI call fails with "PowerToys is starting or running".
- [ ] A PowerToys running elevated gives the timeout warning, is left as it was, and
      nothing is recorded.
- [ ] On a machine where nothing needs changing, `AllowDataDiagnostics` written to 1 while
      PowerToys runs is set to 0, and stays 0 after PowerToys restarts.

### Hardware security keys

- A FIDO2 key (YubiKey or equivalent) as a second factor on the accounts that matter:
  the forge, the cloud providers, Bitwarden. Register two keys everywhere; one key is a
  single point of failure. No key tooling is installed by any profile. Enrolment needs
  physical possession, so nothing is automated.

## W4 acceptance

To run after a full setup pass on a machine with `core,dev` selected. Mark each `[x]` with
the date when observed on hardware.

- [ ] Windows Terminal opens `dev` by default, in `JetBrainsMono Nerd Font Mono`, with
      Solarized Light, whatever the Windows theme.
- [ ] `dev` from a new pwsh opens in the Linux home directory (`pwd` prints
      `/home/<user>`), not under `/mnt/c` (the quoted `'~'` of ADR-024).
- [ ] Terminal's profile dropdown shows exactly one `dev`.
- [ ] Pasting several lines into a Command Prompt tab shows the multi-line paste warning
      (`warning.multiLinePaste` is `automatic`: shells with bracketed paste, such as zsh in
      `dev`, receive the paste safely without a dialog, as on the Mac).
- [ ] The operator's own Terminal profiles and other settings survive the run.
- [ ] A second `pwsh -File script\setup.ps1` run reports Windows Terminal settings up to
      date and leaves no new `settings.json.backup.*` file.
- [ ] Changing the font size in the Terminal Settings UI, then running setup again,
      restores 12 and names a backup file.
- [ ] A new pwsh session has `POWERSHELL_TELEMETRY_OPTOUT=1` and the `dev` function.
- [ ] `code --list-extensions` shows the four extensions of `vscode/extensions.list`, and
      `code .` run inside `dev`, from a Windows Terminal window opened after the apps
      stage installed VS Code, opens a VS Code window connected to WSL. This relies on
      WSL's default `appendWindowsPath`; the Linux repo's planned `~/.local/bin/code`
      wrapper will replace that.
- [ ] The VS Code and Zed values under "Manual settings" are set.

## Posture report

`pwsh -File script\hardening-check.ps1 [-Strict]` reads the machine's security and
privacy settings and prints one line per check, then a summary (ADR-026):

```text
<STATUS> <group>: <title> = <value>
     -> <recommendation>          (RECOMMEND lines only)
Summary: <n> OK, <n> RECOMMEND, <n> INFO, <n> UNKNOWN
```

It is read-only: it writes no setting (winget may refresh its own source cache and writes
a temporary export file that it deletes), never elevates and never prompts. Exit code is 0;
with `-Strict` it is 1 when any check is `RECOMMEND`. `UNKNOWN` never fails. Nothing is
applied: you make each change yourself, in the place the recommendation names.

| Status | Meaning |
|---|---|
| `OK` | The value is the recommended one. |
| `RECOMMEND` | The value differs; the next line says what to change and where. |
| `INFO` | Reported for your decision (Smart App Control, attack surface reduction rule count, Copilot apps, simplewall, the admin account, VBS and Kernel DMA when not on, a diagnostic-data or activity-history value that is not set). |
| `UNKNOWN (<reason>)` | The value could not be read: the cmdlet is missing, the value is absent or hidden by tamper protection, or it needs an elevated terminal. Never a finding. |

Groups and checks: Platform (Secure Boot, TPM, Memory integrity (HVCI), Virtualization-based
security, LSA protection, Kernel DMA protection, Smart App Control, Device encryption);
Defender (Running mode, Real-time protection, Behavior monitoring, Tamper protection, Cloud
protection, Attack surface reduction rules); UAC (UAC on, Secure desktop prompt); Firewall
(Domain, Private and Public profile, WSL Hyper-V firewall inbound); Network (Port proxy,
WSL/Docker listeners); Legacy (SMBv1, PowerShell 2.0 engine, Remote Assistance, AutoPlay);
Privacy (Advertising ID, Tailored experiences, Diagnostic data, Activity history); Apps
(Copilot apps, simplewall filtering); Account (Daily account is an administrator).

Device encryption (and any row that says so) needs an elevated terminal and prints
`UNKNOWN (needs an elevated terminal)` from a normal one. Run it from a normal terminal,
then from an administrator terminal, and read the second run for those rows. Elevating is
your act; the script never does it.

Memory integrity and the other platform settings are check-only on purpose: a firmware or
hypervisor change can leave the machine unbootable (ADR-019), so the recommendation names
the Settings page and nothing changes by itself.

### Posture report acceptance

Not yet run on hardware. Mark each `[x]` with the date when observed.

- [ ] Run `pwsh -File script\hardening-check.ps1` from a normal terminal on the test
      machine and record the full output (with machine-identifying values removed).
- [ ] Run it again from an administrator terminal and record the output; the Device
      encryption row and the Defender rows that said `needs an elevated terminal` now
      show a value.
- [ ] `Account: Daily account is an administrator` says `yes` for the administrator
      account.
- [ ] `-Strict` exits 1 while any row is `RECOMMEND` and 0 when none is; `UNKNOWN` alone
      does not fail it (`$LASTEXITCODE`).
- [ ] With LM Studio running and serving, confirm the process name it shows in Task
      Manager or `Get-Process`; if it is not `LM Studio`, correct `$script:ListenerProcesses`
      in `script/lib/PostureChecks.psm1`.
- [ ] With ComfyUI running (`local-media`), find the process that owns its listening port
      (`Get-NetTCPConnection -State Listen -LocalPort 8000` then `Get-Process -Id`); if it
      is not `ComfyUI`, correct `$script:ListenerProcesses`. The server is a Python child
      of the desktop app, so expect the name of the bundled interpreter. Confirm the
      address is `127.0.0.1`.
- [ ] Nothing changed: no new registry value or firewall rule after either run.

## Test machine (test-vm)

`script\test-vm.ps1` creates a throwaway Ubuntu 26.04 Hyper-V VM, runs setup-dev-linux-wsl's
`script/test-install` in it (its ADR-021) and prints PASS or FAIL. Design and rationale:
ADR-031. Pro only (`lab`); it never elevates and never prompts.

One-time prerequisites:

1. Select `lab`: run `pwsh -File script\setup.ps1 -Profiles <your recorded profiles>,lab` (both
   stages), or `-Stage features` and then `-Stage apps` with the same profiles. The features
   stage enables Hyper-V and adds you to Hyper-V Administrators (`S-1-5-32-578`) in its one
   UAC prompt (`Enable-Features.ps1`); the apps stage installs `SoftwareFreedomConservancy.QEMU`
   (for `qemu-img`) through winget. Restart Windows if asked. If the features stage reports it
   could not add you to Hyper-V Administrators (the group may not exist until Hyper-V is
   enabled and Windows has restarted), restart Windows and run the features stage again.
2. Sign out and back in once. Until you do, the run refuses: "You are in Hyper-V
   Administrators, but this session started before you were added: sign out and back in so the
   Hyper-V Administrators membership takes effect."
3. The default `-VmRoot` is `D:\Hyper-V\setup-dev-test`; the drive must exist.
4. The OpenSSH Client (`ssh-keygen.exe`, inbox in Windows 11) must be present. If it was
   removed, add it back from an elevated terminal with
   `Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0`, or in Settings > System >
   Optional features > Add a feature > OpenSSH Client.

Size, for disk and RAM planning: each VM is Generation 2, 4 vCPU, 8 GB static memory, and a
64 GB (maximum) differencing disk on the cached base image, which is kept in `<VmRoot>\cache`.

Running:

```powershell
pwsh -File script\test-vm.ps1 [-Ref main] [-Profiles CSV] [-VmRoot D:\Hyper-V\setup-dev-test]
                              [-Timeout 60] [-Keep]
pwsh -File script\test-vm.ps1 -Remove
```

`-Ref` is a branch, tag or commit of setup-dev-linux-wsl that is PUSHED (the guest clones from
GitHub). `-Profiles` are that repository's profiles. `-Timeout` is minutes. `-Keep` keeps the VM
after a PASS. Exit 0 PASS (or `-Remove` done), 1 FAIL, timeout or error (or a `-Remove` that
could not remove a VM), 2 refused (the message names the fix: Hyper-V missing and not in
Hyper-V Administrators, pointing at `-Stage features`; `Default Switch` absent; `-VmRoot` drive
absent; `qemu-img.exe` missing, pointing at `-Stage apps`; `ssh-keygen.exe` missing, naming the
OpenSSH Client capability; an invalid `-Ref` or `-Profiles`; a VM name already taken in the same
second). `-Remove` runs the Hyper-V and membership checks
too, so it can also exit 2. The first run downloads the image (checked
against `SHA256SUMS`) into `<VmRoot>\cache`; later runs reuse it.

Reading `<VmRoot>\logs\`: `<vm-name>.log` is the guest's serial console. Look for
`setup-dev-test-install: ip=<address>`, `ref=<sha>` (the commit tested) and the last marker:
`PASS`, `FAIL (<step>)` (a test-install step, or `clone` or `launch` from the guest), `FAIL
(powered off)`, `FAIL (timed out)`, `FAIL (serial access denied)`, `FAIL (error)` or `FAIL
(interrupted)`. The host's own lines
start `setup-dev-test-vm:`. The guest also keeps `/home/tester/test-install.log`, but after a
FAIL it can be empty: the VM is turned off before the guest flushes it. The serial log is
complete.

A FAIL or timeout leaves the VM turned off and kept. Its log ends with the SSH command, for
example `ssh -i "<VmRoot>\logs\setup-dev-test-<yyyyMMdd-HHmmss>" tester@<ip>`; run
`Start-VM -Name <vm-name>` first, since it is off. `-Keep` after a PASS is different: the VM is
left running and the logged ssh command works directly. The line before it gives the VM's MAC:
the Default Switch's subnet can change at each host boot, so after a restart find the current
IP with `Get-NetNeighbor -LinkLayerAddress <mac>` (on `vEthernet (Default Switch)`), or use the
guest's name, `ssh -i "<key>" tester@<vm-name>.mshome.net`. When the IP was not seen, the log
ends with that `.mshome.net` command. (Hyper-V Manager shows no IP: the generic image runs no
KVP daemon.) Kept VMs' cached base images are never swept.

`FAIL (serial access denied)` (exit 1) means this account could not open the VM's COM1 pipe, so
the result cannot be read from it. The VM is left RUNNING with its seed attached, so first boot
finishes and creates `tester`. Give it a few minutes, reach it as above and run
`cat ~/test-install.log`, the guest's own copy of the run; or re-run from an elevated terminal.
`-Remove` deletes the VM and its seed.
`pwsh -File script\test-vm.ps1 -Remove` deletes each kept `setup-dev-test-*` VM, its directory
and its key pair; the `.log` files in `<VmRoot>\logs` are kept (delete them by hand when you no
longer want them). Nothing else in Hyper-V is touched.

### test-vm acceptance

On the machine, in order (design, "Acceptance"):

1. `lab` selected; after one sign-out, `pwsh -File script\test-vm.ps1` runs
   non-elevated, with no window or prompt appearing, and ends `PASS`; the VM is gone.
2. `-Ref` on a pushed branch that breaks bootstrap ends `FAIL (bootstrap)`; the VM is kept
   and reachable with the printed SSH command; `-Remove` deletes it.
3. A second run re-uses the cached image (no download) and still starts clean.
4. `script/test-install` run on a normal machine (no marker) refuses without changing
   anything.
5. The log of a PASS shows the smoke step's cluster `Ready` and the HTTP fetch, and, on a
   boot where the Default Switch landed in 172.30.x.x, the subnet override note.

Proven on hardware, 2026-12-02 (Windows 11 Pro 26300, non-elevated, no prompt or window): the
COM1 pipe opens for a Hyper-V Administrators member; the seed ISO builds; the guest reports an IP
within the 60 s wait; the serial console at 115200 baud kept up (about 3,000 lines); a kept VM
started again is reachable as `tester@<vm-name>.mshome.net`; a second run reuses the cached base.
With the base cached, a run from start to `PASS` took about 5 minutes 20 seconds. The first run
writes the non-sparse base once (2.5 GB). Seen: the guest's own log lost on the hard turn-off after
a FAIL (the serial log has it; TASKS).

Still unproven: the Ctrl+C exit code; the subnet override note (needs a boot where the Default
Switch lands in 172.30.x.x).

## Running the gate

```powershell
pwsh -File script/test.ps1 -RequireLinters
```

Without pwsh on the machine, run it in a throwaway PowerShell container that installs
the versions in `tests/tool-versions.psd1` inside the container only. CI on
`windows-2025` is authoritative; Windows-only behaviour is otherwise proven by mocks.

## Line endings

`.gitattributes` is `* text=auto eol=lf`. A file that needs CRLF is declared per file.

## Browser profiles

`script\browser-profile.ps1` keeps Chrome and Firefox contexts in separate data roots
under `%LOCALAPPDATA%\setup-dev-win\browsers\<browser>\<name>` (ADR-027). It never touches a
browser's default profile and never elevates.

```powershell
pwsh -File script\browser-profile.ps1 ensure-defaults   # personal and work
pwsh -File script\browser-profile.ps1 add cloud-admin
pwsh -File script\browser-profile.ps1 list
pwsh -File script\browser-profile.ps1 open chrome work
pwsh -File script\browser-profile.ps1 open firefox work
```

Names are lowercase letters, digits, dots, underscores and hyphens, starting with a letter
or digit. `open` creates the profile if needed, then starts the browser on it (Chrome with
`--user-data-dir`, Firefox with `-no-remote -profile`) and fails when the browser is not
installed (select `productivity-extra`). Creating the roots does not sign in anywhere.

## Claude Code managed policy

ADR-030 and ADR-033. `mcp\catalogue.json` is the source of truth: the approved MCP servers,
each with a `name` and a `source` (`user`, `plugin`, `connector` or `project`). The committed
`mcp\managed-settings.json` is its render plus `wslInheritsWindowsSettings: true`, so Claude Code
in `dev` follows it too, and a test fails when the two differ. The dotfiles stage installs the
render as `C:\Program Files\ClaudeCode\managed-settings.json`. The catalogue is the same file as
setup-dev-mac's and setup-dev-linux-wsl's.

One command does the rest. It refuses to run elevated; the UAC prompt comes from the
elevated script it starts.

```powershell
pwsh -File script\mcp.ps1 list                       # catalogue and local servers, and whether each is registered
pwsh -File script\mcp.ps1 install NAME... | -All     # register user-source servers with Claude Code
pwsh -File script\mcp.ps1 versions                   # each pin against the latest release; changes nothing
pwsh -File script\mcp.ps1 repin NAME... | -All [-DryRun]   # move catalogue pins; never commits
pwsh -File script\mcp.ps1 policy apply | verify | diff | suspend | resume
```

### Install the policy

`policy apply` installs the managed file and the local drop-in (below). `policy diff` shows the
installed files against the declared ones and never elevates. `policy verify` prints the two
checks `verify.ps1` prints, `Claude Code managed policy` and `Claude Code MCP drop-in`, and
exits 1 when either fails.

A UAC prompt appears only when something differs. An existing different file is first copied
beside it to `managed-settings.json.backup.<UTC yyyyMMddTHHmmssfffZ>`. Before the prompt the
console warns that the installed file will be replaced, and afterwards prints the backup's full
path (the elevated window closes by itself). A declined prompt in the dotfiles stage warns and
the stage still finishes; `pwsh -File script\setup.ps1 -Stage dotfiles` retries, and verify
reports the state. Failures are logged to `%LOCALAPPDATA%\setup-dev-win\elevated.log`.

The elevated script refuses a `C:\Program Files\ClaudeCode` or `managed-settings.d` that is not
owned by Administrators, SYSTEM or TrustedInstaller, or that anyone else can write. Verify refuses the
same. Restart any running Claude Code session after an install.

Verify also fails on any `managed-settings.d\*.json` other than `50-local.json` and names it:
a drop-in can widen the allowlist or change `allowManagedMcpServersOnly`. Review it and
remove it. An HKLM registry policy (the `Settings` value under `HKLM\SOFTWARE\Policies\ClaudeCode`)
ranks above the file and verify does not read it. If the effective policy surprises you, run
`/status` in `claude`: its `Setting sources` line names the managed source in use.

Prove it is in force. The second command must be refused by policy before anything is
contacted, so the URL does not need to be real:

```powershell
claude mcp list
claude mcp add --transport http probe https://example.com/mcp
```

### Project servers (ADR-035)

The allowlist is a soft one, so a project allows its own server with no elevation and no
`policy apply`. Define the server in the project's `.mcp.json`, then add a matching entry
under `allowedMcpServers` in the project's `.claude\settings.json`, or in
`.claude\settings.local.json` when the command holds a machine path:

```json
{
  "allowedMcpServers": [
    { "serverCommand": ["C:\\path\\to\\server.exe", "serve", "--workspace", "C:\\path\\to\\project"] }
  ]
}
```

Use `serverCommand` (the exact command and every argument, in order) or `serverUrl`. A
`serverName` entry does nothing: the managed list has command and URL entries, so Claude Code
matches stdio servers by command only and remote servers by URL only. Nothing here validates a
project's entry, so pin a runner's version yourself, and read the `allowedMcpServers` block of
a repository you did not write before starting a session in it. Claude Code in the `dev` WSL
distro follows this file, so the same holds there.

### Machine-local servers

A project server that names a private host or a machine path does not belong in the catalogue.
Put it in `%USERPROFILE%\.config\setup-dev-win\mcp-local.json`; `SETUP_DEV_WIN_MCP_LOCAL`
overrides the path. The file is untracked and the shape is the catalogue's; `source` may be
omitted and means `user`. The values below are examples only:

```json
[
  { "name": "my-project-api", "url": "http://127.0.0.1:5055/mcp" },
  { "name": "my-local-tool", "source": "user", "command": ["C:\\tools\\server.exe", "--stdio"] }
]
```

The catalogue's rules apply (ADR-033):

- A package runner's spec carries a concrete version. The runners are `npx`, `uvx`, `pipx`,
  `bunx`, `pnpm`, `dlx`, and `npm exec`/`exe`/`x`, `pnpm dlx`, `yarn dlx`, `bun x`, `uv tool run`
  and `pipx run`. Only `-y`, `--yes`, `-q`, `--quiet` and a pinned `--package`/`-p`/`--from` may
  come before the spec, and no flag may come before the subcommand: write
  `uv run --directory DIR server.py`, not `uv --directory DIR run server.py`.
- npm-registry runners need a full `x.y.z` version: `pkg@1.2.3`, not `pkg@1` or `pkg@1.x`.
- No shell as the program (`cmd`, `powershell`, `pwsh`, `sh`, `bash`, `zsh`): name the program
  directly, with no `cmd /c` wrapper.
- No `${` anywhere in a command or URL: Claude Code expands `${VAR}` before it matches the entry.
- No wildcard and no `serverName`.

A name must not equal a catalogue name, and plaintext `http` is accepted only to `127.0.0.1`,
`localhost` or `[::1]` with an explicit numeric port. A server used only inside `dev` goes in
this file too: the entries are strings, valid on either side.

`policy apply` renders the file, without elevation, to
`%LOCALAPPDATA%\setup-dev-win\50-local.json`, and the elevated script installs that as
`C:\Program Files\ClaudeCode\managed-settings.d\50-local.json`. Remove the file (or empty it)
and apply again to remove the drop-in; a backup is kept beside it.

An invalid or refused local file does not block the managed policy. The managed file still
installs, the drop-in is left as it is, the problem is named in a warning, and verify fails
until the file is fixed.

The drop-in widens the allowlist on this machine, so the file must be yours alone: owned by
you, and not writable by anyone but you, SYSTEM and Administrators. Before the UAC prompt,
`apply` and `resume` print the entries the drop-in allows, a diff against the installed
drop-in (on resume, the suspended one) and `These entries widen the allowlist on this machine.`
Read it. The elevated script re-checks the copy against the hash of what was shown and moves
it into place only if it matches. Then register the server with
`pwsh -File script\mcp.ps1 install NAME`; `install -All` includes the local entries.

### Suspend and resume

Set the policy aside to read what a session would otherwise hide, such as the claude.ai
connector URLs, and put it back afterwards:

```powershell
pwsh -File script\mcp.ps1 policy suspend    # one UAC prompt; moves the policy and drop-in to suspended\
claude mcp list                             # Claude Code now loads any MCP server
pwsh -File script\mcp.ps1 policy resume     # installs the declared policy and local file
```

Suspend moves both files into `C:\Program Files\ClaudeCode\suspended\`, each with a UTC stamp.
While suspended, verify fails with `Claude Code MCP policy SUSPENDED since <time>; run pwsh
-File script\mcp.ps1 policy resume`. Resume installs the declared render, not the moved copies,
and the local file as it stands now, so read the diff it prints. Any install ends a suspension
and says so, the dotfiles stage included. Nothing resumes by itself.

Suspending here also releases Claude Code in `dev`. It has no Windows policy to inherit and
falls back to `/etc/claude-code`. If a session in `dev` needs the policy off, or on, run
setup-dev-linux-wsl's `script/mcp policy suspend` or `resume` there as well.

### Updating pins

```powershell
pwsh -File script\mcp.ps1 versions     # which pins are behind
pwsh -File script\mcp.ps1 repin -All   # or NAME...; -DryRun shows the change
git diff                               # review, then commit and open the PR
pwsh -File script\mcp.ps1 policy apply
pwsh -File script\mcp.ps1 install -All
```

`repin` rewrites only versions, re-renders the policy file, and restores both files if it fails
or is interrupted. It prints the same change to make in setup-dev-mac (`mcp/catalogue.json`) and
setup-dev-linux-wsl (`mcp/catalogue.json`). A `plugin` pin follows its plugin, so a plugin update
that moves chrome-devtools needs a catalogue edit by hand.

### Notes

`install` and the command run only `claude.exe`. A `claude.cmd` or `.bat` first on PATH is
refused, because `cmd.exe` re-splits arguments; put Claude Code's native `claude.exe` first.
The policy matches the exact command, so register an `npx` server exactly as the catalogue
lists it, with no `cmd /c` wrapper. `list` reads registrations from `%USERPROFILE%\.claude.json`.
If that file cannot be read, `list` warns and shows every server as not registered, and
`install` stops without registering anything (`Could not compare the registration of ...`).

Effect on existing servers: servers a plugin brings, servers outside the catalogue and every
URL server outside it are refused in Claude Code on Windows and in WSL, unless the catalogue or
the local file lists them. The catalogue's Atlassian entry is the exact URL
`https://mcp.atlassian.com/v2/mcp` (ADR-032). If you had the old `mcp-remote` entry, run
`claude mcp remove atlassian` first. Then add the new one with
`pwsh -File script\mcp.ps1 install atlassian` and sign in with `claude mcp login atlassian`.
Once the new login works, delete `%USERPROFILE%\.mcp-auth` if nothing else on this machine uses
mcp-remote (other clients, such as Claude Desktop or Cursor, may keep their sign-ins there).
Deleting the files does not revoke the old grant at Atlassian: revoke the old mcp-remote
authorization under Connected apps in your Atlassian account settings. Nothing here deletes
either entry for you.

To approve a new server, add it to `mcp\catalogue.json` with a name, a source and an explicit
version (or an exact `https` URL with no `*`), then re-render `mcp\managed-settings.json` from the
repository root and run the gate:

```powershell
Import-Module .\script\lib\McpCatalogue.psm1
$render = ConvertTo-McpPolicyText -Entries @(Read-McpCatalogue -Path mcp\catalogue.json)
[System.IO.File]::WriteAllText((Join-Path $PWD 'mcp\managed-settings.json'), $render)
pwsh -File script\test.ps1
```

The gate validates the catalogue and fails unless the committed file is its render. `policy
apply` and the dotfiles stage refuse, before any UAC prompt, a `mcp\managed-settings.json` that is
not the render of `mcp\catalogue.json`, so an edit to one without the other cannot be installed.
Make the same change in the other two repositories.

Acceptance (needs Claude Code installed, which this repository does not do): the operator's
checks are in `TASKS.md`.
