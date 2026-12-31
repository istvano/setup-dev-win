# setup-dev-win

Provisions a Windows 11 x64 workstation (winget apps, Windows features, a WSL2 distro
on `D:`) and hands off to the companion Linux repository
[`setup-dev-linux-wsl`](https://github.com/istvano/setup-dev-linux-wsl), which builds
the development environment inside the distro. It mirrors the operator's macOS
repository `setup-dev-mac`.

**Status:** milestone 1 (bootstrap to a working WSL distro) is implemented: stage-0,
preflight, features, dotfiles (`.wslconfig`), wsl and verify. Phase W3 adds the apps
stage (winget profiles and the Nerd Font); phase W4 extends dotfiles with the PowerShell
profile, Windows Terminal settings, the PowerShell telemetry opt-out and the one-time PowerToys setup (ADR-029), and apps with
the Windows-side VS Code extensions. Hardware acceptance of W3 and W4 is open. Windows
defaults and hardening are listed in `TASKS.md`. `pwsh -File script\hardening-check.ps1` is a
read-only security and privacy report with recommendations; nothing is applied (ADR-026).
`pwsh -File script\browser-profile.ps1 ensure-defaults` creates isolated `personal` and `work`
browser data roots for Chrome and Firefox (ADR-027). The dotfiles stage also installs the Claude Code managed
policy (the shared named MCP catalogue, inherited by WSL; one UAC prompt when it differs, ADR-030).
`pwsh -File script\mcp.ps1` lists, installs and re-pins its servers, adds machine-local ones and
suspends or resumes the policy (ADR-033).
With `lab` (Pro), `pwsh -File script\test-vm.ps1` proves a first install of setup-dev-linux-wsl in a
throwaway Hyper-V Ubuntu VM with no interaction (ADR-031; see `docs/OPERATIONS.md`).

## Profiles

Selected with `-Profiles` (comma-separated; `core` is always included) and remembered.
Default: `core,dev,security,productivity,backup`.

| Profile | Default | Packages |
|---|---|---|
| core | yes | Windows Terminal, PowerShell, Git, chezmoi, JetBrainsMono Nerd Font Mono |
| dev | yes | Visual Studio Code, Zed |
| security | yes | Bitwarden, simplewall |
| productivity | yes | Obsidian, PowerToys |
| backup | yes | restic, rclone |
| productivity-extra | no | Chrome, Firefox, Slack, Claude, ChatGPT (Microsoft Store), OBS Studio, mpv.net, Tailscale, OpenVPN |
| local-llm | no | LM Studio |
| local-media | no | ComfyUI (desktop app) |
| lab | no | `SoftwareFreedomConservancy.QEMU` (plus Hyper-V, Pro only) |

A machine that already remembered `profiles` keeps it; pass `-Profiles` to change it.

## Quick start

On a fresh Windows 11 x64 machine:

1. Sign in once (winget's App Installer registers only after first interactive login).
2. `winget install --id Git.Git -e --source winget`, then open a new terminal (so `git` is on PATH).
3. `git clone` this repository to a path of your choice (`D:\src\setup-dev-win` is suggested; nothing depends on it).
4. `powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1` from a normal (not elevated) terminal.
   On a machine without a `D:` drive, choose the distro root here:
   `powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1 -DistroRoot C:\WSL`.

After a reboot or a failure, re-run `pwsh -File script\setup.ps1` (or step 4 again);
stages are idempotent and `-Profiles`, `-DistroRoot` and `-LinuxUser` are remembered.
Check the result at any time, read-only, with `pwsh -File script\verify.ps1` (exit 0 =
all good). Expect a few UAC prompts on the first run (Git, enabling Windows features,
the WSL installer, installing the Claude Code managed policy, and any app installer that needs
admin); installing PowerShell 7 (the MSIX package) normally raises none. Later runs prompt for the
Claude Code policy only when the installed file is absent or differs.
See `docs/OPERATIONS.md`.

**When the run finishes, two steps inside `wsl -d dev` are yours:** make zsh your login
shell with `chsh -s /usr/bin/zsh` (until then WSL opens in bash without the installed
tools), and enrol the printed SSH key at GitHub as both an authentication and a signing
key. See "After the first successful run" in `docs/OPERATIONS.md`.

## Principles

- Windows host only; everything engineering lives in WSL (ADR-001).
- winget is the only package manager (ADR-002).
- No download-and-run script anywhere (ADR-003).
- Elevation per step, never for the whole run (ADR-004).
- Resumable, idempotent stages; the operator re-runs after a reboot (ADR-005).
- WSL networking is NAT, never mirrored (ADR-006).
- PowerShell, chezmoi and the Ubuntu image are the latest stable releases at install
  time; the image is verified against the SHA256 in Microsoft's manifest (ADR-016).

## Test

```powershell
pwsh -File script/test.ps1 -RequireLinters
```

Pinned tool versions are in `tests/tool-versions.psd1`. See `AGENTS.md` for the rules
and `docs/` for architecture, decisions and the runbook.
