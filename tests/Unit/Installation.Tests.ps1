#Requires -Version 5.1
# Unit tests for the installing functions (PHASE-03-installation.md, "Steps 1-3"). Written before the functions exist.
# Invoke-WinGet is always mocked. Its mock records an install, and the detection mocks then report the new program.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-Dependency' -Tag 'NotImplemented' {
    BeforeEach {
        $script:status = 'Missing'
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'install') { $script:status = 'Ok' }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = 'Git'; Status = $script:status; FoundVersion = [version] '2.56.1' }
        }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
        $git = (Get-SampleReleaseManifest).Dependencies[0]
    }

    It 'installs the tested version when missing, then refreshes PATH (FR-21)' {
        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'install' -and $Id -eq 'Git.Git' -and $Version -eq '2.56.1'
        }
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly
    }

    It 'changes nothing when present at or above the minimum (FR-21)' {
        $script:status = 'Ok'

        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'changes nothing with -WhatIf (FR-71)' {
        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
            param($Item) Install-Dependency -Dependency $Item -WhatIf
        }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }
}

Describe 'Install-Neovim' -Tag 'NotImplemented' {
    BeforeEach {
        $script:installed = $null
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'install') { $script:installed = [version] $Version }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { throw 'Unexpected Invoke-NeovimHeadless call.' }
        Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:installed }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
    }

    It 'installs the pinned version when Neovim is <State> (FR-10, FR-12)' -ForEach @(
        @{ State = 'absent'; Installed = $null }
        @{ State = 'older'; Installed = '0.11.5' }
    ) {
        $script:installed = if ($Installed) { [version] $Installed }

        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'install' -and $Id -eq 'Neovim.Neovim' -and $Version -eq '0.12.6'
        }
    }

    It 'changes nothing when the pinned version is installed (FR-11)' {
        $script:installed = [version] '0.12.6'

        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'fails and changes nothing when Neovim is newer and the downgrade is not approved (FR-12)' {
        $script:installed = [version] '0.13.0'

        { InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' } } |
            Should -Throw '*newer*'

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'installs the pinned version over a newer one when the downgrade is approved (FR-12)' {
        $script:installed = [version] '0.13.0'

        InModuleScope NeovimBootstrap {
            Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' -AllowDowngrade
        }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'install' -and $Version -eq '0.12.6'
        }
    }

    It 'changes nothing with -WhatIf (FR-71)' {
        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' -WhatIf }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }
}

Describe 'Install-TreeSitterCli' -Tag 'NotImplemented' {
    It 'changes nothing with -WhatIf (FR-71)' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }
        Mock -ModuleName NeovimBootstrap Find-Executable { }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }

        InModuleScope NeovimBootstrap {
            Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' -WhatIf
        }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }
}
