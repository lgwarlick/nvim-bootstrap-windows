#Requires -Version 5.1
# Compatibility test: lua/plugins/formatting.lua and lua/plugins/linting.lua (PHASE-05-plugins.md, "Per area").
# Runs the real Neovim in a sandbox, with the plugins cloned from GitHub at their locked commits. The formatters and
# linters are stand-in scripts, so the test proves when each one runs; that the real tools work is proven by the
# release compatibility check.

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

Describe 'lua/plugins/formatting.lua and lua/plugins/linting.lua' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        # Neovim caches compiled Lua in a file named after the full path of its source, which must stay below the
        # Windows limit of 260 characters, so the data folder is near the top of TestDrive.
        $env:XDG_DATA_HOME = Join-Path $TestDrive 'd'
        New-Item -ItemType Directory -Path $env:XDG_DATA_HOME | Out-Null
        Assert-TestSandbox -TestDrivePath $TestDrive
        $originalPath = $env:PATH

        # Neovim's own answer, so the copy goes exactly where it will look.
        $paths = (Invoke-SandboxNeovim -ArgumentList '--clean',
            "+lua io.stdout:write(vim.fn.stdpath('config') .. '\n' .. vim.fn.stdpath('data'))", '+qa').Output
        $configPath = $paths[0]
        $dataPath = $paths[1]
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $configPath, $dataPath
        Copy-Item -Path (Join-Path $repoRoot 'src\config') -Destination $configPath -Recurse
        # Only these files are tested; the plugins of the other files are not cloned. -Exclude is not used: with
        # -LiteralPath, Windows PowerShell 5.1 ignores it.
        Get-ChildItem -LiteralPath (Join-Path $configPath 'lua\plugins') |
            Where-Object Name -notin 'formatting.lua', 'linting.lua' | Remove-Item

        $lock = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $configPath 'lazy-lock.json')))
        $repositories = [ordered] @{
            'lazy.nvim'    = 'folke/lazy.nvim'
            'conform.nvim' = 'stevearc/conform.nvim'
            'nvim-lint'    = 'mfussenegger/nvim-lint'
        }
        foreach ($name in $repositories.Keys) {
            $target = Join-Path $dataPath "lazy\$name"
            Invoke-TestGit -ArgumentList 'clone', '--quiet', '--filter=blob:none', '--no-checkout',
                "https://github.com/$($repositories[$name]).git", $target
            Invoke-TestGit -ArgumentList '-C', $target, 'checkout', '--quiet', '--detach', $lock.$name.commit
        }

        # Stand-ins for the tools. Each formatter reads the file from standard input and prints one line that names
        # it; each linter reports one problem in the format the nvim-lint parser reads.
        $tools = Join-Path $sandbox.Root 'tools'
        New-Item -ItemType Directory -Path $tools | Out-Null
        $toolScripts = @{
            'prettier.cmd'  = "@more > nul`r`n@echo formatted by prettier`r`n"
            'terraform.cmd' = "@more > nul`r`n@echo formatted by terraform %1`r`n"
            'yamllint.cmd'  = "@more > nul`r`n@echo stdin:1:1: [error] planted problem (stand-in)`r`n"
            'tflint.cmd'    = ('@echo {"issues":[{"rule":{"name":"stand-in","severity":"warning","link":"none"},' +
                '"message":"planted problem","range":{"filename":"main.tf","start":{"line":1,"column":1},' +
                '"end":{"line":1,"column":2}}}]}' + "`r`n")
        }
        foreach ($name in $toolScripts.Keys) {
            [System.IO.File]::WriteAllText((Join-Path $tools $name), $toolScripts[$name])
        }

        $samples = Join-Path $sandbox.Root 'samples'
        New-Item -ItemType Directory -Path $samples | Out-Null
        $sampleNames = 'script.ps1', 'main.tf', 'values.tfvars', 'stack.hcl', 'data.yaml', 'notes.txt'
        foreach ($name in $sampleNames) {
            [System.IO.File]::WriteAllText((Join-Path $samples $name), "unformatted`n")
        }

        $probeScript = Join-Path $sandbox.Root 'probe.lua'
        [System.IO.File]::WriteAllText($probeScript, @'
-- Swap and undo files are named after the full path, which is too long in the sandbox (E303, E828).
vim.o.swapfile = false
vim.o.undofile = false
-- tflint reports file names relative to the current folder.
vim.cmd.cd(vim.fn.fnameescape(vim.g.sample_root))
local conform = require('conform')
local result = { files = {}, linters = require('lint').linters_by_ft }

local mapping = vim.fn.maparg('<leader>f', 'n', false, true)
result.mapping = mapping.desc

local function diagnostics(buf)
  local messages = {}
  for _, item in ipairs(vim.diagnostic.get(buf)) do
    table.insert(messages, item.source .. ': ' .. item.message:gsub('\n.*', ''))
  end
  table.sort(messages)
  return messages
end

local function wait_for_diagnostics(buf)
  vim.wait(5000, function() return #vim.diagnostic.get(buf) > 0 end, 50)
  return diagnostics(buf)
end

for _, name in ipairs(vim.g.sample_names) do
  vim.cmd.edit(vim.fn.fnameescape(name))
  local buf = vim.api.nvim_get_current_buf()
  local entry = { filetype = vim.bo.filetype }
  local formatters = conform.list_formatters_to_run(buf)
  entry.formatters = vim.tbl_map(function(f) return f.name end, formatters)
  entry.on_open = wait_for_diagnostics(buf)
  vim.diagnostic.reset(nil, buf)
  vim.cmd('silent write')
  entry.after_save = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  entry.saved = vim.fn.readfile(name)
  entry.on_save = wait_for_diagnostics(buf)

  -- <leader>f formats the current buffer without saving it.
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'unformatted' })
  if mapping.callback then
    mapping.callback()
  end
  entry.after_mapping = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  entry.modified_after_mapping = vim.bo[buf].modified
  vim.cmd('silent! edit!')
  result.files[name] = entry
end

result.lsp_format = conform.default_format_opts and conform.default_format_opts.lsp_format
result.errmsg = vim.v.errmsg
io.stdout:write(vim.json.encode(result))
'@)
        $names = @($sampleNames | ForEach-Object { "'$_'" }) -join ', '
        $variables = "vim.g.sample_root = [[$samples]]; vim.g.sample_names = { $names }"
        $probeArguments = '--cmd', "lua $variables", "+luafile $probeScript", '+qa!'

        # 1. With the tools. PATH also loses any real copy of them, such as the installed Terraform.
        $toolNames = 'prettier', 'terraform', 'yamllint', 'tflint'
        $pathWithoutTools = @($originalPath.Split(';') | Where-Object {
                $folder = $_.Trim('"')
                $folder -and -not @($toolNames | Where-Object {
                        (Test-Path -LiteralPath (Join-Path $folder "$_.exe")) -or
                        (Test-Path -LiteralPath (Join-Path $folder "$_.cmd")) })
            }) -join ';'
        $env:PATH = "$tools;$pathWithoutTools"
        $withToolsRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $withTools = ConvertFrom-Json -InputObject ($withToolsRun.Output -join "`n")

        # 2. Without the tools, as when Mason has not installed them.
        foreach ($name in $sampleNames) {
            [System.IO.File]::WriteAllText((Join-Path $samples $name), "unformatted`n")
        }
        $env:PATH = $pathWithoutTools
        $withoutToolsRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $withoutTools = ConvertFrom-Json -InputObject ($withoutToolsRun.Output -join "`n")
    }

    AfterAll {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'loads with no errors or messages' {
        $withTools.errmsg | Should -BeNullOrEmpty
        $withToolsRun.ErrorOutput -join "`n" | Should -BeNullOrEmpty
    }

    Context 'formatting (conform.nvim)' {
        It 'formats <File> with <Formatter> on save' -ForEach @(
            @{ File = 'main.tf'; Formatter = 'terraform_fmt'; Output = 'formatted by terraform fmt' }
            @{ File = 'values.tfvars'; Formatter = 'terraform_fmt'; Output = 'formatted by terraform fmt' }
            @{ File = 'stack.hcl'; Formatter = 'terraform_fmt'; Output = 'formatted by terraform fmt' }
            @{ File = 'data.yaml'; Formatter = 'prettier'; Output = 'formatted by prettier' }
        ) {
            $entry = $withTools.files.$File
            @($entry.formatters) | Should -Be $Formatter
            @($entry.saved) | Should -Be $Output
        }

        It 'formats PowerShell through the language server' {
            @($withTools.files.'script.ps1'.formatters) | Should -BeNullOrEmpty
            $withTools.lsp_format | Should -Be 'fallback'
        }

        It 'does not format other files on save' {
            @($withTools.files.'notes.txt'.saved) | Should -Be 'unformatted'
        }

        It 'formats the current buffer with <leader>f, without saving it' {
            $withTools.mapping | Should -Not -BeNullOrEmpty
            @($withTools.files.'data.yaml'.after_mapping) | Should -Be 'formatted by prettier'
            $withTools.files.'data.yaml'.modified_after_mapping | Should -BeTrue
        }
    }

    Context 'linting (nvim-lint)' {
        # The tflint parser adds the rule name to the message.
        It 'lints <File> with <Linter> when it is opened and after it is saved' -ForEach @(
            @{ File = 'data.yaml'; Linter = 'yamllint'; Message = 'yamllint: planted problem' }
            @{ File = 'main.tf'; Linter = 'tflint'; Message = 'tflint: planted problem (stand-in)' }
        ) {
            $entry = $withTools.files.$File
            @($entry.on_open) | Should -Be $Message
            @($entry.on_save) | Should -Be $Message
        }

        It 'lints no other file' {
            foreach ($name in 'script.ps1', 'values.tfvars', 'stack.hcl', 'notes.txt') {
                @($withTools.files.$name.on_open) | Should -BeNullOrEmpty
            }
        }
    }

    Context 'without the tools' {
        It 'opens and saves every file with no errors, and leaves it unchanged' {
            $withoutTools.errmsg | Should -BeNullOrEmpty
            foreach ($name in 'main.tf', 'stack.hcl', 'data.yaml') {
                @($withoutTools.files.$name.saved) | Should -Be 'unformatted'
                @($withoutTools.files.$name.on_open) | Should -BeNullOrEmpty
            }
        }

        It 'does not report the missing linters' {
            $withoutToolsRun.ErrorOutput -join "`n" | Should -Not -BeLike '*yamllint*'
            $withoutToolsRun.ErrorOutput -join "`n" | Should -Not -BeLike '*tflint*'
        }
    }
}
