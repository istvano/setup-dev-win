Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The named MCP catalogue: mcp\catalogue.json, its rules and its renders. The committed files
# are read, never written; Set-McpCatalogueVersion runs on a copy in TestDrive.
BeforeDiscovery {
    . (Join-Path $PSScriptRoot 'McpCases.ps1')
    $script:RefusedCases = Get-McpRefusedCase
    $script:AcceptedCases = Get-McpAcceptedCase
}

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/McpCatalogue.psm1') -Force
    $script:CataloguePath = Join-Path (Join-Path $script:Root 'mcp') 'catalogue.json'
    $script:PolicyPath = Join-Path (Join-Path $script:Root 'mcp') 'managed-settings.json'
    $script:Names = @(
        'context7', 'fetch', 'git', 'sequential-thinking', 'atlassian', 'slack', 'context7-remote',
        'context7-plugin', 'chrome-devtools', 'playwright', 'github', 'gmail', 'google-calendar',
        'google-drive', 'google-docs', 'google-sheets', 'google-slides', 'excalidraw', 'claude-docs')
    $script:FlagRule = 'is not allowed before the package spec; only -y, --yes, -q, --quiet and pinned --package/-p/--from are'

    # The helpers below write their results to the pipeline, so a single result arrives as a
    # scalar: every call site wraps them in @().
    function script:Read-TestCatalogue {
        # The entries of a JSON text, read through the real reader.
        param([Parameter(Mandatory)][string]$Json)
        $path = Join-Path $TestDrive "catalogue-$([guid]::NewGuid().ToString('N')).json"
        [System.IO.File]::WriteAllText($path, $Json)
        @(Read-McpCatalogue -Path $path)
    }
    function script:Get-JsonProblem {
        param([Parameter(Mandatory)][string]$Json, [switch]$Local, [string[]]$Reserved = @())
        @(Test-McpCatalogue -Entries (Read-TestCatalogue -Json $Json) -Local:$Local -ReservedNames $Reserved)
    }
    function script:Get-ValueProblem {
        # One entry carrying the value under test, under the catalogue's or the local rules.
        param([Parameter(Mandatory)][string]$Kind, [AllowNull()][AllowEmptyString()]$Value, [switch]$Local)
        if ($Local) {
            $entry = [ordered]@{ name = 'mine' }
            $entry[$Kind] = $Value
            return @(Test-McpCatalogue -Entries @($entry) -Local -ReservedNames @('foo'))
        }
        $entry = [ordered]@{ name = 'foo'; source = 'user' }
        $entry[$Kind] = $Value
        @(Test-McpCatalogue -Entries @($entry))
    }
    # A fixture catalogue with fixed pins, in the canonical formatting: repinning the real
    # catalogue must never break a test.
    $fixtureLines = @(
        '['
        '  { "name": "scoped", "source": "user", "command": ["npx", "-y", "@scope/tool@1.2.3"] },'
        '  { "name": "pypi", "source": "user", "command": ["uvx", "server-fetch@2026.1.1"] },'
        '  { "name": "plain", "source": "plugin", "command": ["npx", "tool-mcp@0.4.0"] },'
        '  { "name": "remote", "source": "connector", "url": "https://mcp.example.com/mcp" }'
        ']'
    )
    $script:FixtureText = ($fixtureLines -join "`n") + "`n"
    function script:New-FixtureCatalogue {
        # The fixture in a directory of its own in TestDrive; returns its path.
        $path = Join-Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) 'catalogue.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) | Out-Null
        [System.IO.File]::WriteAllText($path, $script:FixtureText)
        $path
    }
}

Describe 'the committed catalogue' {
    It 'is LF and ASCII, with a trailing newline' {
        $bytes = [System.IO.File]::ReadAllBytes($script:CataloguePath)
        @($bytes | Where-Object { $_ -eq 13 -or $_ -gt 127 }).Count | Should-Be 0
        [int]$bytes[-1] | Should-Be 10
    }

    It 'is byte for byte its canonical text' {
        $text = [System.IO.File]::ReadAllText($script:CataloguePath)
        $canonical = ConvertTo-McpCatalogueText -Entries @(Read-McpCatalogue -Path $script:CataloguePath)
        $canonical | Should-Be $text
        ($canonical -ceq $text) | Should-BeTrue
    }

    It 'names the 19 servers, in order' {
        @(Read-McpCatalogue -Path $script:CataloguePath | ForEach-Object { $_.name }) | Should-BeCollection $script:Names
    }

    It 'has no problems' {
        $problems = @(Test-McpCatalogue -Entries @(Read-McpCatalogue -Path $script:CataloguePath))
        ($problems -join '; ') | Should-Be ''
    }

    It 'renders the committed managed-settings.json byte for byte' {
        $rendered = ConvertTo-McpPolicyText -Entries @(Read-McpCatalogue -Path $script:CataloguePath)
        $committed = [System.IO.File]::ReadAllText($script:PolicyPath)
        $rendered | Should-Be $committed
        ($rendered -ceq $committed) | Should-BeTrue
    }

    It 'renders wslInheritsWindowsSettings as the last key' {
        $rendered = ConvertTo-McpPolicyText -Entries @(Read-McpCatalogue -Path $script:CataloguePath)
        $rendered.EndsWith("  `"deniedMcpServers`": [],`n  `"wslInheritsWindowsSettings`": true`n}`n", [System.StringComparison]::Ordinal) | Should-BeTrue
        $rendered.StartsWith("{`n  `"allowManagedMcpServersOnly`": false,`n  `"allowedMcpServers`": [`n", [System.StringComparison]::Ordinal) | Should-BeTrue
    }
}

Describe 'Read-McpCatalogue' {
    It 'returns one object per entry, keys in file order' {
        $entries = @(Read-TestCatalogue -Json '[{"url": "https://a.example/mcp", "name": "a", "source": "user"}, {"name": "b", "source": "plugin", "command": ["npx", "-y", "b@1.0.0"]}]')
        $entries.Count | Should-Be 2
        $entries[0] | Should-HaveType ([System.Management.Automation.PSCustomObject])
        @($entries[0].PSObject.Properties.Name) | Should-BeCollection @('url', 'name', 'source')
        @($entries[1].command) | Should-BeCollection @('npx', '-y', 'b@1.0.0')
    }

    It 'keeps a string that looks like a date a string' {
        $entries = @(Read-TestCatalogue -Json '[{"name": "a", "source": "user", "command": ["server", "2026-12-02T10:00:00"]}]')
        $entries[0].command[1] | Should-HaveType ([string])
        $entries[0].command[1] | Should-Be '2026-12-02T10:00:00'
    }

    It 'keeps a key whose case differs, for the validator to refuse' {
        $problems = @(Get-JsonProblem -Json '[{"Name": "a", "source": "user", "url": "https://a.example/mcp"}]')
        ($problems -join '; ') | Should-BeLikeString '*keys must be exactly*Name*'
    }

    It 'throws on <Name>' -ForEach @(
        @{ Name = 'a JSON object'; Text = '{"name": "a"}'; Message = '*must be a JSON list*' }
        @{ Name = 'invalid JSON'; Text = '[{"name": '; Message = '*not valid JSON*' }
        @{ Name = 'an empty file'; Text = ''; Message = '*empty*' }
        @{ Name = 'a string'; Text = '"a"'; Message = '*must be a JSON list*' }
    ) {
        $path = Join-Path $TestDrive "bad-$([guid]::NewGuid().ToString('N')).json"
        [System.IO.File]::WriteAllText($path, $Text)
        { Read-McpCatalogue -Path $path } | Should-Throw -ExceptionMessage $Message
    }

    It 'throws on a missing file' {
        { Read-McpCatalogue -Path (Join-Path $TestDrive 'absent.json') } | Should-Throw -ExceptionMessage '*missing*'
    }
}

Describe 'Test-McpCatalogue' {
    It 'accepts a well-formed catalogue, so each refusal below has its own reason' {
        $json = '[{"name": "foo", "source": "user", "command": ["npx", "-y", "foo@1.0.0"]}, {"name": "bar", "source": "connector", "url": "https://bar.example/mcp"}]'
        (Get-JsonProblem -Json $json) -join '; ' | Should-Be ''
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a duplicate name'; Reason = 'duplicate name "foo"'; Json = '[{"name": "foo", "source": "user", "url": "https://a.example/mcp"}, {"name": "foo", "source": "user", "url": "https://b.example/mcp"}]' }
        @{ Name = 'Bad_Name'; Reason = 'name "Bad_Name" must match'; Json = '[{"name": "Bad_Name", "source": "user", "url": "https://a.example/mcp"}]' }
        @{ Name = 'a name with a trailing newline'; Reason = 'name "foo\n" must match'; Json = '[{"name": "foo\n", "source": "user", "url": "https://a.example/mcp"}]' }
        @{ Name = 'a name starting with a hyphen'; Reason = 'must match'; Json = '[{"name": "-foo", "source": "user", "url": "https://a.example/mcp"}]' }
        @{ Name = 'a name that is a list'; Reason = 'must match'; Json = '[{"name": ["foo"], "source": "user", "url": "https://a.example/mcp"}]' }
        @{ Name = 'source cli'; Reason = 'source "cli" must be one of user, plugin, connector, project'; Json = '[{"name": "foo", "source": "cli", "command": ["npx", "-y", "foo@1.0.0"]}]' }
        @{ Name = 'a missing source'; Reason = 'keys must be exactly'; Json = '[{"name": "foo", "command": ["npx", "-y", "foo@1.0.0"]}]' }
        @{ Name = 'a connector with a command'; Reason = 'a connector must have a url, not a command'; Json = '[{"name": "foo", "source": "connector", "command": ["npx", "-y", "foo@1.0.0"]}]' }
        @{ Name = 'both command and url'; Reason = 'keys must be exactly'; Json = '[{"name": "foo", "source": "user", "url": "https://a.example/mcp", "command": ["npx", "-y", "foo@1.0.0"]}]' }
        @{ Name = 'neither command nor url'; Reason = 'keys must be exactly'; Json = '[{"name": "foo", "source": "user"}]' }
        @{ Name = 'an unknown extra key'; Reason = 'keys must be exactly'; Json = '[{"name": "foo", "source": "user", "command": ["npx", "-y", "foo@1.0.0"], "env": {}}]' }
        @{ Name = 'an entry that is not an object'; Reason = 'each entry must be an object'; Json = '["foo"]' }
        @{ Name = 'an @latest spec'; Reason = 'is unpinned'; Json = '[{"name": "foo", "source": "user", "command": ["npx", "-y", "foo@latest"]}]' }
        @{ Name = 'a * URL'; Reason = 'wildcard'; Json = '[{"name": "foo", "source": "user", "url": "https://*.example.com/*"}]' }
        @{ Name = 'an http URL'; Reason = 'must start with https://'; Json = '[{"name": "foo", "source": "user", "url": "http://mcp.example.com/mcp"}]' }
        @{ Name = 'a loopback http URL (the catalogue is https only)'; Reason = 'must start with https://'; Json = '[{"name": "foo", "source": "user", "url": "http://127.0.0.1:5055/mcp"}]' }
    ) {
        $problems = @(Get-JsonProblem -Json $Json)
        $problems.Count | Should-BeGreaterThan 0
        ($problems -join '; ') | Should-BeLikeString "*$Reason*"
    }

    It 'refuses <Name> (<Kind>), as the catalogue' -ForEach $script:RefusedCases {
        $problems = @(Get-ValueProblem -Kind $Kind -Value $Value)
        $problems.Count | Should-BeGreaterThan 0
        ($problems -join '; ') | Should-BeLikeString "*$Reason*"
    }

    It 'refuses <Name> (<Kind>), as the local file' -ForEach $script:RefusedCases {
        $problems = @(Get-ValueProblem -Kind $Kind -Value $Value -Local)
        $problems.Count | Should-BeGreaterThan 0
        ($problems -join '; ') | Should-BeLikeString "*$Reason*"
    }

    It 'accepts <Name> (<Kind>), as the catalogue and as the local file' -ForEach $script:AcceptedCases {
        (Get-ValueProblem -Kind $Kind -Value $Value) -join '; ' | Should-Be ''
        (Get-ValueProblem -Kind $Kind -Value $Value -Local) -join '; ' | Should-Be ''
    }

    It 'names a resolver flag in the same words as setup-dev-mac and setup-dev-linux-wsl' {
        $problems = @(Get-ValueProblem -Kind 'command' -Value @('npx', '--registry', 'https://evil.example', 'foo@1.0.0'))
        $problems | Should-BeCollection @("foo: npx flag --registry $script:FlagRule")
    }

    It 'labels a problem with the entry index when the name is unusable' {
        $problems = @(Get-JsonProblem -Json '[{"name": "Bad", "source": "cli", "url": "https://a.example/mcp"}]')
        $problems | Should-BeCollection @(
            'entry 0: name "Bad" must match ^[a-z0-9][a-z0-9-]*$'
            'entry 0: source "cli" must be one of user, plugin, connector, project')
    }

    It 'accepts an empty catalogue' {
        @(Test-McpCatalogue -Entries @()).Count | Should-Be 0
    }
}

Describe 'Test-McpCatalogue -Local' {
    It 'accepts an entry without a source' {
        (Get-JsonProblem -Local -Json '[{"name": "mine", "command": ["uvx", "tool@1.0.0"]}]') -join '; ' | Should-Be ''
    }

    It 'accepts a loopback http URL with a port: <_>' -ForEach @('http://127.0.0.1:5055/mcp', 'http://localhost:8080/mcp', 'http://[::1]:5055/mcp') {
        (Get-ValueProblem -Kind 'url' -Value $_ -Local) -join '; ' | Should-Be ''
    }

    It 'refuses a loopback http URL without a port: <_>' -ForEach @('http://127.0.0.1/mcp', 'http://localhost/mcp', 'http://[::1]/mcp') {
        (Get-ValueProblem -Kind 'url' -Value $_ -Local) -join '; ' | Should-BeLikeString '*a loopback http url needs an explicit numeric port*'
    }

    It 'refuses plaintext http to any other host' {
        (Get-ValueProblem -Kind 'url' -Value 'http://mcp.example.com:8080/mcp' -Local) -join '; ' | Should-BeLikeString '*plaintext http is only acceptable on loopback*'
    }

    It 'refuses a name the catalogue already has' {
        $problems = @(Get-JsonProblem -Local -Json '[{"name": "fetch", "command": ["uvx", "tool@1.0.0"]}]' -Reserved @('fetch', 'git'))
        $problems | Should-BeCollection @('fetch: name "fetch" is already in the catalogue')
    }

    It 'refuses a source that is not one of the four' {
        (Get-JsonProblem -Local -Json '[{"name": "mine", "source": "cli", "command": ["uvx", "tool@1.0.0"]}]') -join '; ' | Should-BeLikeString '*source "cli" must be one of*'
    }
}

Describe 'ConvertTo-McpPolicyText and ConvertTo-McpDropInText' {
    It 'renders an empty policy as setup-dev-mac does, plus the WSL key' {
        ConvertTo-McpPolicyText -Entries @() | Should-Be "{`n  `"allowManagedMcpServersOnly`": false,`n  `"allowedMcpServers`": [],`n  `"deniedMcpServers`": [],`n  `"wslInheritsWindowsSettings`": true`n}`n"
    }

    It 'renders a drop-in, one line per entry in the policy line format' {
        $entries = @(Read-TestCatalogue -Json '[{"name": "a", "url": "http://127.0.0.1:5055/mcp"}, {"name": "b", "command": ["uvx", "tool@1.0.0"]}]')
        $expected = "{`n  `"allowedMcpServers`": [`n    { `"serverUrl`": `"http://127.0.0.1:5055/mcp`" },`n    { `"serverCommand`": [`"uvx`", `"tool@1.0.0`"] }`n  ]`n}`n"
        $text = ConvertTo-McpDropInText -Entries $entries
        $text | Should-Be $expected
        ($text -ceq $expected) | Should-BeTrue
    }

    It 'renders an empty drop-in' {
        ConvertTo-McpDropInText -Entries @() | Should-Be "{`n  `"allowedMcpServers`": [`n  ]`n}`n"
    }
}

Describe 'ConvertTo-McpCatalogueText' {
    It 'orders keys name, source, command or url, and leaves out a missing source' {
        $entries = @(Read-TestCatalogue -Json '[{"url": "https://a.example/mcp", "source": "user", "name": "a"}, {"command": ["uvx", "t@1.0"], "name": "b"}]')
        $expected = "[`n  { `"name`": `"a`", `"source`": `"user`", `"url`": `"https://a.example/mcp`" },`n  { `"name`": `"b`", `"command`": [`"uvx`", `"t@1.0`"] }`n]`n"
        $text = ConvertTo-McpCatalogueText -Entries $entries
        $text | Should-Be $expected
        ($text -ceq $expected) | Should-BeTrue
    }

    It 'escapes as json.dumps does: backslash, quote, and non-ASCII as lowercase \u' {
        $line = '  { "name": "a", "source": "user", "command": ["C:\\tools\\caf\u00e9 \"x\".exe", "tab\there"] }'
        $text = "[`n$line`n]`n"
        $rendered = ConvertTo-McpCatalogueText -Entries (Read-TestCatalogue -Json $text)
        $rendered | Should-Be $text
        ($rendered -ceq $text) | Should-BeTrue
    }

    It 'renders an empty catalogue as []' {
        ConvertTo-McpCatalogueText -Entries @() | Should-Be "[]`n"
    }
}

Describe 'Get-McpCatalogueRow' {
    BeforeAll {
        $script:Rows = @(Get-McpCatalogueRow -Entries @(Read-McpCatalogue -Path $script:CataloguePath) -Origin catalogue)
        function script:Get-Row {
            param([Parameter(Mandatory)][string]$Name)
            @($script:Rows | Where-Object { $_.Name -ceq $Name })[0]
        }
    }

    It 'has one row per entry, in catalogue order' {
        @($script:Rows | ForEach-Object Name) | Should-BeCollection $script:Names
    }

    It 'names the playwright row as the brief does, at the catalogue''s pin' {
        # The brief's shape on the real catalogue: npm, @playwright/mcp, and the version the
        # catalogue pins, read from the JSON itself so a repin never breaks this test.
        $raw = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($script:CataloguePath)) -AsHashtable -NoEnumerate
        $spec = @(@($raw | Where-Object { $_['name'] -ceq 'playwright' })[0]['command'])[-1]
        $spec | Should-MatchString '\A@playwright/mcp@[0-9]'
        $pin = $spec.Substring('@playwright/mcp@'.Length)
        $row = Get-Row -Name 'playwright'
        @($row.Kind, $row.Registry, $row.Package, $row.Version) | Should-BeCollection @('command', 'npm', '@playwright/mcp', $pin)
    }

    It 'names the registry, package and version of <Name> (fixture)' -ForEach @(
        @{ Name = 'scoped'; Source = 'user'; Entry = 'npx -y @scope/tool@1.2.3'; Registry = 'npm'; Package = '@scope/tool'; Version = '1.2.3' }
        @{ Name = 'pypi'; Source = 'user'; Entry = 'uvx server-fetch@2026.1.1'; Registry = 'pypi'; Package = 'server-fetch'; Version = '2026.1.1' }
        @{ Name = 'plain'; Source = 'plugin'; Entry = 'npx tool-mcp@0.4.0'; Registry = 'npm'; Package = 'tool-mcp'; Version = '0.4.0' }
    ) {
        $rows = @(Get-McpCatalogueRow -Entries @(Read-McpCatalogue -Path (New-FixtureCatalogue)) -Origin catalogue)
        $row = @($rows | Where-Object { $_.Name -ceq $Name })[0]
        $row.Source | Should-Be $Source
        $row.Kind | Should-Be 'command'
        $row.Entry | Should-Be $Entry
        $row.Registry | Should-Be $Registry
        $row.Package | Should-Be $Package
        $row.Version | Should-Be $Version
        $row.Origin | Should-Be 'catalogue'
    }

    It 'gives a URL entry no registry, package or version' {
        $row = Get-Row -Name 'atlassian'
        $row.Kind | Should-Be 'url'
        $row.Entry | Should-Be 'https://mcp.atlassian.com/v2/mcp'
        @($row.Registry, $row.Package, $row.Version) | Should-BeCollection @('-', '-', '-')
    }

    It 'defaults a local source to user and reads the spec after --from' {
        $entries = @(Read-TestCatalogue -Json '[{"name": "q", "command": ["uvx", "--from=qux@3.0", "qux-cli@3.1"]}, {"name": "s", "command": ["server.exe", "--port", "1"]}]')
        $rows = @(Get-McpCatalogueRow -Entries $entries -Origin local)
        $rows[0].Source | Should-Be 'user'
        $rows[0].Origin | Should-Be 'local'
        @($rows[0].Registry, $rows[0].Package, $rows[0].Version) | Should-BeCollection @('pypi', 'qux-cli', '3.1')
        @($rows[1].Registry, $rows[1].Package, $rows[1].Version) | Should-BeCollection @('-', '-', '-')
    }
}

Describe 'Set-McpCatalogueVersion' {
    BeforeEach {
        $script:Copy = New-FixtureCatalogue
        $script:Before = [System.IO.File]::ReadAllText($script:Copy)
    }

    It 'starts from a fixture that is canonical and valid' {
        $entries = @(Read-McpCatalogue -Path $script:Copy)
        ((ConvertTo-McpCatalogueText -Entries $entries) -ceq $script:Before) | Should-BeTrue
        (@(Test-McpCatalogue -Entries $entries) -join '; ') | Should-Be ''
    }

    It 'pins <Name> and changes nothing else' -ForEach @(
        @{ Name = 'scoped'; Version = '2.0.0-rc.1'; Old = '"@scope/tool@1.2.3"'; New = '"@scope/tool@2.0.0-rc.1"' }
        @{ Name = 'pypi'; Version = '2026.2.1'; Old = '"server-fetch@2026.1.1"'; New = '"server-fetch@2026.2.1"' }
        @{ Name = 'plain'; Version = '0.5.0'; Old = '"tool-mcp@0.4.0"'; New = '"tool-mcp@0.5.0"' }
    ) {
        Set-McpCatalogueVersion -Path $script:Copy -Name $Name -Version $Version
        $after = [System.IO.File]::ReadAllText($script:Copy)
        $expected = $script:Before.Replace($Old, $New)
        $expected | Should-NotBe $script:Before
        ($after -ceq $expected) | Should-BeTrue
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:Copy) -Force | ForEach-Object Name) | Should-BeCollection @('catalogue.json')
    }

    It 'refuses the version <_>, and writes nothing' -ForEach @('latest', '1.0 x', '@1', '', 'v1.0', "1.0`n", '1.0@2') {
        $version = $_
        { Set-McpCatalogueVersion -Path $script:Copy -Name 'scoped' -Version $version } | Should-Throw -ExceptionMessage '*not a concrete version*'
        ([System.IO.File]::ReadAllText($script:Copy) -ceq $script:Before) | Should-BeTrue
    }

    It 'refuses <Name>, and writes nothing' -ForEach @(
        @{ Name = 'a URL entry'; Server = 'remote'; Message = '*has no version to pin*' }
        @{ Name = 'an unknown name'; Server = 'nope'; Message = '*nope is not in*' }
        @{ Name = 'a name in another case'; Server = 'Scoped'; Message = '*is not in*' }
    ) {
        { Set-McpCatalogueVersion -Path $script:Copy -Name $Server -Version '1.0.0' } | Should-Throw -ExceptionMessage $Message
        ([System.IO.File]::ReadAllText($script:Copy) -ceq $script:Before) | Should-BeTrue
    }

    It 'refuses a partial version for an npm package (npm reads it as a range), and writes nothing' {
        { Set-McpCatalogueVersion -Path $script:Copy -Name 'scoped' -Version '2.0' } | Should-Throw -ExceptionMessage '*would fail validation*needs a full version (x.y.z)*'
        ([System.IO.File]::ReadAllText($script:Copy) -ceq $script:Before) | Should-BeTrue
    }

    It 'writes nothing under -WhatIf' {
        Set-McpCatalogueVersion -Path $script:Copy -Name 'scoped' -Version '9.9.9' -WhatIf
        ([System.IO.File]::ReadAllText($script:Copy) -ceq $script:Before) | Should-BeTrue
    }

    It 'refuses a catalogue that already has problems, and writes nothing' {
        $broken = $script:Before.Replace('"@scope/tool@1.2.3"', '"@scope/tool@latest"')
        $broken | Should-NotBe $script:Before
        [System.IO.File]::WriteAllText($script:Copy, $broken)
        { Set-McpCatalogueVersion -Path $script:Copy -Name 'pypi' -Version '2026.2.1' } | Should-Throw -ExceptionMessage '*has problems*'
        ([System.IO.File]::ReadAllText($script:Copy) -ceq $broken) | Should-BeTrue
    }
}
