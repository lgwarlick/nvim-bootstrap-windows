#Requires -Version 5.1
# Unit tests for the installing functions (PHASE-03-installation.md, "Steps 1-3"). Blocks still tagged NotImplemented
# were written before their functions exist.
# Invoke-WinGet is always mocked. Its mock records an install, and the detection mocks then report the new program.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-Dependency' {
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

    It 'reports <Action> (ADR-020)' -ForEach @(
        @{ Before = 'Missing'; WhatIf = $false; Action = 'Installed' }
        @{ Before = 'Ok'; WhatIf = $false; Action = 'Unchanged' }
        @{ Before = 'Missing'; WhatIf = $true; Action = 'WouldInstall' }
    ) {
        $script:status = $Before

        $result = InModuleScope NeovimBootstrap -Parameters @{ Item = $git; WhatIf = $WhatIf } {
            param($Item, $WhatIf) Install-Dependency -Dependency $Item -WhatIf:$WhatIf
        }

        $result.Name | Should -Be 'Git'
        $result.WinGetId | Should -Be 'Git.Git'
        $result.Action | Should -Be $Action
    }

    It 'does not refresh PATH when nothing was installed' {
        $script:status = 'Ok'

        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } |
            Out-Null

        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }

    It 'fails when the WinGet install fails, without refreshing PATH' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw 'winget install Git.Git failed with exit code 0x8A150006.' }

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*0x8A150006*'
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }

    It 'fails when the program is still not found after the install' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*Git*not found*'
    }

    It 'fails when the installed program reports another version than the tested one' {
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = 'Git'; Status = $script:status; FoundVersion = [version] '2.50.0' }
        }

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*2.50.0*2.56.1*'
    }

    It 'accepts a version that differs only in how it is written' {
        $sevenZip = @{ Name = '7-Zip'; WinGetId = '7zip.7zip'; Command = '7z'; MinimumVersion = $null; TestedVersion = '26.06' }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = '7-Zip'; Status = $script:status; FoundVersion = [version] '26.6.0' }
        }

        $result = InModuleScope NeovimBootstrap -Parameters @{ Item = $sevenZip } {
            param($Item) Install-Dependency -Dependency $Item
        }

        $result.Action | Should -Be 'Installed'
    }

    It 'never installs over a version below the minimum (ADR-007)' {
        $script:status = 'BelowMinimum'

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*below*minimum*'
        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly
    }
}

Describe 'Update-SessionPath' {
    BeforeEach {
        $originalPath = $env:PATH
        $script:machine = 'X:\Windows;X:\Program Files\Git\cmd'
        $script:user = 'X:\Tools;X:\WinGet\Links'
        Mock -ModuleName NeovimBootstrap Get-PersistentPath {
            if ($Scope -eq 'Machine') { $script:machine } else { $script:user }
        }
    }

    AfterEach {
        $env:PATH = $originalPath
    }

    It 'rebuilds PATH from the machine value, then the user value (known issue 3)' {
        $env:PATH = 'X:\Windows'

        InModuleScope NeovimBootstrap { Update-SessionPath }

        $env:PATH | Should -Be 'X:\Windows;X:\Program Files\Git\cmd;X:\Tools;X:\WinGet\Links'
    }

    It 'keeps folders added only to this session, after the others' {
        $env:PATH = 'X:\Session Only;X:\Windows'

        InModuleScope NeovimBootstrap { Update-SessionPath }

        $env:PATH | Should -Be 'X:\Windows;X:\Program Files\Git\cmd;X:\Tools;X:\WinGet\Links;X:\Session Only'
    }

    It 'drops empty entries and duplicates that differ only in case or a trailing backslash' {
        $script:user = ';x:\windows\;X:\WinGet\Links;;'
        $env:PATH = ''

        InModuleScope NeovimBootstrap { Update-SessionPath }

        $env:PATH | Should -Be 'X:\Windows;X:\Program Files\Git\cmd;X:\WinGet\Links'
    }

    It 'leaves PATH unchanged with -WhatIf' {
        $env:PATH = 'X:\Windows'

        InModuleScope NeovimBootstrap { Update-SessionPath -WhatIf }

        $env:PATH | Should -Be 'X:\Windows'
    }

    It 'reads the persistent values only through Get-PersistentPath' {
        InModuleScope NeovimBootstrap { Update-SessionPath }

        Should -Invoke -ModuleName NeovimBootstrap Get-PersistentPath -Times 1 -Exactly -ParameterFilter { $Scope -eq 'Machine' }
        Should -Invoke -ModuleName NeovimBootstrap Get-PersistentPath -Times 1 -Exactly -ParameterFilter { $Scope -eq 'User' }
    }
}

Describe 'Get-PersistentPath' {
    It 'returns the <Scope> PATH as Windows stores it' -ForEach @(
        @{ Scope = 'Machine' }
        @{ Scope = 'User' }
    ) {
        $expected = [string] [Environment]::GetEnvironmentVariable('Path', $Scope)

        InModuleScope NeovimBootstrap -Parameters @{ Scope = $Scope } { param($Scope) Get-PersistentPath -Scope $Scope } |
            Should -Be $expected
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
