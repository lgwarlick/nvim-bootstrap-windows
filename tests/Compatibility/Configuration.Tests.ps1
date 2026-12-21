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

    # The sandbox has no lazy.nvim, so every start shows this message and nothing else (see Lazy.Tests.ps1).
    $missingMessage = 'Plugins are off: lazy.nvim is missing. Run the bootstrapper again.'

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

        # Sample files, opened by the probe below. The indented folder has an .editorconfig that asks for other sizes.
        $samples = Join-Path $sandbox.Root 'samples'
        New-Item -ItemType Directory -Path (Join-Path $samples 'editorconfig') | Out-Null
        $sampleText = [ordered] @{
            'script.ps1'                 = 'function Get-Thing { }'
            'module.psd1'                = '@{ }'
            'main.tf'                    = 'resource "null_resource" "one" { }'
            'values.tfvars'              = 'name = "one"'
            'stack.hcl'                  = 'locals { }'
            'data.yaml'                  = 'name: one'
            'notes.txt'                  = 'plain'
            'editorconfig\.editorconfig' = "root = true`n[*]`nindent_style = space`nindent_size = 3"
            'editorconfig\script.ps1'    = 'function Get-Thing { }'
        }
        foreach ($name in $sampleText.Keys) {
            [System.IO.File]::WriteAllText((Join-Path $samples $name), $sampleText[$name] + "`n")
        }

        # Reports the settings as JSON. The mappings are read the same way with and without the configuration.
        $mappingProbe = @'
local mappings = {}
for _, mode in ipairs({ 'n', 'i', 'x', 's', 'o', 'c', 't' }) do
  for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
    table.insert(mappings, mode .. ' ' .. map.lhs .. ' ' .. (map.desc or map.rhs or ''))
  end
end
table.sort(mappings)
'@
        $settingsProbe = @'
-- A swap file is named after the full path, which is too long in the sandbox (E303).
vim.o.swapfile = false
local result = { leader = vim.g.mapleader, mappings = mappings, options = {}, files = {} }
for _, name in ipairs({ 'number', 'relativenumber', 'clipboard', 'undofile', 'ignorecase', 'smartcase', 'expandtab' }) do
  result.options[name] = vim.api.nvim_get_option_value(name, { scope = 'global' })
end
for _, name in ipairs(vim.g.sample_names) do
  vim.cmd.edit(vim.fn.fnameescape(vim.g.sample_root .. '/' .. name))
  result.files[name] = {
    filetype = vim.bo.filetype,
    expandtab = vim.bo.expandtab,
    shiftwidth = vim.fn.shiftwidth(),
    softtabstop = vim.bo.softtabstop < 0 and vim.fn.shiftwidth() or vim.bo.softtabstop,
  }
end
result.errmsg = vim.v.errmsg
io.stdout:write(vim.json.encode(result))
'@
        $names = @($sampleText.Keys | Where-Object { $_ -notlike '*.editorconfig' } |
                ForEach-Object { "'" + $_.Replace('\', '/') + "'" }) -join ', '
        $variables = "vim.g.sample_root = '$($samples.Replace('\', '/'))'`nvim.g.sample_names = { $names }"
        $settingsScript = Join-Path $sandbox.Root 'settings.lua'
        $defaultsScript = Join-Path $sandbox.Root 'defaults.lua'
        [System.IO.File]::WriteAllText($settingsScript, "$variables`n$mappingProbe`n$settingsProbe`n")
        [System.IO.File]::WriteAllText($defaultsScript, "$mappingProbe`nio.stdout:write(vim.json.encode(mappings))`n")

        $settingsRun = Invoke-SandboxNeovim -ArgumentList "+luafile $settingsScript", '+qa!'
        $settings = ConvertFrom-Json -InputObject ($settingsRun.Output -join "`n")
        # -u NONE would also skip Neovim's own plugins and their mappings; NORC skips only the configuration.
        $defaultsRun = Invoke-SandboxNeovim -ArgumentList '-u', 'NORC', "+luafile $defaultsScript", '+qa!'
        $defaultMappings = ConvertFrom-Json -InputObject ($defaultsRun.Output -join "`n")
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
        @($start.ErrorOutput | Where-Object { $_ }) | Should -Be $missingMessage
    }

    It 'uses Space as the leader key' {
        $settings.leader | Should -BeExactly ' '
    }

    It 'sets <Name> to <Value>' -ForEach @(
        @{ Name = 'number'; Value = $true }
        @{ Name = 'relativenumber'; Value = $true }
        @{ Name = 'clipboard'; Value = 'unnamedplus' }
        @{ Name = 'undofile'; Value = $true }
        @{ Name = 'ignorecase'; Value = $true }
        @{ Name = 'smartcase'; Value = $true }
        @{ Name = 'expandtab'; Value = $true }
    ) {
        $settings.options.$Name | Should -Be $Value
    }

    It 'indents <File> (<FileType>) with <Size> spaces' -ForEach @(
        @{ File = 'script.ps1'; FileType = 'ps1'; Size = 4 }
        @{ File = 'module.psd1'; FileType = 'ps1'; Size = 4 }
        @{ File = 'main.tf'; FileType = 'terraform'; Size = 2 }
        @{ File = 'values.tfvars'; FileType = 'terraform-vars'; Size = 2 }
        @{ File = 'stack.hcl'; FileType = 'hcl'; Size = 2 }
        @{ File = 'data.yaml'; FileType = 'yaml'; Size = 2 }
    ) {
        $actual = $settings.files.$File

        $actual.filetype | Should -Be $FileType
        $actual.expandtab | Should -BeTrue
        $actual.shiftwidth | Should -Be $Size
        $actual.softtabstop | Should -Be $Size
    }

    It 'keeps the default indent size for other file types' {
        $settings.files.'notes.txt'.shiftwidth | Should -Be 8
    }

    It 'lets an .editorconfig file override the indent size' {
        $settings.files.'editorconfig/script.ps1'.shiftwidth | Should -Be 3
    }

    It 'adds no mapping and changes no default mapping' {
        @($defaultMappings).Count | Should -BeGreaterThan 0
        $settings.mappings -join "`n" | Should -BeExactly ($defaultMappings -join "`n")
    }

    It 'opens the sample files with no errors' {
        $settings.errmsg | Should -BeNullOrEmpty
        @($settingsRun.ErrorOutput | Where-Object { $_ }) | Should -Be $missingMessage
    }
}
