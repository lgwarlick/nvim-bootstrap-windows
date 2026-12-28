#Requires -Version 5.1
# Unit tests for Get-NeovimPath (PHASE-04-configuration.md, "Step 4 - Path resolution"; ARCHITECTURE.md, "Path
# resolution"; ADR-023). Neovim is mocked; the environment is pointed into a sandbox and changed per test.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Get-NeovimPath' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $local = $env:LOCALAPPDATA
        $xdgConfig = $env:XDG_CONFIG_HOME
        $xdgData = $env:XDG_DATA_HOME
        # The defaults: no XDG_* and no NVIM_APPNAME. Exit-TestSandbox restores them.
        $env:XDG_CONFIG_HOME = $null
        $env:XDG_DATA_HOME = $null
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { throw 'Neovim must not be asked.' }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'without an installed Neovim (ADR-023)' {
        It 'computes <Case>' -ForEach @(
            @{ Case = 'the defaults'; AppName = $null; Config = $false; Data = $false
                ExpectedConfig = 'L\nvim'; ExpectedData = 'L\nvim-data' }
            @{ Case = 'with NVIM_APPNAME'; AppName = 'work'; Config = $false; Data = $false
                ExpectedConfig = 'L\work'; ExpectedData = 'L\work-data' }
            @{ Case = 'with XDG_CONFIG_HOME'; AppName = $null; Config = $true; Data = $false
                ExpectedConfig = 'C\nvim'; ExpectedData = 'L\nvim-data' }
            @{ Case = 'with XDG_DATA_HOME'; AppName = $null; Config = $false; Data = $true
                ExpectedConfig = 'L\nvim'; ExpectedData = 'D\nvim-data' }
            @{ Case = 'with all three set'; AppName = 'work'; Config = $true; Data = $true
                ExpectedConfig = 'C\work'; ExpectedData = 'D\work-data' }
        ) {
            $env:NVIM_APPNAME = $AppName
            if ($Config) { $env:XDG_CONFIG_HOME = $xdgConfig }
            if ($Data) { $env:XDG_DATA_HOME = $xdgData }
            $roots = @{ L = $local; C = $xdgConfig; D = $xdgData }
            $expand = { param($Value) Join-Path $roots[$Value.Substring(0, 1)] $Value.Substring(2) }

            $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }

            $paths.Config | Should -Be (& $expand $ExpectedConfig)
            $paths.Data | Should -Be (& $expand $ExpectedData)
            $paths.Source | Should -Be 'Environment'
        }

        It 'fails with a clear message when LOCALAPPDATA is not set (NFR-03)' {
            $env:LOCALAPPDATA = $null

            { InModuleScope NeovimBootstrap { Get-NeovimPath } } | Should -Throw '*LOCALAPPDATA*'
        }
    }

    Context 'with an installed Neovim (FR-30)' {
        BeforeEach {
            $script:neovimConfig = Join-Path $local 'from-neovim'
            $script:neovimData = Join-Path $local 'from-neovim-data'
            Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
                [pscustomobject] @{
                    Output      = [string[]] @($script:neovimConfig, $script:neovimData)
                    ErrorOutput = [string[]] @()
                    ExitCode    = 0
                }
            }
        }

        It "uses Neovim's own stdpath('config') and stdpath('data')" {
            $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }

            $paths.Config | Should -Be $script:neovimConfig
            $paths.Data | Should -Be $script:neovimData
            $paths.Source | Should -Be 'Neovim'
        }

        It 'asks Neovim with --clean, so an existing configuration cannot interfere' {
            InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim } | Out-Null

            Should -Invoke -ModuleName NeovimBootstrap Invoke-NeovimHeadless -Times 1 -Exactly -ParameterFilter {
                $ArgumentList -contains '--clean'
            }
        }

        It 'accepts forward slashes in what Neovim prints' {
            $script:neovimConfig = $script:neovimConfig.Replace('\', '/')

            $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }

            $paths.Config | Should -Be ($script:neovimConfig.Replace('/', '\'))
        }

        It 'fails rather than guessing when Neovim prints <Case>' -ForEach @(
            @{ Case = 'one line'; Lines = @('X:\config') }
            @{ Case = 'a relative path'; Lines = @('config', 'X:\data') }
            @{ Case = 'nothing'; Lines = @() }
        ) {
            Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
                [pscustomobject] @{ Output = [string[]] $Lines; ErrorOutput = [string[]] @(); ExitCode = 0 }
            }

            { InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim } } | Should -Throw '*stdpath*'
        }
    }

    Context 'backup items (ROLLBACK.md, "What is backed up")' {
        It 'lists the configuration and the plugin, Mason, parser, and query folders, in that order' {
            $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }
            $data = Join-Path $local 'nvim-data'

            @($paths.BackupItems | ForEach-Object { $_.Name }) |
                Should -Be @('config', 'lazy', 'mason', 'parser', 'parser-info', 'queries')
            @($paths.BackupItems | ForEach-Object { $_.Path }) | Should -Be @(
                (Join-Path $local 'nvim'), (Join-Path $data 'lazy'), (Join-Path $data 'mason'),
                (Join-Path $data 'site\parser'), (Join-Path $data 'site\parser-info'), (Join-Path $data 'site\queries'))
            @($paths.BackupItems | ForEach-Object { $_.BackupPath }) |
                Should -Be @('config', 'data\lazy', 'data\mason', 'data\site\parser', 'data\site\parser-info',
                    'data\site\queries')
            @($paths.BackupItems | Where-Object { $_.IsConfiguration } | ForEach-Object { $_.Name }) |
                Should -Be @('config')
        }
    }
}
