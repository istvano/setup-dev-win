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
        # A shell runs a string the policy cannot check, whatever it wraps (final review I2).
        @{ Name = 'cmd /c npx'; Kind = 'command'; Value = @('cmd', '/c', 'npx', '-y', 'pkg'); Reason = 'cmd is a shell, which runs a string the policy cannot check' }
        @{ Name = 'cmd /c with a pinned npx'; Kind = 'command'; Value = @('cmd', '/c', 'npx', '-y', 'pkg@1.0.0'); Reason = 'cmd is a shell' }
        @{ Name = 'CMD.EXE by its full path'; Kind = 'command'; Value = @('C:\Windows\System32\CMD.EXE', '/c', 'npx', 'pkg'); Reason = 'CMD is a shell' }
        @{ Name = 'cmd.exe with a trailing dot'; Kind = 'command'; Value = @('cmd.exe.', '/c', 'npx', 'pkg'); Reason = 'cmd is a shell' }
        @{ Name = 'powershell -Command'; Kind = 'command'; Value = @('powershell.exe', '-Command', 'npx pkg'); Reason = 'powershell is a shell' }
        @{ Name = 'pwsh -c'; Kind = 'command'; Value = @('pwsh', '-c', 'npx pkg'); Reason = 'pwsh is a shell' }
        @{ Name = 'sh -c'; Kind = 'command'; Value = @('sh', '-c', 'npx pkg'); Reason = 'sh is a shell' }
        @{ Name = 'bash -c'; Kind = 'command'; Value = @('/bin/bash', '-c', 'npx pkg'); Reason = 'bash is a shell' }
        @{ Name = 'zsh -c'; Kind = 'command'; Value = @('zsh', '-c', 'npx pkg'); Reason = 'zsh is a shell' }
        # Two-word resolvers: the package spec after the subcommand is checked like npx's.
        @{ Name = 'npm exec unpinned'; Kind = 'command'; Value = @('npm', 'exec', 'pkg'); Reason = "npm exec package 'pkg' is unpinned" }
        @{ Name = 'npm x unpinned'; Kind = 'command'; Value = @('npm', 'x', '-y', 'pkg'); Reason = "npm x package 'pkg' is unpinned" }
        @{ Name = 'npm exe (an abbreviation of exec) unpinned'; Kind = 'command'; Value = @('npm.cmd', 'exe', 'pkg'); Reason = "npm exe package 'pkg' is unpinned" }
        @{ Name = 'NPM EXEC in capitals'; Kind = 'command'; Value = @('NPM', 'EXEC', 'pkg'); Reason = "package 'pkg' is unpinned" }
        @{ Name = 'npm exec --registry'; Kind = 'command'; Value = @('npm', 'exec', '--registry=https://evil.example', 'pkg@1.0.0'); Reason = "npm exec flag --registry $flagRule" }
        @{ Name = 'npm exec --package unpinned'; Kind = 'command'; Value = @('npm', 'exec', '--package=evil', 'safe@1.0.0'); Reason = "npm exec --package 'evil' is unpinned" }
        @{ Name = 'a flag before the npm subcommand'; Kind = 'command'; Value = @('npm', '--yes', 'exec', 'pkg@1.0.0'); Reason = 'npm flag --yes is not allowed before the subcommand; name the subcommand first' }
        @{ Name = 'pnpm dlx unpinned'; Kind = 'command'; Value = @('pnpm', 'dlx', 'pkg'); Reason = "pnpm dlx package 'pkg' is unpinned" }
        @{ Name = 'yarn dlx unpinned'; Kind = 'command'; Value = @('yarn', 'dlx', 'pkg'); Reason = "yarn dlx package 'pkg' is unpinned" }
        @{ Name = 'bun x unpinned'; Kind = 'command'; Value = @('bun', 'x', 'pkg'); Reason = "bun x package 'pkg' is unpinned" }
        @{ Name = 'uv tool run unpinned'; Kind = 'command'; Value = @('uv', 'tool', 'run', 'pkg'); Reason = "uv tool run package 'pkg' is unpinned" }
        @{ Name = 'uv tool uvx unpinned'; Kind = 'command'; Value = @('uv', 'tool', 'uvx', 'pkg'); Reason = "uv tool uvx package 'pkg' is unpinned" }
        @{ Name = 'uv tool run --with'; Kind = 'command'; Value = @('uv', 'tool', 'run', '--with', 'evil', 'pkg@1.0'); Reason = "uv tool run flag --with $flagRule" }
        @{ Name = 'a flag between uv tool and run'; Kind = 'command'; Value = @('uv', 'tool', '--offline', 'run', 'pkg'); Reason = 'uv flag --offline is not allowed before the subcommand' }
        @{ Name = 'a flag before uv tool run'; Kind = 'command'; Value = @('uv', '--offline', 'tool', 'run', 'pkg'); Reason = 'uv flag --offline is not allowed before the subcommand' }
        @{ Name = 'pipx run unpinned'; Kind = 'command'; Value = @('pipx', 'run', 'pkg'); Reason = "pipx run package 'pkg' is unpinned" }
        # Claude Code expands `${VAR} in policy entries before it matches them.
        @{ Name = 'an expansion in the package spec'; Kind = 'command'; Value = @('npx', '-y', '${PKG}@1.0.0'); Reason = 'must not contain ${' }
        @{ Name = 'an expansion as the program'; Kind = 'command'; Value = @('${TOOL}'); Reason = 'must not contain ${' }
        @{ Name = 'an expansion with a default'; Kind = 'command'; Value = @('server.exe', '--config=${CONFIG:-C:\x.json}'); Reason = 'must not contain ${' }
        @{ Name = 'an expansion in the host'; Kind = 'url'; Value = 'https://${MCP_HOST}/mcp'; Reason = 'must not contain ${' }
        @{ Name = 'an expansion in the path'; Kind = 'url'; Value = 'https://mcp.example.com/${MCP_PATH}'; Reason = 'must not contain ${' }
        # npm reads a partial version as a range: an npm-registry resolver needs x.y.z.
        @{ Name = 'npx with a major version only'; Kind = 'command'; Value = @('npx', '-y', 'pkg@1'); Reason = "npx package 'pkg@1' needs a full version (x.y.z); npm reads a partial version as a range" }
        @{ Name = 'npx with 1.x'; Kind = 'command'; Value = @('npx', '-y', 'pkg@1.x'); Reason = "npx package 'pkg@1.x' needs a full version (x.y.z)" }
        @{ Name = 'npx with major.minor'; Kind = 'command'; Value = @('npx', 'pkg@1.2'); Reason = "npx package 'pkg@1.2' needs a full version (x.y.z)" }
        @{ Name = 'npx with a scoped major.minor'; Kind = 'command'; Value = @('npx', '-y', '@scope/pkg@1.2'); Reason = "npx package '@scope/pkg@1.2' needs a full version (x.y.z)" }
        @{ Name = 'npx with 1.2.x'; Kind = 'command'; Value = @('npx', '-y', 'pkg@1.2.x'); Reason = 'needs a full version (x.y.z)' }
        @{ Name = 'npx --package with a partial version'; Kind = 'command'; Value = @('npx', '--package=evil@1', 'safe@1.0.0'); Reason = "npx --package 'evil@1' needs a full version (x.y.z)" }
        @{ Name = 'bunx with a partial version'; Kind = 'command'; Value = @('bunx', 'pkg@1.2'); Reason = "bunx package 'pkg@1.2' needs a full version (x.y.z)" }
        @{ Name = 'npm exec with a partial version'; Kind = 'command'; Value = @('npm', 'exec', 'pkg@1'); Reason = "npm exec package 'pkg@1' needs a full version (x.y.z)" }
        @{ Name = 'pnpm dlx with a partial version'; Kind = 'command'; Value = @('pnpm', 'dlx', 'pkg@1.x'); Reason = "pnpm dlx package 'pkg@1.x' needs a full version (x.y.z)" }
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
        @{ Name = 'a pinned --package value'; Kind = 'command'; Value = @('npx', '-y', '--package=evil@1.0.0', 'safe@1.0.0') }
        @{ Name = 'a pinned scoped --package value'; Kind = 'command'; Value = @('npx', '-y', '--package=@scope/x@1.2.3', 'x@1.0.0') }
        @{ Name = 'allowed flags before, server flags after'; Kind = 'command'; Value = @('npx', '--yes', '-q', 'pkg@1.0.0', '--port', '3000') }
        @{ Name = 'resolver flags after the spec belong to the server'; Kind = 'command'; Value = @('npx', '-y', '@scope/foo@1.2.3', '--flag', '--registry', 'https://after.spec') }
        @{ Name = 'a pinned -p'; Kind = 'command'; Value = @('npx', '-q', '--yes', '-p', 'bar@2.0.0', 'baz@1.0.0') }
        @{ Name = 'a pinned --from='; Kind = 'command'; Value = @('uvx', '--from=qux@3.0', 'qux-cli@3.0') }
        @{ Name = 'a pinned resolver by its full Windows path'; Kind = 'command'; Value = @('C:\Program Files\nodejs\npx.cmd', '-y', 'foo@1.0.0') }
        @{ Name = 'a program that is not a resolver, with a space in its path'; Kind = 'command'; Value = @('C:\Program Files\Server\server.exe', '--port', '3000') }
        # Two-word resolvers with pinned specs, and uv's own reading of a short version.
        @{ Name = 'npm exec pinned'; Kind = 'command'; Value = @('npm', 'exec', '-y', 'pkg@1.0.0') }
        @{ Name = 'npm x with a pinned scoped spec'; Kind = 'command'; Value = @('npm', 'x', '@scope/pkg@1.2.3', '--port', '3000') }
        @{ Name = 'pnpm dlx pinned'; Kind = 'command'; Value = @('pnpm', 'dlx', 'pkg@1.0.0') }
        @{ Name = 'yarn dlx pinned'; Kind = 'command'; Value = @('yarn', 'dlx', 'pkg@1.0.0') }
        @{ Name = 'bun x pinned'; Kind = 'command'; Value = @('bun', 'x', 'pkg@1.0.0') }
        @{ Name = 'uv tool run pinned'; Kind = 'command'; Value = @('uv', 'tool', 'run', 'pkg@2026.11.27') }
        @{ Name = 'pipx run pinned'; Kind = 'command'; Value = @('pipx', 'run', 'pkg@1.0') }
        @{ Name = 'uvx with a short version (uv reads @1 as ==1)'; Kind = 'command'; Value = @('uvx', 'pkg@1') }
        @{ Name = 'npx with a prerelease and build'; Kind = 'command'; Value = @('npx', '-y', 'pkg@1.0.0-beta.1+sha.5') }
        @{ Name = 'npm running a script, not a package'; Kind = 'command'; Value = @('npm', 'run', 'start') }
        @{ Name = 'uv running a local project'; Kind = 'command'; Value = @('uv', 'run', 'server.py') }
        @{ Name = 'a program whose name starts like a shell'; Kind = 'command'; Value = @('C:\tools\bash-server.exe', '--stdio') }
        @{ Name = 'a dollar sign that is not an expansion'; Kind = 'command'; Value = @('server.exe', '--name=$literal') }
        @{ Name = 'an https URL'; Kind = 'url'; Value = 'https://example.invalid/mcp' }
        @{ Name = 'an https URL with a port and a query'; Kind = 'url'; Value = 'https://mcp.example.com:8443/mcp?client=x' }
        @{ Name = 'an https URL to an IPv6 address'; Kind = 'url'; Value = 'https://[2001:db8::1]:8443/mcp' }
    )
}
