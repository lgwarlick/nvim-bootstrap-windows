#Requires -Version 5.1
# Compatibility test: lua/plugins/treesitter.lua and lua/plugins/completion.lua (PHASE-05-plugins.md, "Per area").
# Runs the real Neovim in a sandbox, with the plugins cloned from GitHub at their locked commits, and downloads
# blink.cmp's prebuilt matcher. No tree-sitter parser is built: Neovim's own Lua parser stands in for each one. That
# the real parsers build and highlight is proven by the release compatibility check.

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

Describe 'lua/plugins/treesitter.lua and lua/plugins/completion.lua' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $originalInstall = $env:NVIM_BOOTSTRAP_INSTALL
        $env:NVIM_BOOTSTRAP_INSTALL = $null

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
            Where-Object Name -notin 'treesitter.lua', 'completion.lua' | Remove-Item

        $lock = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $configPath 'lazy-lock.json')))
        $repositories = [ordered] @{
            'lazy.nvim'       = 'folke/lazy.nvim'
            'nvim-treesitter' = 'nvim-treesitter/nvim-treesitter'
            'blink.cmp'       = 'saghen/blink.cmp'
        }
        foreach ($name in $repositories.Keys) {
            $target = Join-Path $dataPath "lazy\$name"
            Invoke-TestGit -ArgumentList 'clone', '--quiet', '--filter=blob:none', '--no-checkout',
                "https://github.com/$($repositories[$name]).git", $target
            Invoke-TestGit -ArgumentList '-C', $target, 'checkout', '--quiet', '--detach', $lock.$name.commit
        }

        $samples = Join-Path $sandbox.Root 'samples'
        New-Item -ItemType Directory -Path $samples | Out-Null
        $sampleNames = 'script.ps1', 'main.tf', 'values.tfvars', 'stack.hcl', 'data.yaml'
        foreach ($name in $sampleNames) {
            # A comment for the Lua parser that stands in for each language.
            [System.IO.File]::WriteAllText((Join-Path $samples $name), "-- comment`n")
        }

        # Reports the matcher in use and the highlighting of each sample file.
        $probeScript = Join-Path $sandbox.Root 'probe.lua'
        [System.IO.File]::WriteAllText($probeScript, @'
-- Swap files are named after the full path, which is too long in the sandbox (E303).
vim.o.swapfile = false
local result = { files = {}, pinned = {}, loaded = {} }
for name, plugin in pairs(require('lazy.core.config').plugins) do
  result.loaded[name] = plugin._.loaded ~= nil
  if plugin.branch or plugin.tag or plugin.version or plugin.commit then
    table.insert(result.pinned, name)
  end
end

-- blink.cmp chooses its matcher first and defines its highlight groups after that.
vim.wait(60000, function() return vim.fn.hlexists('BlinkCmpMenu') == 1 end, 50)
result.ready = vim.fn.hlexists('BlinkCmpMenu') == 1
result.matcher = require('blink.cmp.fuzzy').implementation_type

if vim.g.stand_in_parser then
  local lua_parser = vim.api.nvim_get_runtime_file('parser/lua.*', false)[1]
  for _, language in ipairs(require('config.pins').treesitter_parsers) do
    vim.treesitter.language.add(language, { path = lua_parser, symbol_name = 'lua' })
  end
end
for _, name in ipairs(vim.g.sample_names) do
  vim.cmd.edit(vim.fn.fnameescape(vim.g.sample_root .. '\\' .. name))
  local buf = vim.api.nvim_get_current_buf()
  local entry = { active = vim.treesitter.highlighter.active[buf] ~= nil, captures = {} }
  if entry.active then
    local parser = vim.treesitter.get_parser(buf)
    parser:parse()
    entry.language = parser:lang()
    entry.captures = vim.tbl_map(function(c) return c.capture end, vim.treesitter.get_captures_at_pos(buf, 0, 4))
  end
  result.files[name] = entry
end
result.errmsg = vim.v.errmsg
io.stdout:write(vim.json.encode(result))
'@)
        $names = @($sampleNames | ForEach-Object { "'$_'" }) -join ', '
        $variables = "vim.g.sample_root = [[$samples]]; vim.g.sample_names = { $names }"
        $probeArguments = '--cmd', "lua $variables", "+luafile $probeScript", '+qa!'

        # Types in a second Neovim with the same configuration, as a user does, and reads its completion menu.
        $menuScript = Join-Path $sandbox.Root 'menu.lua'
        [System.IO.File]::WriteAllText($menuScript, @'
local child = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '--cmd', 'set noswapfile' }, { rpc = true })
local function lua(code) return vim.rpcrequest(child, 'nvim_exec_lua', code, {}) end
local function wait_for(code) return vim.wait(20000, function() return lua(code) == true end, 50) end
local result = {}
result.ready = wait_for("return vim.fn.hlexists('BlinkCmpMenu') == 1")
vim.rpcrequest(child, 'nvim_input', 'ialphabet<CR>alp')
result.opened = wait_for("return require('blink.cmp').is_menu_visible() and #require('blink.cmp').get_items() > 0")
if result.opened then
  result.menu = lua("return vim.api.nvim_buf_get_lines(require('blink.cmp.completion.windows.menu').win:get_buf(), 0, -1, false)")
  result.private_glyphs = 0
  for _, code in ipairs(vim.fn.str2list(table.concat(result.menu))) do
    if (code >= 0xE000 and code <= 0xF8FF) or code >= 0xF0000 then
      result.private_glyphs = result.private_glyphs + 1
    end
  end
  vim.rpcrequest(child, 'nvim_input', '<C-y>')
  wait_for("return vim.api.nvim_get_current_line() == 'alphabet'")
  result.accepted = lua('return vim.api.nvim_get_current_line()')
end
result.errmsg = lua('return vim.v.errmsg')
vim.fn.jobstop(child)
io.stdout:write(vim.json.encode(result))
'@)

        $releaseFolder = Join-Path $dataPath 'lazy\blink.cmp\target'
        $library = Join-Path $releaseFolder 'release\libblink_cmp_fuzzy.dll'

        # 1. A normal start before the bootstrapper has installed the matcher and the parsers.
        $missingRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $missing = ConvertFrom-Json -InputObject ($missingRun.Output -join "`n")
        $releaseFolderAfterMissing = Test-Path -LiteralPath $releaseFolder
        $parserFolderAfterMissing = Test-Path -LiteralPath (Join-Path $dataPath 'site\parser')

        # 2. A start by the bootstrapper, which downloads the matcher.
        $env:NVIM_BOOTSTRAP_INSTALL = '1'
        $install = ConvertFrom-Json -InputObject ((Invoke-SandboxNeovim -ArgumentList $probeArguments).Output -join "`n")
        $env:NVIM_BOOTSTRAP_INSTALL = $null
        $libraryAfterInstall = Test-Path -LiteralPath $library

        # 3. A normal start with everything installed. The queries are where nvim-treesitter installs them.
        foreach ($language in 'powershell', 'terraform', 'hcl', 'yaml') {
            $queryFolder = Join-Path $dataPath "site\queries\$language"
            New-Item -ItemType Directory -Path $queryFolder | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $queryFolder 'highlights.scm'), "(comment) @comment`n")
        }
        $completeRun = Invoke-SandboxNeovim -ArgumentList (@('--cmd', 'lua vim.g.stand_in_parser = true') + $probeArguments)
        $complete = ConvertFrom-Json -InputObject ($completeRun.Output -join "`n")
        $menuRun = Invoke-SandboxNeovim -ArgumentList '--clean', "+luafile $menuScript", '+qa!'
        $menu = ConvertFrom-Json -InputObject ($menuRun.Output -join "`n")

        # A normal start with parsers that Windows cannot load, as when Smart App Control blocks them.
        $parserFolder = Join-Path $dataPath 'site\parser'
        New-Item -ItemType Directory -Path $parserFolder | Out-Null
        foreach ($language in 'powershell', 'terraform', 'hcl', 'yaml') {
            [System.IO.File]::WriteAllText((Join-Path $parserFolder "$language.so"), 'damaged')
        }
        $unloadableRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $unloadable = ConvertFrom-Json -InputObject ($unloadableRun.Output -join "`n")
        Remove-Item -LiteralPath $parserFolder -Recurse

        # 4. A normal start with a damaged matcher, which blink.cmp would download again.
        [System.IO.File]::WriteAllText($library, 'damaged')
        $damagedRun = Invoke-SandboxNeovim -ArgumentList $probeArguments
        $damaged = ConvertFrom-Json -InputObject ($damagedRun.Output -join "`n")
        $libraryAfterDamaged = [System.IO.File]::ReadAllText($library)
    }

    AfterAll {
        $env:NVIM_BOOTSTRAP_INSTALL = $originalInstall
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'loads both plugins with no errors or messages, and leaves their versions to the lockfile' {
        $complete.loaded.PSObject.Properties.Name | Sort-Object | Should -Be @($repositories.Keys | Sort-Object)
        $complete.loaded.PSObject.Properties.Value | Should -Not -Contain $false
        @($complete.pinned) | Should -BeNullOrEmpty
        $complete.errmsg | Should -BeNullOrEmpty
        $completeRun.ErrorOutput -join "`n" | Should -BeNullOrEmpty
    }

    Context 'highlighting (nvim-treesitter)' {
        It 'highlights <File> with the <Language> parser' -ForEach @(
            @{ File = 'script.ps1'; Language = 'powershell' }
            @{ File = 'main.tf'; Language = 'terraform' }
            @{ File = 'values.tfvars'; Language = 'terraform' }
            @{ File = 'stack.hcl'; Language = 'hcl' }
            @{ File = 'data.yaml'; Language = 'yaml' }
        ) {
            $complete.files.$File.active | Should -BeTrue
            $complete.files.$File.language | Should -Be $Language
            $complete.files.$File.captures | Should -Contain 'comment'
        }

        It 'opens files with no errors, and installs nothing, when the parsers are missing' {
            $missing.files.PSObject.Properties.Value.active | Should -Not -Contain $true
            $missing.errmsg | Should -BeNullOrEmpty
            $parserFolderAfterMissing | Should -BeFalse
        }
    }

    Context 'parsers that cannot be loaded' {
        It 'opens the files with standard highlighting and no error' {
            $unloadable.files.PSObject.Properties.Value.active | Should -Not -Contain $true
            $unloadable.errmsg | Should -BeNullOrEmpty
            $unloadableRun.ErrorOutput | Where-Object { $_ -and $_ -notlike 'Highlighting is limited:*' } |
                Should -BeNullOrEmpty
        }

        It 'says so once for each language' {
            $messages = @($unloadableRun.ErrorOutput | Where-Object { $_ -like 'Highlighting is limited:*' })

            $messages.Count | Should -Be 4
            $messages -join "`n" | Should -BeLike '*the terraform parser could not be loaded*'
        }
    }

    Context 'completion (blink.cmp)' {
        It 'uses the prebuilt Rust matcher that the bootstrapper downloaded' {
            $libraryAfterInstall | Should -BeTrue
            $install.matcher | Should -Be 'rust'
            $complete.matcher | Should -Be 'rust'
        }

        It 'downloads nothing on a normal start without the matcher, and says to run the bootstrapper again' {
            $releaseFolderAfterMissing | Should -BeFalse
            $missing.ready | Should -BeTrue
            $missing.matcher | Should -Be 'lua'
            @($missingRun.ErrorOutput | Where-Object { $_ }) |
                Should -Be 'The fast completion matcher is missing. Run the bootstrapper again.'
        }

        It 'downloads nothing on a normal start with a damaged matcher, and still completes' {
            $libraryAfterDamaged | Should -BeExactly 'damaged'
            $damaged.ready | Should -BeTrue
            $damaged.matcher | Should -Be 'lua'
        }

        It 'shows the kind of each item as text, with no Nerd Font glyph' {
            $menu.errmsg | Should -BeNullOrEmpty
            $menu.opened | Should -BeTrue
            @($menu.menu)[0] | Should -BeLike '*alphabet*Text*'
            $menu.private_glyphs | Should -Be 0
        }

        It 'accepts an item with Ctrl+Y, as in the default keymap preset' {
            $menu.accepted | Should -Be 'alphabet'
        }
    }
}
