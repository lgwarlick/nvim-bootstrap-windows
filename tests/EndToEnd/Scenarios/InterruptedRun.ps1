#Requires -Version 5.1
# A run that is killed after the backup and before the deployment (FR-63, ADR-032). The next run exits 3 without approval
# and changes nothing. With -Force it recovers the files of the user and finishes.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$source = "$RepositoryPath\src"
$backupRoot = "$env:LOCALAPPDATA\nvim-bootstrap\backups"
$config = "$env:LOCALAPPDATA\nvim"
$data = "$env:LOCALAPPDATA\nvim-data"
$pausedSource = 'C:\e2e\paused\src'
$marker = 'C:\e2e\paused\reached'
Import-Module "$RepositoryPath\tests\TestHelpers.psm1" -Force

# The current release, except that it waits between step 5 and step 6, so that it is always killed at the same point.
[void] [System.IO.Directory]::CreateDirectory($pausedSource)
Copy-CurrentRelease -Path $pausedSource
$module = "$pausedSource\NeovimBootstrap.psm1"
$text = [System.IO.File]::ReadAllText($module)
$step = "`$step = 'step 6 (deployment)'"
if ([regex]::Matches($text, [regex]::Escape($step)).Count -ne 1) {
    throw "The module does not have the line $step exactly once, so the run cannot be stopped there."
}
[System.IO.File]::WriteAllText($module,
    $text.Replace($step, "$step; [System.IO.File]::WriteAllText('$marker', ''); Start-Sleep -Seconds 3600"))

$files = @{
    "$config\init.lua"         = '-- my config'
    "$config\lua\me\keys.lua"  = '-- my keys'
    "$data\lazy\mine\init.lua" = '-- my plugin'
}
foreach ($path in $files.Keys) {
    [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    [System.IO.File]::WriteAllText($path, $files[$path])
}
$original = @(Get-FileSnapshot -Path $config, $data)

$killed = Invoke-Bootstrapper -SourcePath $pausedSource -ResultPath $ResultPath -Name '1-killed' -ArgumentList '-Force' `
    -StopWhen { Test-Path -LiteralPath $marker }
$interrupted = @(Get-ChildItem -LiteralPath $backupRoot -Directory -ErrorAction SilentlyContinue)
$problems = @(
    if (-not (Test-Path -LiteralPath $marker)) { "The run ended with code $($killed.ExitCode) before it could be killed." }
    if (Test-Path -LiteralPath $config) { 'The killed run left a configuration folder, so it was not stopped in time.' }
    if ($interrupted.Count -ne 1) { "The killed run left $($interrupted.Count) backups, not 1." }
)
if ($problems) {
    return [pscustomobject] @{ ExitCode = $killed.ExitCode; Problems = $problems }
}

$before = @(Get-FileSnapshot -Path $backupRoot, $data)
$refused = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '2-not-approved'
$problems += @(
    Get-RunProblem -Run $refused -Name 'run without approval' -ExitCode 3 -Match 'interrupted'
    if (Test-Path -LiteralPath $config) { 'The run without approval created a configuration folder.' }
    if (Compare-Object $before @(Get-FileSnapshot -Path $backupRoot, $data) -Property Path, Hash) {
        'The run without approval changed the backup or the plugin data.'
    }
)

$recovered = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '3-recovered' -ArgumentList '-Force'
$rerun = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '4-rerun'
$problems += @(
    Get-RunProblem -Run $recovered -Name 'run with -Force' -ExitCode 0 -Match 'recovered', 'backed up'
    Get-InstallProblem -SourcePath $source
    foreach ($file in Get-LostFile -Snapshot $original -ConfigPath $config -DataPath $data -BackupRoot $backupRoot) {
        "$file was lost."
    }
    Get-RunProblem -Run $rerun -Name 'rerun' -ExitCode 0 -Match 'Nothing to change\.'
)
[pscustomobject] @{ ExitCode = $recovered.ExitCode; Problems = $problems }
