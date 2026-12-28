#Requires -Version 5.1
# Unit tests for the wrappers around winget.exe and nvim.exe. Invoke-ExternalProgram, which starts the process, is
# always mocked; it is tested with real (harmless) processes in tests\Integration\Invoke-ExternalProgram.Tests.ps1.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    # WinGet exit codes, as the signed 32-bit values Windows PowerShell reports.
    $script:NoApplicationsFound = -1978335212   # 0x8A150014
    $script:NoManifestFound = -1978335209       # 0x8A150017
    $script:AlreadyInstalled = -1978335135      # 0x8A150061
    $script:InstallFailed = -1978335226         # 0x8A150006
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'ConvertTo-CommandLineArgument' {
    It 'quotes <Case>' -ForEach @(
        @{ Case = 'nothing in a plain argument'; Value = '--exact'; Expected = '--exact' }
        @{ Case = 'an argument with a space'; Value = 'a b'; Expected = '"a b"' }
        @{ Case = 'an empty argument'; Value = ''; Expected = '""' }
        @{ Case = 'an embedded double quote'; Value = 'say "hi"'; Expected = '"say \"hi\""' }
        @{ Case = 'backslashes before a quote'; Value = 'a\"b'; Expected = '"a\\\"b"' }
        @{ Case = 'a trailing backslash in a quoted argument'; Value = 'C:\Program Files\'; Expected = '"C:\Program Files\\"' }
        @{ Case = 'nothing in a path without spaces'; Value = 'C:\tools\nvim'; Expected = 'C:\tools\nvim' }
    ) {
        InModuleScope NeovimBootstrap -Parameters @{ Value = $Value } {
            param($Value)
            ConvertTo-CommandLineArgument -Value $Value
        } | Should -BeExactly $Expected
    }
}

Describe 'Invoke-WinGet' {
    BeforeEach {
        $script:exitCode = 0
        Mock -ModuleName NeovimBootstrap Invoke-ExternalProgram {
            [pscustomobject] @{ Output = [string[]] @('line'); ErrorOutput = [string[]] @(); ExitCode = $script:exitCode }
        }
    }

    It 'runs winget.exe <Command> with the required arguments' -ForEach @(
        @{ Command = 'list'; Version = $null
            Expected = 'list --id Neovim.Neovim --exact --disable-interactivity --accept-source-agreements' }
        @{ Command = 'show'; Version = '0.12.6'
            Expected = 'show --id Neovim.Neovim --exact --version 0.12.6 --source winget --disable-interactivity --accept-source-agreements' }
        @{ Command = 'install'; Version = '0.12.6'
            Expected = 'install --id Neovim.Neovim --exact --version 0.12.6 --source winget --disable-interactivity --accept-source-agreements --accept-package-agreements --silent --scope machine' }
        @{ Command = 'uninstall'; Version = $null
            Expected = 'uninstall --id Neovim.Neovim --exact --disable-interactivity --accept-source-agreements --silent' }
    ) {
        InModuleScope NeovimBootstrap -Parameters @{ Command = $Command; Version = $Version } {
            param($Command, $Version)
            if ($Version) {
                Invoke-WinGet -Command $Command -Id 'Neovim.Neovim' -Version $Version -Confirm:$false
            }
            else {
                Invoke-WinGet -Command $Command -Id 'Neovim.Neovim' -Confirm:$false
            }
        } | Out-Null

        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'winget.exe' -and ($ArgumentList -join ' ') -ceq $Expected
        }
    }

    It 'returns the output and exit code' {
        $result = InModuleScope NeovimBootstrap { Invoke-WinGet -Command list -Id 'Git.Git' }

        $result.Output | Should -Be 'line'
        $result.ExitCode | Should -Be 0
    }

    It 'requires a version for <Command>' -ForEach @(
        @{ Command = 'show' }
        @{ Command = 'install' }
    ) {
        { InModuleScope NeovimBootstrap -Parameters @{ Command = $Command } {
                param($Command)
                Invoke-WinGet -Command $Command -Id 'Git.Git' -Confirm:$false
            } } | Should -Throw '*Version*'
        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 0
    }

    It 'fails with the command and exit code on an unexpected exit code' {
        $script:exitCode = $script:InstallFailed

        { InModuleScope NeovimBootstrap { Invoke-WinGet -Command install -Id 'Git.Git' -Version '2.56.1' -Confirm:$false } } |
            Should -Throw '*winget install*Git.Git*0x8A150006*'
    }

    It 'gives the exit code in the exception, for callers that act on it' {
        $script:exitCode = $script:InstallFailed

        $failure = { InModuleScope NeovimBootstrap {
                Invoke-WinGet -Command install -Id 'Git.Git' -Version '2.56.1' -Confirm:$false
            } } | Should -Throw -PassThru

        $failure.Exception.Data['ExitCode'] | Should -Be $script:InstallFailed
    }

    It 'returns the benign exit code <Name> for <Command>' -ForEach @(
        @{ Command = 'list'; Name = 'no package found'; Code = -1978335212 }
        @{ Command = 'show'; Name = 'no package found'; Code = -1978335212 }
        @{ Command = 'show'; Name = 'version not offered'; Code = -1978335209 }
        @{ Command = 'install'; Name = 'already installed'; Code = -1978335135 }
    ) {
        $script:exitCode = $Code

        $result = InModuleScope NeovimBootstrap -Parameters @{ Command = $Command } {
            param($Command)
            Invoke-WinGet -Command $Command -Id 'Git.Git' -Version '2.56.1' -Confirm:$false
        }

        $result.ExitCode | Should -Be $Code
    }

    It 'fails on <Name> for <Command>, where it is not benign' -ForEach @(
        @{ Command = 'list'; Name = 'version not offered'; Code = -1978335209 }
        @{ Command = 'install'; Name = 'no package found'; Code = -1978335212 }
    ) {
        $script:exitCode = $Code

        { InModuleScope NeovimBootstrap -Parameters @{ Command = $Command } {
                param($Command)
                Invoke-WinGet -Command $Command -Id 'Git.Git' -Version '2.56.1' -Confirm:$false
            } } | Should -Throw '*exit code*'
    }

    It 'installs nothing with -WhatIf (FR-71)' {
        InModuleScope NeovimBootstrap { Invoke-WinGet -Command install -Id 'Git.Git' -Version '2.56.1' -WhatIf } |
            Should -BeNullOrEmpty

        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 0
    }

    It 'uninstalls nothing with -WhatIf (FR-71)' {
        InModuleScope NeovimBootstrap { Invoke-WinGet -Command uninstall -Id 'Neovim.Neovim' -WhatIf } |
            Should -BeNullOrEmpty

        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 0
    }

    It 'still runs read-only <Command> with -WhatIf, so a preview can detect' -ForEach @(
        @{ Command = 'list' }
        @{ Command = 'show' }
    ) {
        InModuleScope NeovimBootstrap -Parameters @{ Command = $Command } {
            param($Command)
            Invoke-WinGet -Command $Command -Id 'Git.Git' -Version '2.56.1' -WhatIf
        } | Out-Null

        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 1 -Exactly
    }
}

Describe 'Invoke-NeovimHeadless' {
    BeforeEach {
        $script:exitCode = 0
        Mock -ModuleName NeovimBootstrap Invoke-ExternalProgram {
            [pscustomobject] @{ Output = [string[]] @('NVIM v0.12.6'); ErrorOutput = [string[]] @('E5113: boom'); ExitCode = $script:exitCode }
        }
    }

    It 'runs nvim.exe headless with the arguments and timeout' {
        InModuleScope NeovimBootstrap { Invoke-NeovimHeadless -ArgumentList '--version' -TimeoutSeconds 15 } | Out-Null

        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'nvim.exe' -and ($ArgumentList -join ' ') -ceq '--headless --version' -and $TimeoutSeconds -eq 15
        }
    }

    It 'returns the output and exit code' {
        $result = InModuleScope NeovimBootstrap { Invoke-NeovimHeadless -ArgumentList '--version' -TimeoutSeconds 15 }

        $result.Output | Should -Be 'NVIM v0.12.6'
        $result.ExitCode | Should -Be 0
    }

    It 'fails with the exit code and error output on a non-zero exit code' {
        $script:exitCode = 1

        { InModuleScope NeovimBootstrap { Invoke-NeovimHeadless -ArgumentList '--version' -TimeoutSeconds 15 } } |
            Should -Throw '*nvim*exit code 1*E5113: boom*'
    }

    It 'passes on a timeout failure' {
        Mock -ModuleName NeovimBootstrap Invoke-ExternalProgram { throw 'nvim.exe did not finish within 15 seconds.' }

        { InModuleScope NeovimBootstrap { Invoke-NeovimHeadless -ArgumentList '--version' -TimeoutSeconds 15 } } |
            Should -Throw '*within 15 seconds*'
    }
}
