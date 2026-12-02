# Architecture

Current state. Section references are to
`docs/superpowers/specs/2026-11-24-setup-dev-win-linux-design.md`.

## Boundaries

| Boundary | What runs there |
|---|---|
| Windows host | GUI apps, VPNs, the outbound firewall, drivers, Windows Terminal |
| WSL2 distro `dev` | All engineering CLI and AI work, owned by `setup-dev-linux-wsl` |
| Hyper-V VM (Pro) | Hostile work and the destructive test harness |

This repository owns the first row and the WSL host settings (`.wslconfig`, the distro
install, cloud-init, the handoff). It never configures anything inside the distro
beyond first boot.

## Stage flow

Stage-0 (`bootstrap.ps1`, Windows PowerShell 5.1) refuses an elevated launch, checks
the OS and winget, runs `winget source update` (stopping with the reset steps on
`0x80070005`), installs the latest stable PowerShell 7 through winget unless a pwsh at or
above `pins.psd1` `MinPowerShell` (7.6) is present (ADR-016), and hands off to
`script/setup.ps1` under that pwsh, waiting for that process only (not its descendants).
`-Profiles`, `-DistroRoot` and `-LinuxUser` are passed through only when given.
It never calls `Set-ExecutionPolicy` (the operator launches it with a process-scope
Bypass). `setup` is a thin entry point; `script/lib/Runner.psm1` runs the stages in
order, keeping results in `%LOCALAPPDATA%\setup-dev-win\state.json`, and seeds
`Context.Edition` from `Get-EditionInfo` (a registry read) so a re-run that skips
preflight still has it. The same file keeps the operator's choices (`profiles`,
`distroRoot`, `linuxUser`): an explicit flag wins and is kept, else the kept value, else
the default (ADR-015).

| Stage | Does | Elevation |
|---|---|---|
| preflight | edition, build, data volume, Documents not redirected, virtualization, Kernel DMA state | none |
| features | enable `VirtualMachinePlatform` (Hyper-V only with `lab` on Pro, refused on Home); state read via CIM | one UAC prompt from this repo (`script/elevated/`); `wsl --install`/`--update` raise their own |
| apps | install the missing packages of the selected profiles with winget, the per-user Nerd Font and the Windows-side VS Code extensions of `vscode/extensions.list` (ADR-020, ADR-021, ADR-022, ADR-025); adopts apps already installed; runs on every pass | none from this repository; installers raise their own UAC prompts; never elevates, and the runner refuses an elevated run |
| dotfiles | latest chezmoi when none is present, apply `.wslconfig` and the PowerShell profile (a differing file is backed up first), offer `wsl --shutdown`, set `POWERSHELL_TELEMETRY_OPTOUT=1`, merge the declared Windows Terminal settings (ADR-024), install the Claude Code managed policy through `Install-ClaudePolicy`: `mcp\managed-settings.json`, which must be the render of `mcp\catalogue.json`, as `C:\Program Files\ClaudeCode\managed-settings.json`, and the machine-local servers as the drop-in `managed-settings.d\50-local.json`, each when absent or different (a different file is backed up first), ending any suspension (ADR-030, ADR-033); runs on every pass | refuses to run elevated; raises one UAC prompt, from this repository (`script/elevated/Set-ClaudePolicy.ps1`), only when the policy or the drop-in is absent or differs |
| (test machine) | `script/test-vm.ps1`, not a stage: a throwaway Hyper-V Ubuntu VM that runs setup-dev-linux-wsl's `test-install`; `lab` adds Hyper-V Administrators (features stage) and QEMU (apps stage) so it never elevates (ADR-031) | none per run |
| wsl | image resolved from Microsoft's manifest, cached in `<root>\cache`, SHA256-verified; install `dev`, default user, password, handoff to the Linux repo | none |
| verify | read-only checks, always run (see OPERATIONS), including the Apps check and an informational drift line | none |

Stage order is `preflight, features, apps, dotfiles, wsl, verify`; `apps`, `dotfiles` and
`verify` run on every pass. A failed stage stops the
run, except `apps`: it is recorded failed and the run continues, ending with exit 1
(ADR-022). The catalogue is
`profiles/apps.psd1` (read by `script/lib/Apps.psm1`); winget calls go through
`script/lib/Winget.psm1`, which maps winget return codes to outcomes; drift ignores the
patterns in `profiles/drift-allowlist.psd1`. The stage lives in
`script/stages/AppsStage.psm1` because a stage module may not share a name with a
library module under Pester.

Exit 3010 means reboot required; the operator re-runs `pwsh -File script\setup.ps1`.
Elevated work lives only under `script/elevated/` and is allowlisted by name; its
`[warn]`/`[fail]` lines also go to `%LOCALAPPDATA%\setup-dev-win\elevated.log`, which the
features stage prints after a failure (ADR-010). With the MSIX PowerShell these files may be virtualised under `%LOCALAPPDATA%\Packages\Microsoft.PowerShell_8wekyb3d8bbwe\LocalCache\Local\setup-dev-win\`. To find where they landed: `Get-ChildItem $env:LOCALAPPDATA -Recurse -Filter state.json -ErrorAction SilentlyContinue | Select-Object FullName`.

UAC prompts on a first run, by source: the Git installer (README step 2, before this
repository runs); app installers that need admin, through winget (the apps stage never
elevates); `Set-ClaudePolicy.ps1` (writes the Claude Code managed policy and the
machine-local drop-in, ADR-030 and ADR-033, only when one differs; `script/mcp.ps1 policy
apply|resume|suspend` starts it too) and `Enable-Features.ps1` (the two elevations this repository performs,
through `script/elevated/`; the second enables features with the native `dism.exe`, not
the DISM cmdlets that fail in MSIX pwsh, ADR-017, and in the same elevated run installs
and updates the WSL package with `wsl.exe`, which no longer elevates itself, ADR-018; with `lab` it also adds the user to Hyper-V Administrators, S-1-5-32-578, given as one user account's SID, `S-1-5-21-...` or Entra ID `S-1-12-1-...`, and nothing else). The PowerShell install is the per-user MSIX package and
normally raises none. The repository itself elevates only through `script/elevated/`
(ADR-004). Under the MSIX pwsh the elevated process is started from its app execution
alias `%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe`, otherwise from
`[Environment]::ProcessPath` (ADR-009, ADR-016). See OPERATIONS.

The handoff runs a fixed bash program inside `dev` that refuses a clone with a foreign
origin, resolves the ref before checking it out and never falls back to stale code
(ADR-013).

`.wslconfig` is rendered from `chezmoi/dot_wslconfig.tmpl`: `[wsl2]` memory, processors,
swap, networkingMode=nat, localhostForwarding, firewall, telemetry=false; `[general]`
distributionInstallPath; `[experimental]` sparseVhd, autoMemoryReclaim. A key in the wrong
section is silently ignored by WSL, so the tests assert each key's section.

`script/mcp.ps1` is the MCP command (ADR-033): `list`, `install`, `versions`, `repin` and
`policy apply|verify|diff|suspend|resume`, the same words and output as setup-dev-mac's
`script/mcp`. Its logic is `script/lib/McpCommand.psm1`; the catalogue rules, the renders and
the render check are `script/lib/McpCatalogue.psm1`, the one implementation of the entry rules;
install, state and integrity are `script/lib/ClaudePolicy.psm1`, whose `Install-ClaudePolicy`
the dotfiles stage shares. It refuses to run elevated: `policy apply`, `resume` and `suspend`
raise the one UAC prompt through `script/elevated/Set-ClaudePolicy.ps1`, which carries its own
copy of the rules and re-checks the hash of every file it installs. Every external call (the
`claude` CLI, the npm and PyPI registries, UAC) goes through one mockable function.

`script/verify.ps1` and the verify stage share `Invoke-VerifyChecks`
(`script/stages/Verify.psm1`); the script (`Invoke-VerifyCommand`) adds no runner, reads
the kept choices when its flags are absent and writes nothing.

## Ownership

Each file or setting has exactly one owner; neither repository writes into the other's
territory (spec 5.1).

| Item | Owner |
|---|---|
| winget apps, fonts, Windows Terminal settings (declared keys merged, ADR-024), PowerShell profile, Windows settings, Defender/ASR, UAC, privacy policy, firewall (Windows + Hyper-V firewall checks), simplewall | win |
| Windows optional features, WSL install/update, Hyper-V | win |
| `%UserProfile%\.wslconfig` | win |
| Downloading, verifying and installing the distro; cloud-init user-data; distro name and location | win |
| `C:\Program Files\ClaudeCode\managed-settings.json` (Windows-side policy for WSL to inherit, the render of `mcp\catalogue.json`), `managed-settings.d\50-local.json` (the machine-local drop-in) and `suspended\` (both, moved aside by `policy suspend`) | win |
| `%LOCALAPPDATA%\setup-dev-win\50-local.json` (the drop-in rendered for the elevated script, removed after each run) | win |
| `%USERPROFILE%\.config\setup-dev-win\mcp-local.json` (machine-local MCP servers, untracked; ADR-033) | operator |
| Windows-side VS Code extensions (`vscode/extensions.list`); VS Code and Zed `settings.json` are the operator's (ADR-025) | win |
| Everything inside the distro: apt, Homebrew, mise, dotfiles, Docker, CUDA, agents | linux |
| `/etc/wsl.conf` | linux (WSL target only) |
| `/etc/claude-code/managed-settings.json`, `/etc/codex/requirements.toml` | linux |
| VS Code WSL-side (workspace) extensions: the operator installs them as needed; no repository manages them (ADR-025) | operator |
| Network exposure verify: Windows listeners, portproxy, Hyper-V firewall | win |
| Network exposure verify: Linux listeners, Docker binds | linux |

Milestone 1 implements the rows for features, `.wslconfig` and the distro; W3 adds the
winget apps and the font; W4 adds the Windows Terminal settings, the PowerShell profile
with the telemetry opt-out, and the Windows-side VS Code extensions; the other `win`
rows are planned (`TASKS.md`).

## The gate

`script/test.ps1` runs PSScriptAnalyzer (any Error or Warning fails), a formatting
check with `Invoke-Formatter`, then Pester 6. Modules are imported by the exact
versions in `tests/tool-versions.psd1`. A missing module is a loud SKIP, or a failure
under `-RequireLinters` / `REQUIRE_LINTERS=1`. Pester runs with
`SETUP_DEV_WIN_NO_ELEVATION=1` (set by the gate and restored after it, and set for the whole
Windows CI job): `Invoke-ElevatedScript` then throws before anything else, so a test that forgets
to mock it fails instead of raising UAC or writing a system path. A test that runs the dotfiles or
features stage must mock `Invoke-ElevatedScript` in that module; `tests/Repo.Tests.ps1` checks
both. Never set the variable outside the test suite: setup's elevated steps refuse under it.
