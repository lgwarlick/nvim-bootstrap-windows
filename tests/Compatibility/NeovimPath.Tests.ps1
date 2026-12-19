#Requires -Version 5.1
# Compatibility test for ADR-023: the configuration and data paths computed from the environment, for use when Neovim
# is not installed, must equal the installed Neovim's own stdpath('config') and stdpath('data') for the same
# environment. Runs the real Neovim with the environment pointed into a sandbox.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    if (-not (Get-Command -Name 'nvim.exe' -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'The Compatibility suite needs Neovim (nvim.exe) on PATH.'
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Computed Neovim paths match Neovim (ADR-023)' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $xdgConfig = $env:XDG_CONFIG_HOME
        $xdgData = $env:XDG_DATA_HOME
        $env:XDG_CONFIG_HOME = $null
        $env:XDG_DATA_HOME = $null
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'for <Case>' -ForEach @(
        @{ Case = 'the defaults'; AppName = $null; Config = $false; Data = $false }
        @{ Case = 'NVIM_APPNAME'; AppName = 'work'; Config = $false; Data = $false }
        @{ Case = 'XDG_CONFIG_HOME'; AppName = $null; Config = $true; Data = $false }
        @{ Case = 'XDG_DATA_HOME'; AppName = $null; Config = $false; Data = $true }
        @{ Case = 'all three set'; AppName = 'work'; Config = $true; Data = $true }
    ) {
        $env:NVIM_APPNAME = $AppName
        if ($Config) { $env:XDG_CONFIG_HOME = $xdgConfig }
        if ($Data) { $env:XDG_DATA_HOME = $xdgData }

        $computed = InModuleScope NeovimBootstrap { Get-NeovimPath }
        $reported = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }

        foreach ($path in $computed.Config, $computed.Data, $reported.Config, $reported.Data) {
            $path | Should -BeLike "$TestDrive\*"
        }
        $computed.Config | Should -Be $reported.Config
        $computed.Data | Should -Be $reported.Data
    }
}
