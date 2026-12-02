#Requires -Version 7.6
<#
.SYNOPSIS
    The MCP command: the Claude Code MCP policy, and the servers it admits.
.DESCRIPTION
    The same command, words and output formats as setup-dev-mac's script/mcp and
    setup-dev-linux-wsl's script/mcp. mcp\catalogue.json is the source of truth;
    mcp\managed-settings.json is its committed render, installed as
    %ProgramFiles%\ClaudeCode\managed-settings.json. Servers this machine alone needs live in
    %USERPROFILE%\.config\setup-dev-win\mcp-local.json and are installed as the drop-in
    managed-settings.d\50-local.json.

      list                          the catalogue and the local file, and what Claude Code has registered
      install NAME...|-All          register user-source servers (claude mcp add -s user); only
                                    what the INSTALLED policy allows
      versions                      each pin against the latest release in npm or PyPI; read-only
      repin NAME...|-All [-DryRun]  move catalogue pins to the latest release and re-render; never commits
      policy apply                  install the declared policy and the drop-in (one UAC prompt); ends a suspension
      policy verify                 exit 1 when the policy is missing, drifted or SUSPENDED
      policy diff                   the installed policy and drop-in against the declared ones; never elevates
      policy suspend                move both aside (one UAC prompt); Claude Code then loads any MCP server
      policy resume                 reinstall the declared policy after a suspension

    Refuses to run elevated. Exit code: 0 done, 1 failed or refused, 2 usage.
.PARAMETER Command
    list, install, versions, repin, policy or help.
.PARAMETER Argument
    The names, or the policy verb.
.PARAMETER All
    install and repin: every user-source entry (repin: every pinned catalogue entry).
.PARAMETER DryRun
    repin: show the change and write nothing.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command = '',
    [Parameter(Position = 1, ValueFromRemainingArguments)][string[]]$Argument = @(),
    [switch]$All,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

Import-Module (Join-Path $PSScriptRoot 'lib/McpCommand.psm1') -Force

if ($env:SETUP_DEV_WIN_NO_MAIN -ne '1') {
    exit (Invoke-McpCommand -Command $Command -Argument $Argument -All:$All -DryRun:$DryRun)
}
