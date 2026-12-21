#Requires -Version 5.1
# Integration test for steps 0-3 (PHASE-03-installation.md, "Test Requirements"; FR-70 for these steps). Runs the real
# orchestrator, release manifest, detection, and installing functions in a sandbox. Only the edges are faked: WinGet,
# the programs it would install, and the machine checks. A fake WinGet records each install, and the fake programs
# then report the installed version, so a second run sees the first run's result.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-NeovimBootstrap, steps 0-3 on a fresh machine' {
    BeforeAll {
        $originalPath = $env:PATH
        $originalProgramFiles = $env:ProgramFiles
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        # 7-Zip is also looked for under Program Files; keep that lookup inside the sandbox.
        $env:ProgramFiles = Join-Path $sandbox.Root 'Program Files'
        $env:PATH = ''

        $manifest = InModuleScope NeovimBootstrap { Get-ReleaseManifest }
        # Command name -> WinGet ID and the version the program reports once installed.
        $script:programs = @{
            nvim          = @{ Id = $manifest.Neovim.WinGetId; Version = $manifest.Neovim.Version }
            'tree-sitter' = @{ Id = $manifest.TreeSitterCli.WinGetId; Version = $manifest.TreeSitterCli.Version }
        }
        foreach ($dependency in $manifest.Dependencies) {
            $script:programs[$dependency.Command] = @{ Id = $dependency.WinGetId; Version = $dependency.TestedVersion }
        }
        $script:installed = New-Object 'System.Collections.Generic.HashSet[string]'
        $script:installCalls = New-Object System.Collections.Generic.List[string]

        Mock -ModuleName NeovimBootstrap Test-IsElevated { $true }
        Mock -ModuleName NeovimBootstrap Test-SupportedArchitecture { $true }
        Mock -ModuleName NeovimBootstrap Test-WinGetAvailable { $true }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            switch ($Command) {
                'show' { return Get-FixtureOutput -Name 'winget-show-neovim-offered' }
                'list' {
                    if ($script:installed.Contains($Id)) { return Get-FixtureOutput -Name 'winget-list-neovim-same' }
                    return Get-FixtureOutput -Name 'winget-list-not-installed'
                }
                'install' {
                    $script:installCalls.Add($Id)
                    [void] $script:installed.Add($Id)
                    return [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
                }
            }
            throw "Unexpected winget $Command."
        }
        Mock -ModuleName NeovimBootstrap Find-Executable {
            $program = $script:programs[$Name]
            if ($program -and $script:installed.Contains($program.Id)) { return "X:\fake\$Name.exe" }
        }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { [version] $script:programs[$Command].Version }
        $script:computedPaths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
            if ($ArgumentList -contains '--clean') {
                # stdpath('config') and stdpath('data'), as Neovim answers for this environment.
                return [pscustomobject] @{
                    Output      = [string[]] @($script:computedPaths.Config, $script:computedPaths.Data)
                    ErrorOutput = [string[]] @()
                    ExitCode    = 0
                }
            }
            Get-FixtureOutput -Name 'nvim-version-same'
        }
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $false }

        function Wait-NextSecond {
            # Each run's log is named by the second it started; a log is never overwritten.
            $start = (Get-Date).ToString('yyyyMMddHHmmss')
            while ((Get-Date).ToString('yyyyMMddHHmmss') -eq $start) {
                Start-Sleep -Milliseconds 50
            }
        }

        $first = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false }
        $firstInstalls = @($script:installCalls)
        Wait-NextSecond
        $script:installCalls.Clear()
        $second = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false }
        $secondInstalls = @($script:installCalls)
    }

    AfterAll {
        $env:PATH = $originalPath
        $env:ProgramFiles = $originalProgramFiles
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'the first run exits 0 and installs every component once' {
        $first.ExitCode | Should -Be 0
        $expected = @($script:programs.Values | ForEach-Object { $_.Id } | Sort-Object)
        @($firstInstalls | Sort-Object) -join ',' | Should -Be ($expected -join ',')
    }

    It 'the second run exits 0, installs nothing, and reports no changes' {
        $second.ExitCode | Should -Be 0
        $secondInstalls.Count | Should -Be 0
        $second.Message | Should -BeLike '*Nothing to change*'
    }

    It 'each run wrote its own log inside the sandbox' {
        $first.LogPath | Should -Exist
        $second.LogPath | Should -Exist
        $first.LogPath | Should -Not -Be $second.LogPath
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $first.LogPath, $second.LogPath
    }
}
