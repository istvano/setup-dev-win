# Decisions

Durable architectural decisions. Section references are to
`docs/superpowers/specs/2026-11-24-setup-dev-win-linux-design.md`.

## ADR-001: Two repositories, this one Windows host only

Status: accepted. Spec sections 3 and 5.

The Windows host and the Linux development environment live in separate repositories
so each follows its platform's conventions. This repository covers the Windows host
and hands off to `setup-dev-linux-wsl`, which is reusable on any Ubuntu machine. The
operator's older `istvano/setup-dev-linux` is unrelated and is never touched or
depended on.

## ADR-002: winget only

Status: accepted. Spec section 3.

| | winget | Scoop | Chocolatey |
|---|---|---|---|
| Installer origin | Publisher's site; redirectors rejected | Publisher's site | Publisher's site, via maintainer script |
| Integrity | SHA256 mandatory per manifest | SHA256, but the update bot hashes whatever it downloaded | Checksum required only for non-HTTPS |
| What executes | The vendor installer only | Installer plus optional arbitrary PowerShell hooks | Maintainer PowerShell, usually as admin |
| Review of new versions | Microsoft pipeline: multi-AV, dynamic analysis, moderators | Mostly none | Human review except trusted maintainers |

winget is Microsoft's, the closest analogue of Homebrew casks, and has the strongest
review. Scoop and Chocolatey are not installed and no script may reference them.

## ADR-003: Stage-0 trust boundary, no download-and-run

Status: accepted. Spec section 6.3.

Windows has no download-and-run script. The only network-to-execution paths are
winget (hash-pinned, Microsoft-validated), `git clone` of the operator's own
repositories, the SHA256-verified Ubuntu image (the hash comes from Microsoft's
manifest, ADR-016) and the SHA256-verified Nerd Font zip from GitHub (ADR-021; never
executed). Stage-0 never downloads winget and never installs a module from PSGallery. `Invoke-Expression`, `iex` and
`DownloadString` are banned and enforced by `tests/Repo.Tests.ps1`.

Stage-0 does not call `Set-ExecutionPolicy`. The documented launch is
`powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1`, and under that
process-scope override `Set-ExecutionPolicy` raises ExecutionPolicyOverride and
would abort before the handoff. PowerShell 7 keeps its own execution policy, which
defaults to RemoteSigned on Windows, so nothing needs persisting.

## ADR-004: Elevation per step, daily admin account

Status: accepted. Spec section 6.2.

The daily account is an administrator, so an elevated step runs as the same user after
a UAC consent. Only scripts under `script/elevated/`, launched by
`Invoke-ElevatedScript`, run elevated and each states why. `script/setup.ps1` refuses
to run elevated so nothing lands in an elevated context by accident. A standard daily
user is not supported in v1.

## ADR-005: Resumable stages, manual re-run after reboot

Status: accepted. Spec section 6.4.

`script/setup.ps1` is a sequence of named, idempotent stages with a state file under
`%LOCALAPPDATA%\setup-dev-win\`. A stage needing a reboot records it and exits with a
distinct code; the operator re-runs after the reboot. There is no RunOnce auto-resume:
that keeps the operator in control and avoids an elevated autorun entry.

## ADR-006: WSL NAT networking, never mirrored

Status: accepted. Spec section 8.1.

Mirrored mode exposes WSL services on the host's LAN address, is documented alongside
advice to set the Hyper-V firewall to inbound Allow, and breaks Docker 28+
loopback-published ports. `.wslconfig` sets `networkingMode=nat` and `firewall=true`
and `mirrored` appears nowhere.

## ADR-007: Distro on D:, repositories on ext4 inside it

Status: accepted. Spec section 2.

The `dev` distro's VHDX is installed at `<root>\dev` (default `D:\WSL`) and
`distributionInstallPath` is set to the root. Repositories live in `~/workspace` on
ext4 inside it, never on `/mnt/c` or `/mnt/d`, where 9P is far slower and exec bits and
case sensitivity break. Docker and tool caches stay at their Linux defaults, which are
physically on D: because the VHDX is.

## ADR-008: Hyper-V only with `lab`, on Pro

Status: accepted. Spec section 6.4.

`Microsoft-Hyper-V-All` is enabled only when the `lab` profile is selected AND the
edition is Pro, which keeps the default attack surface smaller and Home working.
`Containers-DisposableClientVM` (Sandbox) is never touched. Capabilities are detected,
never assumed. The edition is read from the `EditionID` registry value under
`HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion` (`Core` = Home, `Professional` =
Pro): `Get-WindowsEdition` is a DISM cmdlet that needs elevation, and admin-only
cmdlets stay inside `script/elevated/`.

Amended by ADR-031: `lab` now also means the user is a member of the local Hyper-V
Administrators group (so `script/test-vm.ps1` needs no elevation per run) and the
QEMU package that supplies `qemu-img`. The feature is still Pro only.

## ADR-009: Elevated launch quotes every argument and elevates the running pwsh

Status: accepted; amended by ADR-016 (the MSIX package is elevated through its app
execution alias). Spec section 6.2; amends the plan's `Start-Process pwsh -Verb RunAs`.

`Invoke-ElevatedScript` builds ONE argument string, quoting each token by the
`CommandLineToArgvW` rules (embedded quotes escaped, backslashes before a quote or at
the end doubled): `Start-Process -ArgumentList` joins an array with bare spaces, which
breaks a repository path that contains a space. It elevates the absolute path of the
running pwsh (`[Environment]::ProcessPath`), not a `pwsh` looked up on PATH, so a binary
planted earlier on PATH is never what runs elevated. A declined UAC prompt is a
terminating error that the caller turns into a failed stage. Tests assert the exact
argument string for paths with spaces and trailing backslashes.

## ADR-010: Optional-feature state is read through CIM; one elevation, no re-read

Status: accepted. Spec section 6.4; replaces `Get-WindowsOptionalFeature` and the
plan's `-CheckOnly` channel.

`Get-WindowsOptionalFeature -Online` needs elevation, so reading state through it would
raise a UAC prompt per read and put an admin cmdlet outside `script/elevated/`. State is
read without elevation from `Win32_OptionalFeature` (`InstallState` 1 Enabled,
2 Disabled, 3 Absent; to be confirmed for a pending state in the Milestone 1
acceptance run). The missing features are enabled by one elevated run of
`script/elevated/Enable-Features.ps1`, which only enables (features, ADR-018's WSL install
and, with `lab`, the Hyper-V Administrators membership, ADR-031): there is no `-CheckOnly`
mode and no re-read after enabling. Its exit code is the result (0 done, 3010 restart
needed, 1 failed, 2 refused name); a failure after an earlier feature asked for a
restart still exits 1 and says that the restart is owed. Its `[warn]`/`[fail]` lines
also go to `%LOCALAPPDATA%\setup-dev-win\elevated.log`, which the features stage prints
after a failed run, because the elevated window closes on exit. The library module is
`script/lib/WindowsFeatures.psm1` (not `Features.psm1`, which would clash with
`script/stages/Features.psm1` under Pester's `Mock -ModuleName`).

## ADR-011: The effective default user is asserted, not the registry DefaultUid

Status: accepted. Spec section 6.9; replaces the plan's `DefaultUid -ne 0` check.

`/etc/wsl.conf` `[user] default` (written by cloud-init) is not written back to the
`Lxss` registry value `DefaultUid`, and `.wsl` images update it only after the
out-of-box experience on a first interactive shell, so a registry check fails a correct
install. After cloud-init and `wsl --terminate dev` the stage runs
`wsl --manage dev --set-default-user <name>` (a failure there, including an unknown
option, is only a warning), then asserts what the distro itself reports:
`wsl -d dev -- id -un` equals the name and `id -u` is at least 1000. The registry value is
printed for diagnosis only. `Assert-DistroPlacement` keeps the `BasePath` and WSL
version checks. The wsl stage and verify both assert the user, because the install
step returns early when `dev` already exists.

## ADR-012: The Linux password is set whenever passwd -S says it is unset

Status: accepted. Spec section 6.9; replaces the plan's "first install only".

cloud-init creates the user with a locked password and `sudo` needs one. Keying the
`passwd` prompt on "dev was installed by this run" left the user without a password
forever when any later step of that first run failed. Every wsl-stage run reads
`wsl -d dev -u root -- passwd -S <user>`: `L` (locked) or `NP` (none) runs the
interactive `passwd`; `P` skips it; an unreadable status asks (fail safe). The
password is typed into `passwd`, never through this repository. With WSL interop on,
any WSL process can run `wsl.exe -u root`, so this password is not a security boundary
inside WSL; it exists for parity and to stop accidents (spec 6.9).

## ADR-013: Handoff hardening: no stale or foreign code runs silently

Status: accepted. Spec section 5.2; replaces the plan's handoff script.

The handoff runs a fixed bash program, wrapped in single quotes and containing none,
with the URL and ref passed only as `$1` and `$2`. The URL must be
`https://github.com/<owner>/<repo>[.git]` and the ref `[A-Za-z0-9._/-]{1,200}` not
starting with `-`; both are validated at the top of the wsl stage, `-Plan` included,
before anything is downloaded. git is probed first (`command -v git`) and installed as
root when missing, replacing the plan's exit-2 heuristic. An existing clone must have
`remote.origin.url` (read with `git config --get`, which an `insteadOf` rewrite cannot
mask, unlike `git remote get-url`) equal to the URL, ignoring a trailing `.git`;
otherwise the run stops with `existing clone points at ...`. After `git fetch --tags`
the target is resolved first (`origin/<ref>^{commit}`, else `<ref>^{commit}` for a tag
or commit) and the run stops with `unknown ref <ref>` when neither exists; it is then
checked out detached, once, with git's errors visible, so local changes that conflict
stop the run. The plan's `git checkout "$ref"; git pull --ff-only || true` could
silently keep running an old branch and is gone. Linux-only tests execute the real
program against a local bare repository.

## ADR-014: PowerShell is a floor within the 7.6 LTS line, installed as the MSI

Status: superseded by ADR-016. Superseded the exact `7.6.6` pin in the plan and spec.

An exact pin failed every re-run after Windows Update or winget moved pwsh to a later
7.6 patch. `pins.psd1` `PowerShell` is now a floor: stage-0 accepts an installed
`7.6.x` at or above it (same major and minor, not a 7.7, not a preview), both when
deciding to skip the install and when choosing the pwsh to hand off to. When it must
install, it installs exactly the pinned version with
`winget install --id Microsoft.PowerShell --exact --version <pin> --installer-type wix --scope machine`:
the MSI lands in `C:\Program Files\PowerShell\7`, so `[Environment]::ProcessPath`
(ADR-009) is a real path an elevated process can start, with none of the MSIX
package's file-system virtualization. The MSI raises its own UAC prompt.

Lookup, 2026-11-24, with `gh api` against `microsoft/winget-pkgs`
`manifests/m/Microsoft/PowerShell`: versions `7.6.0.0` through `7.6.10.0` and `7.7.0.0`
are present. `7.6.10.0` (`ReleaseDate: 2026-11-10`, merged 2026-11-11 in PR #476823) is
the latest 7.6; its installer manifest has an x64 `InstallerType: wix`, `Scope: machine`,
`ElevationRequirement: elevatesSelf` entry for
`PowerShell-7.6.10-win-x64.msi` (SHA256 `7D8DAEA48B450D4D62FCD1AC4D6FAA7AC2DB5E11ABA5061EE81B7496ADCA8C07`)
alongside the MSIX bundle. The pin is `7.6.10`. The flags: Microsoft's `winget install`
reference (`install.md`, ms.date 2025-07-15) documents `--scope` and
`--installer-type`; winget-cli `ConvertToInstallerTypeEnum` accepts `wix`; winget's
`Version` drops trailing zero parts, so `--version 7.6.10` matches `7.6.10.0`.

## ADR-015: Operator choices are persisted; -LinuxUser exists

Status: accepted. Spec section 6.4.

`bootstrap.ps1` also takes `-DistroRoot` and `-LinuxUser` and passes each to
`script\setup.ps1` only when given, as its own quoted argument, so a machine without
`D:` can start with `-DistroRoot C:\WSL` and a later run still uses the kept value.
When the distro drive does not exist, preflight says to re-run with
`-DistroRoot <drive>:\WSL`.

`-Profiles`, `-DistroRoot` and `-LinuxUser` are kept under `settings` in
`%LOCALAPPDATA%\setup-dev-win\state.json`, written atomically like stage results. A flag
given explicitly wins and is persisted; without the flag the persisted value is used;
without either, the default (`core`, `D:\WSL`, and a Linux user derived from the Windows
user name, which the wsl stage persists once derived and prints before installing).
`-Plan` reads the choices and persists nothing. An explicit or persisted Linux user is
validated before use. `script/verify.ps1` reads the same values when its flags are
absent and never writes. Without this, a re-run after a reboot silently fell back to
the defaults (dropping `lab`, or looking for `dev` under the wrong root), and an invalid
Windows user name was a dead end because the message named a `-LinuxUser` that did not
exist.

## ADR-016: Install the latest stable components

Status: accepted. Operator decision, 2026-11-25 (rulings W21, W22). Supersedes ADR-014,
the frozen image URL and SHA256 in the spec and plan, and the pinned chezmoi version;
amends ADR-009.

Every component the setup installs on the machine is the latest stable release at
install time, not a pinned version:

- PowerShell: stage-0 runs `winget install --id Microsoft.PowerShell --source winget
  --exact --silent --accept-package-agreements --accept-source-agreements
  --disable-interactivity`, with no `--version`, `--installer-type` or `--scope`.
  `pins.psd1` `MinPowerShell = '7.6'` is a floor with no upper bound: an installed
  stable pwsh at or above it is kept and handed off to, an older one triggers the
  install. The handoff target is resolved after refreshing PATH: `pwsh.exe` on PATH,
  then `%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe`, then
  `%ProgramFiles%\PowerShell\7\pwsh.exe`; stage-0 throws naming what each reported.
- chezmoi: `twpayne.chezmoi` through winget at user scope with no `--version`, skipped
  when any chezmoi is present. CI's own chezmoi stays pinned in
  `tests/tool-versions.psd1`: it is the test harness, not installed on the machine.
- Ubuntu image: `wsl/ubuntu.lock.psd1` keeps only `Name` (`Ubuntu-26.04`) and `Source`
  (Microsoft's `DistributionInfo.json`). `Resolve-DistroImage` fetches `Source` over
  https and takes the `Amd64Url` `Url` and `Sha256` of the `ModernDistributions` entry
  with that name, so the newest point release is installed. The download is verified
  against that SHA256 exactly as before. An unreachable manifest, a missing or
  duplicated entry, a non-https URL or a hash that is not 64 hex characters stops the
  stage before anything is downloaded. The URL must also be on `releases.ubuntu.com` or
  `cdimage.ubuntu.com` (host compared exactly, case-insensitively) and its path must end
  with `.wsl`, so a changed manifest cannot point the download elsewhere. The wsl stage
  reads the manifest and downloads only when `dev` is not registered, and after a
  verified download removes other `*.wsl` and stale `*.partial` files from
  `<DistroRoot>\cache`.
- winget health: stage-0 runs `winget source update` before installing. A
  `0x80070005` / "Failed to open the predefined source" failure (seen on the real
  machine) stops it with the fix: `winget source reset --force` in an administrator
  terminal, `winget source update` in a normal one, then an App Installer update from
  the Microsoft Store if it persists.

Consequences of the MSIX package. winget's current `Microsoft.PowerShell` (7.7) ships
only as MSIX: a per-user install that normally raises no UAC prompt, started through
its app execution alias in `%LOCALAPPDATA%\Microsoft\WindowsApps`, which is on the user
PATH. The running pwsh's `[Environment]::ProcessPath` is then under
`C:\Program Files\WindowsApps\`, whose files are not meant to be started by path, so
`Invoke-ElevatedScript` elevates the alias instead and throws when it is missing
(amends ADR-009; verify on the real machine). Writes under AppData from a packaged
process can be virtualised and hidden from `wsl.exe`, so the image is cached in
`<DistroRoot>\cache` rather than `%TEMP%`, which also keeps it off `C:`.

Trade-offs, accepted by the operator:

- Trust in the image hash moves from a value reviewed in this repository to
  Microsoft's manifest, fetched over HTTPS from `raw.githubusercontent.com`
  (`microsoft/WSL`, branch `master`). Whoever can change that file can choose the image
  and its hash together; the SHA256 check now proves only that the download matches
  the manifest.
- Runs are not reproducible over time: machines provisioned weeks apart can get
  different PowerShell, chezmoi and Ubuntu point releases. Verify checks behaviour,
  not versions.
- A later PowerShell can change behaviour the modules rely on; `#Requires -Version 7.6`
  is a floor, not a ceiling.
- winget's own review (ADR-002) still covers the PowerShell and chezmoi installers.

## ADR-017: Enable features with dism.exe

Status: accepted. Operator ruling W23, from a real-machine failure (Windows 11 Home,
PowerShell 7.7.0 MSIX, run elevated through the app alias).

`Enable-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -All
-NoRestart` failed with "Class not registered". The DISM PowerShell module activates a
COM class that is not registered for the packaged (MSIX) pwsh, so the cmdlet cannot
work in the shell this repository now installs (ADR-016). The elevated script itself
ran and the log mechanism worked; only the cmdlet failed.

`Enable-Features.ps1` now runs the native CLI, once per allowlisted name:
`%SystemRoot%\System32\dism.exe /online /enable-feature /featurename:<name> /all
/norestart`, with output captured by `Invoke-Dism`. Exit 0 is success, 3010 means a
restart is needed (the script still exits 3010 if any feature needed it), and anything
else writes a `[fail]` line with the exit code and dism's output to the elevated log
and exits 1, after the existing warning that an earlier feature still owes a restart.
It fails clearly if `SystemRoot` is empty or `dism.exe` is missing. The allowlist is
unchanged.

The repository invariant widens accordingly: `dism.exe` and the DISM cmdlets
(`Enable-`, `Disable-`, `Get-WindowsOptionalFeature`) may appear in code only under
`script/elevated`. State is still read through CIM (ADR-010).

Superseded by implementation: the spec and plan text that names
`Enable-WindowsOptionalFeature` (spec section 6.4 and plan task for `Enable-Features.ps1`)
describes the cmdlet; the implementation uses `dism.exe` as above.

## ADR-018: Install the WSL package through the elevated script

Status: accepted. Operator ruling W24, from a real-machine failure (Windows 11 Home,
PowerShell 7.7.0 MSIX, after ADR-017 enabled `VirtualMachinePlatform`).

The design assumed `wsl --install --no-distribution` elevates itself. Run from the
non-elevated runner it downloaded "Windows Subsystem for Linux 3.0.5", then failed at
"Installing" with "Catastrophic failure / The requested operation requires elevation."
and exit code 1. wsl.exe does not raise its own UAC prompt.

`Enable-Features.ps1` therefore takes `-InstallWsl`: after enabling the allowlisted
features it runs `%SystemRoot%\System32\wsl.exe --install --no-distribution`, then
`--update` (absolute path, output shown in the elevated window and captured). Exit 0 is
success, 3010 a restart, anything else a `[fail]` line with wsl's output in the elevated
log and exit 1; a failed feature skips the WSL step. The features stage makes one
elevated call for both, so a first run raises one UAC prompt from this repository. Its
`-Name` may be empty only with `-InstallWsl`. The repository still elevates only
through `script/elevated/` (ADR-004), and still installs the latest WSL (ADR-016).

The same failure exposed a lost restart: features were enabled (exit 3010) but the
stage failed afterwards, so `reboot-required` was never recorded. The features stage
now also returns `reboot-required` when the Component Based Servicing `RebootPending`
key exists (readable without elevation), so the WSL stage never runs on a platform
whose features are still pending.

Superseded by implementation: the spec and plan text that says wsl.exe raises its own
UAC prompt.

## ADR-019: Milestone 1 accepted on real hardware

Status: accepted, 2026-11-26. Results item by item are in `docs/OPERATIONS.md`,
"Milestone 1 acceptance".

Machine: Minisforum MS-02 Ultra (Intel Core Ultra 9 285HX, Intel graphics), Windows 11
Home (`Core`) build 26300, unactivated, with a `D:` drive. From a fresh install,
`bootstrap.ps1` reached a verified Ubuntu 26.04 `dev` distro with setup-dev-linux-wsl
applied, and `script\verify.ps1` passed all 6 checks.

Defects the runs found, each fixed before acceptance: winget `0x80070005` on a fresh
source (stage-0 runs `winget source update` first); "Class not registered" from the
DISM cmdlets in the MSIX pwsh (ADR-017); `wsl --install` needing elevation and a lost
restart after a failed run (ADR-018); PowerShell 7.5+ expanding a leading `~` in a
native argument to the Windows profile, which broke the Linux verify call (it now passes
`$HOME`, and a repository test refuses string literals that start with `~`); and, on the
Linux side, the `/mnt` check flagging this repository's own checkout (its ADR-012) and
the login shell left as bash (documented as an operator step in both repositories).

Facts settled: the MSIX pwsh writes `state.json` to the real `%LOCALAPPDATA%`, not the
package's `LocalCache`; the Lxss values `DistributionName`, `BasePath`, `Version` and
`DefaultUid` exist; `wsl --manage <distro> --set-default-user` exists in WSL 3.0.5;
`passwd -S` puts the status in the second field (`P` once set); `cloud-init status`
reports `disabled` after install because the user-data file is deleted; systemd runs.

An incident on the first attempt is recorded here because its cause is unknown. After
`VirtualMachinePlatform` was enabled and the elevated WSL install failed with
"Catastrophic failure", the first restart hung on a black screen with only the mouse
pointer; Ctrl+Alt+Del did not respond. The operator restored the system, updated the
BIOS and reinstalled Windows. On the fresh install the hypervisor runs
(`VirtualizationBasedSecurityStatus` 2) and every later restart was normal, so the
hypervisor on this hardware is not the cause in general; an early BIOS combined with the
half-finished WSL install is the leading suspect. The recovery path (WinRE Command
Prompt, `bcdedit /set {default} hypervisorlaunchtype off`) is in the operator's
bring-up notes; a preflight warning before enabling the feature is a possible later
hardening, not a requirement.

Checked only by CI and unit tests, listed in `TASKS.md` for the next fresh machine:
the `-DistroRoot` hand-over without `D:`, the elevated-launch refusals, the forced
elevated-log line, `cloud-init status --wait` exit codes and the non-enabled
`InstallState` values.

## ADR-020: Apps through a winget install loop, not winget configure

Status: accepted, 2026-11-26. Supersedes spec 6.5's "WinGet Configuration v3",
`winget configure test`, exact versions for PowerShell and Git (ADR-016) and
`securityContext: elevated`.

The apps stage installs the packages of the selected profiles with a plain loop over
`winget list` and `winget install` (`script/stages/AppsStage.psm1`, catalogue in
`profiles/apps.psd1`). `winget configure` was rejected for four reasons. It needs a DSC
processor, and DSC v3 is the separate `Microsoft.DSC` package: one more dependency to
install and trust before any app. It runs units declaratively and possibly in parallel
and leaves the results to be checked afterwards, whereas the loop knows per package
which outcome happened and names the package Id with a clear message per known return
code, plus winget's own text for anything else. A loop
adopts what is already there (below) with a mockable exit-code check. And stage-0 and
chezmoi already install through the same `winget install` calls, so there is one
mechanism, not two.

Kept from the spec: declared profiles, check-then-install, and verify with a drift
report. Detection uses the exit code of `winget list --id <id> --exact`, never the
printed table, which truncates long Ids and is localised. Installs carry no
`--version` (ADR-016) and no `--scope` unless a catalogue entry sets `Scope`; browsers
never do, so an app the operator installed by hand is adopted, not duplicated. When
`winget list` does not correlate such an app, the install is attempted and winget's
"already installed", "another version already installed" or "no applicable update"
return codes count as success (adopted). A failing package does not stop the others:
the stage returns `failed` naming each Id and reason, and the re-run installs only what
is still missing. Installers that need admin raise their own UAC prompt through winget;
the stage never elevates (ADR-004).

The catalogue Ids were confirmed present in microsoft/winget-pkgs on 2026-11-26 (the
catalogue holds 21; the font is separate).

## ADR-021: Nerd Font per user from the upstream release

Status: accepted, 2026-11-26. Supersedes spec 6.5's local font manifest and the
`LocalManifestFiles` setting it needed.

The winget package `DEVCOM.JetBrainsMonoNerdFont` is a third-party WiX MSI repack
(DevelopersCommunity/wix-JetBrainsMonoNF) at 3.3.0 with `ElevationRequirement:
elevatesSelf`, while upstream ryanoasis/nerd-fonts is at v3.5.1 (published 2026-08-21).
A local manifest would need the administrator-only `LocalManifestFiles` winget setting
and a pinned version, against ADR-016. So `script/lib/Font.psm1` installs the font
itself: the newest upstream release's `JetBrainsMono.zip`, verified against the SHA256
in the release asset's `digest` field (a missing or malformed digest fails closed), from
`github.com` or GitHub's asset hosts only, and only the `JetBrainsMonoNerdFontMono-*.ttf`
files, by leaf name, into the per-user fonts directory with HKCU registration. No
elevation, no web call when the font is already installed. The font belongs to `core`
and runs after the packages. This is the one place the repository downloads a
non-winget artefact besides the Ubuntu image; it is hash-verified and never executed
(ADR-003). The digest and the download URL come from the same GitHub API response, so
the hash guards against corruption and transport or CDN tampering, not against a
compromised upstream release (unlike the Ubuntu image, whose hash comes from
Microsoft's separate manifest). The family name registered is `JetBrainsMono Nerd Font
Mono`.

## ADR-022: Profiles and the apps stage

Status: accepted, 2026-11-26.

Eight profiles when this was decided, in catalogue order (ADR-036 later adds a ninth,
`local-media`, after `local-llm`): `core`, `dev`, `security`, `productivity`, `backup`,
`productivity-extra`, `local-llm`, `lab` (no packages; Hyper-V only, Pro only). The
default set is `core,dev,security,productivity`; `core` is always included. `backup`
(restic, rclone) is opt-in by operator decision, not part of the default (superseded by
ADR-034: `backup` is now in the default). The default
set is capped at 40 entries (10 packages today: core 4, dev 2, security 2, productivity 2, plus the font) so the baseline stays reviewable.
`productivity-extra` holds Chrome, Firefox, Slack, Claude, ChatGPT (Store source, ADR-023), OBS Studio, mpv.net,
Tailscale and OpenVPN. Firefox is the regular `Mozilla.Firefox`, not the Developer
Edition (operator decision). Hand-installed apps are adopted (ADR-020).

The apps stage runs on every setup run, like verify, so a profile added later installs;
the runner's rule that a stage recorded `done` is skipped exempts `apps` and `verify`.
It prints the profiles in use, and how to change them, as its first line. A `profiles`
value kept in `state.json` by an earlier run wins over the new default (flag, then kept
value, then default, ADR-015), so a machine that persisted `core` in milestone 1 gets
only `core` until the operator passes `-Profiles core,dev,security,productivity`.
Installer UAC prompts come from the installers themselves (OPERATIONS).

A failed `apps` stage does not stop the run (controller ruling, 2026-11-26): the runner
records `apps` as failed, warns, runs the remaining stages and ends with exit 1 (a later
reboot-required still returns 3010 at once). One package that cannot install must not
block dotfiles, WSL and verify, and `-Stage apps` retries it. Every other stage keeps
stop-on-failure, because their successors depend on them. The first line shows the
profiles in use, the default and the available profiles.

## ADR-023: Microsoft Store source for MSIX packages that declare services

Status: accepted, 2026-11-26, from the first W3 run on real hardware.

`OpenAI.ChatGPT` from the winget community source is an MSIX package that declares
packaged services. Deploying such a package needs administrator rights, and the apps
stage never elevates (ADR-004), so the install failed with `0x80073d28` ("administrator
privileges are required"). The same app from the Microsoft Store source,
`winget install --id 9PLM9XGG6VKS --source msstore`, installed from the same non-elevated
terminal with no UAC prompt and exit 0: the Store's install service performs the
deployment.

A catalogue entry may therefore set `Source = 'msstore'`, with the Store product Id
(12 upper-case letters and digits) as its `Id`. `Test-WingetPackage` and
`Install-WingetPackage` take `-Source winget|msstore` (default winget), and the apps
stage and verify pass the entry's source. Only ChatGPT uses it today. A Store entry also
sets `WingetId`, the community-source id `winget export` lists the installed app under
(`OpenAI.ChatGPT`), so the drift line counts it as declared; the second hardware run
showed that name in the drift line until this was added. The winget
community source stays the default: it carries the installer hash in its manifest,
while a Store install is validated by the Store. The drift line reads `winget export
--source winget` only, so Store apps never appear in it.

The first run also tuned the drift allowlist with what a Windows 11 Home machine ships:
`Microsoft.365Copilot`, `Microsoft.Outlook`, `Microsoft.Teams`, and `Nvidia.PhysX` from
the OEM driver bundle.

## ADR-024: Windows Terminal settings merged by the dotfiles stage

Status: accepted, 2026-11-26 (phase W4).

Windows Terminal's `settings.json` is shared with the operator: the Settings UI writes
it, profiles for other distros and shells appear in it, and the operator adds their own.
Replacing the file would destroy that, so the repository declares a small set of keys
and merges only those. Every other key, profile, scheme and action survives.

Declared: top level `defaultProfile` (the `dev` profile's GUID), `copyOnSelect` false,
`warning.multiLinePaste` `automatic`, `warning.largePaste` true, `warning.confirmOnClose`
`automatic` (the names Windows Terminal 1.21+ reads; the legacy `multiLinePasteWarning`,
`largePasteWarning` and `confirmCloseAllTabs` are removed, because Terminal migrates them on
load and rewrites the file, which made the first hardware run fail verify and would have
rewritten settings.json on every pass; `automatic` warns on a multi-line paste unless the
shell enabled bracketed paste, as Ghostty's paste protection does on the Mac);
`profiles.defaults` font `JetBrainsMono Nerd Font Mono` size 12, `colorScheme`
`Catppuccin Mocha` (dark) and `Catppuccin Latte` (light) so it follows the Windows theme,
padding `8, 6`; the two schemes themselves, added or replaced by name; and one profile
`dev` with the command line `wsl.exe -d dev --cd ~`. The font and the Catppuccin palette
match the Mac's Ghostty. The scheme colours are copied from catppuccin/windows-terminal at
commit `4d8bb2f` (recorded in `script/lib/TerminalSettings.psm1`). (The colour scheme part
of this paragraph is superseded by ADR-028; the rest stands.) The dynamic profile
that Terminal generates for the distro (named `dev`, source `Windows.Terminal.Wsl` or
`Microsoft.WSL`) is set hidden so there is one `dev` entry, ours.

The merge lives in PowerShell (`Merge-TerminalSettings`, `Update-TerminalSettings`,
`Test-TerminalSettings`), not in a chezmoi `modify_` script (spec section 6.6). Reasons:
the merge is a pure function that Pester tests on any platform; chezmoi's target naming
for a `.ps1` modify script on Windows was not verified and an unrun script would be a
silent no-op; and the stage can keep the backup rule it already has. Before a changed
file is written it is copied to `settings.json.backup.<UTC yyyyMMddTHHmmssZ>`; when the
merge result equals the current content nothing is written and no backup is made. The
parser accepts the `//` comments the Settings UI writes, and an absent file starts from
an empty object. Terminal never having launched (no `LocalState` directory) is a skip
with an info line, and `verify` treats it as a pass with a note.

The dotfiles stage runs on every setup pass (like `apps` and `verify`; the runner's skip
of a stage recorded `done` exempts all three). A declared key changed in the Settings UI
is therefore restored on the next run, with the backup naming the previous file; keys
that are not declared stay as the operator set them. The same stage backs up any
chezmoi-managed target that differs (`.wslconfig`, the PowerShell profile) to
`<file>.backup.<timestamp>` before applying.

The PowerShell profile `Documents\PowerShell\Microsoft.PowerShell_profile.ps1` is a
chezmoi file. It configures PSReadLine history prediction and defines `dev`, which runs
`wsl.exe -d dev --cd '~'` in the Linux home directory, passing extra arguments through as
a command. The `~` is a quoted literal written at the call site because PowerShell 7.5 and
later expand a tilde in a native argument to the Windows profile path (ADR-019) in every
other form: bare, `([string][char]126)`, a variable, a splatted element and a
backtick-escaped `~` all expand; only `'~'` or `"~"` typed directly at the native call
stays `~`. A probe in the test image showed this matrix; on Windows the expansion would
start the shell in `/mnt/c/Users/<name>`. `tests/Repo.Tests.ps1` refuses `[char]126` and
any quoted string starting with `~` other than `wsl.exe --cd '~'`. The behaviour on Windows
is not yet observed: the acceptance item "`dev` from a new pwsh opens in the Linux home"
has not run. A `~` the operator passes through `@args` (`dev ls ~`) is expanded to the
Windows path too, so quote the command as one string (`dev 'ls ~'`) or open the shell with
`dev` and type there.

A Windows Terminal settings failure (unparseable `settings.json`, sharing violation,
access denied) is a warning, not a stage failure: `dotfiles` runs on every pass before
`wsl`, and an unreadable Terminal file must not block installing the distro. The
`Terminal settings` verify check keeps reporting the problem.

Known loss: Windows Terminal has no middle-click paste (microsoft/terminal#1553, open).
With `copyOnSelect` off, as the paste warnings assume, right-click paste remains. The
operator accepts this.

## ADR-025: Editor settings are the operator's

Status: accepted, 2026-11-26 (phase W4); operator decision.

As on the Mac (setup-dev-mac `vscode/README.md`: "The scripts do not edit settings.json
- that file is yours"), this repository never edits the `settings.json` of VS Code or
Zed. The two settings each editor needs for the posture are listed under "Manual
settings" in `docs/OPERATIONS.md` for the operator to set once. This replaces spec
section 6.5's VS Code and Zed settings management.

The repository does own the Windows-side VS Code extensions, in `vscode/extensions.list`
(one id per line, the UI and remote clients only: Remote - WSL, Remote - SSH, Remote -
Containers, vscode-icons). WSL-side (workspace) extensions are not managed by any
repository: the operator installs them as needed (the Linux repository decided the same,
setup-dev-linux-wsl ADR-014). The apps stage installs the missing ones after the font when `dev` is
selected, through `code.cmd` found on PATH or in the per-user and per-machine install
locations; absent VS Code is a skip with an info line. Extensions install at the latest
version (ADR-016) and nothing is ever uninstalled: removing a line only stops installing
it. The `Apps` verify check names missing extensions.

PowerShell telemetry is switched off with the user environment variable
`POWERSHELL_TELEMETRY_OPTOUT=1` (HKCU), set by the dotfiles stage only when it is not
already `1`; `verify` checks it. Other tools' telemetry is the operator's setting, as
above.

## ADR-026: Posture is reported, not applied, for now

Status: accepted, 2026-11-26 (phase W5); operator decision.

`pwsh -File script\hardening-check.ps1` reads the machine's security and privacy
settings and prints each with a recommendation. It writes no setting, never elevates and
never prompts; winget may refresh its own source cache and writes a temporary export
file that it deletes. The operator chose "check values and list recommendations" over applying
hardening: phase W5's apply half is deferred, and `TASKS.md` says so. The report's source
of truth is `script/lib/PostureChecks.psm1`; `tests/Repo.Tests.ps1` refuses a registry
write, a `Set-`, `Enable-`, `Disable-` or `Remove-` cmdlet, a `netsh` add, set or delete
and `Start-Process -Verb RunAs` in code (a recommendation may name such a command inside
a string).

Statuses: `OK`, `RECOMMEND`, `INFO` and `UNKNOWN`. A reader that throws, returns nothing
or finds no value is `UNKNOWN` with the reason, never `RECOMMEND`: tamper protection,
policy and missing rights hide values, and a hidden value is not a finding. A read that
needs an elevated terminal says `UNKNOWN (needs an elevated terminal)`. Exit code is 0;
with `-Strict` it is 1 when any check is `RECOMMEND`; `UNKNOWN` never fails.

Home limits. The machine is Windows 11 Home, so policies that are Pro or Enterprise only
are not recommended. Attack surface reduction is documented by Microsoft for
Pro/Enterprise, so the report counts configured rules as `INFO` and recommends none.
Windows Update for Business policies are ignored. Smart App Control cannot be turned back
on without a reinstall, so it is `INFO`. Group Policy values are still read first where a
setting honours one (diagnostic data, Remote Assistance, Advertising ID, AutoPlay,
activity history), because Home can carry them from other tools.

Deliberate readings. The firewall values come from the effective policy store
(`ActiveStore`); the WSL Hyper-V firewall (`Block` or `NotConfigured`) accepts either,
because Microsoft's default for it is block. The listener check covers `wslrelay`,
`vmmem`, `vmmemWSL`, `docker-proxy`, `com.docker.backend`, `vpnkit` and `LM Studio` on a
non-loopback address; LM Studio's process name is unconfirmed until it is seen on
hardware.
ADR-036 adds `ComfyUI`, equally unconfirmed. An AutoPlay with no value means on. Diagnostic data reads the Group Policy
value, then the Settings value. Copilot is found through `Get-AppxPackage` and winget.
simplewall is reported as installed and its filtering is the operator's. The PowerShell 2.0 engine was
removed from Windows 11 24H2 (KB5065506), so its feature row is absent; the report says
`Absent (removed from Windows)` when the feature list reads fine without it. The admin-account
row is `INFO`: the daily account is an administrator (spec section 6.2).

What a later apply phase would need, none of which exists:

- One allowlisted elevated script under `script/elevated/` (ADR-004), one UAC prompt.
- Read-back verification of every write. Tamper protection silently ignores writes to
  Defender settings, so exit 0 from the cmdlet proves nothing.
- Never: UEFI-locked VBS or LSA, disabling UAC, an inbound allow on the WSL firewall,
  port proxies, Controlled Folder Access, or automatic Defender exclusions.
- Memory integrity stays check-only. The black-screen restart recorded in ADR-019 had an
  unknown cause involving the hypervisor, and a scripted change there could lock the
  operator out.

## ADR-027: Isolated browser profiles

Status: accepted, 2026-11-26; operator decision (parity with setup-dev-mac ADR-014).

Signing two contexts into one browser profile merges history, extensions and passwords,
so the Mac keeps `personal` and `work` in separate data roots. This repository does the
same with `script/browser-profile.ps1` (logic in `script/lib/BrowserProfiles.psm1`):
roots under `%LOCALAPPDATA%\setup-dev-win\browsers\<browser>\<name>`, Chrome started
with `--user-data-dir` and Firefox with `-no-remote -profile`. Names are lowercase
letters, digits, dots, underscores and hyphens (starting with a letter or digit);
`ensure-defaults` creates `personal` and `work`, `add NAME` creates another. A path that
is a link or reparse point is refused. The script never elevates, never reads or writes a
browser's default profile and signs in nowhere; it is not run by `setup.ps1`, as the Mac
does not run it from its install either. The Mac creates no application launchers, only
the command, so no Start-menu shortcuts are created here. Firefox is the release build
the catalogue installs (`Mozilla.Firefox`), not the Developer Edition the Mac uses.
Whether to sync in a profile is the operator's choice (OPERATIONS, "Browser profiles").

## ADR-028: Windows Terminal uses the built-in Solarized Light scheme

Status: accepted, 2026-11-27; operator decision. Supersedes the colour part of ADR-024.

The operator wants Solarized Light in every Terminal window, whatever the Windows theme,
instead of Catppuccin Mocha or Latte following it. `Solarized Light` is built into
Windows Terminal (microsoft/terminal, `src/cascadia/TerminalSettingsModel/defaults.json`:
background `#FDF6E3`, foreground `#657B83`, brightWhite `#FDF6E3`), so the repository
declares no scheme any more: `Get-CatppuccinScheme` and the `schemes` merge are gone.

`profiles.defaults.colorScheme` is the plain string `Solarized Light`, not the
`{ dark, light }` object; `Merge-TerminalSettings` replaces the old object and
`Test-TerminalSettings` reports it as drift. `profiles.defaults.intenseTextStyle` is
`bold`. Terminal's default, `bright`, paints bold text with the bright palette slots; in
Solarized those hold the base tones and brightWhite equals the background, so bold white
text would be invisible. `bold` keeps the normal colour and only thickens the glyphs.

Schemes already in the operator's `settings.json`, including the Catppuccin entries an
earlier run added, are left where they are: the module's rule is that operator content
survives (ADR-024). They are now unused, and the operator may delete them in the Settings
UI. The font stays `JetBrainsMono Nerd Font Mono`. Colour parity with the Mac is kept:
setup-dev-mac makes the same change (Ghostty `iTerm2 Solarized Light`), and bat uses its
built-in `Solarized (light)` on both the Mac and WSL.

## ADR-029: PowerToys: three utilities on, set up once

Status: accepted, 2026-11-29; operator decision.

PowerToys (`Microsoft.PowerToys`, `productivity`) is installed for Awake mainly, plus Hosts
File Editor and FancyZones. Every other utility is off, Awake is enabled and left at its own
default (passive; setup does not set an Awake mode) and diagnostic data is off. These are starting values: the
dotfiles stage applies them once and records `powertoysSeeded` in the state file; after
that nothing is ever reverted, so a utility the operator switches on stays on. This is the
opposite of Terminal (ADR-024), which is restored every pass: PowerToys is a tool the
operator tunes while using it.

The mechanism is PowerToys' own Settings CLI (`PowerToys.Settings.CLI.exe`: `list --json`,
`enable`, `disable`), which needs PowerToys closed, so the step backs up `settings.json`,
closes it, applies the changes and starts it again if it was running, and does all of that only when a module
must change. Editing `settings.json` by hand would track an undocumented schema that
changes between releases. DSC and Group Policy were rejected: Group Policy keys lock the
operator out of the utility in the Settings UI, which contradicts "later changes are
yours"; no `Software\Policies\PowerToys` key is ever written.

Diagnostic data is off by default since v0.86. The step therefore writes
`HKCU:\Software\Classes\PowerToys\AllowDataDiagnostics` only when it is found on, as `0`
with the value kind already there, and never creates it. Verify reports it, informationally,
when on. It is switched off straight after it is read, before any Settings CLI call,
because each call sends a telemetry event while it is on.

A problem warns and returns `failed` or `missing-modules`; the stage never fails because of PowerToys, and
`powertoysSeeded` is written only after every step succeeded, so the next run retries.

To redo the setup, remove `powertoysSeeded` from `settings` in the state file (its path is
`Get-StatePath`) and run `script\setup.ps1` again.


## ADR-030: Claude Code managed policy: the Mac's catalogue, inherited by WSL

Status: accepted, 2026-11-29; operator decision. Design: `docs/superpowers/specs/2026-11-29-agent-policy-design.md`.

An MCP server is code an agent starts with the user's full privileges, often as an unpinned
`npx -y pkg@latest`. The Mac closes this with a managed policy (setup-dev-mac ADR-029): Claude
Code may run only an approved catalogue of MCP servers, each an exact command with a pinned
version, and no user, project or local setting can widen it. This repository installs the same
policy for Claude Code on Windows and in the `dev` WSL distro.

Facts (Claude Code documentation, checked 2026-11-29). The Windows file is
`C:\Program Files\ClaudeCode\managed-settings.json`; the legacy `C:\ProgramData\ClaudeCode\`
is not read. `allowManagedMcpServersOnly: true` makes the managed `allowedMcpServers` the only
allowlist; a `serverCommand` entry matches the command and every argument exactly, in order;
`serverName` is not a security control; an unset allowlist allows everything, `[]` nothing. A
managed file that exists but is not valid JSON stops Claude Code from starting.
`wslInheritsWindowsSettings: true` (a key in that file, from Claude Code 2.1.118 per its public
changelog) makes Claude Code in WSL follow the Windows policy chain and read `/etc/claude-code`
only when no Windows admin document is present. `/etc/claude-code` is root-writable inside WSL, so
the Windows file is the real control for `dev`, and `/etc/claude-code` is ignored while it exists.

Decisions:

- `mcp/managed-settings.json` is the declared state: the Mac's three keys and values in the
  Mac's order, then `wslInheritsWindowsSettings: true`. The six servers and their pins are the
  Mac's. Each of the three repositories keeps its own copy: no download at setup (ADR-003) and
  no cross-repository runtime dependency; pins are bumped by hand in all three.
- An approved catalogue, not `managed-mcp.json`: that file installs servers and takes exclusive
  control, which would put every server (Slack and Atlassian included) on everywhere.
- `script/lib/ClaudePolicy.psm1` reads, validates (the Mac's `tests/mcp-policy.sh` rules:
  `serverCommand` or `serverUrl`, never `serverName`; an explicit version after a resolver, never
  `@latest|@next|@beta|@canary|@*`) and compares parsed JSON, so key order and whitespace are not
  drift.
- A second elevated script, `script/elevated/Set-ClaudePolicy.ps1`. ADR-004 allowlists elevated
  scripts and `Enable-Features.ps1` was the only one; this is the second. It refuses (exit 2) any
  source that is not the repository's declared file or does not parse as a JSON object, backs up a
  different existing target to `managed-settings.json.backup.<UTC yyyyMMddTHHmmssfffZ>` (milliseconds,
  so two backups in a second do not collide) beside it, creates the directory with the inherited
  Program Files ACL, writes through a temp file in the same directory and moves it into place, and
  exits 0 written-or-equal, 1 failure. It also refuses (exit 2) a declared path that is a reparse
  point (a link). These checks guard against caller mistakes, not against someone who can write
  the checkout, who could edit the elevated script itself: the trust boundary is the checkout's
  integrity plus UAC consent, as for `Enable-Features.ps1` (ADR-004).
- The dotfiles stage stays non-elevated. It validates the declared file first and does not elevate
  (no UAC prompt) when it has problems; it elevates only when the installed file is absent,
  differs or is unreadable. A declined prompt or a failure warns and leaves the stage `done`
  (ADR-024); verify keeps reporting it. `-Plan` calls nothing.
- Verify has a counted check, `Claude Code managed policy`, with one message per state. It checks
  only `managed-settings.json` (ADR-033 adds the drop-in checks): `managed-settings.d\*.json` drop-ins (merged with the file) and an
  HKLM registry policy (ranked above the file), both admin-only, can change the effective policy
  without verify seeing it (Claude Code documentation, checked 2026-11-29).

Rejected: downloading the Mac's file at setup; one generator for all three repositories (couples
them for a six-line list). Not done: Claude Code itself is not installed here, only its policy.

## ADR-031: Hyper-V test machine for setup-dev-linux-wsl

Status: accepted, 2026-11-30; operator decisions. Hardware acceptance passed 2026-12-02 (Windows
11 Pro, build 26300), after four first-run defects were fixed (#16 member SID, #17 image name,
#18 key ACL without SeSecurityPrivilege, #19 non-sparse base). Design:
`docs/superpowers/specs/2026-11-30-test-vm-design.md` (also committed in setup-dev-linux-wsl).
Amends spec sections 6.11, 6.12 and 7.10 and the W6 row. The Linux counterpart is
setup-dev-linux-wsl PR #20 (`script/test-install`, its ADR-021).

Decision: `pwsh -File script\test-vm.ps1` creates a throwaway Ubuntu 26.04 Generation 2 Hyper-V
VM from the vendor image, runs setup-dev-linux-wsl's `script/test-install` in it with no human
action, and prints PASS or FAIL with the log path. It never elevates and never prompts.

- **Scope.** One guest, `--target linux`. The Windows 11 guest and the lab VM (spec 6.12) are
  out of scope and are open items in `TASKS.md`; nothing here is an isolation boundary.
  W6's "done" is: the setup-dev-linux-wsl bootstrap passes in a VM started by `test-vm.ps1`.
- **No elevation per run (changes ADR-008).** With `lab`, `Enable-Features.ps1` takes
  `-AddHyperVAdminSid` and adds the current user to the local Hyper-V Administrators group,
  `S-1-5-32-578`, matched by SID, never by name. Only one user account's SID is accepted
  (`^S-1-5-21-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z`, or Entra ID `^S-1-12-1-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z`,
  case-sensitive); a group SID such as `S-1-1-0` (Everyone), `S-1-5-11` or `S-1-5-32-545`
  would hand Hyper-V to every member and is refused with exit 2. The features stage
  launches the elevated script also when the user is not yet a member. A sign-out and in is
  needed once. `test-vm.ps1` checks the process TOKEN (`WindowsIdentity.GetCurrent().Groups`
  contains the SID) or elevation, not group membership: a member whose session predates the
  change is refused with "sign out and back in so the Hyper-V Administrators membership takes
  effect". verify gains `Hyper-V Administrators`: with `lab` you are in it, without `lab` you
  are not; its hint names every recorded profile plus `lab`, since `-Profiles lab` alone
  would replace the recorded set. Membership is read from the token first, then from the
  group (`Get-LocalGroupMember` fails on a group with an orphaned or Entra ID member). The
  group is Hyper-V administration without a UAC prompt, i.e. a standing grant of
  Hyper-V control to the daily account; that is the trade for no prompt per run.
- **The image.** Ubuntu's generic `ubuntu-26.04-server-cloudimg-amd64.img`
  (`https://cloud-images.ubuntu.com/releases/<codename>/release/`, which names its images by
  version number; the release comes from `wsl/ubuntu.lock.psd1`; corrected 2026-12-02 from the
  codename form, which that directory does not list), converted to a cached base `base-<sha256>.vhdx` with `qemu-img
  convert -O vhdx`; each run uses a differencing disk on it, grown to 64 GB. Newest stable, not
  pinned (the latest-stable rule). Ubuntu's Azure VHDs were rejected on vendor documentation:
  they ship `/etc/cloud/cloud.cfg.d/90_dpkg.cfg` with `datasource_list: [ Azure ]`, which makes
  cloud-init ignore a NoCloud seed, and Canonical says they boot on Hyper-V but are not fully
  functional there; fixing it means editing the image's ext4 offline, which Windows cannot do
  without elevation (Microsoft, "Prepare Ubuntu Azure Marketplace Image for Azure Local VM
  Deployment"; benmaddison/hyperv-cloud-image). No probe was run.
- **`qemu-img`** comes from `SoftwareFreedomConservancy.QEMU`, added to `lab` (a host tool used
  only by `test-vm.ps1`). `Get-QemuImgPath` looks on PATH, then `%ProgramFiles%\qemu\qemu-img.exe`
  (PATH may not refresh in the session after the install).
- **Trust.** HTTPS to Canonical plus `SHA256SUMS` from the same directory, compared before
  conversion; a mismatch deletes the download and the run fails (exit 1). The GPG signature of
  `SHA256SUMS` is NOT checked (no gpg on a stock Windows host): whoever controls that HTTPS
  endpoint controls the image. The image is a test guest that holds a per-run key and nothing of
  the operator's; the guest gets no credential from the host.
- **First boot.** A NoCloud seed ISO (volume label `cidata`, `user-data` and `meta-data`) built
  with the inbox IMAPI2 COM API, no admin. User `tester`, `tester ALL=(ALL:ALL) NOPASSWD:ALL`,
  a per-run SSH key, no password login, the marker `/etc/setup-dev-test-machine` (the run id).
  The clone (as `tester` through `runuser`, `git checkout <ref> --`) goes to
  `/home/tester/workspace/setup-dev-linux-wsl`. `test-install` is launched with
  `systemd-run --no-block` as a transient unit (after `stty -F /dev/ttyS0 115200`, so the
  console does not throttle the output at 9600 baud), outside cloud-init's final stage: run from
  `runcmd`, its `cloud-init status --wait` would wait for the stage that is running it. Its
  output goes to `/dev/ttyS0` and is also tee'd to `/home/tester/test-install.log` in the guest.
  The seed ISO is ejected and deleted after the guest's `ip=` line (first boot is over).
- **Results over the serial console** (COM1 mapped to `\\.\pipe\<vm-name>-com1`), read into
  `<VmRoot>\logs\<vm-name>.log`. Lines: `setup-dev-test-install: ip=<address>` (empty when none
  was seen in 60 s), `ref=<sha>` (the tested commit), then `PASS` or `FAIL (<step>)`. The host
  adds `FAIL (clone)` and `FAIL (launch)` from the guest, and `FAIL (powered off)`, `FAIL
  (timed out)`, `FAIL (serial access denied)`, `FAIL (error)` and `FAIL (interrupted)` itself. The guest IP is printed to the
  console rather than read through Hyper-V's KVP service, which the generic image does not run.
- **Outcomes.** PASS: VM and files deleted, exit 0 (unless `-Keep`). `FAIL (serial access
  denied)`: the account could not open the COM1 pipe; the VM is left RUNNING with its seed
  attached (cloud-init has not created `tester` yet, and the guest's own
  `~/test-install.log` is the only way left to the result), exit 1, and the log says to read
  that file over SSH or re-run from an elevated terminal; the seed goes with `-Remove`.
  Anything else: VM turned off and kept, exit 1. A kept VM's log ends with
  `ssh -i "<key>" tester@<ip>`, or `tester@<vm-name>.mshome.net` (the Default Switch's DNS
  name for the guest) when no IP was seen, after a line giving the VM's MAC and
  `Get-NetNeighbor -LinkLayerAddress <mac>` on `vEthernet (Default Switch)`: the generic image
  runs no KVP daemon, so Hyper-V Manager shows no IP, and the switch's subnet can change at
  each host boot. The private key lives in `<VmRoot>\logs\` with an ACL for the current user
  only. `-Remove` deletes every kept VM, retrying a directory Hyper-V still holds for a
  moment. Names match `^setup-dev-test-[0-9]{8}-[0-9]{6}\z`; nothing else is ever read,
  stopped or removed, and a same-second name that already exists is refused before anything
  changes.
- **Kept VMs' base images.** The sweep of old cached bases skips the parent of every kept VM's
  differencing disk (`-KeepParents`), so a new image never orphans a kept VM; a sweep failure
  warns and is never fatal. The download and the conversion use per-run names (a GUID
  suffix), so concurrent runs never delete each other's files in progress.
- **Refusals (exit 2, naming the fix).** Hyper-V module or `vmms` absent; neither elevated nor
  in the token's Hyper-V Administrators (or the sign-out message above); `Default Switch`
  absent (found by Id `c08cb7b8-9b3c-408e-8e30-5e16a3aeb444`, not by name); `-VmRoot` not on an
  existing drive; `qemu-img.exe` absent; `ssh-keygen.exe` (the OpenSSH Client) absent, naming
  `Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0` or Settings > Optional
  features; an invalid `-Ref` or `-Profiles`; a VM name already taken in the same second. The pointers match the stage: `-Stage features` for Hyper-V and
  the group, `-Stage apps` for `qemu-img`. `-Remove` runs the Hyper-V and membership checks
  only, so it can exit 2; it deletes each kept VM, its directory and key pair, and keeps the
  `.log` files.
- **Network.** Hyper-V's `Default Switch` (NAT, not on the LAN). Its subnet can change at each
  host boot and clash with the substrate's; test-install handles that on the guest side.

Not proven off the machine: whether a non-elevated Hyper-V Administrators member can open the
COM1 pipe (if access is denied, the run ends `FAIL (serial access denied)` with exit 1, the
VM is left running with its seed attached, and the result is read from the guest's own
`~/test-install.log` over SSH), and whether IMAPI2 instantiates
in packaged pwsh (ADR-017 saw DISM's COM class fail there; the fallback is Windows PowerShell
5.1 for the ISO step). CI runs the logic with Hyper-V, web requests and native tools mocked;
GitHub's Windows runners offer no Hyper-V.

Rejected: Azure VHD image; everything in this repository's cloud-init (the Linux acceptance
logic belongs in setup-dev-linux-wsl); driving Hyper-V from the Linux repository.


## ADR-032: Atlassian by URL; mcp-remote removed

Status: accepted, 2026-11-30; operator decision. Design: `docs/superpowers/specs/2026-11-30-atlassian-direct-design.md`. The same change is setup-dev-mac ADR-059.

ADR-030 installs the Mac's approved catalogue. Its Atlassian entry was an exact
`serverCommand`, `npx -y mcp-remote@0.17.2 https://mcp.atlassian.com/v1/sse`. This ADR amends
that catalogue; ADR-030's text does not name the Atlassian command, so nothing in it is
superseded. Its description of every entry as an exact command no longer holds for this one.

Review of mcp-remote 0.17.2 (2026-11-30). The repository moved from geelen/mcp-remote to
punkpeye/mcp-remote in 2026-08. The review found no malicious code and no telemetry. It found one
Medium: the proactive token refresh (`doRefreshTokens` in `src/lib/node-oauth-client-provider.ts`)
sends the refresh token to the currently advertised authorization server without checking it
against the issuer the token came from. The package also keeps the operator's Atlassian OAuth
tokens in plaintext under `%USERPROFILE%\.mcp-auth`.

Facts (checked 2026-11-30). `POST https://mcp.atlassian.com/v2/mcp` without credentials answers
401 with a `resource_metadata` pointer. That metadata names exactly one authorization server, on
`auth.atlassian.com`, which offers dynamic client registration and PKCE S256 and issues refresh
tokens. Claude Code connects to it directly. Atlassian moves remaining v1 usage onto the v2 tools
on 2027-03-01, so the SSE endpoint has a date.

Decisions:

- The fifth catalogue entry, still named `atlassian` and still fifth, is now
  `{ "serverUrl": "https://mcp.atlassian.com/v2/mcp" }`. An exact URL is as specific as the
  exact command it replaces. Claude Code matches it on that host at port 443.
- `script/lib/ClaudePolicy.psm1` already required `https://` for a `serverUrl`. It now also
  refuses a `serverUrl` containing `*`, so a catalogue URL can never be a pattern.
- The package leaves the path to the Atlassian tokens. Claude Code holds the OAuth session
  itself; there is no proxy and no pin to bump for this entry.
- The repository deletes nothing in the operator's home. The old `mcp-remote` server entry and
  `%USERPROFILE%\.mcp-auth` are removed by the operator (docs/OPERATIONS.md).

Rejected: keeping mcp-remote and hardening around it (a third party stays in the token path, on
the old endpoint); `managedMcpServers` to load the server in every session (it breaks the
approved-catalogue pattern: the policy says what may run, the operator adds what they use).

Acceptance, on Windows, after merge: `claude mcp add --transport http -s user atlassian
https://mcp.atlassian.com/v2/mcp`, then `claude mcp login atlassian`; `claude mcp get atlassian`
reports Connected with the managed policy installed.

## ADR-033: The mcp command, a named catalogue, machine-local servers, suspend

Status: accepted, 2026-12-02; operator decision. Design: setup-dev-mac
`docs/superpowers/specs/2026-12-02-mcp-catalogue-local-suspend-design.md`. The same change is
setup-dev-mac ADR-060 and setup-dev-linux-wsl's catalogue change. Extends ADR-030 and ADR-032.
Their rules hold: servers match by `serverCommand` or `serverUrl`, never `serverName`; every
package spec carries an explicit version; a URL is one exact `https` endpoint with no `*`.

Why. With the Mac's policy installed, a new Claude Code session loaded only Atlassian. The
operator uses more servers. Three needs followed: allow the public servers and claude.ai
connectors in use, each by the narrowest entry that works; allow project servers that name
private hosts or machine paths without those values entering a tracked file; and set the policy
aside briefly and put it back. The operator expects to handle MCP servers often, so one command
owns it.

Approaches. A, chosen: a named catalogue for public entries, an untracked per-machine file
installed as a `managed-settings.d` drop-in, and suspend and resume. Claude Code merges
`managed-settings.json` and `managed-settings.d\*.json` as one managed source and combines their
lists (managed-settings documentation, read 2026-12-02), so the drop-in widens the allowlist on
one machine and the reviewed catalogue stays as it is. B, everything in the catalogue: rejected,
private hosts and absolute paths would sit in a tracked file and every machine would allow every
project's servers. C, drop `allowManagedMcpServersOnly`: rejected, any settings file could then
widen the allowlist, which is what the policy exists to prevent.

The catalogue. `mcp\catalogue.json` is the source of truth: 19 entries, each `{ name, source,
command }` or `{ name, source, url }`, byte for byte setup-dev-mac's `mcp/catalogue.json`. Names
match `\A[a-z0-9][a-z0-9-]*\z` and are unique. `source` says who brings the server: `user` (the
operator registers it; `mcp install` can), `plugin` (a Claude Code plugin brings it and its pin
follows the plugin), `connector` (claude.ai brings it, never installed or repinned, always a URL)
and `project` (a project's `.mcp.json` brings it; skipped like `plugin`). `mcp\managed-settings.json`
is the render, still committed: the Mac's file plus `"wslInheritsWindowsSettings": true`, and
`tests\McpCatalogue.Tests.ps1` fails when the committed file differs from the render. The install
path refuses the same drift: `Install-ClaudePolicy` (`policy apply`, `resume` and the dotfiles
stage) throws before any elevation when `mcp\managed-settings.json` is not byte for byte the render
of `mcp\catalogue.json` (`Get-McpRenderProblem`, the check `repin` also runs). Entry rules alone
would let an entry added to the render but not the catalogue be installed as administrator and
never listed; setup-dev-mac refuses that at apply time too. Canva and
CodeRabbit are not allowed, by operator decision. The ADR-032 Atlassian URL is unchanged.

Machine-local servers. `%USERPROFILE%\.config\setup-dev-win\mcp-local.json` is a JSON array in
the catalogue's shape, `source` optional and meaning `user`. The operator's override is
`SETUP_DEV_WIN_MCP_LOCAL`. The catalogue's rules apply, a name must not equal a catalogue name,
and plaintext `http` is allowed only to `127.0.0.1`, `localhost` or `[::1]` with an explicit
numeric port. The command renders it, without elevation, to
`%LOCALAPPDATA%\setup-dev-win\50-local.json`; the elevated script installs that file as
`%ProgramFiles%\ClaudeCode\managed-settings.d\50-local.json`. No local file, or an empty one,
means no drop-in: an installed one is removed after a backup beside it. An invalid or refused
local file fails closed for the drop-in only: the managed file still installs, the drop-in is
left as it is, the problem is named in a warning, and verify fails.

The drop-in widens the allowlist as an administrator, so the file is policy input. Its owner must
be the current user and no Allow ACE may give write, modify or full control to anyone but the
current user, SYSTEM and Administrators. It is validated and rendered from one read. Before the
UAC prompt the command prints the entries the drop-in allows, a line diff against the installed
drop-in (on resume, against the suspended copy) and `These entries widen the allowlist on this
machine.` The non-elevated side passes a sha256 for every file it installs. The elevated script
writes `<file>.new`, re-reads it, requires the hash (and for the drop-in, exactly
`{"allowedMcpServers": [...]}` with valid one-key entries), then moves it into place. Any failure
removes `.new`: a refusal (refused input, a hash or a check that fails) exits 2, and a failed
step (a write, copy or move that throws) exits 1. `-DropInSource` must be exactly
`%LOCALAPPDATA%\setup-dev-win\50-local.json`.

Suspend and resume. `pwsh -File script\mcp.ps1 policy suspend` moves the managed file and the
drop-in into `%ProgramFiles%\ClaudeCode\suspended\` as `managed-settings.json.<UTC stamp>` and
`50-local.json.<same stamp>`, one UAC prompt. Claude Code then loads any MCP server. `resume`
installs the declared render and the local file as it stands, not the moved copies, and removes
`suspended\`. Any install ends a suspension with a warning, including the dotfiles stage, so a
later setup run cannot leave the policy off unseen. While suspended, verify fails with
`Claude Code MCP policy SUSPENDED since <yyyy-MM-ddTHH:mm:ssZ>; run pwsh -File script\mcp.ps1
policy resume`. There is no resume timer. On Windows, suspending also releases WSL's Claude Code:
`wslInheritsWindowsSettings` has nothing to inherit, so it falls back to `/etc/claude-code`.
setup-dev-linux-wsl's `script/mcp policy suspend` covers that one.

Integrity. The elevated script and verify refuse a `%ProgramFiles%\ClaudeCode` or
`managed-settings.d` that is not owned by SYSTEM, Administrators or TrustedInstaller, or whose ACL grants write,
modify or full control to anyone but SYSTEM, Administrators and TrustedInstaller, and an
installed policy file that is a reparse point. Verify also fails, naming them, on any
`managed-settings.d\*.json` other than `50-local.json`, which could widen the allowlist or turn
`allowManagedMcpServersOnly` off. This replaces ADR-030's note that verify checks only
`managed-settings.json`. No variable redirects the policy directory: it comes from
`%ProgramFiles%`, and tests mock the path functions instead. The one Claude config override,
`SETUP_DEV_WIN_CLAUDE_CONFIG`, is read only by `mcp list` and `mcp install`; `verify.ps1` and
`hardening-check.ps1` never read the Claude config. `SETUP_DEV_WIN_MCP_LOCAL` is honoured
everywhere because it is the operator's.

The command. `pwsh -File script\mcp.ps1 list | versions | repin | install | policy`, logic in
`script\lib\McpCommand.psm1`, catalogue rules in `script\lib\McpCatalogue.psm1`, install and state
in `script\lib\ClaudePolicy.psm1`. It refuses to run elevated. `install` refuses an entry the
installed policy does not allow and names `policy apply`. `repin` rewrites only a version, re-renders,
restores both files byte for byte on a failure or Ctrl-C, never commits, and prints the same
change for setup-dev-mac and setup-dev-linux-wsl. The command and `install` run only `claude.exe`:
a `claude.cmd` or `.bat` first on PATH is refused, because `cmd.exe` re-splits arguments.

Where the validator is stricter than the Mac's, because Windows differs: a program name is
compared after trailing dots and spaces are trimmed (Win32 drops them, so `npx.cmd.` and `npx `
launch npx), and without case; URLs are parsed with `[System.Uri]` as well as checked as written, and a URL
the two read differently is refused; names are matched in full, never with a bare `$`.

Pinning cannot be routed around (final review, 2026-12-02). Each rule is in
`Get-McpCommandProblem` and `Get-McpUrlProblem` and in the elevated script's copy, with shared
cases in `tests\McpCases.ps1`, and none of the 19 catalogue entries is affected:

- A shell is refused as the program: `cmd`, `powershell`, `pwsh`, `sh`, `bash` and `zsh`, after
  the same name normalisation (path, case, trailing dots and spaces, extension). A shell runs a
  string the policy cannot check, so `cmd /c npx pkg` would run `pkg` unpinned. There is no
  `cmd /c` exception; if native-Windows Claude Code turns out to need one for `npx`, a follow-up
  allows exactly `cmd /c <validated command>` (`TASKS.md`).
- Two-word resolvers are resolvers: `npm exec`, `npm exe` (npm's abbreviation), `npm x`,
  `pnpm dlx`, `yarn dlx`, `bun x`, `uv tool run`, `uv tool uvx` and `pipx run`. The flag-and-spec
  rules apply after the subcommand, and a flag before the subcommand is refused, because
  `uv tool --offline run pkg` still runs `pkg`. So `uv --directory DIR run server.py` must be
  written `uv run --directory DIR server.py`.
- `${` is refused in every command argument, the program included, and in every URL. Claude
  Code expands `${VAR}` and `${VAR:-default}` in `serverCommand` and `serverUrl` entries before
  it matches them (managed-mcp documentation, read 2026-12-02), so what is enforced would depend
  on the environment Claude Code starts in.
- An npm-registry resolver (`npx`, `bunx`, `pnpm`, `dlx`, `npm exec`, `yarn dlx`, `bun x`) needs a
  full `x.y.z` version, optionally with a prerelease or build suffix, in the package spec and in
  `--package`/`-p`: npm reads `pkg@1`, `pkg@1.2` and `pkg@1.x` as ranges. `uvx`, `uv tool run`
  and `pipx run` keep the concrete-version rule, since uv reads `@1` as `==1`.

setup-dev-mac and setup-dev-linux-wsl carry the same gap; porting these rules there is a
follow-up and does not change the shared catalogue.
Wording differs from the Mac in two places: `policy verify` prints verify.ps1's two lines, `OK|FAIL
Claude Code managed policy` and `Claude Code MCP drop-in` (one implementation,
`Get-ClaudePolicyManagedProblem` and `Get-ClaudePolicyDropInProblem`), and a failed `repin` prints
the cause and the restore status in one warning, then `repin failed; see the warning above.`

Open: whether Claude Code in WSL reads the Windows `managed-settings.d` is not documented.
`wslInheritsWindowsSettings` is documented for the file; acceptance checks the drop-in. A server
used only in WSL goes in the Windows local file (the entries are strings, valid on either side).
Whether the policy's URL match includes the query string is also not documented, so both
context7 URLs are listed. Both are in use (acceptance, 2026-12-03): the context7 plugin connects
with the query-string URL and a project's `.mcp.json` names the hosted one, so both stay.

Rejected: a resume timer; a drop-in fed from anywhere other than `%LOCALAPPDATA%\setup-dev-win`.

Acceptance, on Windows: the four operator checks and the Windows-specific ones are open items in
`TASKS.md`.

## ADR-034: backup in the default profiles

Status: accepted, 2026-12-03.

`backup` (restic, rclone) joins the default set, which becomes
`core,dev,security,productivity,backup`, as on the Mac (setup-dev-mac ADR-018) and in
setup-dev-linux-wsl. Operator decision, replacing ADR-022's opt-in: the profile only installs
two tools, and nothing runs, connects or is scheduled until the operator configures a
repository. The default set is 12 packages, under the cap of 40.

The workflow is a runbook, not a script (`docs/OPERATIONS.md`, Backup): restic over the Windows
profile and `D:` with a VSS snapshot (`--use-fs-snapshot`, elevated), excluding `D:\WSL`, whose
distro is covered by `wsl --export` and by setup-dev-linux-wsl's backup of `$HOME` state.
Backend credentials stay in rclone's config and the repository password in Bitwarden; neither is
ever in this repository. Scheduling stays with the operator.

A machine that persisted `profiles` keeps its value (ADR-015), so it gets `backup` only when the
operator passes `-Profiles` once.

## ADR-035: The MCP allowlist is a soft one

Status: accepted, 2026-12-11, at the operator's explicit request. Follows setup-dev-mac's
ADR-061. Reverses option C of ADR-033 and ADR-030 where it says no user, project or local
setting can widen the allowlist; the entry rules of both are unchanged.

`mcp\managed-settings.json` renders `"allowManagedMcpServersOnly": false`, written out, and
`Test-ClaudePolicyCatalogue` refuses `true` and a missing key. Claude Code then merges
`allowedMcpServers` entries from user, project and local settings into the managed list
(`code.claude.com/docs/en/managed-mcp.md`, read 2026-12-11), so a project allows its own server
from its own `.claude\settings.json` or `.claude\settings.local.json`. The reason is the Mac's:
a project server is an absolute command with the project's path as an argument, and each one
needed a machine-local entry and an elevated apply. `wslInheritsWindowsSettings` stays `true`,
so Claude Code in the `dev` WSL distro gets the same soft allowlist.

Given up: the allowlist is no longer a boundary. Any settings file Claude Code reads can add an
entry, a cloned repository's included, and nothing validates such an entry, so the pinning rule
binds only the catalogue and the local file. ADR-033 rejected this for that reason; the operator
accepts it.

Kept: a server no entry matches still does not load. `serverName` is still refused in the
catalogue and the local file, and does nothing in a project either, because the managed list has
`serverCommand` and `serverUrl` entries and a name match counts only when the list has none of
that kind. Verify still fails on any other drop-in.

Not verified: that project-scope entries merge as the page says has been read, not observed.
The change was made on the Mac, where PowerShell is not installed, so `script\test.ps1` was not
run; run it on Windows before applying.

## ADR-036: local-media, ComfyUI as a second opt-in local inference application

Status: accepted, 2026-12-31, at the operator's request. Follows setup-dev-mac's ADR-063.

A ninth profile, `local-media`, after `local-llm` in catalogue order, holding
`Comfy.ComfyUI-Desktop`. It is opt-in; the default set is unchanged. The operator makes video
and animation (text to video, video to video) for presentations and training material, on the
machine's NVIDIA GPU.

ComfyUI runs on Windows directly, as LM Studio does, and not in the `dev` WSL distro or a
container there. That is the operator's decision: the GPU path through WSL exists
(setup-dev-linux-wsl, `gpu-nvidia`) and was not wanted for this. One instance, on whatever
device the app picks; the repository selects no GPU.

It is a separate profile from `local-llm` because it is not an LLM runtime and the two are
selected independently. winget, newest stable, unpinned (ADR-016). The package was confirmed to
exist in `microsoft/winget-pkgs` under `manifests/c/Comfy/ComfyUI-Desktop` on 2026-12-31; that
it installs without elevation is unproven and is in `TASKS.md`.

The app carries its own Python and PyTorch and updates itself. Nothing in this repository
installs, pins or manages either. Custom nodes are arbitrary Python fetched from GitHub and run
as the user, a larger trust surface than LM Studio's models; reviewing a node is the operator's.
Usage metrics are an opt-in question at onboarding (upstream README, read 2026-12-31): decline.

The posture report's listener check (ADR-026) gains `ComfyUI`. Upstream's default is
`127.0.0.1:8000` (`DEFAULT_SERVER_ARGS` in `Comfy-Org/desktop`), read from source and not seen
on hardware. The server is a Python child of the desktop app, so the process that owns the
port may not be named `ComfyUI`; until that is confirmed (`docs/OPERATIONS.md`, "Posture report acceptance")
this check may not see a ComfyUI server at all, and its `none` is not evidence for ComfyUI.

The port is a starting point: the app scans upward when 8000 is taken. A `COMFY_HOST` override
also exists in that source and was not traced, so a non-loopback bind can come from outside the
app's settings.

Postponed, not rejected: `comfy-cli` and driving ComfyUI from Claude. `comfy-cli` is a PyPI
tool and would need a route that respects winget-only.
