# Tasks

Unfinished work only. Phase names follow the spec (section 9); phase W0 (this
skeleton and the gate), phases W1-W2 (milestone 1) and the W3 and W4 code are
implemented. "Phase Wn" is a spec phase, not a decision; decisions are the ADRs in
`docs/DECISIONS.md`.

- [ ] Milestone 1 acceptance leftovers, checked only in CI so far: the `-DistroRoot`
      hand-over on a machine without `D:`, the elevated-launch refusals and the forced
      `-Name Bogus` log line on hardware, `cloud-init status --wait` exit codes, and
      the disabled/pending `InstallState` values. Run them on the next fresh machine.
- [ ] Phase W3 acceptance leftovers (the run of 2026-11-26 passed: every app installed
      or adopted, a second run installed nothing and exited 0): confirm
      `JetBrainsMono Nerd Font Mono` in Windows Terminal's font list after closing every
      Terminal window, see a re-run of `-Stage apps` retry only a failed app, and see the
      profiles hint on a machine that kept `profiles = core` without `-Profiles`.
- [ ] `local-media` acceptance (ADR-036), on hardware: `Comfy.ComfyUI-Desktop` installs with no
      elevated prompt and `verify` counts it as declared; decline usage metrics at onboarding;
      the server listens on `127.0.0.1` only; the listener's process name is confirmed and
      `$script:ListenerProcesses` corrected (`docs/OPERATIONS.md`). Confirm the metrics
      opt-out on the installed app: ADR-036 rests on upstream's README alone. Record where
      the app keeps models and outputs and add an `--exclude` for it to the restic command
      in `docs/OPERATIONS.md`, beside `.lmstudio`; until then that command backs them up.
- [ ] `comfy-cli` and driving ComfyUI from Claude: postponed by the operator on 2026-12-31.
      Needs an install route that keeps winget-only, and whether the CLI can queue workflows
      against the desktop app's server is unverified.
- [ ] Phase W4 acceptance: the code, ADR-024, ADR-025 and the runbook are done; run the
      "W4 acceptance" checklist in `docs/OPERATIONS.md` on hardware, then set the values
      under "Manual settings". Done when Terminal opens `dev` with the font and posture.
- [ ] Phase W5 posture report: done and unit-tested (`script\hardening-check.ps1`,
      ADR-026). Open: run the "Posture report acceptance" checklist in `docs/OPERATIONS.md`
      on hardware, non-elevated and elevated.
- [ ] Phase W5 apply (Windows defaults and a hardening apply script): deferred by operator
      decision of 2026-11-26; the report only lists recommendations. ADR-026 says what
      an apply phase would need. Start only when the operator asks.
- [ ] test-vm: after a FAIL the guest's `~/test-install.log` can be empty. The host turns the VM
      off as soon as the result line reaches the serial console, before the guest has flushed the
      file (seen 2026-12-02 with a deliberately broken ref; the serial log had everything). Fix:
      stop the guest gracefully (`Stop-VM` without `-TurnOff`, falling back to turn-off), or
      `sync` in the guest before the result line. Until then, read the serial log.
- [ ] test-vm, still unproven on hardware: the Ctrl+C exit code, and the subnet override note (the
      Default Switch was on 172.18.x.x in every run so far).
- [ ] Windows 11 guest for `test-vm` (tests setup-dev-win itself, WSL nested); out of scope
      for W6 (ADR-031). Start only when the operator asks.
- [ ] Lab VM (spec 6.12, isolated VM for hostile work); dropped from W6 (ADR-031), still wanted.
- [ ] Pin rule accepts ranges and other dist-tags (pkg@^1, pkg@rc), as on the Mac; require
      exact versions in all three repositories.
- [ ] Port the ADR-033 pinning rules (no shell as the program, two-word resolvers such as
      `npm exec` and `uv tool run`, no `${`, a full x.y.z for npm-registry runners) to
      setup-dev-mac (`script/lib/mcp_catalogue.py`) and setup-dev-linux-wsl
      (`script/agent-policy`); Windows has them. The catalogue does not change.
- [ ] MCP command acceptance on Windows (ADR-033), after merge and `pwsh -File script\mcp.ps1 policy apply`:
      the spec's four checks (a new session's `/mcp` lists every allowed server and connector while
      Canva stays blocked; a local-file server loads and stops loading once the file is removed
      and the policy re-applied; `policy suspend` fails verify naming the suspension and loads the
      connectors, `resume` passes it again; `claude mcp add --transport http probe
      https://example.com/mcp` is still refused). Plus, on this hardware:
      - whether Claude Code in WSL reads the Windows `managed-settings.d` drop-in (documented only
        for the file); if not, a server used only in WSL needs setup-dev-linux-wsl's local file;
      - that `%ProgramFiles%\ClaudeCode`, created by the elevated script, is owned by
        Administrators and the ACL checks in `policy verify` pass;
      - whether native-Windows Claude Code starts `npx` servers registered by `mcp install`
        without a `cmd /c` wrapper (the policy matches the exact argv, and the validator now
        refuses any shell as the program). If it needs `cmd /c`, a follow-up allows exactly
        `cmd /c <validated command>`: the rest validated as a command, cmd metacharacters
        (`& | < > ^ % "` and `!`) refused in it, nothing else unwrapped; record the result in
        ADR-033;
      - that Ctrl-C during `repin` leaves `mcp\catalogue.json` and `mcp\managed-settings.json`
        unchanged and no `%TEMP%\setup-dev-win-repin-*` directory;

## M1 hardening backlog

Deferred review findings from milestone 1, one line each; none blocks the milestone.

- [ ] Gate: fail on any PSScriptAnalyzer record that is not Information, so a ParseError is never filtered out (N1).
- [ ] Gate: Information-severity rules in the settings can never fail; comment or remove them (N2).
- [ ] Gate: the formatting check's TrimEnd ignores trailing-newline drift (N3).
- [ ] Invariants: `<# #>` help text counts as code lines (N4).
- [ ] Invariants: enforce `$PSNativeCommandUseErrorActionPreference = $true` in PowerShell 7 files (N5).
- [ ] Invariants: the package-manager scan covers only .ps1/.psm1; add .yaml and .psd1 (N6).
- [ ] `.gitignore`: the `testResults.xml` entry is unneeded (N7).
- [ ] Workflow invariants: scan all non-comment lines for `@(latest|main|master)`, not only `uses:` (N8).
- [ ] Workflow invariants: the checkout `with:` block scan can run into the next job (N9).
- [ ] Workflow invariants: the `@v\d` alternative is redundant (N10).
- [ ] Workflow: comment why the gate step runs a nested `pwsh -File` (N11).
- [ ] Anchor validation regexes with `\z` instead of `$` (N12, Task 3 name checks; N20, `ConvertTo-CommandLineArgument` `(\\+)$`).
- [ ] State: tolerate clock skew in the reboot comparison (N13).
- [ ] State: a non-object stage entry gives a raw error (N14).
- [ ] Use `New-Item -LiteralPath` (N15).
- [ ] Detect: the `Get-Volume` catch hides the cause (N16).
- [ ] Detect: Kernel DMA Protection `on` means available, not enforced; reword (N17).
- [ ] Tests: some mocks lack a ParameterFilter; UTC handling is not asserted (N18).
- [ ] wsl.exe parsing: `WSL_UTF8` versus `[Console]::OutputEncoding` decoding (N19). Seen on
      hardware, 2026-12-02: the Linux verify output relayed by `verify.ps1` showed brew's `→`
      as `ÔåÆ` (UTF-8 bytes decoded as a legacy code page).
- [ ] Tests: Bootstrap tests leak `$env:ProgramFiles` (N23).
- [ ] Runner: a `Set-StageResult` throw escapes the int contract and masks the stage error (N26).
- [ ] Tests: duplicate Write-Info/Write-Ok mocks in Setup.Tests (N27).
- [ ] Tests: `-Stage` records its result, noisy stage output, an elevated run reads no state (N28).
- [ ] Runner: "$null" return wording in comments (N29).
- [ ] Tests: `Should-NotInvoke Enable-WindowsOptionalFeature` is only a tripwire (N30).
- [ ] Tests: unknown edition (Enterprise) with and without lab (N31).
- [ ] Preflight: `D:/WSL` is rejected; say so in the message (N32).
- [ ] Runner: `Get-EditionInfo` is unguarded (N34).
- [ ] WindowsFeatures: check the WQL quote escaping (`''` versus `\'`) comment and test (N35).
- [ ] Tests: remove the leftover `Get-WindowsOptionalFeature` stub (N36).
- [ ] WslConfig: the `Request-WslRestart` catch is silent; log a line (N38).
- [ ] WslConfig: the backup timestamp has one-second resolution (N39).
- [ ] WslConfig: Test-Path then write race (N40).
- [ ] Distro: a `Get-FileHash` throw leaves `.partial` behind (self-healing) (N41).
- [ ] Tests: `.partial` cleanup when the download throws (N42).
- [ ] Distro: the reserved-name list lacks group names (sudo, adm, users, staff) and more Ubuntu system users (N43).
- [ ] Distro: a rethrow loses the ErrorRecord (N44).
- [ ] Distro: the `Get-LastResultLine` comment says Internal but it is exported (N47).
- [ ] Verify: check 6 output is buffered, not streamed (N48).
- [ ] `script/verify.ps1` does not refuse to run elevated (N49).
- [ ] `script/verify.ps1`: the `exit` wrapper itself is untested; `Invoke-VerifyCommand` is (N51).
- [ ] README step 3 is paraphrased (N52).
- [ ] chezmoi: pin `sourceDir` in the generated config and prefer the winget-installed binary over another chezmoi earlier on PATH (m11).
- [ ] Posture report: flag `ConsentPromptBehaviorAdmin=0` (elevate without prompting).
- [ ] Posture report: read LSA protection's runtime state from Wininit event 12 when `RunAsPPL` is absent.
