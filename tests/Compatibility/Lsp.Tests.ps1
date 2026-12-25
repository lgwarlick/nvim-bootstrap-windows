#Requires -Version 5.1
# Compatibility test: lua/plugins/lsp.lua sets up Mason and the language servers (PHASE-05-plugins.md, "Per area").
# Runs the real Neovim in a sandbox, with the LSP plugins cloned from GitHub at their locked commits. No Mason tool is
# installed: an empty package folder stands in for one, because Mason lists the folders. That each server attaches is
# proven by the release compatibility check.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    function Invoke-SandboxNeovim {
        param([Parameter(Mandatory)] [string[]] $ArgumentList)

        InModuleScope NeovimBootstrap -Parameters @{ Arguments = $ArgumentList } {
            param($Arguments) Invoke-NeovimHeadless -ArgumentList $Arguments -TimeoutSeconds 120
        }
    }

    function Invoke-TestGit {
        param([Parameter(Mandatory)] [string[]] $ArgumentList)

        $result = InModuleScope NeovimBootstrap -Parameters @{ Arguments = $ArgumentList } {
            param($Arguments) Invoke-ExternalProgram -FilePath 'git.exe' -ArgumentList $Arguments -TimeoutSeconds 120
        }
        if ($result.ExitCode -ne 0) {
            throw "git $($ArgumentList -join ' ') failed: $($result.ErrorOutput -join ' / ')"
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'lua/plugins/lsp.lua' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $originalPath = $env:PATH

        # Neovim's own answer, so the copy goes exactly where it will look.
        $paths = (Invoke-SandboxNeovim -ArgumentList '--clean',
            "+lua io.stdout:write(vim.fn.stdpath('config') .. '\n' .. vim.fn.stdpath('data'))", '+qa').Output
        $configPath = $paths[0]
        $dataPath = $paths[1]
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $configPath, $dataPath
        Copy-Item -Path (Join-Path $repoRoot 'src\config') -Destination $configPath -Recurse
        # Only this file is tested; the plugins of the other files are not cloned.
        # -Exclude is not used: with -LiteralPath, Windows PowerShell 5.1 ignores it.
        Get-ChildItem -LiteralPath (Join-Path $configPath 'lua\plugins') | Where-Object Name -ne 'lsp.lua' | Remove-Item

        $lock = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $configPath 'lazy-lock.json')))
        $repositories = [ordered] @{
            'lazy.nvim'            = 'folke/lazy.nvim'
            'nvim-lspconfig'       = 'neovim/nvim-lspconfig'
            'mason.nvim'           = 'mason-org/mason.nvim'
            'mason-lspconfig.nvim' = 'mason-org/mason-lspconfig.nvim'
        }

        function Install-LockedPlugin {
            param([Parameter(Mandatory)] [string] $Name)

            $target = Join-Path $dataPath "lazy\$Name"
            Invoke-TestGit -ArgumentList 'clone', '--quiet', '--filter=blob:none', '--no-checkout',
                "https://github.com/$($repositories[$Name]).git", $target
            Invoke-TestGit -ArgumentList '-C', $target, 'checkout', '--quiet', '--detach', $lock.$Name.commit
        }

        function Install-LockedPlugin {
            param([Parameter(Mandatory)] [string] $Name)

            $target = Join-Path $dataPath "lazy\$Name"
            Invoke-TestGit -ArgumentList 'clone', '--quiet', '--filter=blob:none', '--no-checkout',
                "https://github.com/$($repositories[$Name]).git", $target
            Invoke-TestGit -ArgumentList '-C', $target, 'checkout', '--quiet', '--detach', $lock.$Name.commit
        }

        $probeScript = Join-Path $sandbox.Root 'probe.lua'
        [System.IO.File]::WriteAllText($probeScript, @'
local result = { loaded = {}, enabled = {} }
local config = require('lazy.core.config')
for name, plugin in pairs(config.plugins) do
  result.loaded[name] = plugin._.loaded ~= nil
end
result.problems = #config.spec.notifs
result.pinned = {}
for name, plugin in pairs(config.plugins) do
  if plugin.branch or plugin.tag or plugin.version or plugin.commit then
    table.insert(result.pinned, name)
  end
end
for _, name in ipairs({ 'powershell_es', 'terraformls', 'yamlls' }) do
  result.enabled[name] = vim.lsp.is_enabled(name)
end
result.other_enabled = vim.lsp.is_enabled('lua_ls')
local mason_ok, mason = pcall(require, 'mason.settings')
if mason_ok then
  result.registries = mason.current.registries
  result.registry_refresh = mason.current.registry_cache.refresh
  result.check_outdated = mason.current.ui.check_outdated_packages_on_open
  result.ensure_installed = #require('mason-lspconfig.settings').current.ensure_installed
end
if result.enabled.powershell_es then
  -- The command the server would be started with. Nothing is started.
  local start = vim.lsp.rpc.start
  vim.lsp.rpc.start = function(command) result.command = command end
  vim.lsp.config.powershell_es.cmd({})
  vim.lsp.rpc.start = start
  result.bundle_path = vim.lsp.config.powershell_es.bundle_path
end
if result.enabled.yamlls then
  result.yaml = vim.lsp.config.yamlls.settings.yaml
end
result.seven_zip = vim.fn.exepath('7z')
result.path = vim.env.PATH
result.pinned_registry = require('config.pins').mason_registry
-- Work that setup scheduled, such as a registry refresh, runs before the errors are read.
vim.wait(500)
result.errmsg = vim.v.errmsg
io.stdout:write(vim.json.encode(result))
'@)
        $probeArguments = "+luafile $probeScript", '+qa!'

        # A stand-in for the 7-Zip installer's folder, which it does not add to PATH. PATH loses any real 7-Zip.
        # Windows sets ProgramFiles again for every new process, so Neovim gets the stand-in before the configuration runs.
        $programFiles = Join-Path $sandbox.Root 'ProgramFiles'
        $sevenZipFolder = Join-Path $programFiles '7-Zip'
        $probeArguments = @('--cmd', "lua vim.env.ProgramFiles = [[$programFiles]]") + $probeArguments
        $env:PATH = @($originalPath.Split(';') | Where-Object {
                $_ -and -not (Test-Path -LiteralPath (Join-Path $_.Trim('"') '7z.exe')) }) -join ';'

        # 1. lazy.nvim without any other plugin, as in the first start of an install.
        Install-LockedPlugin -Name 'lazy.nvim'
        $withoutPluginsRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $withoutPlugins = ConvertFrom-Json -InputObject ($withoutPluginsRun.Output -join "`n")
        'nvim-lspconfig', 'mason.nvim', 'mason-lspconfig.nvim' | ForEach-Object { Install-LockedPlugin -Name $_ }

        # 2. The plugins without Mason tools or 7-Zip.
        $masonPath = Join-Path $dataPath 'mason'
        $withoutToolsRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $withoutTools = ConvertFrom-Json -InputObject ($withoutToolsRun.Output -join "`n")
        $registryAfterStart = Test-Path -LiteralPath (Join-Path $masonPath 'registries')

        # 3. The plugins with the registry, a folder for each server, one for a server that is not approved, and 7-Zip.
        $updateScript = Join-Path $sandbox.Root 'update.lua'
        [System.IO.File]::WriteAllText($updateScript, @'
local done, success
require('mason-registry').update(function(ok) done, success = true, ok end)
vim.wait(90000, function() return done end)
local missing = {}
for name, version in pairs(require('config.pins').mason_tools) do
  local ok, package = pcall(require('mason-registry').get_package, name)
  local source = ok and package.spec.source.id or ''
  if not vim.endswith(source, '@' .. version) then
    table.insert(missing, name .. ' ' .. source)
  end
end
io.stdout:write(vim.json.encode({ success = success == true, missing = missing }))
'@)
        $updateRun = Invoke-SandboxNeovim -ArgumentList "+luafile $updateScript", '+qa!'
        $update = ConvertFrom-Json -InputObject ($updateRun.Output -join "`n")
        if (-not $update.success) {
            throw "The Mason registry could not be downloaded: $($updateRun.Output + $updateRun.ErrorOutput -join ' / ')"
        }
        foreach ($package in 'powershell-editor-services', 'terraform-ls', 'yaml-language-server', 'lua-language-server') {
            New-Item -ItemType Directory -Path (Join-Path $masonPath "packages\$package") -Force | Out-Null
        }
        New-Item -ItemType Directory -Path $sevenZipFolder | Out-Null
        New-Item -ItemType File -Path (Join-Path $sevenZipFolder '7z.exe') | Out-Null
        $registryInfo = Join-Path $masonPath 'registries\github\mason-org\mason-registry\info.json'
        $registryBefore = [System.IO.File]::ReadAllText($registryInfo)
        $withToolsRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $withTools = ConvertFrom-Json -InputObject ($withToolsRun.Output -join "`n")
    }

    AfterAll {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'uses only the approved plugins and leaves their versions to the lockfile' {
        $withTools.loaded.PSObject.Properties.Name | Sort-Object | Should -Be @($repositories.Keys | Sort-Object)
        @($withTools.pinned) | Should -BeNullOrEmpty
    }

    It 'loads every plugin with no errors or messages' {
        $withTools.loaded.PSObject.Properties.Value | Should -Not -Contain $false
        $withTools.problems | Should -Be 0
        $withTools.errmsg | Should -BeNullOrEmpty
        $withToolsRun.ErrorOutput -join "`n" | Should -BeNullOrEmpty
    }

    It 'starts with no errors when the plugins are not installed, and says to run the bootstrapper again' {
        $withoutPlugins.errmsg | Should -BeNullOrEmpty
        @($withoutPluginsRun.ErrorOutput | Where-Object { $_ }) |
            Should -Be '3 plugins are missing. Run the bootstrapper again.'
        $withoutPlugins.loaded.PSObject.Properties.Name | Should -Be 'lazy.nvim'
    }

    Context 'Mason' {
        It 'uses the registry from pins.lua and nothing else' {
            @($withTools.registries) | Should -Be $withTools.pinned_registry
        }

        It 'finds every tool in pins.lua at its pinned version in the pinned registry' {
            $update.success | Should -BeTrue
            @($update.missing) | Should -BeNullOrEmpty
        }

        It 'downloads nothing at startup' {
            $withTools.registry_refresh | Should -BeExactly $false
            $withTools.ensure_installed | Should -Be 0
            $registryAfterStart | Should -BeFalse
            [System.IO.File]::ReadAllText($registryInfo) | Should -BeExactly $registryBefore
        }

        It 'does not look for newer tool versions when its window opens' {
            $withTools.check_outdated | Should -BeExactly $false
        }
    }

    Context 'language servers' {
        It 'enables <_> when Mason has installed it' -ForEach 'powershell_es', 'terraformls', 'yamlls' {
            $withTools.enabled.$_ | Should -BeTrue
        }

        It 'does not enable a server that is not installed, and reports no errors' {
            $withoutTools.enabled.PSObject.Properties.Value | Should -Not -Contain $true
            $withoutTools.errmsg | Should -BeNullOrEmpty
            $withoutToolsRun.ErrorOutput -join "`n" | Should -BeNullOrEmpty
        }

        It 'does not enable an installed server that is not approved' {
            $withTools.other_enabled | Should -BeFalse
        }

        It 'runs the PowerShell server on Windows PowerShell 5.1 with the bundle that Mason installed (ADR-029)' {
            $withTools.command[0] | Should -Be 'powershell.exe'
            $withTools.command -join ' ' | Should -BeLike '*-ExecutionPolicy Bypass*'
            $withTools.command[-1].Replace('/', '\') |
                Should -BeLike "*$masonPath\packages\powershell-editor-services\PowerShellEditorServices\Start-EditorServices.ps1*"
            $withTools.bundle_path.Replace('/', '\') | Should -Be (Join-Path $masonPath 'packages\powershell-editor-services')
        }

        It 'keeps the YAML server defaults, including the automatic schemas from its catalog' {
            $withTools.yaml.PSObject.Properties.Name | Should -Not -Contain 'schemaStore'
            $withTools.yaml.format.enable | Should -BeTrue
        }
    }

    Context '7-Zip (COMPATIBILITY.md, known issue 1)' {
        It 'is found in its install folder, added at the end of PATH inside Neovim' {
            $withTools.seven_zip.Replace('/', '\') | Should -Be (Join-Path $sevenZipFolder '7z.exe')
            $withTools.path.Split(';')[-1].Replace('/', '\') | Should -Be $sevenZipFolder
        }

        It 'changes nothing in PATH when it is not installed' {
            $withoutTools.path | Should -Not -BeLike '*7-Zip*'
        }
    }
}
