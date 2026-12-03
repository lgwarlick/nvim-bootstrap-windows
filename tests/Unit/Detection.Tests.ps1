#Requires -Version 5.1
# Unit tests for the detection functions (PHASE-03-installation.md, "Detection"). Written before the functions exist.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Find-Executable' -Tag 'NotImplemented' {
    BeforeEach {
        $originalPath = $env:PATH
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $stub = Add-StoreAliasStub -TestDrivePath $TestDrive
        $stubFolder = Split-Path -Parent $stub
        $realFolder = Join-Path $sandbox.Root 'Python'
        New-Item -ItemType Directory -Path $realFolder | Out-Null
        $real = Join-Path $realFolder 'python.exe'
        New-Item -ItemType File -Path $real | Out-Null
    }

    AfterEach {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns the full path of a program on PATH' {
        $env:PATH = $realFolder

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -Be $real
    }

    It 'ignores the Store alias stub' {
        $env:PATH = $stubFolder

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -BeNullOrEmpty
    }

    It 'finds the real program behind the Store alias stub' {
        $env:PATH = "$stubFolder;$realFolder"

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -Be $real
    }
}

Describe 'Get-InstalledNeovimVersion' -Tag 'NotImplemented' {
    BeforeEach {
        $script:listFixture = 'winget-list-neovim-same'
        $script:versionFixture = 'nvim-version-same'
        $script:neovimPath = 'X:\Neovim\bin\nvim.exe'
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { Get-FixtureOutput -Name $script:listFixture }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { Get-FixtureOutput -Name $script:versionFixture }
        Mock -ModuleName NeovimBootstrap Find-Executable { $script:neovimPath }
    }

    It 'returns <Expected> from <ListFixture> (FR-11)' -ForEach @(
        @{ ListFixture = 'winget-list-neovim-same'; VersionFixture = 'nvim-version-same'; Expected = '0.12.6' }
        @{ ListFixture = 'winget-list-neovim-same-no-update'; VersionFixture = 'nvim-version-same'; Expected = '0.12.6' }
        @{ ListFixture = 'winget-list-neovim-older'; VersionFixture = 'nvim-version-older'; Expected = '0.11.5' }
        @{ ListFixture = 'winget-list-neovim-newer'; VersionFixture = 'nvim-version-newer'; Expected = '0.13.0' }
    ) {
        $script:listFixture = $ListFixture
        $script:versionFixture = $VersionFixture

        $version = InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' }

        $version | Should -Be ([version] $Expected)
    }

    It 'returns nothing when Neovim is absent (FR-11)' {
        $script:listFixture = 'winget-list-not-installed'
        $script:neovimPath = $null

        InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } |
            Should -BeNullOrEmpty
    }

    It 'fails when Neovim is on PATH but was not installed by WinGet (FR-13)' {
        $script:listFixture = 'winget-list-not-installed'

        { InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } } |
            Should -Throw '*not installed by WinGet*'
    }
}

Describe 'Get-DependencyStatus' -Tag 'NotImplemented' {
    BeforeEach {
        $script:foundPath = 'X:\Git\git.exe'
        $script:foundVersion = [version] '2.56.1'
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw 'Unexpected Invoke-WinGet call.' }
        Mock -ModuleName NeovimBootstrap Find-Executable { $script:foundPath }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { $script:foundVersion }
        $git = (Get-SampleReleaseManifest).Dependencies[0]
    }

    It 'returns Missing when the program is not found (FR-21)' {
        $script:foundPath = $null

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Name | Should -Be 'Git'
        $status.Status | Should -Be 'Missing'
    }

    It 'returns <Expected> for version <Found> with minimum 2.19.0 (FR-21, FR-22)' -ForEach @(
        @{ Found = '2.56.1'; Expected = 'Ok' }
        @{ Found = '2.19.0'; Expected = 'Ok' }
        @{ Found = '2.9.0'; Expected = 'BelowMinimum' }
    ) {
        $script:foundVersion = [version] $Found

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Status | Should -Be $Expected
        $status.FoundVersion | Should -Be ([version] $Found)
    }
}

Describe 'Get-DependencyStatus with the Python Store alias' -Tag 'NotImplemented' {
    BeforeEach {
        $originalPath = $env:PATH
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $env:PATH = Split-Path -Parent (Add-StoreAliasStub -TestDrivePath $TestDrive)
    }

    AfterEach {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns Missing and never runs the stub' {
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { throw 'The stub must not be run.' }
        $python = (Get-SampleReleaseManifest).Dependencies[1]

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $python } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Status | Should -Be 'Missing'
        Should -Invoke -ModuleName NeovimBootstrap Get-ExecutableVersion -Times 0 -Exactly
    }
}
