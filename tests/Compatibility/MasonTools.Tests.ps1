#Requires -Version 5.1
# Compatibility test: Install-MasonTools with the real Neovim (PHASE-05-plugins.md, "Step 7"). Downloads the pinned
# registry and every pinned tool into a sandbox, then repairs an interrupted install. The runs are in order in BeforeAll,
# because each one depends on the state the previous one left.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe', 'node.exe', 'python.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    function Invoke-Install {
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
            param($Paths) Install-MasonTools -DataPath $Paths.Data
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-MasonTools with the real Neovim' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        Copy-Item -Path (Join-Path $repoRoot 'src\config') -Destination $paths.Config -Recurse
        # Only the plugins of this file are needed. lazy.nvim installs them at their locked commits when it starts.
        Get-ChildItem -LiteralPath (Join-Path $paths.Config 'lua\plugins') | Where-Object Name -ne 'lsp.lua' | Remove-Item
        # Some of Mason's file names are too long for Neovim's compiled Lua cache in the sandbox, so it is turned off.
        $lazyConfig = Join-Path $paths.Config 'lua\config\lazy.lua'
        $lazyText = [System.IO.File]::ReadAllText($lazyConfig)
        $rocks = 'rocks = { enabled = false },'
        $lazyText.Contains($rocks) | Should -BeTrue
        [System.IO.File]::WriteAllText($lazyConfig,
            $lazyText.Replace($rocks, "$rocks performance = { cache = { enabled = false } },"))
        InModuleScope NeovimBootstrap { Invoke-NeovimInstall -ArgumentList '+qa!' -TimeoutSeconds 180 | Out-Null }

        $masonRoot = Join-Path $paths.Data 'mason'

        # 1. No Mason data.
        $first = Invoke-Install
        # 2. Nothing left to do.
        $second = Invoke-Install
        # 3. What a stopped install leaves: Mason's lock file, and the command link without the receipt.
        [System.IO.File]::WriteAllText((Join-Path $masonRoot 'staging\tflint.lock'), '1')
        Remove-Item -LiteralPath (Join-Path $masonRoot 'packages\tflint\mason-receipt.json')
        $repair = Invoke-Install
    }

    AfterAll {
        # Pester cannot delete the npm packages with TestDrive: their paths pass 260 characters. The prefix \\?\ turns
        # that limit off.
        if ($masonRoot -and (Test-Path -LiteralPath $masonRoot)) {
            Assert-TestSandbox -TestDrivePath $TestDrive -Path $masonRoot
            [System.IO.Directory]::Delete("\\?\$masonRoot", $true)
        }
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'installs every pinned tool' {
        $first.Status | Should -Be 'Installed'
        $first.Tools.Count | Should -Be 6
    }

    It 'installs a <Command> that reports <Version>' -ForEach @(
        @{ Command = 'terraform-ls'; Version = '0.39.1' }
        @{ Command = 'prettier'; Version = '3.10.1' }
        @{ Command = 'tflint'; Version = '0.66.0' }
        @{ Command = 'yamllint'; Version = '1.38.0' }
    ) {
        $output = & (Join-Path $masonRoot "bin\$Command.cmd") '--version'

        $output -join "`n" | Should -BeLike "*$Version*"
    }

    It 'installs the files of the two servers that do not report a version' {
        Join-Path $masonRoot 'bin\yaml-language-server.cmd' | Should -Exist
        Join-Path $masonRoot 'packages\powershell-editor-services\PowerShellEditorServices\Start-EditorServices.ps1' |
            Should -Exist
    }

    It 'changes nothing on a second run (FR-70)' {
        $second.Status | Should -Be 'Unchanged'
    }

    It 'repairs an interrupted install' {
        $repair.Status | Should -Be 'Installed'
        $repair.Tools | Should -Be 'tflint'
        Join-Path $masonRoot 'staging\tflint.lock' | Should -Not -Exist
    }
}
