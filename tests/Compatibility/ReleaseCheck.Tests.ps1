#Requires -Version 5.1
# The release compatibility check (COMPATIBILITY.md, "Release compatibility check"; FR-01, FR-50): the five gates that a
# pin set must pass before it is released. Installs the full pinned set from scratch into a sandbox with the real tools,
# and uses it on the sample files in tests\Fixtures\Languages. Prints a report with one line for each check.
#
# The work is done in BeforeAll, which records the result of each check. A step that fails does not stop the later ones,
# so the report is always complete. Run it by itself: other work on the machine can make a formatter miss its limit of
# one second.

BeforeDiscovery {
    $checks = @(
        @{ Gate = 1; Name = 'Smart App Control is off' }
        @{ Gate = 1; Name = 'Neovim is the pinned version' }
        @{ Gate = 1; Name = 'every plugin is at its locked commit' }
        @{ Gate = 1; Name = 'every Mason tool is at its pinned version' }
        @{ Gate = 1; Name = 'every tree-sitter parser builds' }
        @{ Gate = 1; Name = 'Zig built the parsers, not MSVC' }
        @{ Gate = 2; Name = 'checkhealth lazy has no errors' }
        @{ Gate = 2; Name = 'checkhealth mason has no errors' }
        @{ Gate = 2; Name = 'checkhealth nvim-treesitter has no errors' }
        @{ Gate = 2; Name = 'checkhealth vim.lsp has no errors' }
        @{ Gate = 2; Name = 'checkhealth clipboard has no errors' }
        foreach ($language in 'PowerShell', 'Terraform', 'YAML') {
            @{ Gate = 3; Name = "${language}: the language server attaches" }
            @{ Gate = 3; Name = "${language}: tree-sitter highlighting is active" }
            @{ Gate = 3; Name = "${language}: saving formats the misformatted sample" }
            @{ Gate = 3; Name = "${language}: the linter reports the planted problem" }
        }
        @{ Gate = 4; Name = 'Neovim starts with no messages' }
        @{ Gate = 4; Name = 'every plugin in PLUGINS.md loads' }
        @{ Gate = 4; Name = 'using the plugins shows no messages' }
        @{ Gate = 4; Name = 'no deprecated function is called' }
        @{ Gate = 4; Name = 'blink.cmp uses its prebuilt Rust matcher' }
        @{ Gate = 4; Name = 'Neovim quits after it was used' }
        @{ Gate = 5; Name = 'lazy-lock.json is unchanged' }
        @{ Gate = 5; Name = 'lazy-lock.json matches PLUGINS.md' }
    )
}

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe', 'node.exe', 'python.exe', 'terraform.exe', 'tree-sitter.exe', 'zig.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    $results = [ordered] @{}

    function Add-CheckResult {
        # Records one check. Problem is what is wrong; the check passed when it is empty.
        param([int] $Gate, [string] $Name, [string[]] $Problem)

        $text = (@($Problem | Where-Object { $_ }) -join '; ') -replace '\s*[\r\n]+\s*', ' '
        $results["$Gate $Name"] = [pscustomobject] @{ Gate = $Gate; Name = $Name; Problem = $text }
    }

    function Invoke-Step {
        # Runs one install step and returns the error message, or nothing.
        param([scriptblock] $Script)

        try { & $Script | Out-Null }
        catch { $_.Exception.Message }
    }

    function Invoke-Probe {
        # Runs a Lua file in a normal start of Neovim. Returns Data, the object it wrote to probe.json; Messages, the
        # error output; and Problem, why Neovim failed or did not quit. The file is written before Neovim quits, so a
        # Neovim that hangs when it quits still gives its results.
        param([string] $Path)

        $dataPath = Join-Path $sandbox.Root 'probe.json'
        $arguments = '--cmd', 'set noswapfile noundofile', '--cmd', "lua vim.g.probe_root = [[$($sandbox.Root)]]",
            "+luafile $Path", '+qa!'
        $probe = [pscustomobject] @{ Data = $null; Messages = @(); Problem = '' }
        try {
            $run = InModuleScope NeovimBootstrap -Parameters @{ Arguments = $arguments } {
                param($Arguments) Invoke-NeovimHeadless -ArgumentList $Arguments -TimeoutSeconds 90
            }
            $probe.Messages = @($run.ErrorOutput | Where-Object { $_ -match '\S' })
        }
        catch { $probe.Problem = $_.Exception.Message }
        if (Test-Path -LiteralPath $dataPath) {
            $probe.Data = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($dataPath))
        }
        elseif (-not $probe.Problem) { $probe.Problem = "no results: $($probe.Messages -join ' / ')" }
        return $probe
    }

    # What each language must show. Formatted is the misformatted sample after it is saved.
    $languages = [ordered] @{
        PowerShell = @{
            File      = 'sample.ps1'; Fixture = 'ps1.txt'; Server = 'powershell_es'
            Problem   = 'PSScriptAnalyzer: *alias of*Get-ChildItem*'
            Formatted = 'function Get-Sample', '{', '    param([string] $Name)', '    if ($Name)', '    {',
                '        Write-Output $Name', '    }', '}'
        }
        Terraform  = @{
            File      = 'sample.tf'; Fixture = 'tf'; Server = 'terraformls'
            Problem   = 'tflint: *"never_used" is declared but not used*'
            Formatted = 'locals {', '  a         = "one"', '  long_name = "two"', '}', '', 'output "sample" {',
                '  value = "${local.a} ${local.long_name}"', '}'
        }
        YAML       = @{
            File      = 'sample.yaml'; Fixture = 'yaml'; Server = 'yamlls'
            Problem   = 'yamllint: duplication of key "name"*'
            Formatted = '---', 'name: sample', 'items:', '  - one', '  - two'
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Release compatibility check' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        $manifest = InModuleScope NeovimBootstrap { Get-ReleaseManifest }
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
            param($Paths) Install-NeovimConfiguration -ConfigPath $Paths.Config | Out-Null
        }
        # Some of Mason's file names are too long for Neovim's compiled Lua cache in the sandbox, so it is turned off.
        $lazyConfig = Join-Path $paths.Config 'lua\config\lazy.lua'
        $lazyText = [System.IO.File]::ReadAllText($lazyConfig)
        $rocks = 'rocks = { enabled = false },'
        $lazyText.Contains($rocks) | Should -BeTrue
        [System.IO.File]::WriteAllText($lazyConfig,
            $lazyText.Replace($rocks, "$rocks performance = { cache = { enabled = false } },"))

        # --- Gate 1: install from scratch. Each function verifies the versions of what it installed.
        $smartAppControl = InModuleScope NeovimBootstrap { Test-SmartAppControl }
        Add-CheckResult -Gate 1 -Name 'Smart App Control is off' -Problem $(if ($smartAppControl) { 'it is on (known issue 7)' })
        $versionRun = InModuleScope NeovimBootstrap { Invoke-NeovimHeadless -ArgumentList '--version' -TimeoutSeconds 60 }
        $neovimVersion = @($versionRun.Output)[0]
        Add-CheckResult -Gate 1 -Name 'Neovim is the pinned version' -Problem $(
            if ($neovimVersion -ne "NVIM v$($manifest.Neovim.Version)") { "found $neovimVersion" })
        Add-CheckResult -Gate 1 -Name 'every plugin is at its locked commit' -Problem (Invoke-Step {
                InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
                    param($Paths) Invoke-PluginRestore -ConfigPath $Paths.Config -DataPath $Paths.Data -TimeoutSeconds 300
                } })
        Add-CheckResult -Gate 1 -Name 'every Mason tool is at its pinned version' -Problem (Invoke-Step {
                InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
                    param($Paths) Install-MasonTools -DataPath $Paths.Data -TimeoutSeconds 300
                } })
        Add-CheckResult -Gate 1 -Name 'every tree-sitter parser builds' -Problem (Invoke-Step {
                InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths } {
                    param($Paths)
                    $result = Install-TreeSitterParsers -DataPath $Paths.Data -TimeoutSeconds 300
                    if ($result.Status -ne 'Installed') { throw "$($result.Status): $($result.Blocked -join ', ')" }
                } })
        # A library built by MSVC needs its runtime, VCRUNTIME140.dll; one built by Zig does not (known issue 6).
        $pinPath = Join-Path $repoRoot 'src\config\lua\config\pins.lua'
        $parserNames = @(InModuleScope NeovimBootstrap -Parameters @{ Path = $pinPath } {
                param($Path) Get-TreeSitterParserPin -Path $Path })
        Add-CheckResult -Gate 1 -Name 'Zig built the parsers, not MSVC' -Problem @(foreach ($name in $parserNames) {
                $library = Join-Path $paths.Data "site\parser\$name.so"
                if (-not (Test-Path -LiteralPath $library)) { "$name is missing" }
                elseif ([System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($library)) -match 'VCRUNTIME140') {
                    "$name needs the MSVC runtime"
                }
            })

        # --- The sample files, in a Git repository, with LF line endings as in most projects.
        & git.exe init --quiet $sandbox.Root
        $fixtures = Join-Path $repoRoot 'tests\Fixtures\Languages'
        foreach ($language in $languages.Keys) {
            foreach ($kind in 'lint', 'misformatted') {
                $text = [System.IO.File]::ReadAllText((Join-Path $fixtures "$kind.$($languages[$language].Fixture)"))
                # A folder for each file, because tflint reads every file in the current folder.
                $folder = Join-Path $sandbox.Root "$language\$kind"
                New-Item -ItemType Directory -Path $folder | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $folder $languages[$language].File), $text.Replace("`r`n", "`n"))
            }
        }

        # --- Gates 2-4: a normal start uses every language, then reports the plugins and the health checks.
        $probePath = Join-Path $sandbox.Root 'probe.lua'
        $luaLanguages = @($languages.Keys | ForEach-Object {
                "{ name = '$_', file = '$($languages[$_].File)', server = '$($languages[$_].Server)' }" }) -join ', '
        [System.IO.File]::WriteAllText($probePath, "local languages = { $luaLanguages }`n" + @'
local result = { languages = {}, loaded = {}, health = {} }

local function open(language, kind)
  vim.cmd.cd(vim.fn.fnameescape(vim.g.probe_root .. '\\' .. language.name .. '\\' .. kind))
  vim.cmd.edit(language.file)
  local buf = vim.api.nvim_get_current_buf()
  local function attached()
    return #vim.lsp.get_clients({ bufnr = buf, name = language.server }) > 0
  end
  vim.wait(20000, attached, 50)
  return buf, attached()
end

for _, language in ipairs(languages) do
  local entry = {}
  local buf
  buf, entry.attached = open(language, 'lint')
  if vim.treesitter.highlighter.active[buf] then
    vim.treesitter.get_parser(buf):parse()
  end
  entry.highlighted = vim.treesitter.highlighter.active[buf] ~= nil
    and #vim.treesitter.get_captures_at_pos(buf, 0, 0) + #vim.treesitter.get_captures_at_pos(buf, 1, 0) > 0
  -- More than one source can report on a file, so this waits until no new problem has come for two seconds.
  local count, changed = 0, vim.uv.now()
  vim.wait(20000, function()
    local current = #vim.diagnostic.get(buf)
    if current ~= count then
      count, changed = current, vim.uv.now()
    end
    return count > 0 and vim.uv.now() - changed > 2000
  end, 50)
  entry.problems = vim.tbl_map(function(item)
    return (item.source or '') .. ': ' .. item.message
  end, vim.diagnostic.get(buf))

  open(language, 'misformatted')
  -- As a user does, saves a while after opening. A formatter can miss its limit of one second when the file is saved in
  -- the same moment that it is opened, while the linter starts.
  vim.wait(2000)
  vim.cmd('silent write')
  entry.saved = vim.fn.readfile(language.file)
  result.languages[language.name] = entry
end

vim.wait(20000, function() return vim.fn.hlexists('BlinkCmpMenu') == 1 end, 50)
result.matcher = require('blink.cmp.fuzzy').implementation_type
for name, plugin in pairs(require('lazy.core.config').plugins) do
  result.loaded[name] = plugin._.loaded ~= nil
end
result.messages = vim.trim(vim.fn.execute('messages'))

for _, name in ipairs({ 'lazy', 'mason', 'nvim-treesitter', 'vim.lsp', 'vim.provider', 'vim.deprecated' }) do
  vim.cmd('silent checkhealth ' .. name)
  result.health[name] = vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
vim.fn.writefile({ vim.json.encode(result) }, vim.g.probe_root .. '\\probe.json')
'@)
        $probe = Invoke-Probe -Path $probePath
        $data = $probe.Data
        # The result of every check that needs the data, when there is none.
        $probeError = $probe.Problem

        # --- Gate 2: health checks. A report without an OK line did not run.
        foreach ($name in 'lazy', 'mason', 'nvim-treesitter', 'vim.lsp', 'clipboard') {
            $problem = @($probeError)
            if ($data) {
                $source = if ($name -eq 'clipboard') { 'vim.provider' } else { $name }
                $lines = @($data.health.$source)
                if ($name -eq 'clipboard') {
                    # From the heading of this section to the next one.
                    $start = [array]::FindIndex([string[]] $lines, [Predicate[string]] { $args[0] -match '^Clipboard' })
                    $end = [array]::FindIndex([string[]] $lines, $start + 1, [Predicate[string]] { $args[0] -match ' ~$' })
                    $lines = @($lines[$start..($end - 1)])
                }
                $problem = @($lines | Where-Object { $_ -cmatch '\bERROR\b' })
                $expected = if ($name -eq 'vim.lsp') { 'Enabled Configurations' } else { '\bOK\b' }
                if (-not @($lines | Where-Object { $_ -cmatch $expected })) { $problem += 'the report is empty' }
            }
            Add-CheckResult -Gate 2 -Name "checkhealth $name has no errors" -Problem $problem
        }

        # --- Gate 3: language support.
        foreach ($language in $languages.Keys) {
            $entry = if ($data) { $data.languages.$language }
            $expected = $languages[$language]
            Add-CheckResult -Gate 3 -Name "${language}: the language server attaches" -Problem $(
                if (-not $entry) { $probeError } elseif (-not $entry.attached) { "$($expected.Server) did not attach" })
            Add-CheckResult -Gate 3 -Name "${language}: tree-sitter highlighting is active" -Problem $(
                if (-not $entry) { $probeError } elseif (-not $entry.highlighted) { 'not active' })
            Add-CheckResult -Gate 3 -Name "${language}: saving formats the misformatted sample" -Problem $(
                if (-not $entry) { $probeError }
                elseif ((@($entry.saved) -join "`n") -cne ($expected.Formatted -join "`n")) { "saved as: $($entry.saved -join ' | ')" })
            Add-CheckResult -Gate 3 -Name "${language}: the linter reports the planted problem" -Problem $(
                if (-not $entry) { $probeError }
                elseif (-not @($entry.problems | Where-Object { $_ -like $expected.Problem })) {
                    "reported: $($entry.problems -join ' | ')"
                })
        }

        # --- Gate 4: plugins load.
        Add-CheckResult -Gate 4 -Name 'Neovim starts with no messages' -Problem (Invoke-Step {
                $setup = InModuleScope NeovimBootstrap { Test-NeovimSetup }
                if (-not $setup.Verified) { throw ($setup.Problems -join ' / ') }
            })
        # The release lockfile has the plugins of PLUGINS.md; gate 5 checks that.
        $releaseLock = [System.IO.File]::ReadAllText((Join-Path $repoRoot 'src\config\lazy-lock.json'))
        $documented = (ConvertFrom-Json -InputObject $releaseLock).PSObject.Properties.Name
        Add-CheckResult -Gate 4 -Name 'every plugin in PLUGINS.md loads' -Problem $(
            if (-not $data) { $probeError }
            else { $documented | Where-Object { $data.loaded.$_ -ne $true } | ForEach-Object { "$_ is not loaded" } })
        Add-CheckResult -Gate 4 -Name 'using the plugins shows no messages' -Problem $(
            if (-not $data) { $probeError } else { @($data.messages) + $probe.Messages })
        Add-CheckResult -Gate 4 -Name 'no deprecated function is called' -Problem $(
            if (-not $data) { $probeError }
            elseif (-not (@($data.health.'vim.deprecated') -match 'No deprecated functions detected')) {
                @($data.health.'vim.deprecated' | Where-Object { $_ -match 'WARNING|ERROR' })
            })
        Add-CheckResult -Gate 4 -Name 'blink.cmp uses its prebuilt Rust matcher' -Problem $(
            if (-not $data) { $probeError } elseif ($data.matcher -ne 'rust') { "it uses: $($data.matcher)" })
        Add-CheckResult -Gate 4 -Name 'Neovim quits after it was used' -Problem $probe.Problem

        # --- Gate 5: no drift, after everything above.
        $deployedLock = [System.IO.File]::ReadAllText((Join-Path $paths.Config 'lazy-lock.json'))
        Add-CheckResult -Gate 5 -Name 'lazy-lock.json is unchanged' -Problem $(if ($deployedLock -cne $releaseLock) { 'the deployed file changed' })
        # The same comparison as in validation. The script runs in its own scope, because it changes error settings.
        $findings = & {
            . (Join-Path $repoRoot 'scripts\Invoke-Validation.ps1')
            Test-PluginLockfile -Root $repoRoot
        }
        Add-CheckResult -Gate 5 -Name 'lazy-lock.json matches PLUGINS.md' -Problem @($findings | ForEach-Object { $_.Message })
    }

    AfterAll {
        # The report: completion and release evidence.
        $lines = @(
            ''
            "Release compatibility check, $((Get-Date).ToString('yyyy-MM-dd HH:mm'))"
            "Release $($manifest.ReleaseVersion), $neovimVersion, Windows $([Environment]::OSVersion.Version)"
            $results.Values | ForEach-Object {
                $status = if ($_.Problem) { 'FAIL' } else { 'PASS' }
                $line = "$status  gate $($_.Gate)  $($_.Name)"
                if ($_.Problem) { "${line}: $($_.Problem)" } else { $line }
            }
            "$(@($results.Values | Where-Object { -not $_.Problem }).Count) of $($results.Count) checks passed."
        )
        Write-Information -MessageData ($lines -join "`n") -InformationAction Continue

        # Pester cannot delete the npm packages with TestDrive: their paths pass 260 characters. The prefix \\?\ turns
        # that limit off.
        $masonRoot = Join-Path $paths.Data 'mason'
        if (Test-Path -LiteralPath $masonRoot) {
            Assert-TestSandbox -TestDrivePath $TestDrive -Path $masonRoot
            [System.IO.Directory]::Delete("\\?\$masonRoot", $true)
        }
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'gate <Gate>: <Name>' -ForEach $checks {
        $result = $results["$Gate $Name"]
        $result | Should -Not -BeNullOrEmpty -Because 'every check must have run'
        $result.Problem | Should -BeNullOrEmpty
    }
}
