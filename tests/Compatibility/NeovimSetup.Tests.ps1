#Requires -Version 5.1
# Compatibility test: Test-NeovimSetup with the real Neovim (PHASE-05-plugins.md, "Step 8"). Installs the plugins from
# GitHub into a sandbox, checks the release configuration, and then damages the copy in the sandbox in several ways.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    function Invoke-SetupTest {
        InModuleScope NeovimBootstrap { Test-NeovimSetup }
    }

    # The path, size, and time of every file in the configuration and data folders.
    function Get-FolderState {
        Get-ChildItem -LiteralPath $paths.Config, $paths.Data -Recurse -File -Force |
            ForEach-Object { '{0} {1} {2}' -f $_.FullName, $_.Length, $_.LastWriteTimeUtc.Ticks } | Sort-Object
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Test-NeovimSetup with the real Neovim' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
            param($Paths)
            Install-NeovimConfiguration -ConfigPath $Paths.Config | Out-Null
            Invoke-PluginRestore -ConfigPath $Paths.Config -DataPath $Paths.Data | Out-Null
        }
        $initPath = Join-Path $paths.Config 'init.lua'
        $initText = [System.IO.File]::ReadAllText($initPath)
    }

    AfterEach {
        [System.IO.File]::WriteAllText($initPath, $initText)
    }

    AfterAll {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'verifies the release configuration, and changes no configuration or data file' {
        $before = Get-FolderState

        $result = Invoke-SetupTest

        $result.Problems -join "`n" | Should -BeNullOrEmpty
        $result.Verified | Should -BeTrue
        (Get-FolderState) -join "`n" | Should -BeExactly ($before -join "`n")
    }

    It 'reports <Name>' -ForEach @(
        @{ Name = 'an error in init.lua'; Lua = "error('sample problem')"; Expected = '*sample problem*' }
        @{
            Name = 'an error in work scheduled for after startup'
            Lua = "vim.schedule(function() error('sample problem') end)"; Expected = '*sample problem*'
        }
        @{
            Name = 'an error when startup finishes'
            Lua = "vim.api.nvim_create_autocmd('VimEnter', { callback = function() error('sample problem') end })"
            Expected = '*sample problem*'
        }
        @{
            Name = 'a deprecated Neovim function'
            Lua = "vim.deprecate('vim.sample', 'vim.other', '0.13')"; Expected = '*vim.sample is deprecated*'
        }
        @{
            Name = 'a deprecated plugin function'
            Lua = "vim.deprecate('sample.old', 'sample.new', '2.0', 'sample.nvim')"; Expected = '*sample.old is deprecated*'
        }
    ) {
        [System.IO.File]::WriteAllText($initPath, "$initText`n$Lua`n")

        $result = Invoke-SetupTest

        $result.Verified | Should -BeFalse
        $result.Problems -join "`n" | Should -BeLike $Expected
    }

    It 'reports a missing plugin, and does not install it' {
        $plugin = Join-Path $paths.Data 'lazy\nvim-autopairs'
        $moved = Join-Path $sandbox.Root 'moved'
        Move-Item -LiteralPath $plugin -Destination $moved
        try {
            $result = Invoke-SetupTest
            $installed = Test-Path -LiteralPath $plugin
        }
        finally {
            if (-not (Test-Path -LiteralPath $plugin)) { Move-Item -LiteralPath $moved -Destination $plugin }
        }

        $result.Verified | Should -BeFalse
        $result.Problems | Should -Contain '1 plugin is missing. Run the bootstrapper again.'
        $installed | Should -BeFalse
    }
}
