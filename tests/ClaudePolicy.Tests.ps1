Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The declared Claude Code managed policy and its validation. Pure: the declared file is read,
# never written, and nothing touches Program Files.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/ClaudePolicy.psm1') -Force
    $script:Declared = Join-Path $script:Root 'mcp/managed-settings.json'
    function script:Get-FreshPolicy {
        Read-ClaudePolicy -Path $script:Declared
    }
    $script:ExpectedCommands = @(
        @('npx', '-y', '@upstash/context7-mcp@4.0.2'),
        @('uvx', 'mcp-server-fetch@2026.8.18'),
        @('uvx', 'mcp-server-git@2026.8.18'),
        @('npx', '-y', '@modelcontextprotocol/server-sequential-thinking@2026.7.4'),
        @('npx', '-y', 'mcp-remote@0.1.38', 'https://mcp.atlassian.com/v1/sse'),
        @('npx', '-y', 'slack-mcp-server@1.3.0')
    )
}

Describe 'Get-ClaudePolicyDeclaredPath' {
    It 'is mcp/managed-settings.json in the repository and exists' {
        $path = Get-ClaudePolicyDeclaredPath
        $path | Should-Be (Join-Path (Join-Path $script:Root 'mcp') 'managed-settings.json')
        Test-Path -LiteralPath $path -PathType Leaf | Should-BeTrue
    }
}

Describe 'the declared policy file' {
    It 'has exactly the four keys, in order' {
        $json = Get-Content -LiteralPath $script:Declared -Raw | ConvertFrom-Json
        @($json.PSObject.Properties.Name) | Should-BeCollection @(
            'allowManagedMcpServersOnly', 'allowedMcpServers', 'deniedMcpServers', 'wslInheritsWindowsSettings')
    }

    It 'allows exactly the six approved commands, in order' {
        $json = Get-Content -LiteralPath $script:Declared -Raw | ConvertFrom-Json
        $entries = @($json.allowedMcpServers)
        $entries.Count | Should-Be 6
        for ($i = 0; $i -lt 6; $i++) {
            @($entries[$i].PSObject.Properties.Name) | Should-BeCollection @('serverCommand')
            @($entries[$i].serverCommand) | Should-BeCollection $script:ExpectedCommands[$i]
        }
    }

    It 'is LF with a trailing newline' {
        $raw = [System.IO.File]::ReadAllText($script:Declared)
        $raw.Contains("`r") | Should-BeFalse
        $raw.EndsWith("`n") | Should-BeTrue
    }

    It 'has no problems' {
        $problems = @(Test-ClaudePolicyCatalogue -Policy (Get-FreshPolicy))
        ($problems -join '; ') | Should-Be ''
    }
}

Describe 'Test-ClaudePolicyCatalogue' {
    It 'names a serverName entry' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverName = 'github' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*serverName*'
    }

    It 'names an unknown key in an entry' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ unknownKey = 'x' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*unknownKey*'
    }

    It 'names an unknown top-level key' {
        $policy = Get-FreshPolicy
        $policy['surprise'] = $true
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*surprise*'
    }

    It 'names an entry with two keys' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('uvx', 'tool@1.0.0'); serverUrl = 'https://example.com/mcp' }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*exactly one key*'
    }

    It 'names an @latest package spec' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', 'some-tool@latest') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*some-tool@latest*'
    }

    It 'names an unversioned package spec after npx -y' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', 'foo') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*foo*'
    }

    It 'accepts a scoped package that carries a version' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', '@scope/name@1.2.3') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        ($problems -join '; ') | Should-Be ''
    }

    It 'names a scoped package without a version' {
        $policy = Get-FreshPolicy
        $policy.allowedMcpServers += @{ serverCommand = @('npx', '-y', '@scope/name') }
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*@scope/name*'
    }

    It 'names a missing wslInheritsWindowsSettings' {
        $policy = Get-FreshPolicy
        $policy.Remove('wslInheritsWindowsSettings')
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*wslInheritsWindowsSettings*'
    }

    It 'names allowManagedMcpServersOnly set to false' {
        $policy = Get-FreshPolicy
        $policy.allowManagedMcpServersOnly = $false
        $problems = @(Test-ClaudePolicyCatalogue -Policy $policy)
        $problems.Count | Should-Be 1
        $problems[0] | Should-BeLikeString '*allowManagedMcpServersOnly*'
    }
}

Describe 'Read-ClaudePolicy' {
    BeforeEach {
        $script:Dir = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
    }

    AfterEach {
        Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'returns the declared file as a hashtable' {
        (Get-FreshPolicy) | Should-HaveType ([hashtable])
    }

    It 'throws on a missing file' {
        { Read-ClaudePolicy -Path (Join-Path $script:Dir 'absent.json') } | Should-Throw
    }

    It 'throws on invalid JSON' {
        $path = Join-Path $script:Dir 'bad.json'
        Set-Content -LiteralPath $path -Value '{ not json'
        { Read-ClaudePolicy -Path $path } | Should-Throw
    }

    It 'throws on a JSON array' {
        $path = Join-Path $script:Dir 'array.json'
        Set-Content -LiteralPath $path -Value '[1, 2]'
        { Read-ClaudePolicy -Path $path } | Should-Throw '*object*'
    }
}
