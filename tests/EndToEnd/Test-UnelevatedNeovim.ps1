#Requires -Version 5.1
<#
.SYNOPSIS
    Checks, without administrator rights, that Neovim works with what an elevated run installed (ADR-006).

.DESCRIPTION
    Started in Windows Sandbox by the scenario Unelevated, with Invoke-Unelevated. Starts Neovim as a user does, uses it
    for a YAML file, and then tries to write every installed file and folder. Neovim itself reports its rights, because
    everything in Windows Sandbox is elevated by default.

.PARAMETER OutputPath
    The JSON file to write: Problems, the evidence from Neovim, and the folders that were checked.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $OutputPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'EndToEnd.psm1') -Force
Assert-Sandbox

$lua = @'
local result = { loaded = {} }
result.groups = vim.fn.systemlist({ vim.env.SystemRoot .. '\\System32\\whoami.exe', '/groups', '/fo', 'csv', '/nh' })
local protected = io.open(vim.env.ProgramFiles .. '\\Neovim\\unelevated-test.txt', 'w')
result.writes_program_files = protected ~= nil
if protected then protected:close() end

vim.cmd.edit(vim.fn.fnameescape(vim.g.sample))
local buf = vim.api.nvim_get_current_buf()
local function attached() return #vim.lsp.get_clients({ bufnr = buf, name = 'yamlls' }) > 0 end
vim.wait(30000, attached, 50)
result.server = attached()
result.highlighted = vim.treesitter.highlighter.active[buf] ~= nil
-- As a user does, saves a while after opening. prettier, a Mason tool, formats the file then.
vim.wait(3000)
vim.cmd('silent write')
result.saved = vim.fn.readfile(vim.g.sample)
vim.wait(20000, function() return vim.fn.hlexists('BlinkCmpMenu') == 1 end, 50)
result.matcher = require('blink.cmp.fuzzy').implementation_type
for name, plugin in pairs(require('lazy.core.config').plugins) do
  result.loaded[name] = plugin._.loaded ~= nil
end
result.messages = vim.trim(vim.fn.execute('messages'))
vim.fn.writefile({ vim.json.encode(result) }, vim.g.report)
'@

$problems = @()
$neovim = $null
$folders = @()
try {
    Set-MediumIntegrity
    $repository = (Get-SandboxFolder).Repository
    $work = Join-Path $env:TEMP 'unelevated'
    [void] [System.IO.Directory]::CreateDirectory($work)
    $text = [System.IO.File]::ReadAllText("$repository\tests\Fixtures\Languages\misformatted.yaml")
    [System.IO.File]::WriteAllText("$work\sample.yaml", $text.Replace("`r`n", "`n"))
    [System.IO.File]::WriteAllText("$work\check.lua", $lua)

    # The PATH of a new session.
    $env:PATH = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
        [Environment]::GetEnvironmentVariable('Path', 'User')
    $program = Get-MachineCommand -Name 'nvim'
    if (-not $program) { throw 'nvim is not on the PATH of the machine.' }
    $process = Start-Process -FilePath $program -PassThru -WindowStyle Hidden -WorkingDirectory $work `
        -RedirectStandardError "$work\errors.txt" -RedirectStandardOutput "$work\output.txt" -ArgumentList @(
            '--headless', '--cmd', "`"lua vim.g.sample = [[$work\sample.yaml]] vim.g.report = [[$work\report.json]]`""
            '-c', "`"luafile $work\check.lua`"", '-c', 'qa!')
    # Without reading Handle first, ExitCode is empty after the process ends.
    [void] $process.Handle
    if (-not $process.WaitForExit(180000)) {
        $process.Kill()
        [void] $process.WaitForExit(30000)
        $problems += 'Neovim did not quit within 180 seconds.'
    }
    elseif ($process.ExitCode -ne 0) { $problems += "Neovim exited with code $($process.ExitCode)." }
    if (Test-Path -LiteralPath "$work\report.json") {
        $neovim = [System.IO.File]::ReadAllText("$work\report.json") | ConvertFrom-Json
    }
    # The programs that Neovim started, such as the language server, can live a little longer. They hold this file open.
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $errors = $null
    while ($null -eq $errors) {
        # Shared after 30 seconds, so that a program that never ends does not hide what Neovim wrote.
        $late = $watch.Elapsed.TotalSeconds -ge 30
        $share = if ($late) { 'ReadWrite' } else { 'None' }
        try {
            $reader = New-Object System.IO.StreamReader ([System.IO.File]::Open("$work\errors.txt", 'Open', 'Read', $share))
            try { $errors = $reader.ReadToEnd().Trim() } finally { $reader.Dispose() }
        }
        catch [System.IO.IOException] {
            if ($late) { throw }
            Start-Sleep -Seconds 1
        }
    }
    if ($errors) { $problems += "Neovim wrote: $errors" }
    if (-not $neovim) { throw 'Neovim gave no results.' }
    $lock = [System.IO.File]::ReadAllText("$repository\src\config\lazy-lock.json") | ConvertFrom-Json
    $problems += @(
        Get-ElevationProblem -GroupLine $neovim.groups | ForEach-Object { "Neovim: $_" }
        if ($neovim.writes_program_files) { 'Neovim can write to Program Files, so it is elevated.' }
        if ($neovim.messages) { "Neovim shows messages: $($neovim.messages)" }
        foreach ($name in $lock.PSObject.Properties.Name) {
            if (-not $neovim.loaded.PSObject.Properties[$name] -or -not $neovim.loaded.$name) { "The plugin $name is not loaded." }
        }
        if (-not $neovim.server) { 'The YAML language server did not attach.' }
        if (-not $neovim.highlighted) { 'Tree-sitter highlighting is not active.' }
        if ($neovim.matcher -ne 'rust') { "blink.cmp uses the matcher '$($neovim.matcher)', not rust." }
        $expected = '---', 'name: sample', 'items:', '  - one', '  - two'
        if (($neovim.saved -join "`n") -cne ($expected -join "`n")) { "The file was saved as: $($neovim.saved -join ' | ')" }
    )

    # After Neovim ended, because Windows does not let anyone write a library that is in use.
    $data = "$env:LOCALAPPDATA\nvim-data"
    $folders = @("$env:LOCALAPPDATA\nvim", "$data\lazy", "$data\mason", "$data\site" | ForEach-Object {
            Test-FolderWritable -Path $_
        })
    $problems += @($folders | ForEach-Object { $_.Problems })
    # The check must be able to fail: a normal user may not write here.
    $control = Test-FolderWritable -Path (Split-Path -Parent $program)
    if (-not $control.Problems) { $problems += "The write check found no problem in $($control.Path), so it proves nothing." }
    $folders += $control
}
catch {
    $problems += "The check stopped: $($_.Exception.Message)"
}

$content = [ordered] @{ Problems = @($problems); Neovim = $neovim; Folders = @($folders) }
[System.IO.File]::WriteAllText("$OutputPath.partial", (ConvertTo-Json -InputObject $content -Depth 5))
[System.IO.File]::Move("$OutputPath.partial", $OutputPath)
