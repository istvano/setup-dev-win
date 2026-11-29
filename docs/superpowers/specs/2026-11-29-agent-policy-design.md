# Agent policy: the Mac's approved MCP catalogue on Windows and in WSL (L5 + W7)

Status: draft for operator approval, 2026-11-29 (builder check done). Covers two repositories:
setup-dev-linux-wsl (phase L5) and setup-dev-win (the Claude policy part of phase W7).
The same document is committed to both.

## Intent

An MCP server is arbitrary code that an AI coding agent starts with the user's full
privileges, usually as `npx -y some-package@latest`: unpinned code downloaded and run
every time. The Mac already closes this (setup-dev-mac ADR-029): a managed policy that
lets Claude Code run only an approved catalogue of MCP servers, each an exact command
with a pinned version, and that no user, project or local setting can widen. The
operator wants the same protection for the agents on the Windows machine: Claude Code on
Windows and in the `dev` WSL distro, and Codex in WSL; and on the Ubuntu host (BLUEBOX),
which setup-dev-linux-wsl also provisions (`--target linux`).

## Operator decisions (2026-11-29)

1. **Approved catalogue, like the Mac**, not a fixed deployment: the policy publishes the
   allowed list; the operator adds the servers they want with `claude mcp add`; anything
   unlisted is refused. (`managed-mcp.json`, which installs servers and gives exclusive
   control, is rejected: every server would be on everywhere, Slack and Atlassian
   included.)
2. **The same six servers as the Mac**, same pinned commands:
   - `["npx", "-y", "@upstash/context7-mcp@4.0.2"]`
   - `["uvx", "mcp-server-fetch@2026.8.18"]`
   - `["uvx", "mcp-server-git@2026.8.18"]`
   - `["npx", "-y", "@modelcontextprotocol/server-sequential-thinking@2026.7.4"]`
   - `["npx", "-y", "mcp-remote@0.1.38", "https://mcp.atlassian.com/v1/sse"]`
   - `["npx", "-y", "slack-mcp-server@1.3.0"]`
3. **Codex gets the same list where its policy can express it**; anything it cannot
   enforce is recorded as a gap.
4. **Each repository keeps its own copy** of the catalogue (no download from the Mac
   repository at setup: the repositories are self-contained, and setup-dev-win forbids
   download-and-run, ADR-003).

## Facts the design rests on (verified 2026-11-29)

From Anthropic's Claude Code documentation (code.claude.com/docs: settings,
managed-settings, managed-mcp, settings-reference):

- Managed settings files: `/Library/Application Support/ClaudeCode/` (macOS),
  `/etc/claude-code/` (Linux and WSL), `C:\Program Files\ClaudeCode\` (Windows; the legacy
  `C:\ProgramData\ClaudeCode\` is not read). File `managed-settings.json`, optionally a
  `managed-settings.d/` directory. Managed settings outrank user, project, local and
  `--settings`.
- `allowManagedMcpServersOnly: true` (managed sources only) makes the managed
  `allowedMcpServers` the only allowlist; the denylist still merges from every scope.
  `serverCommand` entries match the command and every argument exactly, in order; the
  `env` block is not compared. `serverName` is "not a security control". An unset
  allowlist allows everything; `[]` allows nothing.
- `wslInheritsWindowsSettings`, set in the HKLM registry or a file under
  `C:\Program Files\ClaudeCode`, makes Claude Code in WSL read the Windows policy chain and
  read `/etc/claude-code` only when no Windows admin document is present. The docs state
  that on WSL `/etc/claude-code` is user-writable as well (root is reachable), which is why
  the Windows file is the real control for `dev`.
- A managed settings file that exists but is not valid JSON makes Claude Code refuse to
  start. A present-but-unreadable one makes sessions exit unless access was denied.

From OpenAI's Codex documentation (developers.openai.com/codex: managed-configuration,
config-reference):

- `/etc/codex/requirements.toml` holds admin requirements. Its `[mcp_servers.<id>]`
  tables are an allowlist: a configured server is enabled only when both its name (`<id>`)
  and its `identity` match; `identity` is either `command` (stdio; a string, or a matcher
  table requiring an exact executable and ordered argument matchers) or `url`. Anything
  else is disabled; an empty `[mcp_servers]` disables every server.
- Like `/etc/claude-code`, `/etc/codex` is root-writable, so inside WSL it is advisory.
  There is no Windows-side Codex policy in this design (Codex is installed only in WSL, by
  mise under the `dev` profile).

Where it is installed today: Claude Code from Anthropic's apt repository (setup-dev-linux-wsl
profile `ai-agents`); Codex from mise's aqua backend (`dev`); Claude Code on Windows is not
installed by setup-dev-win (the Claude desktop app is, in `productivity-extra`).

## Goals

1. setup-dev-win installs `C:\Program Files\ClaudeCode\managed-settings.json` with the
   Mac's catalogue plus `"wslInheritsWindowsSettings": true`, and verify reports drift.
2. setup-dev-linux-wsl installs `/etc/claude-code/managed-settings.json` (the Mac's
   catalogue) and `/etc/codex/requirements.toml` (the same six servers in Codex's form),
   and verify reports drift.
3. Both repositories reject an unpinned or `serverName` catalogue entry in their tests, as
   the Mac's `tests/mcp-policy.sh` does.

## Non-goals

- Installing or configuring any MCP server, or Claude Code on Windows.
- `managed-mcp.json`, `managedMcpServers`, permission-rule policy
  (`allowManagedPermissionRulesOnly`), or any other managed key. The policy files carry
  exactly the Mac's three keys (plus `wslInheritsWindowsSettings` on Windows).
- ToolHive or container isolation for servers (optional on the Mac, not ported).
- Automatic pin updates. Neither repository has an update report yet (WSL phase L6).
- Changing the Mac. (Its TASKS item "verify `allowManagedMcpServersOnly` is honoured" is
  answered by the documentation above; closing it is a separate one-line Mac change.)

## Anti-goals

- A policy that reads as enforcement but is not: a `serverName` allowlist entry, an
  unpinned spec, or a file Claude Code cannot parse (it would refuse to start, taking the
  operator's agent down).
- Writing the Windows file without elevation tricks: it is a system path and is written
  only by an explicitly elevated step with a UAC prompt the operator sees.
- Silently replacing an existing managed settings file the operator wrote by hand: it is
  backed up first.

## Approaches

- **Each repository keeps its own copy (chosen).** setup-dev-win writes the Windows file;
  setup-dev-linux-wsl renders both Linux files from its own catalogue. Pins match the Mac's
  today and are bumped by hand in all three when the Mac's update report flags a release.
- One catalogue downloaded from the Mac repository at setup: rejected, cross-repository
  runtime dependency and download-and-run.
- One generator emitting all three repositories' files: rejected, couples the repositories
  for a six-line list.

## Design

### setup-dev-win (W7, Claude policy)

- **Catalogue:** `mcp/managed-settings.json`: the Mac's three keys with the Mac's values,
  in the Mac's order (`allowManagedMcpServersOnly`, `allowedMcpServers`,
  `deniedMcpServers: []`), plus `"wslInheritsWindowsSettings": true` as a fourth key. It is
  the declared state. Comparisons are of parsed JSON, so formatting differences are not
  drift. *(Builder-check answer.)*
- **Elevated writer:** a second script in `script/elevated/` (today `Enable-Features.ps1` is
  the only one; the ADR records the change), e.g. `Set-ClaudePolicy.ps1`, launched by
  `Invoke-ElevatedScript`. It takes the declared file's path, refuses anything that is not
  the repository's `mcp/managed-settings.json` resolved under the repository root, parses
  it as JSON (refuse if not an object), backs up an existing different target to
  `managed-settings.json.backup.<UTC timestamp>` in the same directory, creates
  `C:\Program Files\ClaudeCode\` if absent (inherited Program Files ACL: administrators
  write, users read), writes atomically (temp file in the same directory, then move), and
  exits 0 / 1 / 2 like `Enable-Features.ps1`, logging failures to the same elevated log.
- **When it runs:** from the dotfiles stage (non-elevated), only when the installed file is
  absent or its parsed JSON differs from the declared file's, so a steady-state run shows no
  UAC prompt. A declined prompt or a failure warns and does not fail the stage (same rule
  as ADR-024); verify keeps reporting it. `-Plan` describes it and calls nothing.
- **Verify:** a counted check "Claude Code managed policy": the installed file exists, parses,
  and equals the declared file (parsed comparison). Failure names
  `pwsh -File script\setup.ps1 -Stage dotfiles`.
- **Tests (Pester, CI only):** catalogue validation (every `allowedMcpServers` entry is
  `serverCommand` or `serverUrl`, never `serverName`; every package argument carries an
  exact version, no `@latest/@next/@beta/@canary/@*`, the Mac's rules; the three keys and
  `wslInheritsWindowsSettings: true` present; `allowManagedMcpServersOnly` true); the
  elevated script's path refusal and parse refusal; the stage writes only on difference,
  never in `-Plan`, and survives a declined prompt (with `Invoke-ElevatedScript` mocked, as the
  features stage's tests do); verify's three outcomes.
- **Records:** ADR-030; OPERATIONS (what it does, how to add a server with
  `claude mcp add` from the catalogue, how to bump a pin, how to confirm with `/status` and
  `claude mcp list`); README.

### setup-dev-linux-wsl (L5)

- **Catalogue:** `mcp/catalogue.json`, a list of `{ "name": "<id>", "command": [...] }`
  for the six servers, names `context7`, `fetch`, `git`, `sequential-thinking`,
  `atlassian`, `slack`. The names exist because Codex matches on them; Claude Code ignores
  them.
- **`script/agent-policy`** (bash, the repository's script conventions):
  `--profiles CSV [--check]`. With `ai-agents` selected it renders
  `/etc/claude-code/managed-settings.json` = `{"allowManagedMcpServersOnly": true,
  "allowedMcpServers": [{"serverCommand": [...]}, ...], "deniedMcpServers": []}`
  (catalogue order, two-space JSON); with `dev` selected it renders
  `/etc/codex/requirements.toml` with one `[mcp_servers.<name>]` table per server whose
  `identity` requires the exact executable and ordered arguments (the exact TOML shape is
  checked against OpenAI's config reference by the builder; a string `command` that
  ignores arguments is not acceptable, because it would allow any version). Apply writes
  through `sudo install -m 0644` after backing up a different existing file, creating the
  directory; `--check` compares rendered with installed and prints `drift: ...` lines, exit
  1 on drift, no sudo. Profiles without either agent: nothing to do.
- **Both targets install both files.** On BLUEBOX (`--target linux`) `/etc/claude-code`
  is the only Claude control. On `dev` (`--target wsl`) it is the fallback Claude Code reads
  only when no Windows policy is present, and `/etc/codex` is Codex's only policy. The script
  is not target-aware for writing. *(Builder-check call.)*
- **bootstrap:** a step "agent policy" after "Homebrew packages" (independent of Docker);
  `plan` runs `--check`.
- **verify:** "agent policy" check under the same profile conditions. On `--target wsl` only,
  an INFO line (never a failure) reports whether the Windows policy is in place:
  `/mnt/c/Program Files/ClaudeCode/managed-settings.json` exists and has
  `"wslInheritsWindowsSettings": true`; when it does not, the line says Claude Code in `dev`
  is using the root-writable `/etc/claude-code` and names setup-dev-win's dotfiles stage.
  Cross-repository state is reported, not enforced. *(Builder-check call.)*
- **Codex fallback:** if the builder finds that Codex's `identity` matcher cannot require the
  exact executable and ordered arguments, no Codex file is written, the step logs why, and
  TASKS records the gap (operator decision 3); a string `command` that ignores arguments is
  never shipped. *(Builder-check call.)*
- **Removing a server:** the rendered files are rewritten whole from the catalogue; earlier
  backups stay. *(Builder-check call.)*
- **Tests (shell, fakes):** catalogue validation (pinned, no `serverName` concept, unique
  names, names match `^[a-z0-9-]+$`), deterministic rendering of both files against golden
  fixtures, `--check` clean / drifted / missing, apply backs up and uses `sudo install`,
  never writes without sudo, refuses root, profile gating.
- **Records:** ADR-019; OPERATIONS; README; TASKS closes L5 and adds "update report covers
  the catalogue pins" under L6.

### Keeping the copies in step

The Mac's catalogue is the source of truth for the pins; there is no cross-repository check
at build or test time (none of the repositories can see the others), only the procedure
below. The three copies are compared by hand when a pin changes. Each repository's test asserts
its own catalogue is pinned and well-formed; none can see the others. OPERATIONS in both
repositories states the procedure: when the Mac's `./script/update-report` flags a newer
MCP release, bump `mcp/managed-settings.json` on the Mac and the same command in
setup-dev-win's `mcp/managed-settings.json` and setup-dev-linux-wsl's `mcp/catalogue.json`.

## Testing on the machines (acceptance)

Windows: after `script\setup.ps1`, `C:\Program Files\ClaudeCode\managed-settings.json`
exists; in WSL, `claude` `/status` shows the managed source; `claude mcp add` of an unlisted
server fails with "not allowed by enterprise policy"; adding a catalogue server with its
exact command works. BLUEBOX: the same through `/etc/claude-code`. Codex: an unlisted server
in `~/.codex/config.toml` is reported disabled.

## Left to the builder

Script and function names, the exact Codex matcher syntax (verified against OpenAI's
config reference), the Claude Code version that introduced `wslInheritsWindowsSettings`
(record it), and test structure.
