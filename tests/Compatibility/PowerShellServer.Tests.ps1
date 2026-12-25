#Requires -Version 5.1
# Compatibility test: the PowerShell language server works on Windows PowerShell 5.1 (ADR-029). Runs the real Neovim in a
# sandbox with the LSP plugins and PowerShell Editor Services at their pinned versions, downloaded from GitHub.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    function Invoke-Probe {
        $run = InModuleScope NeovimBootstrap -Parameters @{ Script = $probeScript } {
            param($Script) Invoke-NeovimHeadless -ArgumentList "+luafile $Script", '+qa!' -TimeoutSeconds 100
        }
        ConvertFrom-Json -InputObject ($run.Output -join "`n")
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'The PowerShell language server' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        $originalPolicy = $env:PSExecutionPolicyPreference
        $originalModulePath = $env:PSModulePath

        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        Copy-Item -Path (Join-Path $repoRoot 'src\config') -Destination $paths.Config -Recurse
        # Only this file is tested. lazy.nvim installs its plugins at their locked commits when it starts.
        Get-ChildItem -LiteralPath (Join-Path $paths.Config 'lua\plugins') | Where-Object Name -ne 'lsp.lua' | Remove-Item
        # Some of Mason's file names are too long for Neovim's compiled Lua cache in the sandbox, so it is turned off.
        $lazyConfig = Join-Path $paths.Config 'lua\config\lazy.lua'
        $lazyText = [System.IO.File]::ReadAllText($lazyConfig)
        $rocks = 'rocks = { enabled = false },'
        $lazyText.Contains($rocks) | Should -BeTrue
        [System.IO.File]::WriteAllText($lazyConfig,
            $lazyText.Replace($rocks, "$rocks performance = { cache = { enabled = false } },"))
        # Only the PowerShell server is installed.
        $pinPath = Join-Path $paths.Config 'lua\config\pins.lua'
        $pinLines = [System.IO.File]::ReadAllLines($pinPath) |
            Where-Object { $_ -notmatch "^    \['" -or $_ -match 'powershell-editor-services' }
        [System.IO.File]::WriteAllLines($pinPath, [string[]] $pinLines)
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths; Pins = $pinPath } {
            param($Paths, $Pins)
            Invoke-NeovimInstall -ArgumentList '+qa!' -TimeoutSeconds 180 | Out-Null
            Install-MasonTools -DataPath $Paths.Data -PinPath $Pins | Out-Null
        }

        # An apostrophe, as in a user name, must not end the quoted path in the server's command.
        $samples = Join-Path $sandbox.Root "it's"
        New-Item -ItemType Directory -Path $samples | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $samples 'sample.ps1'),
            "function Get-Thing {`nparam(`$Name)`n      if(`$Name){`ngci `$Name`n}`n}`nGet-Chil`n")
        [System.IO.File]::WriteAllText((Join-Path $samples 'seven.ps1'), "`$null ?? 1`n")

        $probeScript = Join-Path $sandbox.Root 'probe.lua'
        [System.IO.File]::WriteAllText($probeScript, "local dir = [[$samples]]`n" + @'
vim.o.swapfile = false
local function open(name)
  vim.cmd.edit(vim.fn.fnameescape(dir .. '\\' .. name))
  return vim.api.nvim_get_current_buf()
end
local function diagnostics(buf, wait)
  vim.wait(wait, function() return #vim.diagnostic.get(buf) > 0 end, 50)
  return vim.tbl_map(function(d) return tostring(d.code) .. ': ' .. d.message end, vim.diagnostic.get(buf))
end
local result = {}
local buf = open('sample.ps1')
result.attached = vim.wait(40000, function()
  local client = vim.lsp.get_clients({ bufnr = buf })[1]
  return client ~= nil and client.initialized == true
end, 50)
if result.attached then
  result.lint = diagnostics(buf, 20000)
  local version = vim.lsp.buf_request_sync(buf, 'powerShell/getVersion', vim.empty_dict(), 10000)
  for _, reply in pairs(version or {}) do
    result.version = reply.result and reply.result.version
  end
  local items = vim.lsp.buf_request_sync(buf, 'textDocument/completion',
    { textDocument = { uri = vim.uri_from_bufnr(buf) }, position = { line = 6, character = 8 } }, 15000)
  for _, reply in pairs(items or {}) do
    local list = reply.result and (reply.result.items or reply.result) or {}
    result.completion = list[1] and list[1].label
  end
  vim.lsp.buf.format({ timeout_ms = 15000 })
  result.formatted = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  vim.cmd('silent! undo')
  vim.bo.modified = false
  result.seven = diagnostics(open('seven.ps1'), 15000)
end
result.errmsg = vim.v.errmsg
io.stdout:write(vim.json.encode(result))
'@)

        # The first start is as hard as it gets: Windows' default policy, which allows no script, and the module path
        # of a Neovim started from PowerShell 7, whose modules do not load in 5.1.
        $coreModule = Join-Path $sandbox.Root 'core\Microsoft.PowerShell.Utility'
        New-Item -ItemType Directory -Path $coreModule | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $coreModule 'Microsoft.PowerShell.Utility.psd1'),
            "@{ ModuleVersion = '7.0.0.0'; PowerShellVersion = '7.0'; CompatiblePSEditions = @('Core'); CmdletsToExport = @('Get-Random', 'Add-Type') }")
        $env:PSExecutionPolicyPreference = 'Restricted'
        $env:PSModulePath = Split-Path -Parent $coreModule
        try {
            $result = Invoke-Probe
        }
        finally {
            $env:PSExecutionPolicyPreference = $originalPolicy
            $env:PSModulePath = $originalModulePath
        }
    }

    AfterAll {
        $env:PSExecutionPolicyPreference = $originalPolicy
        $env:PSModulePath = $originalModulePath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'starts on Windows PowerShell 5.1 with no errors' {
        $result.attached | Should -BeTrue
        $result.version | Should -BeLike '5.1.*'
        $result.errmsg | Should -BeNullOrEmpty
    }

    It 'reports problems found by PSScriptAnalyzer' {
        $result.lint -join "`n" | Should -BeLike '*PSAvoidUsingCmdletAliases*'
    }

    It 'completes a command name' {
        $result.completion | Should -Be 'Get-ChildItem'
    }

    It 'formats the file' {
        $result.formatted | Should -Contain '    param($Name)'
        $result.formatted | Should -Contain '        gci $Name'
    }

    It 'reports PowerShell 7-only syntax as an error (#114)' {
        $result.seven -join "`n" | Should -Match '\?\?'
    }
}
