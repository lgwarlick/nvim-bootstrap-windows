#Requires -Version 5.1
# Integration tests for an approved Neovim downgrade (FR-12, ADR-036): the user has a newer Neovim than the release.
# WinGet refuses to install over it, so it is uninstalled first. Only external programs are faked (FakeMachine.ps1).

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
    . (Join-Path $PSScriptRoot 'FakeMachine.ps1')

    function Invoke-Downgrade {
        InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -AllowNeovimDowngrade -Force -Confirm:$false }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'An approved Neovim downgrade' {
    BeforeEach {
        Enter-FakeMachine
        $neovim = $machine.Release.Neovim
        $machine.Versions[$neovim.WinGetId] = '0.99.0'
        Add-MachineUserSetup
        $config = @(Get-FileSnapshot -Path $machine.Paths.Config)
        $replaced = @("install $($neovim.WinGetId) $($neovim.Version)", "uninstall $($neovim.WinGetId)",
            "install $($neovim.WinGetId) $($neovim.Version)")
    }

    AfterEach {
        Exit-FakeMachine
    }

    It 'replaces the newer Neovim, and says so in the summary' {
        $run = Invoke-Downgrade

        $run.ExitCode | Should -Be 0 -Because $run.Message
        $machine.Versions[$neovim.WinGetId] | Should -Be $neovim.Version
        $machine.Calls | Should -Be $replaced
        $run.Message | Should -BeLike "*Neovim $($neovim.Version) (the newer 0.99.0 was uninstalled first)*"
    }

    It 'brings the newer Neovim and the configuration back when a later step fails (FR-60, FR-61)' {
        $machine.Hooks['plugins'] = { New-ProgramResult -ErrorOutput 'fatal: no network' -ExitCode 1 }

        $run = Invoke-Downgrade

        $run.ExitCode | Should -Be 1 -Because $run.Message
        $run.Message | Should -BeLike '*no network*Rolled back: Neovim 0.99.0 reinstalled*'
        $machine.Versions[$neovim.WinGetId] | Should -Be '0.99.0'
        @(Get-FileSnapshot -Path $machine.Paths.Config | ForEach-Object { $_.Hash }) | Should -Be @($config | ForEach-Object { $_.Hash })
    }

    It 'brings the newer Neovim back when the install after the uninstall fails' {
        # The fake has installed the pinned version when the hook runs; take it away again.
        $machine.Hooks["install $($neovim.WinGetId)"] = {
            if ($machine.Versions[$neovim.WinGetId] -eq $neovim.Version) {
                Uninstall-MachineProgram -Id $neovim.WinGetId
                New-ProgramResult -Output 'The download failed.' -ExitCode -2147012889
            }
        }

        $run = Invoke-Downgrade

        $run.ExitCode | Should -Be 1 -Because $run.Message
        $run.Message | Should -BeLike '*step 2 (Neovim)*not installed*Rolled back: Neovim 0.99.0 reinstalled*'
        $machine.Versions[$neovim.WinGetId] | Should -Be '0.99.0'
    }

    It 'changes nothing without the approval, also with -Force' {
        Mock -ModuleName NeovimBootstrap Confirm-NeovimDowngrade { $false }

        $run = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force -Confirm:$false }

        $run.ExitCode | Should -Be 3
        $machine.Calls | Should -BeNullOrEmpty
    }
}
