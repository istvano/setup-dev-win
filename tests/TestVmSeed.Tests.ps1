Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/TestVmSeed.psm1') -Force
    $script:Key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGoldenFixtureNotARealKeyxxxxxxxxxxxxxxxxxxxx setup-dev-test'
    $script:Fixed = @{
        RunId = 'setup-dev-test-20260101-000000'
        Ref = 'main'
        Profiles = 'core,dev'
        PublicKey = $script:Key
    }
    function script:New-Dir { Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')) }
    function script:Get-UserData {
        param([hashtable]$Override = @{})
        $parameters = $script:Fixed.Clone()
        foreach ($name in $Override.Keys) { $parameters[$name] = $Override[$name] }
        New-TestVmUserData @parameters
    }
}

Describe 'New-TestVmUserData' {
    It 'equals the golden fixture for fixed inputs' {
        $golden = [System.IO.File]::ReadAllText((Join-Path $script:Root 'tests/fixtures/test-vm/user-data')) -replace "`r`n", "`n"
        Get-UserData | Should -BeExactly $golden
    }
    It 'starts with #cloud-config, is LF-only and ASCII' {
        $text = Get-UserData
        $text | Should -BeLike '#cloud-config*'
        $text | Should -Not -Match "`r"
        $text | Should -Match '^[\x00-\x7F]+$'
    }
    It 'writes the marker with the run id' {
        $text = Get-UserData
        $text | Should -Match '(?m)^  - path: /etc/setup-dev-test-machine$'
        $text | Should -Match '(?m)^      setup-dev-test-20260101-000000$'
    }
    It 'clones the exact URL into the production path as tester and checks out the ref' {
        $text = Get-UserData @{ Ref = 'v1.2.3' }
        $text | Should -Match 'runuser -u tester -- git clone https://github\.com/istvano/setup-dev-linux-wsl /home/tester/workspace/setup-dev-linux-wsl'
        $text | Should -Match 'runuser -u tester -- git -C /home/tester/workspace/setup-dev-linux-wsl checkout v1\.2\.3 -- '
    }
    It 'passes --profiles only when Profiles is given' {
        (Get-UserData) | Should -Match 'script/test-install --profiles core,dev 2>&1 \| tee /home/tester/test-install\.log'
        $without = New-TestVmUserData -RunId $script:Fixed.RunId -Ref 'main' -PublicKey $script:Key
        $without | Should -Not -Match '--profiles'
        $without | Should -Match 'script/test-install 2>&1 \| tee '
    }
    It 'launches test-install through systemd-run --no-block with output to the serial console' {
        $text = Get-UserData
        $text | Should -Match 'systemd-run --no-block '
        $text | Should -Match '--uid=tester'
        $text | Should -Match '--setenv=HOME=/home/tester'
        $text | Should -Match '--property=StandardOutput=file:/dev/ttyS0'
        $text | Should -Match '--property=StandardError=file:/dev/ttyS0'
    }
    It 'sets the serial console to 115200 baud before the launch' {
        (Get-UserData) | Should -Match '(?m)^    stty -F /dev/ttyS0 115200 \|\| true; systemd-run --no-block '
    }
    It 'never runs script/test-install directly from runcmd' {
        $runcmd = ((Get-UserData) -split "`n" | Where-Object { $_ -match 'script/test-install' -and $_ -notmatch '^\s*#' })
        @($runcmd).Count | Should -BeGreaterThan 0
        foreach ($line in $runcmd) { $line | Should -Match 'systemd-run' }
    }
    It 'prints the ip line to the serial console' {
        (Get-UserData) | Should -Match 'echo "setup-dev-test-install: ip=\$ip" > /dev/ttyS0'
    }
    It 'ends the ref with -- so a non-ref fails instead of acting as a pathspec' {
        (Get-UserData @{ Ref = '.' }) | Should -Match 'checkout \. -- &&'
        (Get-UserData) | Should -Match 'checkout main -- &&'
    }
    It 'prints the resolved commit after the checkout' {
        (Get-UserData) | Should -Match 'echo "setup-dev-test-install: ref=\$\(runuser -u tester -- git -C \S+ rev-parse HEAD\)" > /dev/ttyS0'
    }
    It 'prints FAIL (launch) when systemd-run fails and FAIL (clone) when the clone fails' {
        $text = Get-UserData
        $text | Should -Match 'systemd-run [^\n]+ \|\| \{ echo "setup-dev-test-install: FAIL \(launch\)" > /dev/ttyS0; exit 1; \}'
        $text | Should -Match 'FAIL \(clone\)'
    }
    It 'waits for an IPv4 address before printing the ip line' {
        (Get-UserData) | Should -Match 'for i in \$\(seq 1 30\); do ip=\$\(hostname -I .*grep -E .*\); \[ -n "\$ip" \] && break; sleep 2; done; echo "setup-dev-test-install: ip=\$ip"'
    }
    It 'tees the test-install output to a guest log under pipefail, keeping the console redirect' {
        $text = Get-UserData
        $text | Should -Match "/bin/bash -o pipefail -c '/home/tester/workspace/setup-dev-linux-wsl/script/test-install --profiles core,dev 2>&1 \| tee /home/tester/test-install\.log'"
        $text | Should -Match '--property=StandardOutput=file:/dev/ttyS0'
    }
    It 'grants tester (ALL:ALL) passwordless sudo and the /bin/bash shell' {
        $text = Get-UserData
        $text | Should -Match '(?m)^    sudo: "ALL=\(ALL:ALL\) NOPASSWD:ALL"$'
        $text | Should -Match '(?m)^    shell: /bin/bash$'
        $text | Should -Match '(?m)^  - name: tester$'
    }
    It 'carries the public key as the only key material and no password keys but lock_passwd: true' {
        $text = Get-UserData
        $text | Should -Match ([regex]::Escape($script:Key))
        $text | Should -Not -Match 'PRIVATE KEY'
        $text | Should -Match '(?m)^    lock_passwd: true$'
        $keys = [regex]::Matches($text, '(?m)^\s*-?\s*([A-Za-z_]*passw[A-Za-z_]*)\s*:') | ForEach-Object { $_.Groups[1].Value }
        @($keys | Where-Object { $_ -ne 'lock_passwd' }) | Should -BeNullOrEmpty
        $text | Should -Not -Match '(?m)^\s*ssh_pwauth:\s*true'
    }
    It 'rejects a -Ref that could reach the shell: <_>' -ForEach @('main; rm -rf /', '$(id)', 'a b', '-x', '', 'x`id`', 'a..b', "main`nruncmd: x", 'a|b', 'a&b') {
        { Get-UserData @{ Ref = $_ } } | Should -Throw
    }
    It 'accepts ordinary refs: <_>' -ForEach @('main', 'release/1.0', 'v1.2.3', 'feature/a_b-c', '0123abcd') {
        { Get-UserData @{ Ref = $_ } } | Should -Not -Throw
    }
    It 'allows only [a-z0-9,-] in -Profiles; rejects <_>' -ForEach @('core;x', 'Core', 'core dev', '$(x)', 'a_b', "a`nb") {
        { Get-UserData @{ Profiles = $_ } } | Should -Throw
    }
    It 'rejects a bad run id: <_>' -ForEach @('x; y', 'a b', '', '-lead', "a`nb", 'a_b') {
        { Get-UserData @{ RunId = $_ } } | Should -Throw
    }
    It 'rejects anything but one ed25519 public key line' {
        { Get-UserData @{ PublicKey = 'not a key' } } | Should -Throw
        { Get-UserData @{ PublicKey = "$script:Key`nruncmd: [x]" } } | Should -Throw
        { Get-UserData @{ PublicKey = 'ssh-rsa AAAAB3NzaC1yc2E x' } } | Should -Throw
    }
}

Describe 'New-TestVmMetaData' {
    It 'has the run id as instance-id and local-hostname' {
        $text = New-TestVmMetaData -RunId 'setup-dev-test-20260101-000000'
        $text | Should -Match '(?m)^instance-id: setup-dev-test-20260101-000000$'
        $text | Should -Match '(?m)^local-hostname: setup-dev-test-20260101-000000$'
    }
    It 'rejects a bad run id' {
        { New-TestVmMetaData -RunId 'a; b' } | Should -Throw
    }
}

Describe 'Get-TestVmSshKeygenPath' {
    It 'prefers PATH' {
        Mock -ModuleName TestVmSeed Get-Command { [pscustomobject]@{ Source = 'C:\fake\ssh-keygen.exe' } }
        Get-TestVmSshKeygenPath | Should -Be 'C:\fake\ssh-keygen.exe'
    }
    It 'falls back to the inbox System32\OpenSSH' {
        $root = New-Dir
        $null = New-Item -ItemType Directory -Path (Join-Path (Join-Path $root 'System32') 'OpenSSH') -Force
        $inbox = Join-Path (Join-Path (Join-Path $root 'System32') 'OpenSSH') 'ssh-keygen.exe'
        Set-Content -LiteralPath $inbox -Value 'x'
        $saved = $env:SystemRoot
        try {
            $env:SystemRoot = $root
            Mock -ModuleName TestVmSeed Get-Command { $null }
            Get-TestVmSshKeygenPath | Should -Be $inbox
        }
        finally { $env:SystemRoot = $saved }
    }
    It 'returns null when neither exists' {
        $saved = $env:SystemRoot
        try {
            $env:SystemRoot = New-Dir
            Mock -ModuleName TestVmSeed Get-Command { $null }
            Get-TestVmSshKeygenPath | Should -BeNullOrEmpty
        }
        finally { $env:SystemRoot = $saved }
    }
}

Describe 'New-TestVmSshKey' {
    It 'generates through ssh-keygen, restricts the private key and returns both halves' {
        Mock -ModuleName TestVmSeed Invoke-TestVmSshKeygen {
            param($Path)
            Set-Content -LiteralPath $Path -Value 'private'
            Set-Content -LiteralPath "$Path.pub" -Value 'ssh-ed25519 AAAAfixture setup-dev-test'
        }
        Mock -ModuleName TestVmSeed Set-TestVmPrivateKeyAcl { param($Path) }
        $dir = New-Dir
        $key = New-TestVmSshKey -Directory $dir -Name 'run1-key'
        $key.PrivateKey | Should -Be (Join-Path $dir 'run1-key')
        $key.PublicKey | Should -Be 'ssh-ed25519 AAAAfixture setup-dev-test'
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmSshKeygen -Exactly 1 -ParameterFilter { $Path -eq (Join-Path $dir 'run1-key') }
        Should -Invoke -ModuleName TestVmSeed Set-TestVmPrivateKeyAcl -Exactly 1 -ParameterFilter { $Path -eq (Join-Path $dir 'run1-key') }
    }
    It 'refuses to overwrite an existing key' {
        Mock -ModuleName TestVmSeed Invoke-TestVmSshKeygen { param($Path) }
        Mock -ModuleName TestVmSeed Set-TestVmPrivateKeyAcl { param($Path) }
        $dir = New-Dir
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'k') -Value 'x'
        { New-TestVmSshKey -Directory $dir -Name 'k' } | Should -Throw '*already exists*'
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmSshKeygen -Exactly 0
    }
    It 'rejects a key name with a path or shell characters' {
        { New-TestVmSshKey -Directory (New-Dir) -Name '..\evil' } | Should -Throw
    }
    It 'passes ed25519 and an empty passphrase to the ssh-keygen it found' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'script/lib/TestVmSeed.psm1') -Raw
        $text | Should -Match "& \`$keygen -q -t ed25519 -N '' "
    }
    It 'throws naming the OpenSSH Client when ssh-keygen is missing' {
        Mock -ModuleName TestVmSeed Get-TestVmSshKeygenPath { $null }
        { InModuleScope TestVmSeed { Invoke-TestVmSshKeygen -Path 'unused' } } | Should -Throw '*ssh-keygen*OpenSSH Client*'
    }
    It 'leaves only the current user on the private key (Windows)' -Skip:(-not $IsWindows) {
        $file = New-Dir
        Set-Content -LiteralPath $file -Value 'x'
        InModuleScope TestVmSeed -Parameters @{ File = $file } {
            param($File)
            Set-TestVmPrivateKeyAcl -Path $File
        }
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $sids = @((Get-Acl -LiteralPath $file).Access | ForEach-Object { $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value } | Select-Object -Unique)
        $sids | Should -Be @($me)
        (Get-Acl -LiteralPath $file).AreAccessRulesProtected | Should -BeTrue
    }
    It 'never uses Set-Acl, which needs SeSecurityPrivilege (the run is non-elevated)' {
        # CI runs elevated, so only the source can show this.
        $src = Get-Content -LiteralPath (Join-Path $script:Root 'script/lib/TestVmSeed.psm1') -Raw
        $src | Should -Not -Match '(?m)^[^#]*\bSet-Acl\b'
    }
}

Describe 'New-TestVmSeedIso' {
    It 'calls the builder with label cidata and exactly user-data and meta-data' {
        Mock -ModuleName TestVmSeed Invoke-TestVmIsoBuilder { param($Label, $Files, $Path) }
        $dir = New-Dir
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'user-data') -Value 'u'
        Set-Content -LiteralPath (Join-Path $dir 'meta-data') -Value 'm'
        Set-Content -LiteralPath (Join-Path $dir 'stray') -Value 's'
        $iso = Join-Path $dir 'seed.iso'
        New-TestVmSeedIso -Directory $dir -Path $iso
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmIsoBuilder -Exactly 1 -ParameterFilter {
            $Label -ceq 'cidata' -and $Path -eq $iso -and
            (@($Files | ForEach-Object { Split-Path -Leaf $_ }) -join ',') -ceq 'user-data,meta-data'
        }
    }
    It 'passes absolute paths to the builder' {
        Mock -ModuleName TestVmSeed Invoke-TestVmIsoBuilder { param($Label, $Files, $Path) }
        $dir = New-Dir
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'user-data') -Value 'u'
        Set-Content -LiteralPath (Join-Path $dir 'meta-data') -Value 'm'
        Push-Location $dir
        try { New-TestVmSeedIso -Directory '.' -Path 'rel.iso' }
        finally { Pop-Location }
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmIsoBuilder -Exactly 1 -ParameterFilter {
            [System.IO.Path]::IsPathRooted($Path) -and (@($Files | Where-Object { -not [System.IO.Path]::IsPathRooted($_) }).Count -eq 0)
        }
    }
    It 'throws when a seed file is missing' {
        Mock -ModuleName TestVmSeed Invoke-TestVmIsoBuilder { param($Label, $Files, $Path) }
        $dir = New-Dir
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'user-data') -Value 'u'
        { New-TestVmSeedIso -Directory $dir -Path (Join-Path $dir 'seed.iso') } | Should -Throw '*meta-data*'
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmIsoBuilder -Exactly 0
    }
}

Describe 'Invoke-TestVmIsoBuilder' {
    It 'builds in this process when IMAPI2 instantiates' {
        Mock -ModuleName TestVmSeed Test-TestVmImapi2 { $true }
        Mock -ModuleName TestVmSeed Invoke-TestVmWindowsPowerShell { param($Arguments) }
        Mock -ModuleName TestVmSeed Invoke-TestVmIsoBuilderScript {
            param($Label, $Path, $FileList)
            Set-Content -LiteralPath $Path -Value 'iso'
        }
        $iso = Join-Path (New-Dir) 'seed.iso'
        New-Item -ItemType Directory -Path (Split-Path -Parent $iso) | Out-Null
        InModuleScope TestVmSeed -Parameters @{ Iso = $iso } {
            param($Iso)
            Invoke-TestVmIsoBuilder -Label 'cidata' -Files @('a/user-data', 'a/meta-data') -Path $Iso
        }
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmIsoBuilderScript -Exactly 1 -ParameterFilter { $Label -ceq 'cidata' -and $FileList -ceq 'a/user-data|a/meta-data' }
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmWindowsPowerShell -Exactly 0
    }
    It 'falls back to Windows PowerShell 5.1 when the COM class cannot be created' {
        Mock -ModuleName TestVmSeed Test-TestVmImapi2 { $false }
        Mock -ModuleName TestVmSeed Invoke-TestVmIsoBuilderScript { param($Label, $Path, $FileList) }
        Mock -ModuleName TestVmSeed Invoke-TestVmWindowsPowerShell {
            param($Arguments)
            Set-Content -LiteralPath $Arguments[$Arguments.IndexOf('-Path') + 1] -Value 'iso'
        }
        $iso = Join-Path (New-Dir) 'seed.iso'
        New-Item -ItemType Directory -Path (Split-Path -Parent $iso) | Out-Null
        InModuleScope TestVmSeed -Parameters @{ Iso = $iso } {
            param($Iso)
            Invoke-TestVmIsoBuilder -Label 'cidata' -Files @('a/user-data', 'a/meta-data') -Path $Iso
        }
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmWindowsPowerShell -Exactly 1 -ParameterFilter {
            $Arguments -contains '-File' -and $Arguments -contains 'cidata' -and ($Arguments -join ' ') -like '*TestVmIso.ps1*'
        }
        Should -Invoke -ModuleName TestVmSeed Invoke-TestVmIsoBuilderScript -Exactly 0
    }
    It 'throws when no ISO appears' {
        Mock -ModuleName TestVmSeed Test-TestVmImapi2 { $true }
        Mock -ModuleName TestVmSeed Invoke-TestVmIsoBuilderScript { param($Label, $Path, $FileList) }
        $iso = Join-Path (New-Dir) 'none.iso'
        {
            InModuleScope TestVmSeed -Parameters @{ Iso = $iso } {
                param($Iso)
                Invoke-TestVmIsoBuilder -Label 'cidata' -Files @('a', 'b') -Path $Iso
            }
        } | Should -Throw '*not created*'
    }
    It 'ships a builder that is ASCII-only, uses IMAPI2FS and sets the cidata label from its parameter' {
        $path = Join-Path $script:Root 'script/lib/TestVmIso.ps1'
        $bytes = [System.IO.File]::ReadAllBytes($path)
        @($bytes | Where-Object { $_ -gt 127 }) | Should -BeNullOrEmpty
        $text = [System.Text.Encoding]::ASCII.GetString($bytes)
        $text | Should -Match 'IMAPI2FS\.MsftFileSystemImage'
        $text | Should -Match '\$image\.VolumeName = \$Label'
        $text | Should -Match 'ReleaseComObject'
        $text | Should -Match 'Write-Warning "Could not delete'
        $text | Should -Match 'FileSystemsToCreate = 3'
    }
}
