#Requires -Version 5.1
# Unit tests for the FR-34 checks: Test-NeovimRunning and Wait-NeovimClosed (PHASE-04-configuration.md, "Step 5";
# ADR-025). The process list and the prompt are mocked.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Test-NeovimRunning' {
    It 'returns <Expected> when <Case> (FR-34)' -ForEach @(
        @{ Case = 'no Neovim process runs'; Count = 0; Expected = $false }
        @{ Case = 'one Neovim process runs'; Count = 1; Expected = $true }
        @{ Case = 'two Neovim processes run'; Count = 2; Expected = $true }
    ) {
        $script:count = $Count
        Mock -ModuleName NeovimBootstrap Get-Process {
            for ($i = 0; $i -lt $script:count; $i++) { [pscustomobject] @{ Name = 'nvim'; Id = 100 + $i } }
        } -ParameterFilter { $Name -eq 'nvim' }

        InModuleScope NeovimBootstrap { Test-NeovimRunning } | Should -Be $Expected
        Should -Invoke -ModuleName NeovimBootstrap Get-Process -Times 1 -Exactly -ParameterFilter { $Name -eq 'nvim' }
    }
}

Describe 'Wait-NeovimClosed' {
    BeforeEach {
        # Each Test-NeovimRunning call takes the next answer; the last one repeats.
        $script:running = @($false)
        $script:checks = 0
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning {
            $answer = $script:running[[Math]::Min($script:checks, $script:running.Count - 1)]
            $script:checks++
            $answer
        }
        Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $true }
        $script:answers = @($true)
        $script:prompts = 0
        Mock -ModuleName NeovimBootstrap Confirm-NeovimClosed {
            $answer = $script:answers[[Math]::Min($script:prompts, $script:answers.Count - 1)]
            $script:prompts++
            $answer
        }
    }

    It 'continues without asking when Neovim is not running' {
        { InModuleScope NeovimBootstrap { Wait-NeovimClosed } } | Should -Not -Throw

        Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimClosed -Times 0 -Exactly
    }

    It 'asks the user to close Neovim and continues once it is closed (ADR-025)' {
        $script:running = @($true, $false)

        { InModuleScope NeovimBootstrap { Wait-NeovimClosed } } | Should -Not -Throw

        Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimClosed -Times 1 -Exactly
    }

    It 'asks again while Neovim is still running after the user answered' {
        $script:running = @($true, $true, $false)

        { InModuleScope NeovimBootstrap { Wait-NeovimClosed } } | Should -Not -Throw

        Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimClosed -Times 2 -Exactly
    }

    It 'fails when the user cancels' {
        $script:running = @($true)
        $script:answers = @($false)

        { InModuleScope NeovimBootstrap { Wait-NeovimClosed } } | Should -Throw '*Neovim*cancel*'
    }

    It 'fails without asking in a non-interactive session' {
        $script:running = @($true)
        Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $false }

        { InModuleScope NeovimBootstrap { Wait-NeovimClosed } } | Should -Throw '*Neovim is running*'

        Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimClosed -Times 0 -Exactly
    }

    It 'fails without asking with -Force, which never waits (ADR-025)' {
        $script:running = @($true)

        { InModuleScope NeovimBootstrap { Wait-NeovimClosed -Force } } | Should -Throw '*Neovim is running*'

        Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimClosed -Times 0 -Exactly
    }
}

Describe 'Confirm-NeovimClosed' {
    It 'answers no without asking in a non-interactive session' {
        Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $false }

        InModuleScope NeovimBootstrap { Confirm-NeovimClosed } | Should -BeFalse
    }
}
