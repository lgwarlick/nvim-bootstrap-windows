#Requires -Version 5.1
# Integration tests for Invoke-ExternalProgram, the process runner under the WinGet and Neovim wrappers. Each test
# starts Windows PowerShell itself with a harmless command; nothing outside TestDrive is changed.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    $script:PowerShellPath = Join-Path $PSHOME 'powershell.exe'

    function Invoke-Runner {
        param([string[]] $ArgumentList, [int] $TimeoutSeconds = 60)

        InModuleScope NeovimBootstrap -Parameters @{
            FilePath = $script:PowerShellPath; ArgumentList = $ArgumentList; TimeoutSeconds = $TimeoutSeconds
        } {
            param($FilePath, $ArgumentList, $TimeoutSeconds)
            Invoke-ExternalProgram -FilePath $FilePath -ArgumentList $ArgumentList -TimeoutSeconds $TimeoutSeconds
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-ExternalProgram' {
    It 'returns the output lines and the exit code' {
        $result = Invoke-Runner -ArgumentList '-NoProfile', '-Command', "'first'; 'second'; exit 3"

        $result.Output | Should -Be @('first', 'second')
        $result.ExitCode | Should -Be 3
    }

    It 'returns the error output separately' {
        $result = Invoke-Runner -ArgumentList '-NoProfile', '-Command', "[Console]::Error.WriteLine('problem'); 'fine'"

        $result.Output | Should -Be 'fine'
        $result.ErrorOutput | Should -Be 'problem'
        $result.ExitCode | Should -Be 0
    }

    It 'returns an empty array when there is no output' {
        $result = Invoke-Runner -ArgumentList '-NoProfile', '-Command', 'exit 0'

        , $result.Output | Should -BeOfType [string[]]
        $result.Output.Count | Should -Be 0
    }

    It 'passes arguments with spaces, quotes, and trailing backslashes unchanged' {
        $script = Join-Path $TestDrive 'echo-arguments.ps1'
        [System.IO.File]::WriteAllText($script, "foreach (`$a in `$args) { '[' + `$a + ']' }`r`n")
        $values = @('plain', 'with space', 'say "hi"', 'C:\Program Files\', '')

        $result = Invoke-Runner -ArgumentList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $values)

        $result.Output | Should -Be @('[plain]', '[with space]', '[say "hi"]', '[C:\Program Files\]', '[]')
    }

    It 'stops the program and fails when it runs longer than the timeout' {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()

        { Invoke-Runner -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 60' -TimeoutSeconds 2 } |
            Should -Throw '*did not finish within 2 seconds*'

        $watch.Elapsed.TotalSeconds | Should -BeLessThan 30
    }

    It 'fails with the program name when the program cannot be started' {
        $missing = Join-Path $TestDrive 'no-such-program.exe'

        { InModuleScope NeovimBootstrap -Parameters @{ FilePath = $missing } {
                param($FilePath)
                Invoke-ExternalProgram -FilePath $FilePath -ArgumentList '--version'
            } } | Should -Throw '*no-such-program.exe*could not be started*'
    }
}
