Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# pwsh -File script\mcp.ps1: list, install, versions, repin and policy. Every external call is
# mocked in the McpCommand module: Invoke-ClaudeCli (the claude CLI), Invoke-McpRegistry (npm and
# PyPI), Install-ClaudePolicy and Invoke-ElevatedScript (UAC). The catalogue and its render are a
# copy in TestDrive with FIXED pins, so a real repin of mcp\catalogue.json cannot turn these
# tests red; ProgramFiles, LOCALAPPDATA, the machine-local file and Claude Code's configuration
# all point into TestDrive, and the real mcp\ files are checked unchanged at the end.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/McpCommand.psm1') -Force
    $script:RealCatalogue = Join-Path (Join-Path $script:Root 'mcp') 'catalogue.json'
    $script:RealDeclared = Join-Path (Join-Path $script:Root 'mcp') 'managed-settings.json'
    function script:Get-TestHash {
        param([Parameter(Mandatory)][string]$Path)
        [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.IO.File]::ReadAllBytes($Path)))
    }
    $script:RealHashes = @((Get-TestHash -Path $script:RealCatalogue), (Get-TestHash -Path $script:RealDeclared))
    # The pins the tests are written against, whatever mcp\catalogue.json carries today.
    $script:Pins = [ordered]@{
        playwright = '0.0.86'
        context7 = '4.9.1'
        fetch = '2026.11.27'
        git = '2026.11.27'
        'sequential-thinking' = '2.2.0'
        slack = '1.3.0'
        'chrome-devtools' = '1.11.0'
    }
    $script:Hint = 'run pwsh -File script\mcp.ps1 policy apply first.'
    $script:Good = '[ { "name": "bi-toolbox", "url": "http://127.0.0.1:5055/mcp" } ]'
    function script:Write-TestFile {
        param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force
        [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
    }
    function script:Get-TestRender {
        # The policy rendered from a catalogue file, by the module's own renderer.
        param([Parameter(Mandatory)][string]$Path)
        InModuleScope McpCommand -ArgumentList $Path { param($File) ConvertTo-McpPolicyText -Entries @(Read-McpCatalogue -Path $File) }
    }
    function script:Get-TestDropIn {
        # The drop-in rendered from local JSON text, by the module's own renderer.
        param([Parameter(Mandatory)][string]$Json)
        InModuleScope McpCommand -ArgumentList $Json { param($Text) ConvertTo-McpDropInText -Entries @(ConvertFrom-McpCatalogueJson -Text $Text -Label 'test') }
    }
    function script:Install-TestPolicy {
        # The fixture render as the installed managed file, and the local file's drop-in when one is declared.
        Write-TestFile -Path $script:Target -Text ([System.IO.File]::ReadAllText($script:Declared))
        if ($script:LocalText) { Write-TestFile -Path $script:DropIn -Text (Get-TestDropIn -Json $script:LocalText) }
    }
    function script:Invoke-Mcp {
        # Runs the command; the exit code is returned and every printed line lands in $script:Out.
        param([string]$Command = '', [string[]]$Argument = @(), [switch]$All, [switch]$DryRun)
        Invoke-McpCommand -Command $Command -Argument $Argument -All:$All -DryRun:$DryRun
    }
    function script:Get-CallText {
        # Each claude call as one line, for readable comparisons; $script:Calls keeps the elements.
        @($script:Calls | ForEach-Object { $_ -join ' ' })
    }
}

Describe 'pwsh -File script\mcp.ps1' {
    BeforeEach {
        $script:Base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:Base
        $script:Saved = @{
            ProgramFiles = $env:ProgramFiles
            LocalAppData = $env:LOCALAPPDATA
            Local = $env:SETUP_DEV_WIN_MCP_LOCAL
            Config = $env:SETUP_DEV_WIN_CLAUDE_CONFIG
        }
        $env:ProgramFiles = Join-Path $script:Base 'pf'
        $env:LOCALAPPDATA = Join-Path $script:Base 'lad'
        $script:LocalPath = Join-Path $script:Base 'mcp-local.json'
        $env:SETUP_DEV_WIN_MCP_LOCAL = $script:LocalPath
        $script:ConfigPath = Join-Path $script:Base 'claude.json'
        $env:SETUP_DEV_WIN_CLAUDE_CONFIG = $script:ConfigPath
        $script:PolicyDir = Join-Path $env:ProgramFiles 'ClaudeCode'
        $script:Target = Join-Path $script:PolicyDir 'managed-settings.json'
        $script:DropIn = Join-Path (Join-Path $script:PolicyDir 'managed-settings.d') '50-local.json'
        $script:Suspended = Join-Path $script:PolicyDir 'suspended'

        # The fixture: the real catalogue's entries with the fixed pins, and its render.
        $script:Catalogue = Join-Path $script:Base 'catalogue.json'
        $script:Declared = Join-Path $script:Base 'managed-settings.json'
        Copy-Item -LiteralPath $script:RealCatalogue -Destination $script:Catalogue
        InModuleScope McpCommand -ArgumentList $script:Catalogue, $script:Pins {
            param($File, $Pins)
            foreach ($name in $Pins.Keys) { Set-McpCatalogueVersion -Path $File -Name $name -Version $Pins[$name] }
        }
        Write-TestFile -Path $script:Declared -Text (Get-TestRender -Path $script:Catalogue)

        $script:Out = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName McpCommand Write-Host { $script:Out.Add([string]$Object) }
        Mock -ModuleName McpCommand Write-Info { $script:Out.Add("info:$Message") }
        Mock -ModuleName McpCommand Write-Ok { $script:Out.Add("ok:$Message") }
        Mock -ModuleName McpCommand Write-Warn { $script:Out.Add("warn:$Message") }
        Mock -ModuleName McpCommand Test-IsElevated { $false }
        Mock -ModuleName McpCommand Get-ClaudePolicyCataloguePath { $script:Catalogue }
        Mock -ModuleName McpCommand Get-ClaudePolicyDeclaredPath { $script:Declared }

        # The machine-local file, already read and checked (Read-ClaudePolicyLocal has its own tests).
        $script:LocalText = ''
        $script:LocalProblems = @()
        Mock -ModuleName McpCommand Read-ClaudePolicyLocal {
            $entries = if ($script:LocalText) { @(ConvertFrom-Json -InputObject $script:LocalText) } else { @() }
            $render = if ($script:LocalText -and @($script:LocalProblems).Count -eq 0) { Get-TestDropIn -Json $script:LocalText } else { '' }
            [pscustomobject]@{ Path = $script:LocalPath; Exists = [bool]$script:LocalText; Entries = $entries; Problems = @($script:LocalProblems); DropInText = $render }
        }

        $script:Calls = [System.Collections.Generic.List[string[]]]::new()
        $script:ClaudeFails = $false
        Mock -ModuleName McpCommand Invoke-ClaudeCli {
            $script:Calls.Add([string[]]$Argument)
            if ($script:ClaudeFails) { throw 'claude exited with code 1.' }
        }

        $script:Registry = @{
            'https://registry.npmjs.org/@playwright/mcp' = '{"dist-tags":{"latest":"0.0.90"}}'
            'https://registry.npmjs.org/@upstash/context7-mcp' = '{"dist-tags":{"latest":"4.9.1"}}'
            'https://pypi.org/pypi/mcp-server-fetch/json' = '{"info":{"version":"2026.12.1"}}'
        }
        $script:RegistryCalls = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName McpCommand Invoke-McpRegistry {
            $script:RegistryCalls.Add($Uri)
            if (-not $script:Registry.ContainsKey($Uri)) { throw "404 Not Found: $Uri" }
            ConvertFrom-Json -InputObject $script:Registry[$Uri]
        }

        $script:InstallExit = 0
        Mock -ModuleName McpCommand Install-ClaudePolicy { $script:InstallExit }
        $script:ElevExit = 0
        Mock -ModuleName McpCommand Invoke-ElevatedScript { $script:ElevExit }
    }

    AfterEach {
        $env:ProgramFiles = $script:Saved.ProgramFiles
        $env:LOCALAPPDATA = $script:Saved.LocalAppData
        $env:SETUP_DEV_WIN_MCP_LOCAL = $script:Saved.Local
        $env:SETUP_DEV_WIN_CLAUDE_CONFIG = $script:Saved.Config
    }

    Describe 'Invoke-McpCommand usage' {
        It 'prints the usage and exits 2 with no command' {
            Invoke-Mcp | Should-Be 2
            $script:Out | Should-ContainCollection 'Usage: pwsh -File script\mcp.ps1 <command>'
        }

        It 'prints the usage and exits 2 for an unknown command' {
            Invoke-Mcp -Command 'bogus' | Should-Be 2
            $script:Out | Should-ContainCollection 'Usage: pwsh -File script\mcp.ps1 <command>'
            $script:Out | Should-ContainCollection 'warn:Unknown command: bogus.'
        }

        It 'prints the policy usage and exits 2 for an unknown or missing policy verb' {
            foreach ($verb in @(@('bogus'), @(), @('dry-run'), @('apply', 'extra'))) {
                $script:Out.Clear()
                Invoke-Mcp -Command 'policy' -Argument $verb | Should-Be 2
                $script:Out | Should-ContainCollection 'Usage: pwsh -File script\mcp.ps1 policy <apply|verify|diff|suspend|resume>'
            }
        }

        It 'prints the usage and exits 0 for help' {
            Invoke-Mcp -Command 'help' | Should-Be 0
            ($script:Out -join "`n") | Should-BeLikeString '*repin NAME...|-All `[-DryRun`]*'
        }

        It 'refuses to run elevated, before it reads or calls anything' {
            Mock -ModuleName McpCommand Test-IsElevated { $true }
            foreach ($command in 'list', 'install', 'versions', 'repin') {
                Invoke-Mcp -Command $command -Argument @('playwright') | Should-Be 1
            }
            Invoke-Mcp -Command 'policy' -Argument @('apply') | Should-Be 1
            Should-NotInvoke -ModuleName McpCommand -CommandName Read-ClaudePolicyLocal
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
            Should-NotInvoke -ModuleName McpCommand -CommandName Install-ClaudePolicy
        }

        It 'refuses -All and -DryRun where they do not apply' {
            Invoke-Mcp -Command 'list' -All | Should-Be 1
            Invoke-Mcp -Command 'install' -Argument @('playwright') -DryRun | Should-Be 1
            Invoke-Mcp -Command 'versions' -Argument @('playwright') | Should-Be 1
            Invoke-Mcp -Command 'policy' -Argument @('apply') -All | Should-Be 2
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }
    }

    Describe 'list' {
        It 'shows the catalogue and the local file, with REGISTERED yes, differs, no and -' {
            $script:LocalText = $script:Good
            Write-TestFile -Path $script:ConfigPath -Text '{"mcpServers":{"atlassian":{"type":"http","url":"https://mcp.atlassian.com/v2/mcp"},"slack":{"type":"stdio","command":"npx","args":["-y","slack-mcp-server@1.3.0"]},"git":{"type":"stdio","command":"uvx","args":["mcp-server-git@0.0.1"]}}}'
            Invoke-Mcp -Command 'list' | Should-Be 0
            $script:Out[0] | Should-Be "NAME`tSOURCE`tORIGIN`tENTRY`tREGISTERED"
            $script:Out.Count | Should-Be 21 -Because 'a header, 19 catalogue rows and 1 local row'
            $script:Out | Should-ContainCollection "playwright`tuser`tcatalogue`tnpx -y @playwright/mcp@0.0.86`tno"
            $script:Out | Should-ContainCollection "atlassian`tuser`tcatalogue`thttps://mcp.atlassian.com/v2/mcp`tyes"
            $script:Out | Should-ContainCollection "slack`tuser`tcatalogue`tnpx -y slack-mcp-server@1.3.0`tyes"
            $script:Out | Should-ContainCollection "git`tuser`tcatalogue`tuvx mcp-server-git@2026.11.27`tdiffers"
            $script:Out | Should-ContainCollection "gmail`tconnector`tcatalogue`thttps://gmailmcp.googleapis.com/mcp/v1`t-"
            $script:Out | Should-ContainCollection "chrome-devtools`tplugin`tcatalogue`tnpx chrome-devtools-mcp@1.11.0`t-"
            $script:Out[-1] | Should-Be "bi-toolbox`tuser`tlocal`thttp://127.0.0.1:5055/mcp`tno"
        }

        It 'says differs for another URL, and no without a configuration file' {
            Write-TestFile -Path $script:ConfigPath -Text '{"mcpServers":{"atlassian":{"type":"http","url":"https://other.example/mcp"}}}'
            Invoke-Mcp -Command 'list' | Should-Be 0
            $script:Out | Should-ContainCollection "atlassian`tuser`tcatalogue`thttps://mcp.atlassian.com/v2/mcp`tdiffers"
            Remove-Item -LiteralPath $script:ConfigPath
            $script:Out.Clear()
            Invoke-Mcp -Command 'list' | Should-Be 0
            $script:Out | Should-ContainCollection "atlassian`tuser`tcatalogue`thttps://mcp.atlassian.com/v2/mcp`tno"
        }

        It 'matches a registered name exactly: Playwright is not playwright' {
            Write-TestFile -Path $script:ConfigPath -Text '{"mcpServers":{"Playwright":{"type":"stdio","command":"npx","args":["-y","@playwright/mcp@0.0.86"]}}}'
            Invoke-Mcp -Command 'list' | Should-Be 0
            $script:Out | Should-ContainCollection "playwright`tuser`tcatalogue`tnpx -y @playwright/mcp@0.0.86`tno"
        }

        It 'compares commands as argument lists: a re-split argument differs' {
            $script:LocalText = '[ { "name": "spaced", "command": ["node", "C:/Users/x/My Projects/s.js"] } ]'
            Write-TestFile -Path $script:ConfigPath -Text '{"mcpServers":{"spaced":{"type":"stdio","command":"node","args":["C:/Users/x/My Projects/s.js"]}}}'
            Invoke-Mcp -Command 'list' | Should-Be 0
            $script:Out[-1] | Should-Be "spaced`tuser`tlocal`tnode C:/Users/x/My Projects/s.js`tyes"
            Write-TestFile -Path $script:ConfigPath -Text '{"mcpServers":{"spaced":{"type":"stdio","command":"node","args":["C:/Users/x/My","Projects/s.js"]}}}'
            $script:Out.Clear()
            Invoke-Mcp -Command 'list' | Should-Be 0
            $script:Out[-1] | Should-Be "spaced`tuser`tlocal`tnode C:/Users/x/My Projects/s.js`tdiffers"
        }

        It 'fails, naming why, when the machine-local file is refused' {
            $script:LocalText = $script:Good
            $script:LocalProblems = @('grants write access to Everyone (S-1-1-0); only you, SYSTEM and Administrators may write it')
            Invoke-Mcp -Command 'list' | Should-Be 1
            ($script:Out -join "`n") | Should-BeLikeString "*The machine-local MCP file $script:LocalPath was refused: grants write access to Everyone*"
        }
    }

    Describe 'install' {
        It 'refuses while the policy is not installed, and never calls claude' {
            Invoke-Mcp -Command 'install' -Argument @('playwright') | Should-Be 1
            $script:Out | Should-ContainCollection "warn:playwright is not in the installed policy; $script:Hint"
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It 'refuses what it cannot install: <Name>' -ForEach @(
            @{ Name = 'gmail'; Message = 'gmail is brought by claude.ai; there is nothing to install.' }
            @{ Name = 'chrome-devtools'; Message = 'chrome-devtools is brought by its plugin; there is nothing to install.' }
            @{ Name = 'context7-remote'; Message = "context7-remote is brought by a project's .mcp.json; there is nothing to install." }
            @{ Name = 'nonesuch'; Message = 'Unknown MCP server: nonesuch' }
        ) {
            Install-TestPolicy
            Invoke-Mcp -Command 'install' -Argument @($Name) | Should-Be 1
            $script:Out | Should-ContainCollection "warn:$Message"
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It 'checks every name before it registers any' {
            Install-TestPolicy
            Invoke-Mcp -Command 'install' -Argument @('playwright', 'gmail') | Should-Be 1
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It 'registers a command entry with claude mcp add -s user NAME -- and the command, element by element' {
            Install-TestPolicy
            Invoke-Mcp -Command 'install' -Argument @('playwright') | Should-Be 0
            $script:Calls.Count | Should-Be 1
            $script:Calls[0] | Should-BeCollection @('mcp', 'add', '-s', 'user', 'playwright', '--', 'npx', '-y', '@playwright/mcp@0.0.86')
            $script:Out | Should-ContainCollection 'ok:Registered playwright.'
        }

        It 'registers a URL entry over http' {
            Install-TestPolicy
            Invoke-Mcp -Command 'install' -Argument @('atlassian') | Should-Be 0
            $script:Calls[0] | Should-BeCollection @('mcp', 'add', '--transport', 'http', '-s', 'user', 'atlassian', 'https://mcp.atlassian.com/v2/mcp')
        }

        It 'removes, then adds, a server registered with another command' {
            Install-TestPolicy
            Write-TestFile -Path $script:ConfigPath -Text '{"mcpServers":{"playwright":{"type":"stdio","command":"npx","args":["-y","@playwright/mcp@0.0.1"]}}}'
            Invoke-Mcp -Command 'install' -Argument @('playwright') | Should-Be 0
            Get-CallText | Should-BeCollection @('mcp remove -s user playwright', 'mcp add -s user playwright -- npx -y @playwright/mcp@0.0.86')
        }

        It 'does not call claude when the registration is already equal' {
            Install-TestPolicy
            Write-TestFile -Path $script:ConfigPath -Text '{"mcpServers":{"playwright":{"type":"stdio","command":"npx","args":["-y","@playwright/mcp@0.0.86"]}}}'
            Invoke-Mcp -Command 'install' -Argument @('playwright') | Should-Be 0
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
            $script:Out | Should-ContainCollection 'info:playwright is already registered.'
        }

        It 'looks for the entry in the installed policy by content, not by name' {
            Install-TestPolicy
            $text = [System.IO.File]::ReadAllText($script:Target)
            Write-TestFile -Path $script:Target -Text $text.Replace('"@playwright/mcp@0.0.86"', '"@playwright/mcp@0.0.1"')
            Invoke-Mcp -Command 'install' -Argument @('playwright') | Should-Be 1
            $script:Out | Should-ContainCollection "warn:playwright is not in the installed policy; $script:Hint"
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It 'refuses while the policy is suspended: the managed file was moved aside' {
            Install-TestPolicy
            $null = New-Item -ItemType Directory -Path $script:Suspended
            Move-Item -LiteralPath $script:Target -Destination (Join-Path $script:Suspended 'managed-settings.json.20261202T101112Z')
            Invoke-Mcp -Command 'install' -Argument @('playwright') | Should-Be 1
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It 'refuses an installed policy that is not valid JSON' {
            Write-TestFile -Path $script:Target -Text '{ not json'
            Invoke-Mcp -Command 'install' -Argument @('atlassian') | Should-Be 1
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It '-All registers the user-source catalogue entries only' {
            Install-TestPolicy
            Invoke-Mcp -Command 'install' -All | Should-Be 0
            $script:Calls.Count | Should-Be 7
            @($script:Calls | ForEach-Object { $_[[array]::IndexOf($_, 'user') + 1] }) | Should-BeCollection @('context7', 'fetch', 'git', 'sequential-thinking', 'atlassian', 'slack', 'playwright')
        }

        It 'a local entry needs the drop-in; -All includes it' {
            $script:LocalText = $script:Good
            Write-TestFile -Path $script:Target -Text ([System.IO.File]::ReadAllText($script:Declared))
            Invoke-Mcp -Command 'install' -Argument @('bi-toolbox') | Should-Be 1
            $script:Out | Should-ContainCollection "warn:bi-toolbox is not in the installed policy; $script:Hint"
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
            Install-TestPolicy
            Invoke-Mcp -Command 'install' -Argument @('bi-toolbox') | Should-Be 0
            $script:Calls[0] | Should-BeCollection @('mcp', 'add', '--transport', 'http', '-s', 'user', 'bi-toolbox', 'http://127.0.0.1:5055/mcp')
            $script:Calls.Clear()
            Invoke-Mcp -Command 'install' -All | Should-Be 0
            $script:Calls.Count | Should-Be 8
            (Get-CallText)[-1] | Should-Be 'mcp add --transport http -s user bi-toolbox http://127.0.0.1:5055/mcp'
        }

        It 'a catalogue entry is never looked for in the drop-in' {
            $script:LocalText = $script:Good
            Write-TestFile -Path $script:DropIn -Text "{`n  `"allowedMcpServers`": [`n    { `"serverUrl`": `"https://mcp.atlassian.com/v2/mcp`" }`n  ]`n}`n"
            Invoke-Mcp -Command 'install' -Argument @('atlassian') | Should-Be 1
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It 'keeps an argument with a space as one argument' {
            $script:LocalText = '[ { "name": "spaced", "command": ["node", "C:/Users/x/My Projects/s.js"] } ]'
            Install-TestPolicy
            Invoke-Mcp -Command 'install' -Argument @('spaced') | Should-Be 0
            $script:Calls[0] | Should-BeCollection @('mcp', 'add', '-s', 'user', 'spaced', '--', 'node', 'C:/Users/x/My Projects/s.js')
        }

        It 'needs names or -All, never both' {
            Install-TestPolicy
            Invoke-Mcp -Command 'install' | Should-Be 1
            $script:Out | Should-ContainCollection 'warn:Name at least one MCP server, or use -All.'
            Invoke-Mcp -Command 'install' -Argument @('playwright') -All | Should-Be 1
            $script:Out | Should-ContainCollection 'warn:Give either names or -All, not both.'
            Invoke-Mcp -Command 'install' -Argument @('--all') | Should-Be 1
            $script:Out | Should-ContainCollection 'warn:Unknown option: --all'
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ClaudeCli
        }

        It 'fails when claude fails' {
            Install-TestPolicy
            $script:ClaudeFails = $true
            Invoke-Mcp -Command 'install' -Argument @('playwright') | Should-Be 1
            $script:Out | Should-ContainCollection 'warn:claude exited with code 1.'
        }
    }

    Describe 'versions' {
        It 'reports behind, current, unknown and no pin, with the plugin suffix' {
            $script:LocalText = $script:Good
            Invoke-Mcp -Command 'versions' | Should-Be 0
            $script:Out | Should-ContainCollection 'behind   playwright 0.0.86 -> 0.0.90'
            $script:Out | Should-ContainCollection 'current  context7 4.9.1'
            $script:Out | Should-ContainCollection 'behind   fetch 2026.11.27 -> 2026.12.1'
            $script:Out | Should-ContainCollection 'unknown  git 2026.11.27 (registry unreachable)'
            $script:Out | Should-ContainCollection 'no pin   atlassian (url)'
            $script:Out | Should-ContainCollection 'unknown  chrome-devtools 1.11.0 (registry unreachable) (pin follows the plugin)'
            $script:Out | Should-ContainCollection 'no pin   github (url) (pin follows the plugin)'
            $script:Out | Should-ContainCollection 'no pin   gmail (url)'
            $script:Out[-1] | Should-Be 'no pin   bi-toolbox (url)'
            $script:Out.Count | Should-Be 20
            $script:Registry['https://registry.npmjs.org/chrome-devtools-mcp'] = '{"dist-tags":{"latest":"1.11.0"}}'
            $script:Out.Clear()
            Invoke-Mcp -Command 'versions' | Should-Be 0
            $script:Out | Should-ContainCollection 'current  chrome-devtools 1.11.0 (pin follows the plugin)'
        }

        It 'asks npm and PyPI at their documented URLs, a scoped package unescaped' {
            Invoke-Mcp -Command 'versions' | Should-Be 0
            $script:RegistryCalls | Should-ContainCollection 'https://registry.npmjs.org/@playwright/mcp'
            $script:RegistryCalls | Should-ContainCollection 'https://registry.npmjs.org/@modelcontextprotocol/server-sequential-thinking'
            $script:RegistryCalls | Should-ContainCollection 'https://pypi.org/pypi/mcp-server-fetch/json'
            $script:RegistryCalls | Should-ContainCollection 'https://pypi.org/pypi/mcp-server-git/json'
            $script:RegistryCalls.Count | Should-Be 7
        }

        It 'says unknown when the registry answers with no concrete version: <Body>' -ForEach @(
            @{ Body = '{"dist-tags":{"latest":"latest"}}' }
            @{ Body = '{"dist-tags":{"next":"1.0.0"}}' }
            @{ Body = '{"dist-tags":{"latest":"1.0 0"}}' }
            @{ Body = '{"dist-tags":{"latest":1}}' }
            @{ Body = '[]' }
        ) {
            $script:Registry['https://registry.npmjs.org/@playwright/mcp'] = $Body
            Invoke-Mcp -Command 'versions' | Should-Be 0
            $script:Out | Should-ContainCollection 'unknown  playwright 0.0.86 (registry unreachable)'
        }

        It 'says no pin for a command that runs no resolver' {
            $script:LocalText = '[ { "name": "tool", "command": ["node", "C:/tools/server.js"] } ]'
            Invoke-Mcp -Command 'versions' | Should-Be 0
            $script:Out[-1] | Should-Be 'no pin   tool (command)'
        }
    }

    Describe 'repin' {
        BeforeEach {
            $script:CatalogueBefore = [System.IO.File]::ReadAllBytes($script:Catalogue)
            $script:DeclaredBefore = [System.IO.File]::ReadAllBytes($script:Declared)
            function script:Assert-Unchanged {
                [Convert]::ToHexString([System.IO.File]::ReadAllBytes($script:Catalogue)) | Should-Be ([Convert]::ToHexString($script:CatalogueBefore))
                [Convert]::ToHexString([System.IO.File]::ReadAllBytes($script:Declared)) | Should-Be ([Convert]::ToHexString($script:DeclaredBefore))
                Test-Path -LiteralPath "$script:Declared.new" | Should-BeFalse
            }
        }

        It '-DryRun shows the change and changes nothing' {
            Invoke-Mcp -Command 'repin' -Argument @('playwright') -DryRun | Should-Be 0
            $script:Out | Should-ContainCollection 'Would repin:'
            $script:Out | Should-ContainCollection '  playwright 0.0.86 -> 0.0.90'
            $script:Out | Should-ContainCollection 'info:Dry run: nothing was changed.'
            Assert-Unchanged
        }

        It 'rewrites one pin, in the canonical LF bytes, and re-renders the policy' {
            $before = [System.IO.File]::ReadAllText($script:Catalogue)
            Invoke-Mcp -Command 'repin' -Argument @('playwright') | Should-Be 0
            $after = [System.IO.File]::ReadAllBytes($script:Catalogue)
            $expected = [System.Text.UTF8Encoding]::new($false).GetBytes($before.Replace('"@playwright/mcp@0.0.86"', '"@playwright/mcp@0.0.90"'))
            [Convert]::ToHexString($after) | Should-Be ([Convert]::ToHexString($expected)) -Because 'exactly one argument changes; key order, spacing and LF stay'
            ($after -contains [byte]13) | Should-BeFalse -Because 'the catalogue is LF only'
            [System.IO.File]::ReadAllText($script:Declared) | Should-Be (Get-TestRender -Path $script:Catalogue)
            $script:Out | Should-ContainCollection 'Make the same change in setup-dev-mac (mcp/catalogue.json) and setup-dev-linux-wsl (mcp/catalogue.json):'
            $script:Out | Should-ContainCollection '  playwright 0.0.86 -> 0.0.90'
            $script:Out[-1] | Should-Be 'Next: commit, then pwsh -File script\mcp.ps1 policy apply && pwsh -File script\mcp.ps1 install playwright'
        }

        It 'keeps the scope of a scoped package' {
            $script:Registry['https://registry.npmjs.org/@upstash/context7-mcp'] = '{"dist-tags":{"latest":"4.10.0"}}'
            Invoke-Mcp -Command 'repin' -Argument @('context7') | Should-Be 0
            [System.IO.File]::ReadAllText($script:Catalogue) | Should-BeLikeString '*"command": `["npx", "-y", "@upstash/context7-mcp@4.10.0"`]*'
        }

        It 'names every repinned server on one Next line' {
            Invoke-Mcp -Command 'repin' -Argument @('playwright', 'fetch') | Should-Be 0
            @($script:Out | Where-Object { $_ -like 'Next:*' }) | Should-BeCollection @('Next: commit, then pwsh -File script\mcp.ps1 policy apply && pwsh -File script\mcp.ps1 install playwright fetch')
        }

        It 'says so, and changes nothing, when the pin is already current' {
            Invoke-Mcp -Command 'repin' -Argument @('context7') | Should-Be 0
            $script:Out | Should-ContainCollection 'info:context7 is already at 4.9.1.'
            $script:Out | Should-ContainCollection 'info:Nothing to repin.'
            Assert-Unchanged
        }

        It 'refuses <Name>' -ForEach @(
            @{ Name = 'chrome-devtools'; Message = "chrome-devtools's pin follows its plugin" }
            @{ Name = 'atlassian'; Message = 'atlassian has no version to pin' }
            @{ Name = 'nonesuch'; Message = 'Unknown MCP server: nonesuch' }
            @{ Name = 'git'; Message = 'git: the pypi registry could not be reached; nothing was changed.' }
        ) {
            Invoke-Mcp -Command 'repin' -Argument @($Name) | Should-Be 1
            $script:Out | Should-ContainCollection "warn:$Message"
            Assert-Unchanged
        }

        It 'refuses a machine-local entry, naming the local file' {
            $script:LocalText = '[ { "name": "mine", "command": ["uvx", "tool@1.0"] } ]'
            Invoke-Mcp -Command 'repin' -Argument @('mine') | Should-Be 1
            $script:Out | Should-ContainCollection "warn:mine is machine-local; edit $script:LocalPath"
            Assert-Unchanged
        }

        It '-All covers the catalogue npx and uvx entries, and leaves an unreachable one as it is' {
            $script:LocalText = '[ { "name": "mine", "command": ["uvx", "tool@1.0"] } ]'
            Invoke-Mcp -Command 'repin' -All -DryRun | Should-Be 0
            $script:Out | Should-ContainCollection '  fetch 2026.11.27 -> 2026.12.1'
            $script:Out | Should-ContainCollection '  playwright 0.0.86 -> 0.0.90'
            $script:Out | Should-ContainCollection 'warn:git: registry unreachable; left as it is.'
            ($script:Out -join "`n") | Should-NotBeLikeString '*chrome-devtools*'
            ($script:RegistryCalls -contains 'https://pypi.org/pypi/tool/json') | Should-BeFalse
            Assert-Unchanged
        }

        It 'restores both files byte for byte when the result fails validation' {
            Mock -ModuleName McpCommand Test-McpDeclaredFile { @('the render is wrong') }
            Invoke-Mcp -Command 'repin' -Argument @('playwright') | Should-Be 1
            ($script:Out -join "`n") | Should-BeLikeString '*the render is wrong*Both mcp\catalogue.json and mcp\managed-settings.json were restored; nothing was changed.*'
            Assert-Unchanged
        }

        It 'restores both files when the second pin fails after the first was written' {
            # The first pin is written (by hand here: Pester 6 has no fall-through to the real
            # command), then the second fails.
            Mock -ModuleName McpCommand Set-McpCatalogueVersion {
                if ($Name -eq 'fetch') { throw 'disk full' }
                $text = [System.IO.File]::ReadAllText($Path).Replace('"@playwright/mcp@0.0.86"', "`"@playwright/mcp@$Version`"")
                [System.IO.File]::WriteAllText($Path, $text, [System.Text.UTF8Encoding]::new($false))
            }
            Invoke-Mcp -Command 'repin' -Argument @('playwright', 'fetch') | Should-Be 1
            ($script:Out -join "`n") | Should-BeLikeString '*Could not repin fetch: disk full*were restored; nothing was changed.*'
            Assert-Unchanged
        }

        It 'restores both files when the render cannot be written' {
            Mock -ModuleName McpCommand ConvertTo-McpPolicyText { throw 'render failed' }
            Invoke-Mcp -Command 'repin' -Argument @('playwright') | Should-Be 1
            ($script:Out -join "`n") | Should-BeLikeString '*render failed*were restored*'
            Assert-Unchanged
        }

        It 'keeps and names the backup when the restore itself fails' {
            Mock -ModuleName McpCommand Test-McpDeclaredFile { @('the render is wrong') }
            # A directory where the restore copy goes makes the restore itself fail.
            $null = New-Item -ItemType Directory -Path "$script:Catalogue.restore"
            Invoke-Mcp -Command 'repin' -Argument @('playwright') | Should-Be 1
            Remove-Item -LiteralPath "$script:Catalogue.restore" -Recurse -Force
            $text = $script:Out -join "`n"
            $text | Should-NotBeLikeString '*were restored*'
            $match = [regex]::Match($text, 'could not be restored; the originals are in (.+?) \(copy both back into mcp\\ by hand\)')
            $match.Success | Should-BeTrue -Because $text
            $backup = $match.Groups[1].Value
            [Convert]::ToHexString([System.IO.File]::ReadAllBytes((Join-Path $backup 'catalogue.json'))) | Should-Be ([Convert]::ToHexString($script:CatalogueBefore))
            [Convert]::ToHexString([System.IO.File]::ReadAllBytes((Join-Path $backup 'managed-settings.json'))) | Should-Be ([Convert]::ToHexString($script:DeclaredBefore))
            Remove-Item -LiteralPath $backup -Recurse -Force
        }

        It 'restores and removes the backup when the pipeline is stopped mid-repin, even when output then throws' {
            # A real stop, as Ctrl-C does it: repin runs in a runspace of its own (Pester mocks do
            # not reach it), blocks in the policy check after both files were rewritten, and is
            # stopped with PowerShell.Stop(). Writing output then throws, as it can while a
            # pipeline stops. The backup lives in a TEMP of its own here.
            $temp = Join-Path $script:Base 'temp'
            $null = New-Item -ItemType Directory -Path $temp
            $marker = Join-Path $script:Base 'blocked'
            $savedTemp = @{ TEMP = $env:TEMP; TMP = $env:TMP }
            $env:TEMP = $temp
            $env:TMP = $temp
            $body = {
                param($Module, $Catalogue, $Declared, $Marker)
                Import-Module $Module -Force
                & (Get-Module McpCommand) {
                    param($Catalogue, $Declared, $Marker)
                    $script:FixCatalogue = $Catalogue
                    $script:FixDeclared = $Declared
                    $script:FixMarker = $Marker
                    function script:Test-IsElevated { $false }
                    function script:Get-ClaudePolicyCataloguePath { $script:FixCatalogue }
                    function script:Get-ClaudePolicyDeclaredPath { $script:FixDeclared }
                    function script:Invoke-McpRegistry { param($Uri) [pscustomobject]@{ 'dist-tags' = [pscustomobject]@{ latest = '0.0.90' }; Uri = $Uri } }
                    function script:Test-McpDeclaredFile {
                        param($CataloguePath, $DeclaredPath)
                        [System.IO.File]::WriteAllText($script:FixMarker, "$CataloguePath $DeclaredPath")
                        Start-Sleep -Seconds 120
                    }
                    function script:Write-Warn { param($Message) throw [System.Management.Automation.PipelineStoppedException]::new($Message) }
                } $Catalogue $Declared $Marker
                Invoke-McpCommand -Command 'repin' -Argument @('playwright')
            }
            $ps = [powershell]::Create()
            try {
                $module = Join-Path (Join-Path (Join-Path $script:Root 'script') 'lib') 'McpCommand.psm1'
                $null = $ps.AddScript($body.ToString()).AddArgument($module).AddArgument($script:Catalogue).AddArgument($script:Declared).AddArgument($marker)
                $async = $ps.BeginInvoke()
                $deadline = [datetime]::UtcNow.AddSeconds(90)
                while (-not (Test-Path -LiteralPath $marker) -and -not $async.IsCompleted -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
                $errors = @($ps.Streams.Error | ForEach-Object { [string]$_ })
                Test-Path -LiteralPath $marker | Should-BeTrue -Because "repin must reach the policy check; errors: $($errors -join '; ')"
                [System.IO.File]::ReadAllText($script:Catalogue) | Should-BeLikeString '*@playwright/mcp@0.0.90*' -Because 'the pin was rewritten before the stop'
                $ps.Stop()
                [string]$ps.InvocationStateInfo.State | Should-Be 'Stopped'
            }
            finally {
                $ps.Dispose()
                $env:TEMP = $savedTemp.TEMP
                $env:TMP = $savedTemp.TMP
            }
            Assert-Unchanged
            @(Get-ChildItem -LiteralPath $temp -Force).Count | Should-Be 0 -Because 'the backup is removed before any output'
        }

        It 'leaves no backup behind when it succeeds or restores' {
            $temp = [System.IO.Path]::GetTempPath()
            $before = @(Get-ChildItem -LiteralPath $temp -Directory -Filter 'setup-dev-win-repin-*' -ErrorAction SilentlyContinue).Count
            Invoke-Mcp -Command 'repin' -Argument @('playwright') | Should-Be 0
            Mock -ModuleName McpCommand Test-McpDeclaredFile { @('the render is wrong') }
            Invoke-Mcp -Command 'repin' -Argument @('fetch') | Should-Be 1
            @(Get-ChildItem -LiteralPath $temp -Directory -Filter 'setup-dev-win-repin-*' -ErrorAction SilentlyContinue).Count | Should-Be $before
        }
    }

    Describe 'Test-McpDeclaredFile' {
        It 'passes the fixture and fails a render that is not the catalogue''s, or CRLF bytes' {
            @(InModuleScope McpCommand -ArgumentList $script:Catalogue, $script:Declared { param($C, $D) Test-McpDeclaredFile -CataloguePath $C -DeclaredPath $D }).Count | Should-Be 0
            Write-TestFile -Path $script:Declared -Text ([System.IO.File]::ReadAllText($script:Declared).Replace('"wslInheritsWindowsSettings": true', '"wslInheritsWindowsSettings": false'))
            @(InModuleScope McpCommand -ArgumentList $script:Catalogue, $script:Declared { param($C, $D) Test-McpDeclaredFile -CataloguePath $C -DeclaredPath $D }).Count | Should-BeGreaterThan 0
            Write-TestFile -Path $script:Declared -Text (Get-TestRender -Path $script:Catalogue)
            Write-TestFile -Path $script:Catalogue -Text ([System.IO.File]::ReadAllText($script:Catalogue).Replace("`n", "`r`n"))
            @(InModuleScope McpCommand -ArgumentList $script:Catalogue, $script:Declared { param($C, $D) Test-McpDeclaredFile -CataloguePath $C -DeclaredPath $D }) | Should-ContainCollection 'mcp\catalogue.json is not in the canonical formatting (one entry per line, LF, no BOM)'
        }
    }

    Describe 'policy' {
        It 'apply calls Install-ClaudePolicy once, without -Resume' {
            Invoke-Mcp -Command 'policy' -Argument @('apply') | Should-Be 0
            Should-Invoke -ModuleName McpCommand -CommandName Install-ClaudePolicy -Times 1 -Exactly -ParameterFilter { -not $Resume }
            Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ElevatedScript
        }

        It 'resume calls Install-ClaudePolicy -Resume' {
            Invoke-Mcp -Command 'policy' -Argument @('resume') | Should-Be 0
            Should-Invoke -ModuleName McpCommand -CommandName Install-ClaudePolicy -Times 1 -Exactly -ParameterFilter { $Resume }
        }

        It 'apply fails with the elevated exit code, or when Install-ClaudePolicy throws' {
            $script:InstallExit = 2
            Invoke-Mcp -Command 'policy' -Argument @('apply') | Should-Be 1
            ($script:Out -join "`n") | Should-BeLikeString '*not installed (exit 2)*elevated.log*'
            Mock -ModuleName McpCommand Install-ClaudePolicy { throw 'The Claude Code MCP policy is not suspended; nothing to resume.' }
            Invoke-Mcp -Command 'policy' -Argument @('resume') | Should-Be 1
            $script:Out | Should-ContainCollection 'warn:The Claude Code MCP policy is not suspended; nothing to resume.'
        }

        Context 'suspend' {
            It 'goes through the elevated script with -Suspend and nothing else' {
                Install-TestPolicy
                Invoke-Mcp -Command 'policy' -Argument @('suspend') | Should-Be 0
                Should-Invoke -ModuleName McpCommand -CommandName Invoke-ElevatedScript -Times 1 -Exactly -ParameterFilter {
                    $Name -eq 'Set-ClaudePolicy' -and @($ArgumentList).Count -eq 1 -and $ArgumentList[0] -ceq '-Suspend'
                }
                ($script:Out -join "`n") | Should-BeLikeString '*falls back to /etc/claude-code*'
                Should-NotInvoke -ModuleName McpCommand -CommandName Install-ClaudePolicy
            }

            It 'suspends a drop-in alone' {
                Write-TestFile -Path $script:DropIn -Text (Get-TestDropIn -Json $script:Good)
                Invoke-Mcp -Command 'policy' -Argument @('suspend') | Should-Be 0
                Should-Invoke -ModuleName McpCommand -CommandName Invoke-ElevatedScript -Times 1 -Exactly
            }

            It 'refuses, without elevating, when already suspended' {
                $null = New-Item -ItemType Directory -Path $script:Suspended -Force
                Write-TestFile -Path (Join-Path $script:Suspended 'managed-settings.json.20261202T101112Z') -Text '{}'
                Invoke-Mcp -Command 'policy' -Argument @('suspend') | Should-Be 1
                ($script:Out -join "`n") | Should-BeLikeString '*already suspended*SUSPENDED since 2026-12-02T10:11:12Z*'
                Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ElevatedScript
            }

            It 'refuses, without elevating, when nothing is installed' {
                Invoke-Mcp -Command 'policy' -Argument @('suspend') | Should-Be 1
                $script:Out | Should-ContainCollection 'warn:No Claude Code MCP policy is installed; nothing to suspend.'
                Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ElevatedScript
            }

            It 'fails with the elevated exit code' {
                Install-TestPolicy
                $script:ElevExit = 2
                Invoke-Mcp -Command 'policy' -Argument @('suspend') | Should-Be 1
                ($script:Out -join "`n") | Should-BeLikeString '*not suspended (exit 2)*'
            }
        }

        Context 'verify' {
            BeforeEach {
                $script:PolicyState = 'matches'
                Mock -ModuleName 'McpCommand/ClaudePolicy' Get-ClaudePolicyState { if ($script:PolicyState -eq 'throw') { throw 'declared file is broken' }; $script:PolicyState }
                Mock -ModuleName 'McpCommand/ClaudePolicy' Test-ClaudePolicySuspended { $script:PolicyState -eq 'suspended' }
                $script:Since = [datetime]::new(2026, 12, 2, 10, 11, 12, [System.DateTimeKind]::Utc)
                Mock -ModuleName 'McpCommand/ClaudePolicy' Get-ClaudePolicySuspendedSince { $script:Since }
                $script:Integrity = @()
                Mock -ModuleName 'McpCommand/ClaudePolicy' Get-ClaudePolicyIntegrityProblem { $script:Integrity }
                $script:DropInState = 'absent'
                Mock -ModuleName 'McpCommand/ClaudePolicy' Get-ClaudePolicyDropInState { $script:DropInState }
                $script:OtherDropIns = @()
                Mock -ModuleName 'McpCommand/ClaudePolicy' Get-ClaudePolicyOtherDropIn { $script:OtherDropIns }
                # The checks are ClaudePolicy's own functions, so the local file is mocked in there too.
                Mock -ModuleName 'McpCommand/ClaudePolicy' Read-ClaudePolicyLocal {
                    $render = if ($script:LocalText -and @($script:LocalProblems).Count -eq 0) { Get-TestDropIn -Json $script:LocalText } else { '' }
                    [pscustomobject]@{ Path = $script:LocalPath; Exists = [bool]$script:LocalText; Entries = @(); Problems = @($script:LocalProblems); DropInText = $render }
                }
            }

            It 'passes both checks when the policy matches and no drop-in is declared or installed' {
                Invoke-Mcp -Command 'policy' -Argument @('verify') | Should-Be 0
                $script:Out | Should-ContainCollection 'OK Claude Code managed policy'
                $script:Out | Should-ContainCollection 'OK Claude Code MCP drop-in'
                Should-NotInvoke -ModuleName McpCommand -CommandName Install-ClaudePolicy
                Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ElevatedScript
            }

            It 'fails while suspended with exactly the SUSPENDED line' {
                $script:PolicyState = 'suspended'
                Invoke-Mcp -Command 'policy' -Argument @('verify') | Should-Be 1
                $script:Out | Should-ContainCollection 'FAIL Claude Code managed policy: Claude Code MCP policy SUSPENDED since 2026-12-02T10:11:12Z; run pwsh -File script\mcp.ps1 policy resume'
            }

            It 'fails the managed check with the reason when it is <State>' -ForEach @(
                @{ State = 'absent'; Reason = 'not installed; run pwsh -File script\mcp.ps1 policy apply.' }
                @{ State = 'differs'; Reason = 'differs from mcp\managed-settings.json; run pwsh -File script\mcp.ps1 policy apply.' }
                @{ State = 'unreadable'; Reason = 'cannot be read or is not valid JSON; Claude Code may not start or may run without the policy; run pwsh -File script\mcp.ps1 policy apply.' }
                @{ State = 'throw'; Reason = 'declared file is broken' }
            ) {
                $script:PolicyState = $State
                Invoke-Mcp -Command 'policy' -Argument @('verify') | Should-Be 1
                $script:Out | Should-ContainCollection "FAIL Claude Code managed policy: $Reason"
            }

            It 'fails the managed check on a writable policy directory, naming it' {
                $script:Integrity = @('C:\Program Files\ClaudeCode grants write access to Everyone (S-1-1-0); only SYSTEM, Administrators and TrustedInstaller may write there')
                Invoke-Mcp -Command 'policy' -Argument @('verify') | Should-Be 1
                $script:Out | Should-ContainCollection 'FAIL Claude Code managed policy: C:\Program Files\ClaudeCode grants write access to Everyone (S-1-1-0); only SYSTEM, Administrators and TrustedInstaller may write there.'
            }

            It 'fails the drop-in check when it is <State>' -ForEach @(
                @{ State = 'absent'; Local = $true; Like = '*50-local.json is not installed (*mcp-local.json declares machine-local servers)*' }
                @{ State = 'differs'; Local = $true; Like = '*50-local.json differs from the render of *mcp-local.json*' }
                @{ State = 'stale'; Local = $false; Like = '*50-local.json is installed but no local file declares it*' }
            ) {
                if ($Local) { $script:LocalText = $script:Good }
                $script:DropInState = $State
                Invoke-Mcp -Command 'policy' -Argument @('verify') | Should-Be 1
                @($script:Out | Where-Object { $_ -like 'FAIL Claude Code MCP drop-in: *' }) | Should-BeLikeString $Like
            }

            It 'fails the drop-in check on a refused local file, and on a foreign drop-in even while suspended' {
                $script:LocalText = $script:Good
                $script:LocalProblems = @('grants write access to Everyone (S-1-1-0)')
                Invoke-Mcp -Command 'policy' -Argument @('verify') | Should-Be 1
                @($script:Out | Where-Object { $_ -like 'FAIL Claude Code MCP drop-in: *' }) | Should-BeLikeString '*is refused (grants write access to Everyone (S-1-1-0))*'
                $script:PolicyState = 'suspended'
                $script:OtherDropIns = @('10-other.json')
                $script:Out.Clear()
                Invoke-Mcp -Command 'policy' -Argument @('verify') | Should-Be 1
                @($script:Out | Where-Object { $_ -like 'FAIL Claude Code MCP drop-in: *' }) | Should-BeLikeString '*unexpected drop-ins in *: 10-other.json; each can widen the allowlist*'
            }
        }

        Context 'diff' {
            BeforeEach {
                $script:PolicyState = 'absent'
                Mock -ModuleName McpCommand Get-ClaudePolicyState { $script:PolicyState }
            }

            It 'shows the declared policy when none is installed, and never elevates' {
                Invoke-Mcp -Command 'policy' -Argument @('diff') | Should-Be 0
                $script:Out | Should-ContainCollection "warn:No policy is installed at $script:Target."
                $script:Out | Should-ContainCollection '  "allowManagedMcpServersOnly": true,'
                Should-NotInvoke -ModuleName McpCommand -CommandName Install-ClaudePolicy
                Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-ElevatedScript
            }

            It 'says when the installed policy matches' {
                Install-TestPolicy
                $script:PolicyState = 'matches'
                Invoke-Mcp -Command 'policy' -Argument @('diff') | Should-Be 0
                $script:Out | Should-ContainCollection 'ok:Installed policy matches the declared policy.'
            }

            It 'shows a line diff, - installed and + declared' {
                Install-TestPolicy
                $script:PolicyState = 'differs'
                Write-TestFile -Path $script:Target -Text ([System.IO.File]::ReadAllText($script:Declared).Replace('"@playwright/mcp@0.0.86"', '"@playwright/mcp@0.0.1"'))
                Invoke-Mcp -Command 'policy' -Argument @('diff') | Should-Be 0
                $script:Out | Should-ContainCollection 'info:The installed policy differs from the declared policy (- installed, + declared).'
                $script:Out | Should-ContainCollection '-    { "serverCommand": ["npx", "-y", "@playwright/mcp@0.0.1"] },'
                $script:Out | Should-ContainCollection '+    { "serverCommand": ["npx", "-y", "@playwright/mcp@0.0.86"] },'
            }

            It 'reports the suspension, the drop-in against the local file, and foreign drop-ins' {
                $script:PolicyState = 'suspended'
                $null = New-Item -ItemType Directory -Path $script:Suspended -Force
                Write-TestFile -Path (Join-Path $script:Suspended 'managed-settings.json.20261202T101112Z') -Text '{}'
                $script:LocalText = $script:Good
                Write-TestFile -Path $script:DropIn -Text (Get-TestDropIn -Json '[ { "name": "bi-toolbox", "url": "http://127.0.0.1:6000/mcp" } ]')
                Write-TestFile -Path (Join-Path (Split-Path -Parent $script:DropIn) '60-other.json') -Text '{}'
                Invoke-Mcp -Command 'policy' -Argument @('diff') | Should-Be 0
                $script:Out | Should-ContainCollection 'warn:Claude Code MCP policy SUSPENDED since 2026-12-02T10:11:12Z; run pwsh -File script\mcp.ps1 policy resume'
                $script:Out | Should-ContainCollection 'info:The installed drop-in differs from the local file (- installed, + declared).'
                $script:Out | Should-ContainCollection '-    { "serverUrl": "http://127.0.0.1:6000/mcp" }'
                $script:Out | Should-ContainCollection '+    { "serverUrl": "http://127.0.0.1:5055/mcp" }'
                ($script:Out -join "`n") | Should-BeLikeString '*Other drop-ins in * also widen the policy: 60-other.json*'
            }

            It 'names a drop-in no local file declares' {
                Write-TestFile -Path $script:DropIn -Text (Get-TestDropIn -Json $script:Good)
                Invoke-Mcp -Command 'policy' -Argument @('diff') | Should-Be 0
                $script:Out | Should-ContainCollection "info:The drop-in $script:DropIn is installed but no local file declares it ($script:LocalPath)."
            }
        }
    }

    Describe 'the script and its overrides' {
        It 'script\mcp.ps1 is a thin wrapper with -All and -DryRun that does not run when SETUP_DEV_WIN_NO_MAIN is 1' {
            $path = Join-Path (Join-Path $script:Root 'script') 'mcp.ps1'
            $parameters = @((Get-Command -Name $path).Parameters.Keys)
            foreach ($name in 'Command', 'Argument', 'All', 'DryRun') { $parameters | Should-ContainCollection $name }
            $text = [System.IO.File]::ReadAllText($path)
            $text | Should-BeLikeString "*if (`$env:SETUP_DEV_WIN_NO_MAIN -ne '1') {*exit (Invoke-McpCommand -Command `$Command -Argument `$Argument -All:`$All -DryRun:`$DryRun)*"
        }

        It 'only the mcp command reads SETUP_DEV_WIN_CLAUDE_CONFIG; verify and hardening-check never do' {
            $readers = @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'script') -Recurse -File -Include '*.ps1', '*.psm1' |
                    Where-Object { [System.IO.File]::ReadAllText($_.FullName).Contains('SETUP_DEV_WIN_CLAUDE_CONFIG') } |
                    ForEach-Object Name)
            $readers | Should-BeCollection @('McpCommand.psm1')
        }

        It 'verify.ps1 and policy verify share one implementation of the policy checks' {
            $lib = Join-Path (Join-Path $script:Root 'script') 'lib'
            foreach ($caller in @((Join-Path $lib 'McpCommand.psm1'), (Join-Path (Join-Path (Join-Path $script:Root 'script') 'stages') 'Verify.psm1'))) {
                $text = [System.IO.File]::ReadAllText($caller)
                $text | Should-BeLikeString '*Get-ClaudePolicyManagedProblem -Hint *'
                $text | Should-BeLikeString '*Get-ClaudePolicyDropInProblem -Hint *'
            }
            # The reasons themselves are written once, in ClaudePolicy.psm1.
            foreach ($reason in 'each can widen the allowlist, so review', 'not installed; run $Hint', 'differs from mcp\managed-settings.json; run $Hint', 'differs from the render of') {
                $writers = @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'script') -Recurse -File -Include '*.ps1', '*.psm1' |
                        Where-Object { [System.IO.File]::ReadAllText($_.FullName).Contains($reason) } |
                        ForEach-Object Name)
                $writers | Should-BeCollection @('ClaudePolicy.psm1') -Because $reason
            }
        }

        It 'the real mcp\ files are untouched by these tests' {
            @((Get-TestHash -Path $script:RealCatalogue), (Get-TestHash -Path $script:RealDeclared)) | Should-BeCollection $script:RealHashes
        }
    }
}

# The real Invoke-ClaudeCli and Invoke-McpRegistry, outside the Describe above that mocks them.
Describe 'the external calls' {
    It 'Invoke-ClaudeCli passes each argument as one element to claude.exe' {
        Mock -ModuleName McpCommand Get-ClaudeCliPath { 'C:\Users\me\.local\bin\claude.exe' }
        Mock -ModuleName McpCommand Invoke-Native { $script:Native = @{ FilePath = $FilePath; ArgumentList = @($ArgumentList) }; [pscustomobject]@{ ExitCode = 0; Output = @() } }
        InModuleScope McpCommand { Invoke-ClaudeCli -Argument @('mcp', 'add', '-s', 'user', 'spaced', '--', 'node', 'C:/My Projects/s.js') }
        $script:Native.FilePath | Should-Be 'C:\Users\me\.local\bin\claude.exe'
        $script:Native.ArgumentList | Should-BeCollection @('mcp', 'add', '-s', 'user', 'spaced', '--', 'node', 'C:/My Projects/s.js')
    }

    It 'Invoke-ClaudeCli refuses a missing claude and a .cmd shim' {
        Mock -ModuleName McpCommand Invoke-Native { throw 'must not run' }
        Mock -ModuleName McpCommand Get-ClaudeCliPath { '' }
        { InModuleScope McpCommand { Invoke-ClaudeCli -Argument @('mcp', 'list') } } | Should-Throw -ExceptionMessage 'The claude CLI is not installed*'
        Mock -ModuleName McpCommand Get-ClaudeCliPath { 'C:\npm\claude.cmd' }
        { InModuleScope McpCommand { Invoke-ClaudeCli -Argument @('mcp', 'list') } } | Should-Throw -ExceptionMessage '*not an .exe*'
        Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-Native
    }

    It 'Invoke-McpRegistry is one GET with connection and operation timeouts' {
        Mock -ModuleName McpCommand Invoke-RestMethod { $script:Rest = @{ Uri = [string]$PesterBoundParameters['Uri']; Connect = [int]$PesterBoundParameters['ConnectionTimeoutSeconds']; Operation = [int]$PesterBoundParameters['OperationTimeoutSeconds'] }; [pscustomobject]@{ ok = $true } }
        $answer = InModuleScope McpCommand { Invoke-McpRegistry -Uri 'https://registry.npmjs.org/@playwright/mcp' }
        $answer.ok | Should-BeTrue
        $script:Rest.Uri | Should-Be 'https://registry.npmjs.org/@playwright/mcp'
        $script:Rest.Connect | Should-BeGreaterThan 0
        $script:Rest.Operation | Should-BeGreaterThan 0
    }

    It 'never asks a registry about a package name that is not plain' {
        Mock -ModuleName McpCommand Invoke-McpRegistry { throw 'must not be asked' }
        $answer = InModuleScope McpCommand { Get-McpLatestRelease -Registry 'npm' -Package 'evil/../x?y=1' }
        $answer | Should-Be ''
        Should-NotInvoke -ModuleName McpCommand -CommandName Invoke-McpRegistry
    }
}
