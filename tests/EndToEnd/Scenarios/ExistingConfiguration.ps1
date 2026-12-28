#Requires -Version 5.1
# A machine with the user's own configuration and plugin data. Without approval the run exits 3 and changes nothing
# (FR-33). With -Force it installs the release, and every file of the user is in the backup or where it was (NFR-04).
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$source = "$RepositoryPath\src"
$backupRoot = "$env:LOCALAPPDATA\nvim-bootstrap\backups"
$config = "$env:LOCALAPPDATA\nvim"
$data = "$env:LOCALAPPDATA\nvim-data"
Import-Module "$RepositoryPath\tests\TestHelpers.psm1" -Force

$files = @{
    "$config\init.lua"                = '-- my config'
    "$config\lua\me\keys.lua"         = '-- my keys'
    "$data\lazy\mine\init.lua"        = '-- my plugin'
    "$data\site\queries\lua\my.scm"   = '; my queries'
    "$data\my-notes\notes.txt"        = 'not part of a backup'
}
foreach ($path in $files.Keys) {
    [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    [System.IO.File]::WriteAllText($path, $files[$path])
}
$original = @(Get-FileSnapshot -Path $config, $data)

$refused = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '1-not-approved'
$now = @(Get-FileSnapshot -Path $config, $data)
$problems = @(
    Get-RunProblem -Run $refused -Name 'run without approval' -ExitCode 3 -Match 'not approved'
    if (Compare-Object $original $now -Property Path, Hash) { 'The run without approval changed the files of the user.' }
    if (Get-MachineCommand -Name 'nvim') { 'The run without approval installed Neovim.' }
    if (Test-Path -LiteralPath $backupRoot) { 'The run without approval made a backup.' }
)

$approved = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '2-approved' -ArgumentList '-Force'
$problems += @(
    Get-RunProblem -Run $approved -Name 'run with -Force' -ExitCode 0 -Match 'backed up', 'Neovim starts with no errors'
    Get-InstallProblem -SourcePath $source
    foreach ($file in Get-LostFile -Snapshot $original -ConfigPath $config -DataPath $data -BackupRoot $backupRoot) {
        "$file was lost."
    }
    if (-not (Test-Path -LiteralPath "$data\my-notes\notes.txt")) { 'A folder that no run replaces was moved.' }
)
[pscustomobject] @{ ExitCode = $approved.ExitCode; Problems = $problems }
