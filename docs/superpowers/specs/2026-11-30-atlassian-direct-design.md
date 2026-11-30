# Atlassian by URL, without mcp-remote — design

Date: 2026-11-30. Applies to setup-dev-mac, setup-dev-win and setup-dev-linux-wsl together.

## Why

- The catalogue reaches Jira and Confluence through `npx -y mcp-remote@0.17.2
  https://mcp.atlassian.com/v1/sse`.
- mcp-remote changed hands in 2026-08: the repository moved from geelen to punkpeye.
- Our review of 0.17.2 found nothing malicious. It did find one Medium weakness: the
  proactive token refresh sends the refresh token to whatever authorization server the
  resource currently advertises, without checking it against the issuer the token came from.
- The package holds the operator's Atlassian OAuth tokens in plaintext under `~/.mcp-auth`.
- Both clients the catalogue governs now do remote MCP with OAuth natively:
  - Claude Code: `type: "http"`, signed in through `/mcp` or `claude mcp login`.
  - Codex: `codex mcp add --url`, signed in with `codex mcp login`.
- Atlassian's own setup guidance configures both clients directly, with no proxy.
- The SSE endpoint is the old one:
  - Atlassian's current endpoint is `https://mcp.atlassian.com/v2/mcp`.
  - Atlassian moves remaining v1 usage onto the v2 tools on 2027-03-01.

Goal: remove a third-party package from the path to the Atlassian tokens, and move to the
current endpoint. The policy stays exactly as strict as it is today.

## Verified on 2026-11-30

- **The v2 endpoint.** `POST https://mcp.atlassian.com/v2/mcp` (MCP `initialize`, no
  credentials) answers `401` with
  `www-authenticate: Bearer resource_metadata=".../.well-known/oauth-protected-resource/v2/mcp"`.
- **Its protected-resource metadata.**
  - `resource` is `https://mcp.atlassian.com/v2/mcp`.
  - There is exactly one authorization server, on `auth.atlassian.com`.
- **That authorization server's metadata.**
  - It offers dynamic client registration (`registration_endpoint`).
  - PKCE is `S256`.
  - It issues refresh tokens.
- **Claude Code works.** Claude Code 2.1.326 added
  `https://mcp.atlassian.com/v2/mcp` as an `http` server, signed in with
  `claude mcp login atlassian`, and reported Connected. The operator ran this on the Mac on
  2026-11-30.
- **Codex has the commands.** Codex 0.172.0 has `codex mcp add --url` and
  `codex mcp login`.
- **The documented allowlist forms.**
  - Claude Code managed policy: a `serverUrl` entry; an exact URL matches only that host on
    port 443 (code.claude.com/docs/en/managed-mcp).
  - Codex `requirements.toml`: `identity = { url = "…" }` for streamable HTTP servers
    (learn.chatgpt.com/docs/enterprise/managed-configuration).
  - Neither policy file was exercised here: both are system files.

## Approaches

- **A. Allowlist Atlassian's URL; each client connects and signs in itself (chosen).**
  - The package disappears, along with its token store and the refresh weakness.
  - The policy entry is an exact HTTPS URL, which is as specific as today's exact command.
  - Cost: one sign-in per client. update-report has no version left to report for this
    entry.
- **B. Keep mcp-remote 0.17.2, harden around it.** `~/.mcp-auth` would become 0700, and the
  operator would file the refresh issue upstream. This keeps a third party in the token
  path, and keeps the old endpoint.
- **C. Provide the server to every session through Claude Code's `managedMcpServers`.** The
  server would then load without anyone adding it. Rejected:
  - Every repository uses the approved-catalogue pattern: the policy says what may run, and
    the operator adds what they use.
  - Codex has no equivalent.
  - It can be revisited on its own.

## Design

1. **The catalogue entry.** It keeps its name `atlassian` and its position: fifth, after
   sequential-thinking and before slack.
   - Mac and Windows `mcp/managed-settings.json`: the
     `{ "serverCommand": ["npx","-y","mcp-remote@0.17.2","https://mcp.atlassian.com/v1/sse"] }`
     entry becomes `{ "serverUrl": "https://mcp.atlassian.com/v2/mcp" }`.
   - The URL is exact: no wildcard in the host, port or path.
   - The `allowedMcpServers` lists stay identical in the three repositories. The Windows
     file also keeps its extra `wslInheritsWindowsSettings` key.
   - `allowManagedMcpServersOnly: true` is unchanged.
2. **setup-dev-linux-wsl.**
   - **`mcp/catalogue.json`:** an entry is now either `{name, command}` or `{name, url}`.
     The new entry is `{ "name": "atlassian", "url": "https://mcp.atlassian.com/v2/mcp" }`.
   - **`script/agent-policy`, Claude Code file:** a url entry renders as `serverUrl`, so the
     file is still byte for byte the Mac's.
   - **`script/agent-policy`, Codex file:** a url entry renders as
     `[mcp_servers.atlassian]` with `identity = { url = "https://mcp.atlassian.com/v2/mcp" }`.
     The builder confirms the exact form against OpenAI's `requirements.toml` reference
     (see "Left to the builder").
   - **agent-policy's parse-back check:** it covers url entries as well as command entries.
3. **Validators.** Each repository already accepts `serverUrl`; check this rather than
   assume it.
   - The URL rule is `https://` only.
   - No `*` may appear anywhere in a catalogue URL. The Mac's ToolHive loopback rule stays
     as it is.
   - The WSL catalogue validator rejects an entry that has both `command` and `url`, or
     neither.
4. **update-report.**
   - Mac and WSL skip URL entries when listing package pins.
   - WSL's catalogue comparison with the Mac's file already maps `serverUrl` entries
     (`update-report.sh:30`). Extend its fixtures so it is exercised.
   - A URL entry is reported once as `not checked: atlassian (remote URL, no version pin)`.
     A remote endpoint has no pin, so the report must not look as if it was checked.
5. **Records in each repository.**
   - **A new ADR:** "Atlassian by URL; mcp-remote removed". It records the review findings
     in one paragraph and the 2027-03-01 date.
   - **`mcp/README.md` trust table:** Atlassian becomes a first-party remote, connected
     directly.
   - **setup-dev-win `docs/OPERATIONS.md`:** "every URL (`serverUrl`) server is refused"
     becomes "URL servers outside the catalogue are refused".
   - **Operator steps:**
     - Claude Code: `claude mcp add --transport http -s user atlassian https://mcp.atlassian.com/v2/mcp`,
       then `claude mcp login atlassian`.
     - Codex (WSL): `codex mcp add atlassian --url https://mcp.atlassian.com/v2/mcp`, then
       `codex mcp login atlassian`.
     - Remove the old `mcp-remote` entry, then delete `~/.mcp-auth`.
     - The repositories delete nothing in the operator's home.
6. **Tests.**
   - Mac `tests/mcp-policy.sh` and Windows `tests/ClaudePolicy.Tests.ps1` expect the new
     entry at position five.
   - WSL `tests/agent-policy.sh` asserts both rendered forms of the url entry.
   - WSL `tests/update-report.sh` asserts the `not checked:` line, and that no npm lookup is
     made for it.
   - Every fixture that names `mcp-remote@0.17.2` is updated.
   - A negative fixture proves that a wildcard URL and an `http://` URL are rejected.

## Non-goals

- No other catalogue entry changes. Slack stays as it is.
- No automatic removal of the operator's existing `mcp-remote` server entries or token
  directory.
- No `managedMcpServers`, and no `managed-mcp.json`.

## Acceptance (operator, after merge)

1. **Mac:** already done at user scope on 2026-11-30. On a machine where the managed policy
   is installed, confirm that `claude mcp get atlassian` still reports Connected.
2. **WSL:**
   - Bootstrap applies the policy.
   - The Claude Code step as on the Mac works.
   - `codex mcp add … --url …` and `codex mcp login atlassian` succeed, and a Codex session
     lists the Atlassian tools.
3. **Windows:** Claude Code add and login, as on the Mac.
4. **Fallback:** if any client refuses the URL entry, revert that one line to the
   mcp-remote command in all three repositories.

## Left to the builder

- **The exact Codex `identity` form for a URL.**
  - The docs show the plain string `identity = { url = "…" }`, and say URL rules support
    `exact`, `prefix` and `regex`.
  - Use an explicit exact matcher if the `requirements.toml` reference documents its
    syntax. Otherwise use the plain string.
  - Record which form was used, and the source, in the ADR.
- **Whether WSL's `mcp/catalogue.json` gains a schema check.** Today shape is checked only by
  agent-policy's parse-back. Follow whichever is already there.
- **Order:** three PRs, merged together. The WSL comparison with the Mac's file fails while
  only some of them are merged.
