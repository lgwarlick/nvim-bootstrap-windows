#Requires -Version 5.1
# Compatibility test: Invoke-PluginRestore with the real Neovim and Git (PHASE-05-plugins.md, "Step 7"). Installs every
# plugin from GitHub into a sandbox, then repairs it. The runs are in order in BeforeAll, because each one depends on the
# state the previous one left.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    function Invoke-Restore {
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
            param($Paths) Invoke-PluginRestore -ConfigPath $Paths.Config -DataPath $Paths.Data
        }
    }

    function Get-InstalledCommit {
        $commits = [ordered] @{}
        foreach ($name in $lock.PSObject.Properties.Name) {
            $commits[$name] = [string] (& git.exe --git-dir (Join-Path $lazyRoot "$name\.git") rev-parse HEAD)
        }
        $commits
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-PluginRestore with the real Neovim' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
            param($Paths) Install-NeovimConfiguration -ConfigPath $Paths.Config | Out-Null
        }
        $lazyRoot = Join-Path $paths.Data 'lazy'
        $lockPath = Join-Path $paths.Config 'lazy-lock.json'
        $lockText = [System.IO.File]::ReadAllText($lockPath)
        $lock = ConvertFrom-Json -InputObject $lockText

        # 1. An empty profile.
        $first = Invoke-Restore
        $firstCommits = Get-InstalledCommit
        $firstLock = [System.IO.File]::ReadAllText($lockPath)
        # 2. Nothing left to do.
        $second = Invoke-Restore
        # 3. One plugin missing and one at the wrong commit: lazy.nvim then records the wrong commit in its lockfile.
        Move-Item -LiteralPath (Join-Path $lazyRoot 'nui.nvim') -Destination (Join-Path $sandbox.Root 'moved')
        & git.exe -C (Join-Path $lazyRoot 'plenary.nvim') checkout --quiet 'HEAD~1'
        $repair = Invoke-Restore
        $repairCommits = Get-InstalledCommit
    }

    AfterAll {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'installs every plugin at its locked commit from an empty profile' {
        $first.Status | Should -Be 'Restored'
        foreach ($name in $firstCommits.Keys) {
            $firstCommits[$name] | Should -Be $lock.$name.commit -Because $name
        }
    }

    It 'installs no plugin that is not in the lockfile' {
        @(Get-ChildItem -LiteralPath $lazyRoot -Directory | Where-Object Name -ne 'readme').Name | Sort-Object |
            Should -Be @($lock.PSObject.Properties.Name | Sort-Object)
    }

    It 'downloads the prebuilt matcher' {
        Join-Path $lazyRoot 'blink.cmp\target\release\libblink_cmp_fuzzy.dll' | Should -Exist
    }

    It 'changes nothing on a second run (FR-70)' {
        $second.Status | Should -Be 'Unchanged'
    }

    It 'repairs a missing plugin and one at the wrong commit in the same run' {
        $repair.Status | Should -Be 'Restored'
        @($repair.Plugins | Sort-Object) | Should -Be 'nui.nvim', 'plenary.nvim'
        foreach ($name in 'nui.nvim', 'plenary.nvim') {
            $repairCommits[$name] | Should -Be $lock.$name.commit -Because $name
        }
    }

    It 'leaves lazy-lock.json unchanged' {
        $firstLock | Should -BeExactly $lockText
        [System.IO.File]::ReadAllText($lockPath) | Should -BeExactly $lockText
    }
}
