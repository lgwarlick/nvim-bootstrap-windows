#Requires -Version 5.1
# Compatibility test: lua/config/lazy.lua clones lazy.nvim only when the bootstrapper asks for it, and starts it with
# the release settings (PHASE-05-plugins.md, "Neovim configuration"). Runs the real Neovim and Git on PATH in a sandbox,
# and downloads lazy.nvim from GitHub. The starts run in order in BeforeAll, because each one depends on the state the
# previous one left.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    # Runs Neovim without the exit code check of Invoke-NeovimHeadless, because some starts are expected to fail.
    # -Install sets the variable that the bootstrapper sets when it installs plugins.
    function Invoke-SandboxNeovim {
        param([Parameter(Mandatory)] [string[]] $ArgumentList, [switch] $Install)

        $original = $env:NVIM_BOOTSTRAP_INSTALL
        $env:NVIM_BOOTSTRAP_INSTALL = if ($Install) { '1' } else { $null }
        try {
            InModuleScope NeovimBootstrap -Parameters @{ Arguments = $ArgumentList } {
                param($Arguments)
                Invoke-ExternalProgram -FilePath 'nvim.exe' -ArgumentList (@('--headless') + $Arguments) -TimeoutSeconds 180
            }
        }
        finally {
            $env:NVIM_BOOTSTRAP_INSTALL = $original
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'lua/config/lazy.lua' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive

        # Neovim's own answer, so the copy goes exactly where it will look.
        $paths = (Invoke-SandboxNeovim -ArgumentList '--clean',
            "+lua io.stdout:write(vim.fn.stdpath('config') .. '\n' .. vim.fn.stdpath('data'))", '+qa').Output
        $configPath = $paths[0]
        $lazyRoot = Join-Path $paths[1] 'lazy'
        $lazyPath = Join-Path $lazyRoot 'lazy.nvim'
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $configPath, $lazyPath
        Copy-Item -Path (Join-Path $repoRoot 'src\config') -Destination $configPath -Recurse

        $lockPath = Join-Path $configPath 'lazy-lock.json'
        $lockText = [System.IO.File]::ReadAllText($lockPath)
        $lockedCommit = (ConvertFrom-Json -InputObject $lockText).'lazy.nvim'.commit

        $probeScript = Join-Path $sandbox.Root 'probe.lua'
        [System.IO.File]::WriteAllText($probeScript, @'
local result = {
  errmsg = vim.v.errmsg,
  number = vim.o.number,
  leader = vim.g.mapleader,
  started = vim.g.lazy_did_setup == true,
}
if result.started then
  local config = require('lazy.core.config')
  local options = config.options
  result.checker = options.checker.enabled
  result.change_detection = options.change_detection.enabled
  result.rocks = options.rocks.enabled
  result.install_missing = options.install.missing
  result.local_spec = options.local_spec
  result.lockfile = options.lockfile
  result.plugins = vim.tbl_keys(config.plugins)
  result.disabled = vim.tbl_keys(config.spec.disabled)
  result.problems = #config.spec.notifs
  result.private_glyphs = {}
  local function check(name, value)
    if type(value) == 'table' then
      for key, item in pairs(value) do
        check(name .. '.' .. key, item)
      end
      return
    end
    for _, code in ipairs(vim.fn.str2list(value)) do
      if (code >= 0xE000 and code <= 0xF8FF) or code >= 0xF0000 then
        table.insert(result.private_glyphs, name)
      end
    end
  end
  check('icons', options.ui.icons)
  result.icon_count = vim.tbl_count(options.ui.icons)
end
io.stdout:write(vim.json.encode(result))
'@)
        $probeArguments = "+luafile $probeScript", '+qa!'

        # 1. A normal start without lazy.nvim.
        $normalRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $normal = ConvertFrom-Json -InputObject ($normalRun.Output -join "`n")
        $lazyRootAfterNormalStart = Test-Path -LiteralPath $lazyRoot

        # 2. An install without a locked commit for lazy.nvim.
        [System.IO.File]::WriteAllText($lockPath, "{`n}`n")
        $unlockedRun = Invoke-SandboxNeovim -Install -ArgumentList $probeArguments
        $lazyRootAfterUnlocked = Test-Path -LiteralPath $lazyRoot

        # 3. An install whose locked commit does not exist: the clone succeeds and the checkout fails.
        [System.IO.File]::WriteAllText($lockPath, $lockText.Replace($lockedCommit, '0' * 40))
        $failedRun = Invoke-SandboxNeovim -Install -ArgumentList $probeArguments
        $normalAfterFailureRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $normalAfterFailure = ConvertFrom-Json -InputObject ($normalAfterFailureRun.Output -join "`n")

        # 4. The install run again with the real lockfile, and a plugin folder without plugin files.
        $pluginFolder = Join-Path $configPath 'lua\plugins'
        New-Item -ItemType Directory -Path $pluginFolder -Force | Out-Null
        Get-ChildItem -LiteralPath $pluginFolder | Remove-Item
        [System.IO.File]::WriteAllText($lockPath, $lockText)
        $installRun = Invoke-SandboxNeovim -Install -ArgumentList $probeArguments
        $headCommit = [string] (& git.exe -C $lazyPath rev-parse HEAD)

        # 5. A normal start with lazy.nvim, and a plugin that is not installed.
        [System.IO.File]::WriteAllText((Join-Path $pluginFolder 'sample.lua'),
            "return { { 'example/not-installed', lazy = true } }`n")
        $startedRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $started = ConvertFrom-Json -InputObject ($startedRun.Output -join "`n")
    }

    AfterAll {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'the compiled Lua cache' {
        It 'is written inside the sandbox and not to the real cache folder' {
            # Cache files are named after the full path of their source, so a file of this run contains the name of
            # its TestDrive. Files of other Neovim processes are ignored.
            $runFiles = "*$(Split-Path -Leaf $TestDrive)*"
            $realCache = Join-Path ([System.IO.Path]::GetTempPath()) 'nvim\luac'
            $realFiles = if (Test-Path -LiteralPath $realCache) { Get-ChildItem -LiteralPath $realCache -Filter $runFiles }

            @($realFiles) | Should -BeNullOrEmpty
            @(Get-ChildItem -Path (Join-Path $env:XDG_CACHE_HOME 'nvim\luac') -Filter $runFiles -ErrorAction SilentlyContinue).Count |
                Should -BeGreaterThan 0
        }
    }

    Context 'a normal start without lazy.nvim' {
        It 'downloads nothing' {
            $lazyRootAfterNormalStart | Should -BeFalse
        }

        It 'shows one message that says to run the bootstrapper again' {
            @($normalRun.ErrorOutput | Where-Object { $_ }) |
                Should -Be 'Plugins are off: lazy.nvim is missing. Run the bootstrapper again.'
        }

        It 'loads the rest of the configuration with no errors' {
            $normalRun.ExitCode | Should -Be 0
            $normal.errmsg | Should -BeNullOrEmpty
            $normal.started | Should -BeFalse
            $normal.number | Should -BeTrue
            $normal.leader | Should -BeExactly ' '
        }
    }

    Context 'an install that fails' {
        It 'stops with an error, and clones nothing, when the lockfile has no commit for lazy.nvim' {
            $unlockedRun.ExitCode | Should -Not -Be 0
            $unlockedRun.ErrorOutput -join "`n" | Should -BeLike '*lazy-lock.json has no commit for lazy.nvim*'
            $lazyRootAfterUnlocked | Should -BeFalse
        }

        It 'stops with an error that names the Git command when the locked commit cannot be checked out' {
            $failedRun.ExitCode | Should -Not -Be 0
            $failedRun.ErrorOutput -join "`n" | Should -BeLike '*git checkout failed*'
        }

        It 'leaves a normal start usable, with the message' {
            $normalAfterFailureRun.ExitCode | Should -Be 0
            $normalAfterFailureRun.ErrorOutput -join "`n" | Should -BeLike '*lazy.nvim is missing*'
            $normalAfterFailure.errmsg | Should -BeNullOrEmpty
        }
    }

    Context 'an install' {
        It 'finishes a clone that a failed install left behind, with no errors' {
            $installRun.ErrorOutput -join "`n" | Should -BeNullOrEmpty
            $installRun.ExitCode | Should -Be 0
        }

        It 'checks out lazy.nvim at its locked commit' {
            $headCommit | Should -Be $lockedCommit
        }
    }

    Context 'a normal start with lazy.nvim' {
        It 'starts lazy.nvim with no errors, and says that the plugin is missing' {
            $startedRun.ExitCode | Should -Be 0
            @($startedRun.ErrorOutput | Where-Object { $_ }) | Should -Be '1 plugin is missing. Run the bootstrapper again.'
            $started.errmsg | Should -BeNullOrEmpty
            $started.problems | Should -Be 0
            $started.started | Should -BeTrue
        }

        It 'turns off <Name>' -ForEach @(
            @{ Name = 'checker' }
            @{ Name = 'change_detection' }
            @{ Name = 'rocks' }
            @{ Name = 'install_missing' }
            @{ Name = 'local_spec' }
        ) {
            $started.$Name | Should -BeExactly $false
        }

        It 'keeps the lockfile in the configuration folder and does not change it' {
            $started.lockfile.Replace('/', '\') | Should -Be $lockPath
            [System.IO.File]::ReadAllText($lockPath) | Should -BeExactly $lockText
        }

        It 'reads the plugin files but does not install or load a missing plugin' {
            $started.plugins | Should -Not -Contain 'not-installed'
            $started.disabled | Should -Contain 'not-installed'
            @(Get-ChildItem -LiteralPath $lazyRoot).Name | Should -Be 'lazy.nvim'
        }

        It 'uses no Nerd Font glyph in the lazy.nvim window' {
            $started.icon_count | Should -BeGreaterThan 0
            @($started.private_glyphs) | Should -BeNullOrEmpty
        }
    }
}
