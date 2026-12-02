Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'script/lib/TestVmImage.psm1') -Force
    $script:ImgBytes = [System.Text.Encoding]::ASCII.GetBytes('fixture cloud image')
    $script:ImgHash = [System.BitConverter]::ToString(
        [System.Security.Cryptography.SHA256]::HashData($script:ImgBytes)).Replace('-', '').ToLowerInvariant()
    $script:ImgName = 'ubuntu-26.04-server-cloudimg-amd64.img'
    function script:New-Dir { Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')) }
}

Describe 'Get-TestVmSha256Sums' {
    It 'parses hash and name, with or without the binary marker' {
        Mock -ModuleName TestVmImage Get-TestVmText { "$('a' * 64) *one.img`n$('b' * 64)  two.img`n" }
        $sums = Get-TestVmSha256Sums -Uri 'https://example.invalid/SHA256SUMS'
        $sums['one.img'] | Should -Be ('a' * 64)
        $sums['two.img'] | Should -Be ('b' * 64)
    }
    It 'throws when a name appears twice' {
        Mock -ModuleName TestVmImage Get-TestVmText { "$('a' * 64) *one.img`n$('b' * 64) *one.img`n" }
        { Get-TestVmSha256Sums -Uri 'https://example.invalid/SHA256SUMS' } | Should -Throw '*one.img*'
    }
}

Describe 'Get-QemuImgPath' {
    It 'prefers PATH' {
        Mock -ModuleName TestVmImage Get-Command { [pscustomobject]@{ Source = 'C:\fake\qemu-img.exe' } }
        Get-QemuImgPath | Should -Be 'C:\fake\qemu-img.exe'
    }
    It 'falls back to Program Files\qemu' {
        $pf = New-Dir
        New-Item -ItemType Directory -Path (Join-Path $pf 'qemu') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $pf 'qemu/qemu-img.exe') -Value 'x'
        $saved = $env:ProgramFiles
        try {
            $env:ProgramFiles = $pf
            Mock -ModuleName TestVmImage Get-Command { $null }
            Get-QemuImgPath | Should -Be (Join-Path (Join-Path $pf 'qemu') 'qemu-img.exe')
        }
        finally { $env:ProgramFiles = $saved }
    }
    It 'returns null when neither exists' {
        $saved = $env:ProgramFiles
        try {
            $env:ProgramFiles = New-Dir
            Mock -ModuleName TestVmImage Get-Command { $null }
            Get-QemuImgPath | Should -BeNullOrEmpty
        }
        finally { $env:ProgramFiles = $saved }
    }
}

Describe 'Get-TestVmBaseImage' {
    BeforeEach {
        $script:Cache = New-Dir
        # Mock bodies run in the module's scope: share mutable state by reference.
        $state = @{ Sums = "$script:ImgHash *$script:ImgName`n"; Bytes = $script:ImgBytes }
        $script:State = $state
        Mock -ModuleName TestVmImage Get-QemuImgPath { 'C:\fake\qemu-img.exe' }
        Mock -ModuleName TestVmImage Get-TestVmText { $state.Sums }.GetNewClosure()
        Mock -ModuleName TestVmImage Invoke-TestVmDownload { param($Uri, $OutFile) [System.IO.File]::WriteAllBytes($OutFile, $state.Bytes) }.GetNewClosure()
        Mock -ModuleName TestVmImage Convert-TestVmImage { param($Source, $Destination) Set-Content -LiteralPath $Destination -Value 'vhdx' }
    }

    It 'downloads, verifies, converts once, names the base by hash and deletes the img' {
        $path = Get-TestVmBaseImage -CacheDir $script:Cache
        $path | Should -Be (Join-Path $script:Cache "base-$script:ImgHash.vhdx")
        Test-Path -LiteralPath $path | Should -BeTrue
        Get-ChildItem -LiteralPath $script:Cache -Filter '*.img*' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName TestVmImage Invoke-TestVmDownload -Times 1 -Exactly
        Should -Invoke -ModuleName TestVmImage Convert-TestVmImage -Times 1 -Exactly
    }

    It 'downloads the image from the release directory' {
        Get-TestVmBaseImage -CacheDir $script:Cache | Out-Null
        Should -Invoke -ModuleName TestVmImage Invoke-TestVmDownload -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://cloud-images.ubuntu.com/releases/resolute/release/ubuntu-26.04-server-cloudimg-amd64.img'
        }
    }

    It 'deletes the download and throws on a hash mismatch, without converting' {
        $script:State.Sums = "$('0' * 64) *$script:ImgName`n"
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Throw '*SHA256*'
        Get-ChildItem -LiteralPath $script:Cache | Should -BeNullOrEmpty
        Should -Invoke -ModuleName TestVmImage Convert-TestVmImage -Times 0 -Exactly
    }

    It 'throws when SHA256SUMS has no entry for the image' {
        $script:State.Sums = "$('a' * 64) *other.img`n"
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Throw "*$script:ImgName*"
        Should -Invoke -ModuleName TestVmImage Invoke-TestVmDownload -Times 0 -Exactly
    }

    It 'throws when SHA256SUMS has two entries for the image' {
        $script:State.Sums = "$('a' * 64) *$script:ImgName`n$('b' * 64) *$script:ImgName`n"
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Throw "*$script:ImgName*"
        Should -Invoke -ModuleName TestVmImage Invoke-TestVmDownload -Times 0 -Exactly
    }

    It 'reuses the base on a second run with the same hash, downloading nothing' {
        $first = Get-TestVmBaseImage -CacheDir $script:Cache
        $second = Get-TestVmBaseImage -CacheDir $script:Cache
        $second | Should -Be $first
        Should -Invoke -ModuleName TestVmImage Invoke-TestVmDownload -Times 1 -Exactly
        Should -Invoke -ModuleName TestVmImage Convert-TestVmImage -Times 1 -Exactly
    }

    It 'builds a new base for a new hash and removes the old one' {
        $old = Get-TestVmBaseImage -CacheDir $script:Cache
        $script:State.Bytes = [System.Text.Encoding]::ASCII.GetBytes('a newer cloud image')
        $newHash = [System.BitConverter]::ToString(
            [System.Security.Cryptography.SHA256]::HashData($script:State.Bytes)).Replace('-', '').ToLowerInvariant()
        $script:State.Sums = "$newHash *$script:ImgName`n"
        $new = Get-TestVmBaseImage -CacheDir $script:Cache
        $new | Should -Be (Join-Path $script:Cache "base-$newHash.vhdx")
        Test-Path -LiteralPath $new | Should -BeTrue
        Test-Path -LiteralPath $old | Should -BeFalse
    }

    It 'keeps an old base listed in -KeepParents (a kept VM depends on it)' {
        $old = Get-TestVmBaseImage -CacheDir $script:Cache
        $script:State.Bytes = [System.Text.Encoding]::ASCII.GetBytes('a newer cloud image')
        $newHash = [System.BitConverter]::ToString(
            [System.Security.Cryptography.SHA256]::HashData($script:State.Bytes)).Replace('-', '').ToLowerInvariant()
        $script:State.Sums = "$newHash *$script:ImgName`n"
        $messy = ($old -replace '\\', '/')
        $new = Get-TestVmBaseImage -CacheDir $script:Cache -KeepParents @($messy)
        Test-Path -LiteralPath $new | Should -BeTrue
        Test-Path -LiteralPath $old | Should -BeTrue
    }

    It 'warns instead of failing when an old base cannot be deleted' {
        $old = Get-TestVmBaseImage -CacheDir $script:Cache
        $script:State.Bytes = [System.Text.Encoding]::ASCII.GetBytes('a newer cloud image')
        $newHash = [System.BitConverter]::ToString(
            [System.Security.Cryptography.SHA256]::HashData($script:State.Bytes)).Replace('-', '').ToLowerInvariant()
        $script:State.Sums = "$newHash *$script:ImgName`n"
        # Pester 6 has no fall-through to the real command: the default mock deletes files.
        Mock -ModuleName TestVmImage Remove-Item { foreach ($file in @($LiteralPath)) { if ($file -and [System.IO.File]::Exists($file)) { [System.IO.File]::Delete($file) } } }
        Mock -ModuleName TestVmImage Remove-Item { throw 'The process cannot access the file because it is being used by another process.' } -ParameterFilter { "$LiteralPath" -like '*base-*.vhdx' -and "$LiteralPath" -notlike '*.partial' }
        Mock -ModuleName TestVmImage Write-Warning { }
        $new = Get-TestVmBaseImage -CacheDir $script:Cache
        $new | Should -Be (Join-Path $script:Cache "base-$newHash.vhdx")
        Test-Path -LiteralPath $new | Should -BeTrue
        Test-Path -LiteralPath $old | Should -BeTrue
        Should -Invoke -ModuleName TestVmImage Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*Could not delete the old base*being used*' }
    }

    It 'throws with the lab message when qemu-img is absent, before downloading' {
        Mock -ModuleName TestVmImage Get-QemuImgPath { $null }
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Throw '*lab*'
        Should -Invoke -ModuleName TestVmImage Invoke-TestVmDownload -Times 0 -Exactly
    }

    It 'canonicalises a CacheDir with forward slashes and a .. segment; the base is returned and kept' {
        $messy = ($script:Cache -replace '\\', '/') + '/sub/../'
        $old = Join-Path (New-Item -ItemType Directory -Path $script:Cache -Force).FullName ('base-' + ('0' * 64) + '.vhdx')
        Set-Content -LiteralPath $old -Value 'old'
        $path = Get-TestVmBaseImage -CacheDir $messy
        Test-Path -LiteralPath $path | Should -BeTrue
        $path | Should -Be (Join-Path ([System.IO.Path]::GetFullPath($script:Cache)) "base-$script:ImgHash.vhdx")
        Test-Path -LiteralPath $old | Should -BeFalse
    }

    It 'fails closed on a release with no known codename' {
        Mock -ModuleName TestVmImage Get-DistroLock { @{ Name = 'Ubuntu-99.04'; Source = 'https://example.invalid/x' } }
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Throw '*99.04*'
        Should -Invoke -ModuleName TestVmImage Invoke-TestVmDownload -Times 0 -Exactly
    }

    It 'matches an uppercase hash in SHA256SUMS' {
        $script:State.Sums = "$($script:ImgHash.ToUpperInvariant()) *$script:ImgName`n"
        $path = Get-TestVmBaseImage -CacheDir $script:Cache
        $path | Should -Be (Join-Path $script:Cache "base-$script:ImgHash.vhdx")
    }

    It 'leaves no img or partial when the download throws' {
        Mock -ModuleName TestVmImage Invoke-TestVmDownload { param($Uri, $OutFile) Set-Content -LiteralPath $OutFile -Value 'half'; throw 'network down' }
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Throw '*network down*'
        Get-ChildItem -LiteralPath $script:Cache | Should -BeNullOrEmpty
    }

    It 'leaves no img or partial when the conversion throws' {
        Mock -ModuleName TestVmImage Convert-TestVmImage { param($Source, $Destination) Set-Content -LiteralPath $Destination -Value 'half'; throw 'convert failed' }
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Throw '*convert failed*'
        Get-ChildItem -LiteralPath $script:Cache | Should -BeNullOrEmpty
    }

    It 'uses per-run names for the download and the partial, and leaves another run''s in-progress files alone' {
        $null = New-Item -ItemType Directory -Path $script:Cache -Force
        $base = Join-Path $script:Cache "base-$script:ImgHash.vhdx"
        # What a concurrent run may be writing right now, under the names a fixed scheme would use.
        $others = @((Join-Path $script:Cache $script:ImgName), "$base.partial", (Join-Path $script:Cache "$script:ImgName.0123456789abcdef0123456789abcdef"))
        foreach ($other in $others) { Set-Content -LiteralPath $other -Value 'another run' }
        $script:State.OutFiles = [System.Collections.Generic.List[string]]::new()
        $script:State.Destinations = [System.Collections.Generic.List[string]]::new()
        $state = $script:State
        Mock -ModuleName TestVmImage Invoke-TestVmDownload { param($Uri, $OutFile) $state.OutFiles.Add($OutFile); [System.IO.File]::WriteAllBytes($OutFile, $state.Bytes) }.GetNewClosure()
        Mock -ModuleName TestVmImage Convert-TestVmImage { param($Source, $Destination) $state.Destinations.Add($Destination); Set-Content -LiteralPath $Destination -Value 'vhdx' }.GetNewClosure()
        Get-TestVmBaseImage -CacheDir $script:Cache | Should -Be $base
        foreach ($other in $others) { Test-Path -LiteralPath $other | Should -BeTrue }
        Split-Path -Leaf $script:State.OutFiles[0] | Should -Match ('^' + [regex]::Escape($script:ImgName) + '\.[0-9a-f]{32}\z')
        Split-Path -Leaf $script:State.Destinations[0] | Should -Match ('^' + [regex]::Escape("base-$script:ImgHash.vhdx") + '\.[0-9a-f]{32}\.partial\z')
        Test-Path -LiteralPath $script:State.OutFiles[0] | Should -BeFalse
        Test-Path -LiteralPath $script:State.Destinations[0] | Should -BeFalse
        # A second run gets names of its own.
        Remove-Item -LiteralPath $base -Force
        Get-TestVmBaseImage -CacheDir $script:Cache | Out-Null
        $script:State.OutFiles[1] | Should -Not -Be $script:State.OutFiles[0]
        $script:State.Destinations[1] | Should -Not -Be $script:State.Destinations[0]
    }

    It 'keeps the base another run finished first and drops its own conversion' {
        $base = Join-Path $script:Cache "base-$script:ImgHash.vhdx"
        Mock -ModuleName TestVmImage Convert-TestVmImage {
            param($Source, $Destination)
            Set-Content -LiteralPath $Destination -Value 'ours'
            Set-Content -LiteralPath $base -Value 'theirs'
        }.GetNewClosure()
        Get-TestVmBaseImage -CacheDir $script:Cache | Should -Be $base
        (Get-Content -LiteralPath $base -Raw).Trim() | Should -BeExactly 'theirs'
        @(Get-ChildItem -LiteralPath $script:Cache -Filter '*.partial').Count | Should -Be 0
    }

    It 'makes the converted partial dense before it becomes the base' {
        Mock -ModuleName TestVmImage Copy-TestVmDenseFile {}
        $script:BaseOut = Get-TestVmBaseImage -CacheDir $script:Cache
        Should -Invoke -ModuleName TestVmImage Copy-TestVmDenseFile -Times 1 -Exactly -ParameterFilter {
            $Path -like '*.partial' -and $Path.StartsWith("$($script:BaseOut).")
        }
    }

    It 'makes an already cached base dense (a sparse base from an earlier version)' {
        Get-TestVmBaseImage -CacheDir $script:Cache | Out-Null
        Mock -ModuleName TestVmImage Copy-TestVmDenseFile {}
        $script:BaseOut = Get-TestVmBaseImage -CacheDir $script:Cache
        Should -Invoke -ModuleName TestVmImage Copy-TestVmDenseFile -Times 1 -Exactly -ParameterFilter { $Path -eq $script:BaseOut }
    }

    It 'does not require qemu-img when the base is already cached' {
        Get-TestVmBaseImage -CacheDir $script:Cache | Out-Null
        Mock -ModuleName TestVmImage Get-QemuImgPath { $null }
        { Get-TestVmBaseImage -CacheDir $script:Cache } | Should -Not -Throw
    }
}

Describe 'Convert-TestVmImage' {
    It 'runs qemu-img convert to a dynamic vhdx' -Skip:(-not $IsWindows) {
        $dir = New-Dir
        New-Item -ItemType Directory -Path $dir | Out-Null
        $src = Join-Path $dir 'in put.img'
        $log = Join-Path $dir 'args.txt'
        $fake = Join-Path $dir 'qemu-img.cmd'
        Set-Content -LiteralPath $fake -Value "@echo %* > `"$log`"" -Encoding ascii
        Mock -ModuleName TestVmImage Get-QemuImgPath { $fake }.GetNewClosure()
        & (Get-Module TestVmImage) { Convert-TestVmImage -Source $args[0] -Destination 'out.vhdx' } $src
        (Get-Content -LiteralPath $log -Raw) | Should -Match ([regex]::Escape("convert -O vhdx -o subformat=dynamic `"$src`" out.vhdx"))
    }
}

Describe 'Copy-TestVmDenseFile' {
    It 'leaves a file that is not sparse untouched' {
        $file = New-Dir
        [System.IO.File]::WriteAllBytes($file, [byte[]](1..64))
        $before = (Get-Item -LiteralPath $file).LastWriteTimeUtc
        Start-Sleep -Milliseconds 50
        InModuleScope TestVmImage -Parameters @{ File = $file } { param($File) Copy-TestVmDenseFile -Path $File }
        (Get-Item -LiteralPath $file).LastWriteTimeUtc | Should -Be $before
    }
    It 'replaces a sparse file with a non-sparse copy of the same bytes' -Skip:(-not $IsWindows) {
        $file = New-Dir
        $bytes = [byte[]]::new(3MB)
        $bytes[0] = 7; $bytes[-1] = 9
        [System.IO.File]::WriteAllBytes($file, $bytes)
        & "$env:SystemRoot\System32\fsutil.exe" sparse setflag $file | Out-Null
        (Get-Item -LiteralPath $file).Attributes.HasFlag([System.IO.FileAttributes]::SparseFile) | Should -BeTrue -Because 'the fixture must start sparse'
        Mock -ModuleName TestVmImage Write-Info {}
        InModuleScope TestVmImage -Parameters @{ File = $file } { param($File) Copy-TestVmDenseFile -Path $File }
        (Get-Item -LiteralPath $file).Attributes.HasFlag([System.IO.FileAttributes]::SparseFile) | Should -BeFalse
        $expected = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData($bytes)).Replace('-', '')
        (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash | Should -Be $expected
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $file) -Filter "$(Split-Path -Leaf $file).*.dense") | Should -BeNullOrEmpty
    }
}
