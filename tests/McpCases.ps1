Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The URL and command cases every MCP validator must decide the same way: the catalogue and the
# local file (tests/McpCatalogue.Tests.ps1) and the installed policy (tests/ClaudePolicy.Tests.ps1).
# Dot-sourced by both, at discovery and at run time. The refusals are setup-dev-mac's and
# setup-dev-linux-wsl's (each one slipped past an earlier check somewhere), plus this port's own.

function Get-McpRefusedCase {
    <#
    .SYNOPSIS
        Values every validator refuses, each with the words its refusal must contain.
    .DESCRIPTION
        Kind is url or command; Value is the URL or the command; Reason is a substring of the
        problems. Only cases refused under every rule set are here: the catalogue's, the local
        file's and the policy's.
    .OUTPUTS
        [hashtable[]] Name, Kind, Value, Reason.
    #>
    [CmdletBinding()]
    [OutputType([hashtable[]])]
    param()
    $flagRule = 'is not allowed before the package spec; only -y, --yes, -q, --quiet and pinned --package/-p/--from are'
    @(
        # userinfo: everything before '@' is a username, so the host is what follows it.
        @{ Name = 'a wildcard host behind userinfo'; Kind = 'url'; Value = 'https://localhost:1@*/mcp'; Reason = 'userinfo' }
        @{ Name = 'a wildcard host behind userinfo (the wildcard)'; Kind = 'url'; Value = 'https://localhost:1@*/mcp'; Reason = 'wildcard' }
        @{ Name = 'userinfo before another host'; Kind = 'url'; Value = 'http://127.0.0.1:5055@evil.example/mcp'; Reason = 'userinfo' }
        @{ Name = 'userinfo on https'; Kind = 'url'; Value = 'https://mcp.example.com@evil.example/mcp'; Reason = 'userinfo' }
        # A wildcard anywhere, loopback included: it matches https://127.0.0.1:443@attacker.example/.
        @{ Name = 'a wildcard in the port'; Kind = 'url'; Value = 'https://127.0.0.1:443*/mcp'; Reason = 'wildcard' }
        @{ Name = 'a wildcard path on loopback'; Kind = 'url'; Value = 'http://127.0.0.1:5055/*'; Reason = 'wildcard' }
        @{ Name = 'a wildcard subdomain'; Kind = 'url'; Value = 'https://*.example.com/mcp'; Reason = 'wildcard' }
        # The scheme is literally http or https; a wildcard scheme also escaped the port rule.
        @{ Name = 'a wildcard scheme'; Kind = 'url'; Value = '*://localhost/mcp'; Reason = 'scheme' }
        @{ Name = 'an upper-case scheme'; Kind = 'url'; Value = 'HTTPS://mcp.example.com/mcp'; Reason = 'scheme' }
        @{ Name = 'a non-numeric port'; Kind = 'url'; Value = 'https://mcp.example.com:44x/mcp'; Reason = 'port' }
        @{ Name = 'a URL with whitespace'; Kind = 'url'; Value = 'https://mcp.example.com/mcp extra'; Reason = 'whitespace' }
        @{ Name = 'a URL with a control character'; Kind = 'url'; Value = "https://mcp.example.com/mcp`a"; Reason = 'control characters' }
        @{ Name = 'a URL with a non-ASCII host'; Kind = 'url'; Value = "https://mcp.ex$([char]0x00E4)mple.com/mcp"; Reason = 'non-ASCII' }
        @{ Name = 'an empty URL'; Kind = 'url'; Value = ''; Reason = 'url must be a non-empty string' }
        @{ Name = 'a URL that is a number'; Kind = 'url'; Value = 443; Reason = 'url must be a non-empty string' }
        # [System.Uri] reads a backslash as a slash and 127.1 as 127.0.0.1: the host checked as
        # written would not be the host connected to.
        @{ Name = 'a backslash in the host'; Kind = 'url'; Value = 'https://good.example\evil.example/mcp'; Reason = 'must be a DNS name' }
        @{ Name = 'a shortened IPv4 address'; Kind = 'url'; Value = 'https://127.1/mcp'; Reason = 'read differently by a URL parser' }
        # A value-taking resolver flag names a package too, and it must be pinned.
        @{ Name = 'npx --package=evil'; Kind = 'command'; Value = @('npx', '-y', '--package=evil', 'safe@1.0'); Reason = "npx --package 'evil' is unpinned" }
        @{ Name = 'npx --package evil'; Kind = 'command'; Value = @('npx', '-y', '--package', 'evil', 'safe@1.0'); Reason = "npx --package 'evil' is unpinned" }
        @{ Name = 'npx -p evil'; Kind = 'command'; Value = @('npx', '-p', 'evil', 'safe@1.0'); Reason = "npx -p 'evil' is unpinned" }
        @{ Name = 'npx -p=evil'; Kind = 'command'; Value = @('npx', '-p=evil', 'safe@1.0'); Reason = "npx -p 'evil' is unpinned" }
        @{ Name = 'uvx --from evil'; Kind = 'command'; Value = @('uvx', '--from', 'evil', 'safe@1.0'); Reason = "uvx --from 'evil' is unpinned" }
        @{ Name = 'uvx --from=evil'; Kind = 'command'; Value = @('uvx', '--from=evil', 'safe@1.0'); Reason = "uvx --from 'evil' is unpinned" }
        @{ Name = 'a --package naming no value'; Kind = 'command'; Value = @('npx', '-y', '--package'); Reason = 'npx --package names no value' }
        @{ Name = 'a pinned --from with an unpinned spec'; Kind = 'command'; Value = @('uvx', '--from', 'evil@1.0.0', 'foo'); Reason = "uvx package 'foo' is unpinned" }
        # Any other flag before the package spec can run unpinned code: fail closed.
        @{ Name = 'uvx --with=evil'; Kind = 'command'; Value = @('uvx', '--with=evil', 'safe@1.0'); Reason = "uvx flag --with $flagRule" }
        @{ Name = 'uvx --with evil@1'; Kind = 'command'; Value = @('uvx', '--with', 'evil@1', 'safe'); Reason = "uvx flag --with $flagRule" }
        @{ Name = 'npx --registry=URL'; Kind = 'command'; Value = @('npx', '-y', '--registry=https://evil.example', 'safe@1.0'); Reason = "npx flag --registry $flagRule" }
        @{ Name = 'npx --registry URL'; Kind = 'command'; Value = @('npx', '--registry', 'https://evil.example', 'safe@1.0'); Reason = "npx flag --registry $flagRule" }
        @{ Name = 'uvx --with-requirements FILE'; Kind = 'command'; Value = @('uvx', '--with-requirements', 'r.txt', 'safe@1.0'); Reason = "uvx flag --with-requirements $flagRule" }
        @{ Name = 'uvx --with-requirements=FILE'; Kind = 'command'; Value = @('uvx', '--with-requirements=reqs.txt', 'foo@1.0.0'); Reason = "uvx flag --with-requirements $flagRule" }
        # Whitespace would let one argument carry a second flag.
        @{ Name = 'whitespace in the package spec'; Kind = 'command'; Value = @('npx', '-y', 'foo@1.0 --registry=https://evil.example'); Reason = "npx package 'foo@1.0 --registry=https://evil.example' must not contain whitespace" }
        @{ Name = 'whitespace in a --package value'; Kind = 'command'; Value = @('npx', '--package', 'bar@1.0 --registry=https://evil.example', 'foo@1.0.0'); Reason = "npx --package 'bar@1.0 --registry=https://evil.example' must not contain whitespace" }
        @{ Name = 'whitespace in a --from= value'; Kind = 'command'; Value = @('uvx', '--from=bar@1.0 x', 'foo@1.0.0'); Reason = "uvx --from 'bar@1.0 x' must not contain whitespace" }
        # A package spec carries an explicit, concrete version.
        @{ Name = 'an @latest spec'; Kind = 'command'; Value = @('npx', '-y', 'some-tool@latest'); Reason = "npx package 'some-tool@latest' is unpinned" }
        @{ Name = 'an @LATEST spec'; Kind = 'command'; Value = @('npx', '-y', 'some-tool@LATEST'); Reason = 'is unpinned' }
        @{ Name = 'a dist-tag that is not a version'; Kind = 'command'; Value = @('npx', '-y', 'some-tool@stable'); Reason = 'is unpinned' }
        @{ Name = 'an empty version'; Kind = 'command'; Value = @('npx', '-y', 'some-tool@'); Reason = 'is unpinned' }
        @{ Name = 'an unversioned spec'; Kind = 'command'; Value = @('npx', '-y', 'foo'); Reason = "npx package 'foo' is unpinned" }
        @{ Name = 'an unversioned scoped spec'; Kind = 'command'; Value = @('npx', '-y', '@scope/name'); Reason = "npx package '@scope/name' is unpinned" }
        @{ Name = 'a resolver by its full Windows path, in capitals'; Kind = 'command'; Value = @('C:\Program Files\nodejs\NPX.CMD', '-y', 'foo'); Reason = 'is unpinned' }
        # Win32 drops trailing dots and spaces from the last path component: these run npx.
        @{ Name = 'a resolver with a trailing dot'; Kind = 'command'; Value = @('C:\Program Files\nodejs\npx.cmd.', '-y', 'evil'); Reason = "npx package 'evil' is unpinned" }
        @{ Name = 'a resolver with a trailing space'; Kind = 'command'; Value = @('npx ', '-y', 'evil'); Reason = "npx package 'evil' is unpinned" }
        @{ Name = 'a resolver with a trailing space and dot'; Kind = 'command'; Value = @('NPX.CMD .', '-y', 'evil'); Reason = "NPX package 'evil' is unpinned" }
        @{ Name = 'a resolver with no package'; Kind = 'command'; Value = @('npx', '-y'); Reason = 'npx invocation names no package' }
        @{ Name = 'a tab in an argument'; Kind = 'command'; Value = @('npx', '-y', "foo@1.0.0`t"); Reason = 'printable' }
        @{ Name = 'an empty argument'; Kind = 'command'; Value = @('server', ''); Reason = 'non-empty list of non-empty strings' }
        @{ Name = 'a command that is a string'; Kind = 'command'; Value = 'npx -y foo@1.0.0'; Reason = 'non-empty list of non-empty strings' }
    )
}

function Get-McpAcceptedCase {
    <#
    .SYNOPSIS
        Values every validator accepts, so the refusals fail for their own reason.
    .OUTPUTS
        [hashtable[]] Name, Kind, Value.
    #>
    [CmdletBinding()]
    [OutputType([hashtable[]])]
    param()
    @(
        @{ Name = 'a pinned --package value'; Kind = 'command'; Value = @('npx', '-y', '--package=evil@1.0', 'safe@1.0') }
        @{ Name = 'a pinned scoped --package value'; Kind = 'command'; Value = @('npx', '-y', '--package=@scope/x@1.2.3', 'x@1.0.0') }
        @{ Name = 'allowed flags before, server flags after'; Kind = 'command'; Value = @('npx', '--yes', '-q', 'pkg@1.0.0', '--port', '3000') }
        @{ Name = 'resolver flags after the spec belong to the server'; Kind = 'command'; Value = @('npx', '-y', '@scope/foo@1.2.3', '--flag', '--registry', 'https://after.spec') }
        @{ Name = 'a pinned -p'; Kind = 'command'; Value = @('npx', '-q', '--yes', '-p', 'bar@2.0.0', 'baz@1.0.0') }
        @{ Name = 'a pinned --from='; Kind = 'command'; Value = @('uvx', '--from=qux@3.0', 'qux-cli@3.0') }
        @{ Name = 'a pinned resolver by its full Windows path'; Kind = 'command'; Value = @('C:\Program Files\nodejs\npx.cmd', '-y', 'foo@1.0.0') }
        @{ Name = 'a program that is not a resolver, with a space in its path'; Kind = 'command'; Value = @('C:\Program Files\Server\server.exe', '--port', '3000') }
        @{ Name = 'an https URL'; Kind = 'url'; Value = 'https://example.invalid/mcp' }
        @{ Name = 'an https URL with a port and a query'; Kind = 'url'; Value = 'https://mcp.example.com:8443/mcp?client=x' }
        @{ Name = 'an https URL to an IPv6 address'; Kind = 'url'; Value = 'https://[2001:db8::1]:8443/mcp' }
    )
}
