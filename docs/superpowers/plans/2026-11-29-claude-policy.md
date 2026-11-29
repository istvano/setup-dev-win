# W7 Claude Code Managed Policy (setup-dev-win) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install the Mac's approved MCP catalogue as `C:\Program Files\ClaudeCode\managed-settings.json` with `wslInheritsWindowsSettings: true`, written by an elevated step only when it differs, and checked by verify.

**Architecture:** A declared file `mcp/managed-settings.json`; a library `script/lib/ClaudePolicy.psm1` that reads, validates and compares declared versus installed; a second elevated script `script/elevated/Set-ClaudePolicy.ps1` that backs up and writes the file; a call from the dotfiles stage; a counted verify check.

**Tech Stack:** PowerShell 7.6, Pester 6.2.0, PSScriptAnalyzer 1.25.0. Tests run in GitHub CI only (operator decision: no PowerShell on the build Mac).

**Spec:** `docs/superpowers/specs/2026-11-29-agent-policy-design.md`

## Global Constraints

- Module/script header as the repo's: `#Requires -Version 7.6`, `Set-StrictMode -Version Latest`, `$ErrorActionPreference = 'Stop'`, `$PSNativeCommandUseErrorActionPreference = $true`; comment-based help on exported functions.
- Gate: `pwsh -NoLogo -NoProfile -File script/test.ps1 -RequireLinters` passes in CI (`windows-2025` + static) on PR #11, branch `claude-policy`. Red first: push failing tests, record the CI failure, then the code; fix forward with new commits; never amend or force-push.
- Declared file `mcp/managed-settings.json`, exactly these four keys in this order: `allowManagedMcpServersOnly: true`; `allowedMcpServers` = the six `serverCommand` entries below in this order; `deniedMcpServers: []`; `wslInheritsWindowsSettings: true`. Two-space JSON, LF line ending, trailing newline (`.gitattributes` may need an entry so it is not converted).
  - `["npx", "-y", "@upstash/context7-mcp@4.0.2"]`
  - `["uvx", "mcp-server-fetch@2026.8.18"]`
  - `["uvx", "mcp-server-git@2026.8.18"]`
  - `["npx", "-y", "@modelcontextprotocol/server-sequential-thinking@2026.7.4"]`
  - `["npx", "-y", "mcp-remote@0.1.38", "https://mcp.atlassian.com/v1/sse"]`
  - `["npx", "-y", "slack-mcp-server@1.3.0"]`
- Validation rules (setup-dev-mac `tests/mcp-policy.sh`): every allowlist entry is an object with exactly one key, `serverCommand` or `serverUrl`, never `serverName`; a package spec after a resolver (`npx`, `uvx`, `pipx`, `bunx`, `pnpm`, `dlx`) carries a version (`@` after a leading `@scope/`) and does not end in `@latest|@next|@beta|@canary|@*`.
- Target: `C:\Program Files\ClaudeCode\managed-settings.json` (from `$env:ProgramFiles`); never `C:\ProgramData`. Directory created if absent with the inherited Program Files ACL (no ACL edits). An existing different target is copied to `managed-settings.json.backup.<UTC yyyyMMddTHHmmssZ>` beside it first. Atomic write: temp file in the same directory, then move.
- Comparison is of parsed JSON (canonical, key-order-insensitive), never bytes.
- The elevated script follows `script/elevated/Enable-Features.ps1`: launched by `Invoke-ElevatedScript`, imports nothing, refuses bad input with exit 2, failure exit 1, success 0, logs `[warn]`/`[fail]` lines to `%LOCALAPPDATA%\setup-dev-win\elevated.log`.
- The dotfiles stage stays non-elevated; a declined UAC prompt or a failure warns and leaves the stage `done` (ADR-024 rule); `-Plan` calls nothing.
- Never put credentials, private addresses or machine-specific absolute paths in tracked files. Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **An existing managed-settings.json the operator wrote** (other keys): the step replaces it only after backing it up, and the warning names the backup. Test in Task 2.
2. **A target that exists but is not valid JSON** (Claude Code would refuse to start): verify fails with a message saying Claude Code will not start until it is fixed, and the stage rewrites it (after backup). Test in Tasks 2–3.
3. **Steady state**: installed equals declared → no elevated call at all (no UAC prompt). Test in Task 3.
4. **Declined UAC prompt** (`Invoke-ElevatedScript` throws): warning, stage `done`, verify keeps failing. Test in Task 3.
5. **The elevated script handed any path other than the repository's declared file**: refuses with exit 2 and writes nothing. Test in Task 2.

---

### Task 1: Declared policy and its validation

**Files:** Create `mcp/managed-settings.json`, `script/lib/ClaudePolicy.psm1` (validation part), `tests/ClaudePolicy.Tests.ps1`; modify `.gitattributes` only if needed for LF.

**Interfaces:** Produces in ClaudePolicy.psm1 (exported): `Get-ClaudePolicyDeclaredPath` → `[string]` (`<repo>\mcp\managed-settings.json`); `Read-ClaudePolicy -Path [string]` → `[hashtable]` (throws on missing file, invalid JSON or non-object); `Test-ClaudePolicyCatalogue -Policy [hashtable]` → `[string[]]` problems (empty = valid).

- [ ] **Step 1: Tests:** the real declared file passes with zero problems and has exactly the four keys in order with the exact six commands; injected `serverName`, an unknown key, a two-key entry, `@latest`, an unversioned `npx -y foo`, a missing `wslInheritsWindowsSettings`, and `allowManagedMcpServersOnly: false` each produce one named problem; `Read-ClaudePolicy` throws on invalid JSON and on a JSON array.
- [ ] **Step 2:** push tests; CI RED. **Step 3:** implement. **Step 4:** CI GREEN.
- [ ] **Step 5: Commit** `feat: the Mac's MCP catalogue as the declared Claude Code policy` (tests commit first, then this).

### Task 2: Comparison and the elevated writer

**Files:** Modify `script/lib/ClaudePolicy.psm1`; create `script/elevated/Set-ClaudePolicy.ps1`; tests in `tests/ClaudePolicy.Tests.ps1` (and a `Describe` for the elevated script, dot-sourcing or invoking it the way `Enable-Features.ps1` is tested — read that test first).

**Interfaces:** Produces `Get-ClaudePolicyTargetPath` → `[string]`; `Get-ClaudePolicyState` → `[string]` one of `absent`, `matches`, `differs`, `unreadable` (exists but invalid JSON or not an object). `Set-ClaudePolicy.ps1 -Source [string]` with the behaviour in Global Constraints; its exit codes 0/1/2.

- [ ] **Step 1: Tests:** state for absent / equal (different key order and whitespace still `matches`) / different / invalid JSON → `unreadable`; elevated script: `-Source` not equal to the repository's declared path (resolved, case-insensitive) → exit 2, nothing written; a declared file that does not parse → exit 2; absent target → directory created and file written atomically; different target → backup with the original content, then the new file; equal target → no write, no backup, exit 0; a write failure → exit 1 and a `[fail]` log line (filesystem calls mocked or redirected to `TestDrive:` through an internal path function).
- [ ] **Step 2:** CI RED. **Step 3:** implement. **Step 4:** CI GREEN. **Step 5: Commit** `feat: elevated writer for the Claude Code managed policy`.

### Task 3: Dotfiles stage, verify, records

**Files:** Modify `script/stages/Dotfiles.psm1`, `script/stages/Verify.psm1`; tests in `tests/Dotfiles.Tests.ps1`, `tests/Verify.Tests.ps1`; docs `docs/DECISIONS.md` (ADR-030 "Claude Code managed policy: the Mac's catalogue, inherited by WSL"; note ADR text elsewhere that calls `Enable-Features.ps1` "the only elevated script" and update it), `docs/OPERATIONS.md`, `README.md`.

**Interfaces:** Consumes Task 1–2 functions and `Invoke-ElevatedScript -Name 'Set-ClaudePolicy' -ArgumentList @('-Source', $declared)`.

Behaviour:
- Dotfiles stage (after the PowerToys block, own try/catch): state `matches` → `Write-Ok 'Claude Code managed policy is up to date.'`; `absent`/`differs`/`unreadable` → `Write-Info 'Installing the Claude Code managed policy (approve the UAC prompt).'` then the elevated call; exit 0 → `Write-Ok 'Claude Code managed policy installed.'`; non-zero or throw → `Write-Warn` naming `script\setup.ps1 -Stage dotfiles` and the elevated log; stage result unaffected. `-Plan` → one `Write-Info` describing it, no call.
- Verify: a counted check `Claude Code managed policy`: `matches` → pass; `absent` → `not installed; run pwsh -File script\setup.ps1 -Stage dotfiles.`; `differs` → `differs from mcp\managed-settings.json; run ...`; `unreadable` → `is not valid JSON: Claude Code will not start until it is fixed; run ...`.
- ADR-030: the design's facts, decisions and approaches; that WSL follows this file via `wslInheritsWindowsSettings` and ignores `/etc/claude-code` while it exists; the elevated-script change. OPERATIONS: what is installed, adding a catalogue server with `claude mcp add <name> -- <exact command>`, bumping a pin in all three repositories, the acceptance checks from the design (`/status` in WSL shows the managed source; an unlisted `claude mcp add` fails with "not allowed by enterprise policy").

- [ ] **Step 1: Tests first** (stage: no elevated call when `matches`, exactly one when `differs`, none in `-Plan`, a throw → warning and `done`; verify: the four messages). **Step 2:** CI RED. **Step 3:** implement + docs. **Step 4:** CI GREEN. **Step 5: Commit** `feat: dotfiles stage installs the Claude Code policy; verify checks it` and `docs: ADR-030, Claude Code managed policy`.
