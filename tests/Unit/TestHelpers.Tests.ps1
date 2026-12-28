#Requires -Version 5.1
# Self-tests for the shared test helpers: the sandbox and the isolation guard. The guard only inspects paths, so the
# tests that point a variable at the real user profile never read or write there.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force

    $names = 'LOCALAPPDATA', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME', 'NVIM_APPNAME'
    function Get-EnvironmentSnapshot {
        ($names | ForEach-Object { "$_=" + [Environment]::GetEnvironmentVariable($_) }) -join '|'
    }
    $realLocalAppData = $env:LOCALAPPDATA
}

AfterAll {
    Remove-Module -Name TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Import-ModuleUnderTest' {
    It 'loads NeovimBootstrap from the repository' {
        Import-ModuleUnderTest

        (Get-Module NeovimBootstrap).ModuleBase | Should -Be (Join-Path $repoRoot 'src')
        Remove-Module NeovimBootstrap
    }
}

Describe 'Enter-TestSandbox and Exit-TestSandbox' {
    BeforeEach {
        $before = Get-EnvironmentSnapshot
        $sandbox = $null
    }

    AfterEach {
        if ($sandbox) { Exit-TestSandbox -Sandbox $sandbox }
    }

    It 'points <Name> at an existing folder inside the sandbox' -ForEach @(
        @{ Name = 'LOCALAPPDATA' }
        @{ Name = 'XDG_CONFIG_HOME' }
        @{ Name = 'XDG_DATA_HOME' }
    ) {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $value = [Environment]::GetEnvironmentVariable($Name)

        $sandbox.Root | Should -BeLike "$TestDrive\*"
        $value | Should -BeLike "$($sandbox.Root)\*"
        Test-Path -LiteralPath $value -PathType Container | Should -BeTrue
    }

    It 'points XDG_CACHE_HOME at an existing folder inside the sandbox, through the short name of TestDrive' {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $shortTestDrive = (New-Object -ComObject Scripting.FileSystemObject).GetFolder([string] $TestDrive).ShortPath

        $env:XDG_CACHE_HOME | Should -Be (Join-Path $shortTestDrive "$(Split-Path -Leaf $sandbox.Root)\c")
        Test-Path -LiteralPath $env:XDG_CACHE_HOME -PathType Container | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $sandbox.Root 'c') -PathType Container | Should -BeTrue
    }

    It 'gives each sandbox in one TestDrive its own folder' {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $firstRoot = $sandbox.Root
        Exit-TestSandbox -Sandbox $sandbox
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive

        $sandbox.Root | Should -Not -Be $firstRoot
    }

    It 'removes the cache folder on exit, with the files in it, and nothing else' {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $root = $sandbox.Root
        $luacPath = Join-Path $root 'c\nvim\luac'
        New-Item -ItemType Directory -Path $luacPath | Out-Null
        # Longer than 260 characters in total, as Neovim's cache files can be by their long path.
        [System.IO.File]::WriteAllText("\\?\$luacPath\$('n' * 240)", 'cache')
        Exit-TestSandbox -Sandbox $sandbox
        $sandbox = $null

        Test-Path -LiteralPath (Join-Path $root 'c') | Should -BeFalse
        (Get-ChildItem -LiteralPath $root).Name | Sort-Object | Should -Be 'd', 'l', 'x'
    }

    It 'clears <Name>, which could lead Neovim out of the sandbox' -ForEach @(
        @{ Name = 'XDG_STATE_HOME' }
        @{ Name = 'NVIM_APPNAME' }
    ) {
        $original = [Environment]::GetEnvironmentVariable($Name)
        try {
            [Environment]::SetEnvironmentVariable($Name, 'outside')
            $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive

            [Environment]::GetEnvironmentVariable($Name) | Should -BeNullOrEmpty
            Exit-TestSandbox -Sandbox $sandbox
            $sandbox = $null
            [Environment]::GetEnvironmentVariable($Name) | Should -Be 'outside'
        }
        finally {
            if ($sandbox) { Exit-TestSandbox -Sandbox $sandbox; $sandbox = $null }
            [Environment]::SetEnvironmentVariable($Name, $original)
        }
    }

    It 'restores the environment on exit' {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Get-EnvironmentSnapshot | Should -Not -Be $before

        Exit-TestSandbox -Sandbox $sandbox
        $sandbox = $null

        Get-EnvironmentSnapshot | Should -Be $before
    }

    It 'refuses a folder outside the temporary folder and leaves the environment unchanged' {
        { Enter-TestSandbox -TestDrivePath $env:USERPROFILE } | Should -Throw '*isolation guard*'

        Get-EnvironmentSnapshot | Should -Be $before
    }
}

Describe 'Assert-TestSandbox' {
    It 'fails outside a sandbox' {
        { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw '*isolation guard*'
    }

    Context 'inside a sandbox' {
        BeforeEach { $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive }
        AfterEach { Exit-TestSandbox -Sandbox $sandbox }

        It 'passes' {
            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Not -Throw
        }

        It 'passes for an extra path inside the sandbox that does not exist yet' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path (Join-Path $sandbox.Root 'new\nvim') } |
                Should -Not -Throw
        }

        It 'fails when <Name> points at the real user profile' -ForEach @(
            @{ Name = 'LOCALAPPDATA' }
            @{ Name = 'XDG_CONFIG_HOME' }
            @{ Name = 'XDG_DATA_HOME' }
            @{ Name = 'XDG_CACHE_HOME' }
        ) {
            [Environment]::SetEnvironmentVariable($Name, $realLocalAppData)

            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw "*isolation guard*$Name*"
        }

        It 'fails when <Name> is not set' -ForEach @(
            @{ Name = 'LOCALAPPDATA' }
            @{ Name = 'XDG_CONFIG_HOME' }
            @{ Name = 'XDG_DATA_HOME' }
            @{ Name = 'XDG_CACHE_HOME' }
        ) {
            [Environment]::SetEnvironmentVariable($Name, $null)

            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw "*isolation guard*$Name*"
        }

        It 'fails when <Name> is set again' -ForEach @(
            @{ Name = 'XDG_STATE_HOME' }
            @{ Name = 'NVIM_APPNAME' }
        ) {
            [Environment]::SetEnvironmentVariable($Name, 'outside')

            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw "*isolation guard*$Name*"
        }

        It 'fails for an extra path in the real user profile' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path (Join-Path $realLocalAppData 'nvim') } |
                Should -Throw '*isolation guard*'
        }

        It 'fails for a path that leaves TestDrive through .. after its short name' {
            $shortTestDrive = Split-Path -Parent (Split-Path -Parent $env:XDG_CACHE_HOME)

            { Assert-TestSandbox -TestDrivePath $TestDrive -Path "$shortTestDrive\..\nvim" } |
                Should -Throw '*isolation guard*'
        }

        It 'fails for a path that leaves the sandbox through ..' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path "$TestDrive\..\nvim" } |
                Should -Throw '*isolation guard*'
        }

        It 'fails for a sibling folder that only shares the name prefix' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path "$TestDrive-other\nvim" } |
                Should -Throw '*isolation guard*'
        }

        It 'fails for a path below a junction, which could lead anywhere' {
            # The junction points to another folder in TestDrive, so cleanup can never reach real files.
            $target = Join-Path $TestDrive 'junction-target'
            $link = Join-Path $sandbox.Root 'link'
            New-Item -ItemType Directory -Path $target -Force | Out-Null
            New-Item -ItemType Junction -Path $link -Value $target | Out-Null
            try {
                { Assert-TestSandbox -TestDrivePath $TestDrive -Path (Join-Path $link 'nvim') } |
                    Should -Throw '*isolation guard*'
            }
            finally {
                [System.IO.Directory]::Delete($link)
            }
        }
    }
}

Describe 'Fixture index' {
    BeforeAll {
        $fixtureRoot = Join-Path $repoRoot 'tests\Fixtures'
        $index = Import-PowerShellDataFile -LiteralPath (Join-Path $fixtureRoot 'Fixtures.psd1')
    }

    It 'records a valid origin for every fixture' {
        $index.Count | Should -BeGreaterThan 0
        foreach ($name in $index.Keys) {
            $index[$name].Origin | Should -BeIn 'Captured', 'Derived', 'Constructed' -Because $name
            $index[$name].Details | Should -Not -BeNullOrEmpty -Because $name
            if ($index[$name].Origin -eq 'Captured') {
                $index[$name].Command | Should -Not -BeNullOrEmpty -Because $name
            }
            if ($index[$name].Origin -eq 'Derived') {
                $index.Keys | Should -Contain $index[$name].DerivedFrom -Because $name
                $index[$index[$name].DerivedFrom].Origin | Should -Be 'Captured' -Because $name
            }
        }
    }

    It 'lists every fixture text file exactly once, and no missing file' {
        $listed = @($index.Values | Where-Object { $_.ContainsKey('File') } | ForEach-Object { $_.File } | Sort-Object)
        $onDisk = @(Get-ChildItem -LiteralPath $fixtureRoot -Recurse -File -Filter '*.txt' |
                ForEach-Object { $_.FullName.Substring($fixtureRoot.Length + 1) } | Sort-Object)

        $listed -join '|' | Should -Be ($onDisk -join '|')
    }
}

Describe 'Get-FixtureOutput' {
    It 'returns <Name> with exit code <ExitCode> and a line like "<Line>"' -ForEach @(
        @{ Name = 'winget-list-neovim-same'; ExitCode = 0; Line = 'Neovim Neovim.Neovim 0.12.6  0.12.7    winget' }
        @{ Name = 'winget-list-neovim-same-no-update'; ExitCode = 0; Line = 'Neovim Neovim.Neovim 0.12.6  winget' }
        @{ Name = 'winget-list-neovim-older'; ExitCode = 0; Line = 'Neovim Neovim.Neovim 0.11.5  0.12.7    winget' }
        @{ Name = 'winget-list-neovim-newer'; ExitCode = 0; Line = 'Neovim Neovim.Neovim 0.13.0  winget' }
        @{ Name = 'winget-list-not-installed'; ExitCode = -1978335212; Line = 'No installed package found*' }
        @{ Name = 'winget-show-neovim-offered'; ExitCode = 0; Line = 'Version: 0.12.6' }
        @{ Name = 'winget-show-version-not-offered'; ExitCode = -1978335209; Line = 'No version found matching: 0.0.1' }
        @{ Name = 'nvim-version-same'; ExitCode = 0; Line = 'NVIM v0.12.6' }
        @{ Name = 'nvim-version-older'; ExitCode = 0; Line = 'NVIM v0.11.5' }
        @{ Name = 'nvim-version-newer'; ExitCode = 0; Line = 'NVIM v0.13.0' }
    ) {
        $result = Get-FixtureOutput -Name $Name

        $result.ExitCode | Should -Be $ExitCode
        @($result.Output -like $Line).Count | Should -Be 1
    }

    It 'returns the output as separate lines, like a captured native command' {
        $output = (Get-FixtureOutput -Name 'nvim-version-same').Output

        $output.Count | Should -Be 4
        $output -match '[\r\n]' | Should -BeNullOrEmpty
    }

    It 'returns an array for one-line output' {
        , (Get-FixtureOutput -Name 'winget-list-not-installed').Output | Should -BeOfType [string[]]
    }

    It 'fails for an unknown name' {
        { Get-FixtureOutput -Name 'no-such-fixture' } | Should -Throw "*no-such-fixture*"
    }

    It 'fails for a fixture without output' {
        { Get-FixtureOutput -Name 'python-store-alias' } | Should -Throw '*python-store-alias*'
    }

    It 'can be returned from a mock in the module under test' {
        Import-ModuleUnderTest
        try {
            Mock -ModuleName NeovimBootstrap Invoke-WinGet { Get-FixtureOutput -Name 'winget-list-not-installed' }

            $result = InModuleScope NeovimBootstrap { Invoke-WinGet -Command list -Id 'zig.zig' }

            $result.ExitCode | Should -Be -1978335212
        }
        finally {
            Remove-Module NeovimBootstrap
        }
    }
}

Describe 'Add-StoreAliasStub' {
    It 'creates an empty python.exe in the WindowsApps folder of the sandbox' {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        try {
            $stub = Add-StoreAliasStub -TestDrivePath $TestDrive

            $stub | Should -Be (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\python.exe')
            (Get-Item -LiteralPath $stub).Length | Should -Be 0
        }
        finally {
            Exit-TestSandbox -Sandbox $sandbox
        }
    }

    It 'refuses to run outside a sandbox' {
        { Add-StoreAliasStub -TestDrivePath $TestDrive } | Should -Throw '*isolation guard*'
    }
}

Describe 'New-PreviousRelease and Copy-CurrentRelease' {
    BeforeAll {
        $source = Join-Path $repoRoot 'src'
        $release = Join-Path $TestDrive 'previous'
        $pins = Import-PowerShellDataFile -LiteralPath (Join-Path $repoRoot 'tests\Fixtures\PreviousRelease.psd1')

        function Get-ReleaseFile {
            param([string] $Path)
            @(Get-FileSnapshot -Path $Path | ForEach-Object { "$($_.Path.Substring($Path.Length))|$($_.Hash)" })
        }

        New-PreviousRelease -Path $release
        $changed = @(Compare-Object (Get-ReleaseFile $source) (Get-ReleaseFile $release) |
                ForEach-Object { $_.InputObject.Split('|')[0] } | Sort-Object -Unique)
        $manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $release 'ReleaseManifest.psd1')
        $lock = [System.IO.File]::ReadAllText((Join-Path $release 'config\lazy-lock.json')) | ConvertFrom-Json
        $lua = [System.IO.File]::ReadAllText((Join-Path $release 'config\lua\config\pins.lua'))
    }

    It 'changes only the files that hold pins' {
        $changed | Should -Be '\config\lazy-lock.json', '\config\lua\config\pins.lua', '\ReleaseManifest.psd1'
    }

    It 'has the pins of the fixture' {
        $manifest.ReleaseVersion | Should -Be $pins.ReleaseVersion
        $manifest.Neovim.Version | Should -Be $pins.Neovim
        $manifest.TreeSitterCli.Version | Should -Be $pins.TreeSitterCli
        foreach ($name in $pins.Plugins.Keys) { $lock.$name.commit | Should -Be $pins.Plugins[$name] }
        foreach ($name in $pins.MasonTools.Keys) { $lua | Should -BeLike "*``['$name'``] = '$($pins.MasonTools[$name])',*" }
    }

    It 'is older than the current release' {
        $current = Import-PowerShellDataFile -LiteralPath (Join-Path $source 'ReleaseManifest.psd1')
        [version] $pins.ReleaseVersion | Should -BeLessThan ([version] $current.ReleaseVersion)
        [version] $pins.Neovim | Should -BeLessThan ([version] $current.Neovim.Version)
        [version] $pins.TreeSitterCli | Should -BeLessThan ([version] $current.TreeSitterCli.Version)
    }

    It 'does not replace an existing folder' {
        { New-PreviousRelease -Path $release } | Should -Throw '*already exists*'
    }

    It 'becomes the current release' {
        $copy = Join-Path $TestDrive 'upgraded'
        New-PreviousRelease -Path $copy
        Copy-CurrentRelease -Path $copy
        Get-ReleaseFile $copy | Should -Be (Get-ReleaseFile $source)
    }
}

Describe 'Get-FileSnapshot and Get-LostFile' {
    BeforeEach {
        # A new folder for each test: TestDrive is shared by the tests of a block.
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $folders = @{
            ConfigPath = Join-Path $root 'nvim'
            DataPath   = Join-Path $root 'nvim-data'
            BackupRoot = Join-Path $root 'backups'
        }
        $file = Join-Path $folders.ConfigPath 'lua\mine.lua'
        New-Item -ItemType Directory -Path (Split-Path -Parent $file), $folders.DataPath -Force | Out-Null
        [System.IO.File]::WriteAllText($file, '-- mine')
        [System.IO.File]::WriteAllText((Join-Path $folders.DataPath 'history'), 'history')
        $snapshot = @(Get-FileSnapshot -Path $folders.ConfigPath, $folders.DataPath, (Join-Path $root 'missing'))
        $backup = Join-Path $folders.BackupRoot '2026-11-25T14-03-07'
    }

    It 'lists every file with its hash' {
        $snapshot.Count | Should -Be 2
        $snapshot[0].Path | Should -Be $file
        $snapshot[0].Hash | Should -Be (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    }

    It 'reports nothing when every file is where it was' {
        Get-LostFile -Snapshot $snapshot @folders | Should -BeNullOrEmpty
    }

    It 'accepts a file that was moved to its place in a backup' {
        New-Item -ItemType Directory -Path $backup -Force | Out-Null
        [System.IO.Directory]::Move($folders.ConfigPath, (Join-Path $backup 'config'))

        Get-LostFile -Snapshot $snapshot @folders | Should -BeNullOrEmpty
    }

    It 'reports a file that <Case>' -ForEach @(
        @{ Case = 'is gone'; Target = 'aside' }
        @{ Case = 'is in a backup, but not at its place'; Target = 'backups\2026-11-25T14-03-07\other' }
    ) {
        $destination = Join-Path $root $Target
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        [System.IO.Directory]::Move($folders.ConfigPath, $destination)

        Get-LostFile -Snapshot $snapshot @folders | Should -Be $file
    }

    It 'reports a file whose content changed' {
        [System.IO.File]::WriteAllText($file, '-- other')

        Get-LostFile -Snapshot $snapshot @folders | Should -Be $file
    }
}
