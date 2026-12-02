# The `mcp` command, catalogue additions, local servers, suspend (setup-dev-win) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `mcp\catalogue.json` (named, 19 entries) renders `mcp\managed-settings.json`; the
dotfiles stage and `script\mcp.ps1 policy apply` also install a machine-local file as a
`managed-settings.d` drop-in; `script\mcp.ps1` adds `list`, `versions`, `repin`, `install`
and `policy verify|diff|suspend|resume`.

**Architecture:** A new `script\lib\McpCatalogue.psm1` reads, validates and renders the
catalogue and the local file, lists rows and rewrites a pin. `ClaudePolicy.psm1` gains the
drop-in and suspension state. `script\elevated\Set-ClaudePolicy.ps1` gains a drop-in source
and suspend/resume modes, keeping its self-contained checks. `script\mcp.ps1` is the command;
the dotfiles stage calls the same install function.

**Tech Stack:** PowerShell 7.6, Pester 6 (`Should-*` style already used). Tests run in CI
only: push and read `gh pr checks`.

**Spec:** `docs/superpowers/specs/2026-12-02-mcp-catalogue-local-suspend-design.md` in
setup-dev-mac.

## Global Constraints

- **The catalogue**, `mcp\catalogue.json`: byte for byte setup-dev-mac's `mcp/catalogue.json`
  (LF, trailing newline):
  ```json
  [
    { "name": "context7", "source": "user", "command": ["npx", "-y", "@upstash/context7-mcp@4.9.1"] },
    { "name": "fetch", "source": "user", "command": ["uvx", "mcp-server-fetch@2026.11.27"] },
    { "name": "git", "source": "user", "command": ["uvx", "mcp-server-git@2026.11.27"] },
    { "name": "sequential-thinking", "source": "user", "command": ["npx", "-y", "@modelcontextprotocol/server-sequential-thinking@2.2.0"] },
    { "name": "atlassian", "source": "user", "url": "https://mcp.atlassian.com/v2/mcp" },
    { "name": "slack", "source": "user", "command": ["npx", "-y", "slack-mcp-server@1.3.0"] },
    { "name": "context7-remote", "source": "project", "url": "https://mcp.context7.com/mcp" },
    { "name": "context7-plugin", "source": "plugin", "url": "https://mcp.context7.com/mcp?client=claude-code-plugin" },
    { "name": "chrome-devtools", "source": "plugin", "command": ["npx", "chrome-devtools-mcp@1.11.0"] },
    { "name": "playwright", "source": "user", "command": ["npx", "-y", "@playwright/mcp@0.0.86"] },
    { "name": "github", "source": "plugin", "url": "https://api.githubcopilot.com/mcp/" },
    { "name": "gmail", "source": "connector", "url": "https://gmailmcp.googleapis.com/mcp/v1" },
    { "name": "google-calendar", "source": "connector", "url": "https://calendarmcp.googleapis.com/mcp/v1" },
    { "name": "google-drive", "source": "connector", "url": "https://drivemcp.googleapis.com/mcp/v1" },
    { "name": "google-docs", "source": "connector", "url": "https://docsmcp.googleapis.com/mcp/v1" },
    { "name": "google-sheets", "source": "connector", "url": "https://sheetsmcp.googleapis.com/mcp/v1" },
    { "name": "google-slides", "source": "connector", "url": "https://slidesmcp.googleapis.com/mcp/v1" },
    { "name": "excalidraw", "source": "connector", "url": "https://mcp.excalidraw.com/mcp" },
    { "name": "claude-docs", "source": "connector", "url": "https://api.anthropic.com/v1/pages/mcp" }
  ]
  ```
  `source`: `user` (installable), `plugin`, `connector` (claude.ai), `project` (a project's
  `.mcp.json`). Rules: keys exactly `{name, source, command}` or `{name, source, url}`; names
  `^[a-z0-9][a-z0-9-]*$`, unique; a connector has a url; the existing `Get-ClaudePolicyEntryProblem`
  rules apply to each rendered entry (pinned specs, https, no `*`).
- **The render**, `mcp\managed-settings.json`: setup-dev-mac's render (one line per entry in
  catalogue order, between `"allowManagedMcpServersOnly": true,` and `"deniedMcpServers": [],`)
  plus the final line `  "wslInheritsWindowsSettings": true` before `}`, LF, trailing
  newline. The committed file must equal the render (test).
- **Local file:** `%USERPROFILE%\.config\setup-dev-win\mcp-local.json` (test override
  `$env:SETUP_DEV_WIN_MCP_LOCAL`), the catalogue's shape, `source` optional (default `user`);
  same rules except loopback `http://` (`127.0.0.1`, `localhost`, `[::1]`) with an explicit
  numeric port is allowed, and names must not equal catalogue names.
- **Drop-in:** rendered (non-elevated) to `%LOCALAPPDATA%\setup-dev-win\50-local.json`, then
  installed by the elevated script to `%ProgramFiles%\ClaudeCode\managed-settings.d\50-local.json`;
  content `{`, `  "allowedMcpServers": [`, entries in the line format joined by `,\n`, `  ]`,
  `}`; removed (after a backup beside it) when the local file is absent or empty.
- **Elevated script** `Set-ClaudePolicy.ps1` parameters: `-Source` (unchanged rules),
  `-DropInSource` (must be exactly `%LOCALAPPDATA%\setup-dev-win\50-local.json`, a plain file,
  a JSON object whose only key is `allowedMcpServers`, each entry one key `serverCommand` (array
  of strings) or `serverUrl` (string without `*`)), `-RemoveDropIn`, `-Suspend`, `-Resume`.
  Still one UAC prompt per run; exit codes unchanged (0, 1, 2).
- **Suspension:** `-Suspend` moves the managed file and the drop-in to
  `%ProgramFiles%\ClaudeCode\suspended\managed-settings.json.<UTC yyyyMMddTHHmmssZ>` and
  `50-local.json.<same stamp>`; `-Resume` installs `-Source`/`-DropInSource` and removes
  `suspended\`. Verify while suspended fails with
  `Claude Code MCP policy SUSPENDED since <yyyy-MM-ddTHH:mm:ssZ>; run pwsh -File script\mcp.ps1 policy resume`.
  The runbook says that suspending here also releases Claude Code in WSL, which then falls back
  to `/etc/claude-code` (setup-dev-linux-wsl's `script/mcp policy suspend` covers that one).
- **`script\mcp.ps1` surface** (same words and output formats as setup-dev-mac's `script/mcp`):
  `list` (header `NAME	SOURCE	ORIGIN	ENTRY	REGISTERED`, REGISTERED from user `mcpServers` in
  `$env:USERPROFILE\.claude.json`, test override `$env:SETUP_DEV_WIN_CLAUDE_CONFIG`);
  `versions` (`current  `, `behind   `, `unknown  `, `no pin   ` lines; plugin lines end
  ` (pin follows the plugin)`; npm `https://registry.npmjs.org/<package>`, PyPI
  `https://pypi.org/pypi/<package>/json`); `repin NAME...|-All [-DryRun]` (footer
  `Make the same change in setup-dev-mac (mcp/catalogue.json) and setup-dev-linux-wsl (mcp/catalogue.json):`);
  `install NAME...|-All` (`claude mcp add -s user …`, refused with
  `<name> is not in the installed policy; run pwsh -File script\mcp.ps1 policy apply first.`);
  `policy apply|verify|diff|suspend|resume`.
- **Hardening ported from setup-dev-mac** (its final review, 2026-12-02; amends the rules above;
  Ruling: the port copies the hardened behaviour, not the first version — cost if wrong: extra
  work in Tasks 1–2):
  - URLs parsed with `[System.Uri]` plus explicit checks: scheme literally `http` or `https`;
    no userinfo (`@` before the host); no `*` anywhere; port empty or digits; catalogue https
    only; a local loopback `http` URL needs an explicit port. Refused examples (one test each):
    `https://localhost:1@*/mcp`, `https://127.0.0.1:443*/mcp`, `http://127.0.0.1:5055@evil.example/mcp`,
    `http://127.0.0.1:5055/*`, `*://localhost/mcp`.
  - Resolver commands: before the package spec only `-y`, `--yes`, `-q`, `--quiet` and
    `--package`/`-p`/`--from` with a pinned value are allowed; otherwise
    `<program> flag <flag> is not allowed before the package spec; only -y, --yes, -q, --quiet and pinned --package/-p/--from are`.
    The same rule in `Get-ClaudePolicyEntryProblem` and in the elevated script's drop-in check.
  - Local file: refused unless its owner is the current user and no Allow ACE grants write,
    modify or full control to any principal other than the current user, SYSTEM and
    Administrators; validated and rendered from ONE read. Before the UAC prompt, the entries
    the drop-in allows are printed with a line diff against the installed drop-in (on resume,
    against the suspended copy) and `These entries widen the allowlist on this machine.`
  - The elevated script receives `-DropInSha256`; it writes `50-local.json.new`, re-reads it,
    requires the sha256 to match and the content to be exactly `{"allowedMcpServers": [...]}`
    with valid one-key entries, then moves it into place; any failure removes `.new`, exit 2.
  - Verify fails, naming them, on any `managed-settings.d\*.json` other than `50-local.json`.
  - From setup-dev-linux-wsl's final review (2026-12-02): the elevated script receives a
    sha256 for EVERY file it installs (`-SourceSha256` for the managed file too, computed by
    the non-elevated side from the bytes it validated), writes each to `<file>.new`, re-reads
    it and requires the hash before the move, and removes `.new` on every failure path; the
    entries shown before the UAC prompt are the exact hashed bytes; the elevated script and
    verify refuse a `%ProgramFiles%\ClaudeCode` or `managed-settings.d` whose ACL grants write,
    modify or full control to anyone other than SYSTEM, Administrators and TrustedInstaller, and
    an installed policy file that is a reparse point; test-only overrides (any variable that
    redirects the policy directory or the Claude config) are ignored by `script\verify.ps1` and
    `hardening-check.ps1`, while `SETUP_DEV_WIN_MCP_LOCAL` stays honoured as the operator's
    local-file override (as `AGENT_POLICY_LOCAL` is in setup-dev-linux-wsl); names are matched
    in full (`\A…\z`), never with a bare `$`.
  - Lessons from the Mac build: tests never touch the real `mcp\` files and use fixed pins in a
    temporary copy; one mockable function per external call; check CI on every pushed head.
- **Repository rules:** the gate (`pwsh -File script\test.ps1`) runs in CI; LF files; no
  string literal starting with `~`; `$PSNativeCommandUseErrorActionPreference = $true`; commits
  end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; push to `mcp-command`
  only; after each push, `gh pr checks` must pass before the next task.

## Review Focus

1. **The committed render drifts from the catalogue** or loses `wslInheritsWindowsSettings`. Task 1.
2. **The elevated script accepts a drop-in source from anywhere** or with a wildcard. Task 2
   tests a path outside `%LOCALAPPDATA%\setup-dev-win` and a `*` URL: exit 2, target untouched.
3. **Suspend half-applies, or verify says "not installed" instead of SUSPENDED.** Task 2.
4. **`install` registers a server the installed policy refuses.** Task 3.
5. **`repin` breaks a scoped spec or the catalogue's bytes (CRLF, key order).** Task 3.

---

### Task 1: The named catalogue renders the policy

**Files:** Create `mcp\catalogue.json`, `script\lib\McpCatalogue.psm1`,
`tests\McpCatalogue.Tests.ps1`. Modify `mcp\managed-settings.json` (the render),
`tests\ClaudePolicy.Tests.ps1` (ExpectedEntries become the 19).

**Interfaces — produces** (exported from `McpCatalogue.psm1`):
`Read-McpCatalogue -Path` → `[pscustomobject[]]`; `Test-McpCatalogue -Entries [-Local]
[-ReservedNames]` → `[string[]]` problems; `ConvertTo-McpPolicyText -Entries` → `[string]`;
`ConvertTo-McpDropInText -Entries` → `[string]`; `ConvertTo-McpCatalogueText -Entries` →
`[string]` (canonical); `Get-McpCatalogueRow -Entries -Origin` → objects with Name, Source,
Kind, Entry, Registry, Package, Version, Origin; `Set-McpCatalogueVersion -Path -Name -Version`.

- [ ] **Step 1: Failing tests:** render equals the committed `managed-settings.json`; canonical
  text equals `catalogue.json`; 19 names in order; one-defect cases refused (duplicate,
  `Bad_Name`, source `cli`, connector with command, both keys, `@latest`, `*` URL, the five URL
  bypasses and the resolver-flag cases of "Hardening ported from setup-dev-mac"); a
  playwright row with Registry `npm`, Package `@playwright/mcp`, Version `0.0.86`.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Commit** `feat: mcp\catalogue.json names the MCP servers and renders the policy`; push; `gh pr checks` passes.

### Task 2: Drop-in and suspension (module, elevated script, stage, verify)

**Files:** Modify `script\lib\ClaudePolicy.psm1`, `script\elevated\Set-ClaudePolicy.ps1`,
`script\stages\Dotfiles.psm1`, `script\stages\Verify.psm1`, `tests\ClaudePolicy.Tests.ps1`.

**Interfaces — produces:** `Get-ClaudePolicyState` adds `suspended`; `Get-ClaudePolicyDropInState`
→ `absent|matches|differs|stale` (stale = installed but no local file);
`Install-ClaudePolicy` (one function the stage and `mcp.ps1 policy apply` both call: validates,
renders the drop-in, one elevated call with the needed parameters, returns the elevated exit
code); `Get-ClaudePolicySuspendedSince` → `[datetime]` or `$null`.

- [ ] **Step 1: Failing tests:** the elevated script installs the drop-in from the allowed path
  and refuses another path and a `*` URL (exit 2, target untouched); `-RemoveDropIn` backs up
  and removes; `-Suspend` moves both with one stamp; `-Resume` installs the declared bytes
  (moved copy edited first is not restored) and removes `suspended\`; verify shows the exact
  SUSPENDED text; the stage installs the drop-in when a local file exists and removes a stale
  one; a bad local file warns and installs nothing local; a local file with a foreign owner or a
  write ACE for Everyone is refused; the entries and diff are printed before the elevated call;
  `-DropInSha256` mismatch → exit 2 and no `.new` left; verify fails on a foreign drop-in.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Commit** `feat: install machine-local MCP servers as a drop-in; suspend and resume the policy`; push; checks pass.

### Task 3: `script\mcp.ps1`

**Files:** Create `script\mcp.ps1`, `tests\Mcp.Tests.ps1`.

**Interfaces — consumes:** Tasks 1 and 2. **Produces:** the surface in Global Constraints;
external calls go through one mockable function each (`Invoke-ClaudeCli`, `Invoke-McpRegistry`).

- [ ] **Step 1: Failing tests:** list (19 rows + a local row, REGISTERED yes/differs/no/-),
  install (add; remove then add; no call when equal; refusal without the policy; connector and
  plugin messages), versions (behind/current/unknown/no pin/plugin suffix), repin (scoped spec,
  canonical LF bytes, `-DryRun` unchanged, refusals), policy verbs reach `Install-ClaudePolicy`
  and the elevated `-Suspend`/`-Resume`.
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Commit** `feat: script\mcp.ps1 list, versions, repin, install and policy`; push; checks pass.

### Task 4: Records

**Files:** `docs\DECISIONS.md` (`## ADR-033: The mcp command, a named catalogue, machine-local
servers, suspend`, following setup-dev-mac ADR-060), `docs\OPERATIONS.md` ("Claude Code managed
policy": the command, the local file, suspend and WSL, the typical flow), `README.md` (only if it
names the policy file as the source), `TASKS.md` (acceptance on the machine: the spec's four
checks, and whether WSL's Claude Code reads this drop-in).

- [ ] **Step 1: Write the records.**
- [ ] **Step 2: Commit** `docs: ADR-033, the mcp command`; push; checks pass.
