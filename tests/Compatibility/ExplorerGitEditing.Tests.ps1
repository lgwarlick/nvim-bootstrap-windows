#Requires -Version 5.1
# Compatibility test: lua/plugins/explorer.lua, git.lua, and editing.lua (PHASE-05-plugins.md, "Per area"). Runs the
# real Neovim in a sandbox, with the plugins cloned from GitHub at their locked commits, and types in it as a user does.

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

Describe 'lua/plugins/explorer.lua, git.lua, and editing.lua' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive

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
            Where-Object Name -notin 'explorer.lua', 'git.lua', 'editing.lua' | Remove-Item

        $lock = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $configPath 'lazy-lock.json')))
        $repositories = [ordered] @{
            'lazy.nvim'      = 'folke/lazy.nvim'
            'neo-tree.nvim'  = 'nvim-neo-tree/neo-tree.nvim'
            'plenary.nvim'   = 'nvim-lua/plenary.nvim'
            'nui.nvim'       = 'MunifTanjim/nui.nvim'
            'gitsigns.nvim'  = 'lewis6991/gitsigns.nvim'
            'nvim-autopairs' = 'windwp/nvim-autopairs'
        }
        foreach ($name in $repositories.Keys) {
            $target = Join-Path $dataPath "lazy\$name"
            Invoke-TestGit -ArgumentList 'clone', '--quiet', '--filter=blob:none', '--no-checkout',
                "https://github.com/$($repositories[$name]).git", $target
            Invoke-TestGit -ArgumentList '-C', $target, 'checkout', '--quiet', '--detach', $lock.$name.commit
        }

        # A Git repository with a file in each state that the explorer marks.
        $project = Join-Path $sandbox.Root 'project'
        New-Item -ItemType Directory -Path (Join-Path $project 'closed'), (Join-Path $project 'empty') | Out-Null
        $lines = 1..20 | ForEach-Object { "line $_" }
        foreach ($name in 'changed.txt', 'staged.txt', 'removed.txt', 'before.txt', 'closed\inner.txt') {
            [System.IO.File]::WriteAllText((Join-Path $project $name), "$name`n$($lines -join "`n")`n")
        }
        Invoke-TestGit -ArgumentList 'init', '--quiet', $project
        Invoke-TestGit -ArgumentList '-C', $project, 'add', '--all'
        Invoke-TestGit -ArgumentList '-C', $project, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            '-c', 'commit.gpgsign=false', 'commit', '--quiet', '--message', 'Start'
        # Hunks at lines 5 and 15.
        $changed = @('changed.txt') + $lines
        $changed[4] = 'changed'
        $changed[14] = 'changed'
        [System.IO.File]::WriteAllText((Join-Path $project 'changed.txt'), "$($changed -join "`n")`n")
        [System.IO.File]::WriteAllText((Join-Path $project 'staged.txt'), "staged`n")
        [System.IO.File]::WriteAllText((Join-Path $project 'added.txt'), "added`n")
        Invoke-TestGit -ArgumentList '-C', $project, 'add', 'staged.txt', 'added.txt'
        Invoke-TestGit -ArgumentList '-C', $project, 'mv', 'before.txt', 'renamed.txt'
        [System.IO.File]::WriteAllText((Join-Path $project 'untracked.txt'), "untracked`n")

        $probeScript = Join-Path $sandbox.Root 'probe.lua'
        [System.IO.File]::WriteAllText($probeScript, @'
local result = { pinned = {}, loaded = {}, private_glyphs = {}, icon_count = 0 }
for name, plugin in pairs(require('lazy.core.config').plugins) do
  result.loaded[name] = plugin._.loaded ~= nil
  if plugin.branch or plugin.tag or plugin.version or plugin.commit then
    table.insert(result.pinned, name)
  end
end
result.problems = #require('lazy.core.config').spec.notifs

-- Every string in the settings that hold the icons. Private Use Area characters need a Nerd Font.
local function check(name, value)
  if type(value) == 'table' then
    for key, item in pairs(value) do
      check(name .. '.' .. key, item)
    end
  elseif type(value) == 'string' then
    result.icon_count = result.icon_count + 1
    for _, code in ipairs(vim.fn.str2list(value)) do
      if (code >= 0xE000 and code <= 0xF8FF) or code >= 0xF0000 then
        table.insert(result.private_glyphs, name)
      end
    end
  end
end
require('neo-tree').ensure_config()
check('neo-tree', require('neo-tree').config.default_component_configs)
for _, source in ipairs(require('neo-tree').config.sources) do
  check('neo-tree.' .. source, require('neo-tree').config[source].default_component_configs or {})
end
check('gitsigns', require('gitsigns.config').config.signs)
check('gitsigns staged', require('gitsigns.config').config.signs_staged)
vim.wait(500)
result.errmsg = vim.v.errmsg
io.stdout:write(vim.json.encode(result))
'@)
        $probeRun = Invoke-SandboxNeovim -ArgumentList "+luafile $probeScript", '+qa!'
        $probe = ConvertFrom-Json -InputObject ($probeRun.Output -join "`n")

        # Types in a second Neovim with the same configuration.
        $typeScript = Join-Path $sandbox.Root 'type.lua'
        [System.IO.File]::WriteAllText($typeScript, @'
local child = vim.fn.jobstart(
  { vim.v.progpath, '--embed', '--headless', '--cmd', 'set noswapfile', 'changed.txt' },
  { rpc = true, cwd = vim.g.project }
)
local function lua(code) return vim.rpcrequest(child, 'nvim_exec_lua', code, {}) end
local function wait_for(code) return vim.wait(15000, function() return lua(code) == true end, 50) end
local function input(keys) vim.rpcrequest(child, 'nvim_input', keys) end
local result = { hunks = {} }

result.attached = wait_for('return #(require("gitsigns").get_hunks() or {}) == 2')
for _, step in ipairs({ { ']c', 5 }, { ']c', 15 }, { '[c', 5 } }) do
  input(step[1])
  vim.wait(3000, function() return lua('return vim.fn.line(".")') == step[2] end, 50)
  table.insert(result.hunks, lua('return vim.fn.line(".")'))
end

input('ggO(')
wait_for('return vim.api.nvim_get_current_line() == "()"')
result.pair = lua('return vim.api.nvim_get_current_line()')
input('<Esc>:edit!<CR>')
wait_for('return vim.fn.mode() == "n" and not vim.bo.modified')

-- The explorer, with the Git status that arrives after it opens.
local tree = 'local tree; for _, win in ipairs(vim.api.nvim_list_wins()) do local buf = vim.api.nvim_win_get_buf(win) '
  .. 'if vim.bo[buf].filetype == "neo-tree" then tree = buf end end '
local read = tree .. 'return tree and table.concat(vim.api.nvim_buf_get_lines(tree, 0, -1, false), "\\n") or ""'
input(' e')
result.opened = wait_for(tree .. 'return tree ~= nil')
vim.wait(15000, function()
  return lua(read):find('untracked%.txt *%?') ~= nil
end, 100)
result.tree = vim.split(lua(read), '\n')
result.tree_glyphs = 0
for _, code in ipairs(vim.fn.str2list(lua(read))) do
  if (code >= 0xE000 and code <= 0xF8FF) or code >= 0xF0000 then
    result.tree_glyphs = result.tree_glyphs + 1
  end
end
result.focused = lua('return vim.bo.filetype')
-- The same keys close it from inside its window.
input(' e')
result.closed = wait_for(tree .. 'return tree == nil')

-- A folder change, then a third change in the file.
result.folder_autocmds = lua('return #vim.api.nvim_get_autocmds({ group = "gitsigns", event = "DirChanged" })')
lua('vim.cmd.cd("closed"); vim.api.nvim_buf_set_lines(0, 9, 10, false, { "changed" })')
result.signs_after_cd = wait_for('return #(require("gitsigns").get_hunks() or {}) == 3')

-- Not v:errmsg: gitsigns.nvim opens folds with :silent!, which sets it when there is no fold.
result.messages = lua('return vim.fn.execute("messages")')
vim.fn.jobstop(child)
io.stdout:write(vim.json.encode(result))
'@)
        $typeRun = Invoke-SandboxNeovim -ArgumentList '--clean', '--cmd', "lua vim.g.project = [[$project]]",
            "+luafile $typeScript", '+qa!'
        $typed = ConvertFrom-Json -InputObject ($typeRun.Output -join "`n")

        # gitsigns.nvim stops its setup early when Git is not on PATH.
        $noGitRun = Invoke-SandboxNeovim -ArgumentList '--cmd', "lua vim.env.PATH = ''", '+lua vim.wait(500)', '+qa!'
    }

    AfterAll {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'loads only the approved plugins, with no errors or messages, and leaves their versions to the lockfile' {
        $probe.loaded.PSObject.Properties.Name | Sort-Object | Should -Be @($repositories.Keys | Sort-Object)
        $probe.loaded.PSObject.Properties.Value | Should -Not -Contain $false
        @($probe.pinned) | Should -BeNullOrEmpty
        $probe.problems | Should -Be 0
        $probe.errmsg | Should -BeNullOrEmpty
        $probeRun.ErrorOutput -join "`n" | Should -BeNullOrEmpty
    }

    It 'configures no Nerd Font glyph as an icon' {
        $probe.icon_count | Should -BeGreaterThan 20
        @($probe.private_glyphs) | Should -BeNullOrEmpty
    }

    It 'causes no errors while it is used' {
        $typed.messages | Should -Not -Match '\bE\d+:|[Ee]rror'
    }

    Context 'explorer (neo-tree.nvim)' {
        It 'opens and closes with the leader key and e' {
            $typed.opened | Should -BeTrue
            $typed.focused | Should -Be 'neo-tree'
            $typed.closed | Should -BeTrue
        }

        It 'marks <Name>, with no Nerd Font glyph' -ForEach @(
            @{ Name = 'a closed folder'; Pattern = '\+ closed\s*$' }
            @{ Name = 'an open folder'; Pattern = '^\s*- \S' }
            @{ Name = 'a changed file'; Pattern = '\* changed\.txt\s+M\s*$' }
            @{ Name = 'a changed and staged file'; Pattern = '\* staged\.txt\s+M\s*S\s*$' }
            @{ Name = 'an added file'; Pattern = '\* added\.txt\s+A\s*S\s*$' }
            @{ Name = 'a renamed file'; Pattern = '\* renamed\.txt\s+R\s*S\s*$' }
            @{ Name = 'an untracked file'; Pattern = '\* untracked\.txt\s+\?\s*$' }
        ) {
            $typed.tree_glyphs | Should -Be 0
            @($typed.tree | Where-Object { $_ -match $Pattern }).Count | Should -Be 1 -Because ($typed.tree -join "`n")
        }
    }

    Context 'Git signs (gitsigns.nvim)' {
        It 'finds the changes, and moves between them with ]c and [c' {
            $typed.attached | Should -BeTrue
            $typed.hunks | Should -Be 5, 15, 5
        }

        It 'does not restart its folder watcher when the folder changes, which can make Neovim hang on Windows' {
            $typed.folder_autocmds | Should -Be 0
        }

        It 'still finds changes after the folder changes' {
            $typed.signs_after_cd | Should -BeTrue
        }

        It 'shows only its own message when Git is not on PATH' {
            $noGitRun.ErrorOutput -join "`n" | Should -Match 'git not in path'
            $noGitRun.ErrorOutput -join "`n" | Should -Not -Match 'Failed to run|Invalid|stack traceback'
        }
    }

    Context 'editing (nvim-autopairs)' {
        It 'closes a bracket' {
            $typed.pair | Should -BeExactly '()'
        }
    }
}
