#Requires -Version 5.1
# Unit tests for Test-NeovimSetup (PHASE-05-plugins.md, "Step 8"). Neovim is mocked.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    function Invoke-SetupTest {
        param([hashtable] $Extra = @{})

        InModuleScope NeovimBootstrap -Parameters @{ Extra = $Extra } {
            param($Extra) Test-NeovimSetup @Extra
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Test-NeovimSetup' {
    BeforeEach {
        $originalInstall = $env:NVIM_BOOTSTRAP_INSTALL
        $env:NVIM_BOOTSTRAP_INSTALL = $null

        # Every start of the program: its arguments, time limit, and the install variable it saw.
        $starts = New-Object System.Collections.Generic.List[object]
        # What the start does. A test replaces these.
        $errorOutput = @()
        $exitCode = 0
        $timesOut = $false
        # Mocked below the wrapper, so that its handling of the exit code is tested too.
        Mock -ModuleName NeovimBootstrap Invoke-ExternalProgram {
            $starts.Add([pscustomobject] @{
                    FilePath = $FilePath; Arguments = $ArgumentList; Timeout = $TimeoutSeconds
                    Install = $env:NVIM_BOOTSTRAP_INSTALL })
            if ($timesOut) { throw "$FilePath did not finish within $TimeoutSeconds seconds and was stopped." }
            [pscustomobject] @{ Output = @(); ErrorOutput = $errorOutput; ExitCode = $exitCode }
        }
    }

    AfterEach {
        $env:NVIM_BOOTSTRAP_INSTALL = $originalInstall
    }

    Context 'a clean start' {
        It 'is verified, with no problems, after one start' {
            $result = Invoke-SetupTest

            $result.Verified | Should -BeTrue
            $result.Problems | Should -BeNullOrEmpty
            $starts.Count | Should -Be 1
            $starts[0].FilePath | Should -Be 'nvim.exe'
        }

        It 'ignores blank lines in the error output' {
            $errorOutput = @('', '  ')

            (Invoke-SetupTest).Verified | Should -BeTrue
        }

        It 'uses the deployed configuration, and writes no history file' {
            Invoke-SetupTest | Out-Null

            $starts[0].Arguments | Should -Contain '--headless'
            $starts[0].Arguments | Should -Not -Contain '--clean'
            $starts[0].Arguments | Should -Not -Contain '-u'
            "$($starts[0].Arguments)" | Should -BeLike '*-i NONE*'
        }

        It 'starts Neovim as the user does, so nothing is installed, and puts the install variable back' {
            $env:NVIM_BOOTSTRAP_INSTALL = '1'

            Invoke-SetupTest | Out-Null

            $starts[0].Install | Should -BeNullOrEmpty
            $env:NVIM_BOOTSTRAP_INSTALL | Should -Be '1'
        }

        It 'passes its time limit to Neovim' {
            Invoke-SetupTest -Extra @{ TimeoutSeconds = 33 } | Out-Null

            $starts[0].Timeout | Should -Be 33
        }
    }

    Context 'a start that reports something' {
        It 'is not verified after <Name>, and returns the message' -ForEach @(
            @{ Name = 'an error'; Text = 'E5113: Lua chunk: init.lua:3: module not found' }
            @{ Name = 'a deprecation warning'; Text = 'vim.old is deprecated. Run ":checkhealth vim.deprecated" for more information' }
            @{ Name = 'a missing plugin'; Text = '1 plugin is missing. Run the bootstrapper again.' }
        ) {
            $errorOutput = @($Text)

            $result = Invoke-SetupTest

            $result.Verified | Should -BeFalse
            $result.Problems | Should -Be $Text
        }

        It 'returns every line in order, without blank lines' {
            $errorOutput = @('first', '', 'second')

            (Invoke-SetupTest).Problems | Should -Be 'first', 'second'
        }
    }

    Context 'a start that fails' {
        It 'throws with the exit code and the error output when Neovim exits with a non-zero code' {
            $exitCode = 1
            $errorOutput = @('broken setup')

            { Invoke-SetupTest } | Should -Throw '*exit code 1*broken setup*'
        }

        It 'throws when Neovim does not finish in time' {
            $timesOut = $true

            { Invoke-SetupTest } | Should -Throw '*did not finish within*'
        }

        It 'puts the install variable back' {
            $env:NVIM_BOOTSTRAP_INSTALL = '1'
            $timesOut = $true

            { Invoke-SetupTest } | Should -Throw '*did not finish within*'

            $env:NVIM_BOOTSTRAP_INSTALL | Should -Be '1'
        }
    }
}
