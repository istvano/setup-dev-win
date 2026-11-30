# Atlassian by URL (setup-dev-win) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The declared Claude Code policy allows Atlassian by its exact URL instead of through
`mcp-remote`, and `ClaudePolicy.psm1` refuses a wildcard URL.

**Architecture:** One entry changes in `mcp/managed-settings.json`, and the `serverUrl`
branch of `Get-ClaudePolicyEntryProblem` gains one rule. The Pester tests and the records are
updated to match.

**Tech Stack:** PowerShell 7, Pester 6 (the `Should-*` assertion style already used). Tests
run in CI only; there is no PowerShell on the Mac.

**Spec:** `docs/superpowers/specs/2026-11-30-atlassian-direct-design.md`

## Global Constraints

- The URL is exactly `https://mcp.atlassian.com/v2/mcp`. The entry is
  `{ "serverUrl": "https://mcp.atlassian.com/v2/mcp" }`.
- It is the fifth of the six entries. The other five, and the file's four keys in order, are
  unchanged.
- The file stays LF with a trailing newline, one entry per line.
- The new rule's message: `$where serverUrl must not contain a wildcard (*).`
- No `mcp-remote` string remains outside `docs/superpowers/` and the new ADR's history
  paragraph.
- Tests run in CI only. Push and read `gh pr checks`; do not try to run Pester locally.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Push to
  `atlassian-direct` only.

## Review Focus

1. **A wildcard URL is accepted.** `https://*.atlassian.com/*` and
   `https://mcp.atlassian.com/*` must each be a problem. Test in Task 1.
2. **The declared-entries test still assumes every entry is a `serverCommand`.** Entry 4 must
   be asserted as exactly one `serverUrl` key with the exact URL. Test in Task 1.
3. **An `http://` URL** is already refused. Keep a test that proves it (add one if none
   exists). Test in Task 1.
4. **The runbook still says every URL server is refused.** That is no longer true for the
   catalogue's own entry. Records in Task 2.

---

### Task 1: The URL entry and the wildcard rule

**Files:**
- Modify `mcp/managed-settings.json` (line 8).
- Modify `script/lib/ClaudePolicy.psm1`: the `serverUrl` branch of
  `Get-ClaudePolicyEntryProblem`.
- Modify `tests/ClaudePolicy.Tests.ps1`.

**Interfaces:**
- Consumes: `Test-ClaudePolicyCatalogue -Policy` (returns `[string[]]`) and the test file's
  `Get-FreshPolicy` helper, both unchanged.

- [ ] **Step 1: Write the failing tests.**
  - Replace `$script:ExpectedCommands` with `$script:ExpectedEntries`: six items, each a
    hashtable with one key. Item 4 is `@{ serverUrl = 'https://mcp.atlassian.com/v2/mcp' }`.
    The rest are `@{ serverCommand = @(...) }`, as today.
  - Rename `'allows exactly the six approved commands, in order'` to
    `'allows exactly the six approved entries, in order'`. For each index, assert that the
    entry's single property name equals the expected key, and that its value equals the
    expected value. Use `Should-BeCollection` for commands and `Should-Be` for the URL.
  - New `It 'names a wildcard serverUrl'`, run twice (or as two `It` blocks), for
    `https://*.atlassian.com/*` and for `https://mcp.atlassian.com/*`. Add the entry to
    `Get-FreshPolicy`. Expect exactly one problem, matching `*wildcard*`.
  - `It 'names an http serverUrl'` with `http://mcp.atlassian.com/v2/mcp`. Expect exactly one
    problem, matching `*https://*`. Add it only if no such test exists.
- [ ] **Step 2: Implement.**
  - Replace line 8 of `mcp/managed-settings.json` with the Global Constraints entry.
  - In the `serverUrl` branch, after the existing https check, return the Global Constraints
    message when `$value.Contains('*')`.
- [ ] **Step 3: Commit**
  `feat: allow Atlassian by URL; drop mcp-remote from the Claude Code policy`. Push, then
  `gh pr checks`. **Expected:** every check passes. On a failure, read the job log, fix and
  push again.

### Task 2: Records

**Files:**
- Modify `docs/DECISIONS.md`: a new `## ADR-032: Atlassian by URL; mcp-remote removed`.
- Modify `docs/OPERATIONS.md`:
  - "Effect on existing servers" (around line 765);
  - "Add a catalogue server" (around line 769);
  - "Bump a pin", which no longer applies to the Atlassian entry.
- Modify `README.md`: only if it names mcp-remote or the Atlassian command.

- [ ] **Step 1: Write the records.**
  - **ADR-032:**
    - It follows setup-dev-mac ADR-059 and the spec.
    - The review of mcp-remote 0.17.2, in one paragraph: one Medium, refresh without an
      issuer check.
    - The v2 endpoint facts.
    - The 2027-03-01 date.
    - The new wildcard rule.
    - Acceptance: `claude mcp add --transport http -s user atlassian https://mcp.atlassian.com/v2/mcp`,
      then `claude mcp login atlassian`, on Windows.
    - It supersedes ADR-030 only where ADR-030 lists the Atlassian command.
  - **OPERATIONS:**
    - "every URL (`serverUrl`) server" becomes "every URL server outside the catalogue".
    - The Atlassian sentence becomes: the catalogue's Atlassian entry is the exact URL
      `https://mcp.atlassian.com/v2/mcp`; add it with the command above and sign in with
      `claude mcp login atlassian`.
    - "Add a catalogue server" covers both forms: `claude mcp add <name> -- <exact command>`
      for a command, `claude mcp add --transport http <name> <exact URL>` for a URL.
    - The old `mcp-remote` entry is removed with `claude mcp remove atlassian`. Delete
      `%USERPROFILE%\.mcp-auth` after the new login works.
- [ ] **Step 2: Run** `git grep -n mcp-remote -- ':!docs/superpowers'`. **Expected:** only
  ADR-032's history lines.
- [ ] **Step 3: Commit** `docs: ADR-032, Atlassian by URL`, push, then `gh pr checks`.
  **Expected:** every check passes.
