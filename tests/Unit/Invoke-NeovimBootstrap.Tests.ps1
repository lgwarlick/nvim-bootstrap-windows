#Requires -Version 5.1
# Unit tests for the orchestrator, steps 0-3 (ARCHITECTURE.md, "Execution flow" and "Exit codes"; ADR-025). Written
# before the functions exist. The sandbox keeps the run log away from the real user profile.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-NeovimBootstrap' -Tag 'NotImplemented' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive

        # The machine: everything is already in the desired state. Each test changes what it needs.
        $script:elevated = $true
        $script:supported = $true
        $script:wingetAvailable = $true
        $script:statuses = @{ Git = 'Ok'; Python = 'Ok' }
        $script:foundVersions = @{ Git = '2.56.1'; Python = '3.14.10' }
        $script:neovim = [version] '0.12.6'
        $script:treeSitterPath = 'X:\tree-sitter.exe'
        $script:downgradeAnswer = $false
        $script:showFixture = 'winget-show-neovim-offered'

        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'show') { return Get-FixtureOutput -Name $script:showFixture }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { throw 'Unexpected Invoke-NeovimHeadless call.' }
        Mock -ModuleName NeovimBootstrap Test-IsElevated { $script:elevated }
        Mock -ModuleName NeovimBootstrap Test-SupportedArchitecture { $script:supported }
        Mock -ModuleName NeovimBootstrap Test-WinGetAvailable { $script:wingetAvailable }
        Mock -ModuleName NeovimBootstrap Get-ReleaseManifest { Get-SampleReleaseManifest }
        Mock -ModuleName NeovimBootstrap Find-Executable { $script:treeSitterPath }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { [version] '0.27.2' }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{
                Name         = $Dependency.Name
                Status       = $script:statuses[$Dependency.Name]
                FoundVersion = [version] $script:foundVersions[$Dependency.Name]
            }
        }
        Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:neovim }
        Mock -ModuleName NeovimBootstrap Confirm-NeovimDowngrade { $script:downgradeAnswer }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'with the real installing functions' {
        It 'exits 0 and installs nothing when nothing needs to change' {
            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
                $Command -eq 'install'
            }
        }

        It 'exits 0 and installs nothing with -WhatIf on a fresh machine (FR-71)' {
            $script:statuses = @{ Git = 'Missing'; Python = 'Missing' }
            $script:neovim = $null
            $script:treeSitterPath = $null

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
                $Command -eq 'install'
            }
        }
    }

    Context 'with mocked installing functions' {
        BeforeEach {
            Mock -ModuleName NeovimBootstrap Install-Dependency { }
            Mock -ModuleName NeovimBootstrap Install-Neovim { }
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli { }

            function Assert-NothingInstalled {
                foreach ($name in 'Install-Dependency', 'Install-Neovim', 'Install-TreeSitterCli') {
                    Should -Invoke -ModuleName NeovimBootstrap $name -Times 0 -Exactly
                }
            }
        }

        It 'exits 3 before any install when the session is not elevated (NFR-02)' {
            $script:elevated = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*elevated*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when the architecture is not x64 (NFR-08)' {
            $script:supported = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*x64*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when WinGet is missing' {
            $script:wingetAvailable = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*WinGet*'
            Assert-NothingInstalled
        }

        It 'exits 3 for a dependency below minimum, even when another one is missing (FR-22)' {
            $script:statuses = @{ Git = 'Missing'; Python = 'BelowMinimum' }
            $script:foundVersions.Python = '3.8.1'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*Python*'
            $result.Message | Should -BeLike '*3.8.1*'
            $result.Message | Should -BeLike '*3.10*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when Neovim was not installed by WinGet (FR-13)' {
            $script:statuses.Git = 'Missing'
            Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { throw 'Neovim was not installed by WinGet.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*not installed by WinGet*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when WinGet no longer offers a needed version' {
            $script:statuses.Git = 'Missing'
            $script:showFixture = 'winget-show-version-not-offered'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*Git*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when the downgrade is declined, <Case> (FR-12)' -ForEach @(
            @{ Case = 'without switches'; Arguments = @{} }
            @{ Case = 'and -Force does not approve it'; Arguments = @{ Force = $true } }
        ) {
            $script:statuses.Git = 'Missing'
            $script:neovim = [version] '0.13.0'

            $result = InModuleScope NeovimBootstrap -Parameters @{ Switches = $Arguments } {
                param($Switches) Invoke-NeovimBootstrap @Switches
            }

            $result.ExitCode | Should -Be 3
            Assert-NothingInstalled
        }

        It 'approves the downgrade in the prompt and passes the approval on (FR-12)' {
            $script:neovim = [version] '0.13.0'
            $script:downgradeAnswer = $true

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Install-Neovim -Times 1 -Exactly -ParameterFilter {
                $AllowDowngrade
            }
        }

        It 'approves the downgrade with -AllowNeovimDowngrade, without a prompt (FR-12)' {
            $script:neovim = [version] '0.13.0'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -AllowNeovimDowngrade }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimDowngrade -Times 0 -Exactly
            Should -Invoke -ModuleName NeovimBootstrap Install-Neovim -Times 1 -Exactly -ParameterFilter {
                $AllowDowngrade
            }
        }

        It 'exits 1 when installing a dependency fails, and stops there' {
            $script:statuses.Git = 'Missing'
            Mock -ModuleName NeovimBootstrap Install-Dependency { throw 'winget install failed.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*winget install failed*'
            Should -Invoke -ModuleName NeovimBootstrap Install-Neovim -Times 0 -Exactly
        }

        It 'exits 1 and names the dependencies it kept when a later step fails (ADR-020)' {
            $script:statuses.Git = 'Missing'
            $script:neovim = $null
            Mock -ModuleName NeovimBootstrap Install-Neovim { throw 'winget install failed.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*Git*'
            $result.Message | Should -Not -BeLike '*Python*'
        }
    }
}
