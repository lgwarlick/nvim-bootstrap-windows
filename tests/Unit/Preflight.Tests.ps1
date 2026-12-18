#Requires -Version 5.1
# Unit tests for the preflight functions (PHASE-03-installation.md, "Step 0").

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Test-IsElevated' {
    It 'reports whether this session is elevated (NFR-02)' {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $expected = ([Security.Principal.WindowsPrincipal] $identity).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)

        InModuleScope NeovimBootstrap { Test-IsElevated } | Should -Be $expected
    }
}

Describe 'Test-SupportedArchitecture' {
    BeforeEach {
        $originalArchitecture = $env:PROCESSOR_ARCHITECTURE
        $originalWow = $env:PROCESSOR_ARCHITEW6432
        $env:PROCESSOR_ARCHITEW6432 = $null
    }

    AfterEach {
        $env:PROCESSOR_ARCHITECTURE = $originalArchitecture
        $env:PROCESSOR_ARCHITEW6432 = $originalWow
    }

    It 'returns <Expected> for <Architecture> (NFR-08)' -ForEach @(
        @{ Architecture = 'AMD64'; Expected = $true }
        @{ Architecture = 'ARM64'; Expected = $false }
        @{ Architecture = 'x86'; Expected = $false }
    ) {
        $env:PROCESSOR_ARCHITECTURE = $Architecture

        InModuleScope NeovimBootstrap { Test-SupportedArchitecture } | Should -Be $Expected
    }

    It 'returns <Expected> for 32-bit PowerShell on a <Machine> machine (NFR-08)' -ForEach @(
        @{ Machine = 'AMD64'; Expected = $true }
        @{ Machine = 'ARM64'; Expected = $false }
    ) {
        # A 32-bit process sees x86 here; Windows puts the machine's architecture in PROCESSOR_ARCHITEW6432.
        $env:PROCESSOR_ARCHITECTURE = 'x86'
        $env:PROCESSOR_ARCHITEW6432 = $Machine

        InModuleScope NeovimBootstrap { Test-SupportedArchitecture } | Should -Be $Expected
    }

    It 'returns false when the architecture is not set' {
        $env:PROCESSOR_ARCHITECTURE = $null

        InModuleScope NeovimBootstrap { Test-SupportedArchitecture } | Should -BeFalse
    }
}

Describe 'Test-WinGetAvailable' {
    BeforeEach {
        $originalPath = $env:PATH
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $windowsApps = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
        New-Item -ItemType Directory -Path $windowsApps | Out-Null
        $env:PATH = $windowsApps
    }

    AfterEach {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns true when winget.exe is an alias in WindowsApps, its normal location' {
        New-Item -ItemType File -Path (Join-Path $windowsApps 'winget.exe') | Out-Null

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeTrue
    }

    It 'returns false when winget.exe is not on PATH' {
        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeFalse
    }

    It 'finds winget.exe in a later PATH entry, skipping empty and quoted entries' {
        $tools = Join-Path $sandbox.Root 'Tools Folder'
        New-Item -ItemType Directory -Path $tools | Out-Null
        New-Item -ItemType File -Path (Join-Path $tools 'winget.exe') | Out-Null
        $env:PATH = $windowsApps + ';;"' + $tools + '"'

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeTrue
    }

    It 'does not count a folder named winget.exe' {
        New-Item -ItemType Directory -Path (Join-Path $windowsApps 'winget.exe') | Out-Null

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeFalse
    }

    It 'returns false when PATH is empty' {
        $env:PATH = ''

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeFalse
    }
}

Describe 'Get-UnofferedPackage' {
    BeforeEach {
        # Fixture per package ID; packages not listed are offered.
        $script:showFixtures = @{}
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            $name = 'winget-show-neovim-offered'
            if ($script:showFixtures.ContainsKey($Id)) {
                $name = $script:showFixtures[$Id]
            }
            Get-FixtureOutput -Name $name
        }
        $packages = @(
            @{ WinGetId = 'Neovim.Neovim'; Version = '0.12.6' }
            @{ WinGetId = 'zig.zig'; Version = '0.17.1' }
        )
    }

    It 'returns nothing when WinGet offers every version' {
        InModuleScope NeovimBootstrap -Parameters @{ Packages = $packages } {
            param($Packages)
            Get-UnofferedPackage -Package $Packages
        } | Should -BeNullOrEmpty

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 2 -Exactly -ParameterFilter { $Command -eq 'show' }
        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Id -eq 'zig.zig' -and $Version -eq '0.17.1'
        }
    }

    It 'returns the package ID and version that WinGet no longer offers (known issue 4)' {
        $script:showFixtures['zig.zig'] = 'winget-show-version-not-offered'

        $unoffered = @(InModuleScope NeovimBootstrap -Parameters @{ Packages = $packages } {
                param($Packages)
                Get-UnofferedPackage -Package $Packages
            })

        $unoffered.Count | Should -Be 1
        $unoffered[0].WinGetId | Should -Be 'zig.zig'
        $unoffered[0].Version | Should -Be '0.17.1'
    }

    It 'checks every package, so all missing versions are reported together' {
        $script:showFixtures['Neovim.Neovim'] = 'winget-show-version-not-offered'
        $script:showFixtures['zig.zig'] = 'winget-show-version-not-offered'

        @(InModuleScope NeovimBootstrap -Parameters @{ Packages = $packages } {
                param($Packages)
                Get-UnofferedPackage -Package $Packages
            }).Count | Should -Be 2
    }

    It 'treats a package WinGet does not know at all as not offered' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { Get-FixtureOutput -Name 'winget-list-not-installed' }

        @(InModuleScope NeovimBootstrap -Parameters @{ Packages = $packages } {
                param($Packages)
                Get-UnofferedPackage -Package $Packages
            }).Count | Should -Be 2
    }

    It 'calls WinGet not at all when nothing will be installed' {
        InModuleScope NeovimBootstrap { Get-UnofferedPackage -Package @() } | Should -BeNullOrEmpty

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly
    }

    It 'passes on a WinGet failure, which is not an answer about the version' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw 'winget show zig.zig failed with exit code 0x8A15000F.' }

        { InModuleScope NeovimBootstrap -Parameters @{ Packages = $packages } {
                param($Packages)
                Get-UnofferedPackage -Package $Packages
            } } | Should -Throw '*0x8A15000F*'
    }

    It 'changes nothing: only WinGet show is used' {
        InModuleScope NeovimBootstrap -Parameters @{ Packages = $packages } {
            param($Packages)
            Get-UnofferedPackage -Package $Packages
        } | Out-Null

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter { $Command -ne 'show' }
    }
}
