#Requires -Version 5.1
# Compatibility test: the configuration in src\config starts in the pinned Neovim with no errors (PHASE-04-configuration.md,
# "Configuration structure"). Runs the real Neovim on PATH, read-only, with the environment pointed into a sandbox, so
# the real configuration and data folders are never read or written. Compatibility tests are opt-in because they need
# Neovim (PHASE-02-tests.md).

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    if (-not (Get-Command -Name 'nvim.exe' -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'The Compatibility suite needs Neovim (nvim.exe) on PATH.'
    }

    function Invoke-SandboxNeovim {
        param([Parameter(Mandatory)] [string[]] $ArgumentList)

        InModuleScope NeovimBootstrap -Parameters @{ Arguments = $ArgumentList } {
            param($Arguments) Invoke-NeovimHeadless -ArgumentList $Arguments -TimeoutSeconds 60
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'The configuration in src\config' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive

        $manifest = InModuleScope NeovimBootstrap { Get-ReleaseManifest }
        $versionLine = @((Invoke-SandboxNeovim -ArgumentList '--version').Output)[0]

        # Neovim's own answer, so the copy goes exactly where it will look.
        $configPath = [string] (Invoke-SandboxNeovim -ArgumentList '--clean',
            "+lua io.stdout:write(vim.fn.stdpath('config'))", '+qa').Output
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $configPath
        Copy-Item -Path (Join-Path $repoRoot 'src\config') -Destination $configPath -Recurse

        $probe = "+lua io.stdout:write(string.format('options=%s keymaps=%s errmsg=%s', " +
            "tostring(package.loaded['config.options'] ~= nil), tostring(package.loaded['config.keymaps'] ~= nil), " +
            'vim.v.errmsg))'
        $start = Invoke-SandboxNeovim -ArgumentList $probe, '+qa'
    }

    AfterAll {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'is tested with the pinned Neovim' {
        $versionLine | Should -Be "NVIM v$($manifest.Neovim.Version)"
    }

    It 'loads config.options and config.keymaps from init.lua' {
        ([string] $start.Output) | Should -BeLike 'options=true keymaps=true *'
    }

    It 'starts headless with no errors' {
        ([string] $start.Output) | Should -Match 'errmsg=$'
        @($start.ErrorOutput | Where-Object { $_ }) | Should -BeNullOrEmpty
    }
}
