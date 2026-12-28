#Requires -Version 5.1
# Compatibility test: Install-TreeSitterParsers with the real Neovim, tree-sitter-cli, and Zig (PHASE-05-plugins.md,
# "Step 7"; ADR-014). Downloads and builds every pinned parser in a sandbox, then repairs an interrupted install. The
# runs are in order in BeforeAll, because each one depends on the state the previous one left.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe', 'tree-sitter.exe', 'zig.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    function Invoke-Install {
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
            param($Paths) Install-TreeSitterParsers -DataPath $Paths.Data
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-TreeSitterParsers with the real Neovim' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        Copy-Item -Path (Join-Path $repoRoot 'src\config') -Destination $paths.Config -Recurse
        # Only the plugin of this file is needed. lazy.nvim installs it at its locked commit when it starts.
        Get-ChildItem -LiteralPath (Join-Path $paths.Config 'lua\plugins') |
            Where-Object Name -ne 'treesitter.lua' | Remove-Item
        InModuleScope NeovimBootstrap { Invoke-NeovimInstall -ArgumentList '+qa!' -TimeoutSeconds 180 | Out-Null }

        $parserFolder = Join-Path $paths.Data 'site\parser'

        # 1. No parsers.
        $first = Invoke-Install
        # 2. Nothing left to do.
        $second = Invoke-Install
        # 3. What a stopped install leaves: a library without its revision. An earlier build also left a file in Neovim's
        # cache folder that nvim-treesitter cannot delete, because its path passes 260 characters (#151).
        $leftover = Join-Path $env:XDG_CACHE_HOME "nvim\tree-sitter-yaml\$('a' * 120)\$('b' * 120)"
        [System.IO.Directory]::CreateDirectory("\\?\$leftover") | Out-Null
        [System.IO.File]::WriteAllText("\\?\$leftover\left.over", 'leftover')
        Remove-Item -LiteralPath (Join-Path $paths.Data 'site\parser-info\yaml.revision')
        $repair = Invoke-Install

        # A normal start opens a sample of each language and reports the syntax captures of its first line.
        $samples = [ordered] @{
            'script.ps1' = 'function Get-Thing { return 1 }'
            'main.tf'    = 'resource "a" "b" { count = 1 }'
            'stack.hcl'  = 'block "a" { count = 1 }'
            'data.yaml'  = 'key: value'
        }
        $probe = Join-Path $sandbox.Root 'probe.lua'
        [System.IO.File]::WriteAllText($probe, @'
vim.o.swapfile = false
local result = {}
for _, name in ipairs({ 'script.ps1', 'main.tf', 'stack.hcl', 'data.yaml' }) do
  vim.cmd.edit(vim.fn.fnameescape(vim.g.sample_root .. '\\' .. name))
  local buf = vim.api.nvim_get_current_buf()
  local parser = vim.treesitter.get_parser(buf)
  local tree = parser:parse()[1]
  result[name] = {
    active = vim.treesitter.highlighter.active[buf] ~= nil,
    language = parser:lang(),
    has_error = tree:root():has_error(),
    captures = #vim.treesitter.get_captures_at_pos(buf, 0, 0),
  }
end
io.stdout:write(vim.json.encode(result))
'@)
        foreach ($name in $samples.Keys) {
            [System.IO.File]::WriteAllText((Join-Path $sandbox.Root $name), "$($samples[$name])`n")
        }
        $probeArguments = '--cmd', "lua vim.g.sample_root = [[$($sandbox.Root)]]", "+luafile $probe", '+qa!'
        $probeRun = InModuleScope NeovimBootstrap -Parameters @{ Arguments = $probeArguments } {
            param($Arguments) Invoke-NeovimHeadless -ArgumentList $Arguments -TimeoutSeconds 120
        }
        $highlight = ConvertFrom-Json -InputObject ($probeRun.Output -join "`n")
    }

    AfterAll {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'installs every pinned parser' {
        $first.Status | Should -Be 'Installed'
        $first.Parsers | Should -Be 'powershell', 'terraform', 'hcl', 'yaml'
    }

    # This device can have Visual Studio, which tree-sitter-cli would use without being asked (COMPATIBILITY.md, known
    # issue 6). A library built by MSVC needs its runtime, VCRUNTIME140.dll; one built by Zig does not.
    It 'builds the <_> parser with Zig, not MSVC (ADR-014)' -ForEach 'powershell', 'terraform', 'hcl', 'yaml' {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $parserFolder "$_.so"))
        $text = [System.Text.Encoding]::ASCII.GetString($bytes)

        $text | Should -Match "tree_sitter_$_"
        $text | Should -Not -Match 'VCRUNTIME140'
    }

    It 'highlights <File> with the <Language> parser on a normal start (FR-50)' -ForEach @(
        @{ File = 'script.ps1'; Language = 'powershell' }
        @{ File = 'main.tf'; Language = 'terraform' }
        @{ File = 'stack.hcl'; Language = 'hcl' }
        @{ File = 'data.yaml'; Language = 'yaml' }
    ) {
        $highlight.$File.active | Should -BeTrue
        $highlight.$File.language | Should -Be $Language
        $highlight.$File.has_error | Should -BeFalse
        $highlight.$File.captures | Should -BeGreaterThan 0
    }

    It 'changes nothing on a second run (FR-70)' {
        $second.Status | Should -Be 'Unchanged'
    }

    It 'repairs an interrupted install, also when an earlier build left files that cannot be deleted (#151)' {
        $repair.Status | Should -Be 'Installed'
        $repair.Parsers | Should -Be 'yaml'
        [System.IO.File]::Exists("\\?\$leftover\left.over") | Should -BeTrue
    }
}
