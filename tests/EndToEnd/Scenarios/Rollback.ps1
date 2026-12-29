#Requires -Version 5.1
# Rollback with a real Neovim (FR-60, FR-61). An earlier release is upgraded by a release whose configuration is broken:
# the run fails after it replaced Neovim, puts everything back, and exits 1. When a file of the backup is locked, the
# rollback fails too, and the run exits 2. The current release then recovers from that (FR-63). At the end, WinGet
# installs the older Neovim over the newer one directly, which shows how the Neovim installer handles a downgrade.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$source = "$RepositoryPath\src"
$backupRoot = "$env:LOCALAPPDATA\nvim-bootstrap\backups"
$config = "$env:LOCALAPPDATA\nvim"
$previousSource = 'C:\e2e\previous\src'
$brokenSource = 'C:\e2e\broken\src'
Import-Module "$RepositoryPath\tests\TestHelpers.psm1" -Force
New-PreviousRelease -Path $previousSource
[void] [System.IO.Directory]::CreateDirectory($brokenSource)
Copy-CurrentRelease -Path $brokenSource
[System.IO.File]::AppendAllText("$brokenSource\config\init.lua", "`nerror('broken by the end-to-end test')`n")
$newNeovim = (Import-PowerShellDataFile -LiteralPath "$source\ReleaseManifest.psd1").Neovim
$oldNeovim = (Import-PowerShellDataFile -LiteralPath "$previousSource\ReleaseManifest.psd1").Neovim

$previous = Invoke-Bootstrapper -SourcePath $previousSource -ResultPath $ResultPath -Name '1-earlier-release'
$problems = @(
    Get-RunProblem -Run $previous -Name 'install of the earlier release' -ExitCode 0
    Get-InstallProblem -SourcePath $previousSource
)
if ($problems) {
    return [pscustomobject] @{ ExitCode = $previous.ExitCode; Problems = $problems }
}
$original = @(Get-FileSnapshot -Path $config)

$failed = Invoke-Bootstrapper -SourcePath $brokenSource -ResultPath $ResultPath -Name '2-rolled-back' -ArgumentList '-Force'
$problems += @(
    Get-RunProblem -Run $failed -Name 'run with a broken configuration' -ExitCode 1 -Match @(
        'configuration and plugin data \(.*\) restored'
        "Neovim $([regex]::Escape($oldNeovim.Version)) reinstalled"
    )
    # A new tree-sitter-cli is kept (ADR-034); everything else is the earlier release again.
    Get-InstallProblem -SourcePath $previousSource | Where-Object { $_ -notmatch 'tree-sitter\.exe reports' }
    if (Compare-Object $original @(Get-FileSnapshot -Path $config) -Property Path, Hash) {
        'The rollback did not restore the configuration.'
    }
)

# Lock a file of the new backup as soon as the run has deployed its configuration, so that the rollback cannot copy it.
$known = @(Get-ChildItem -LiteralPath $backupRoot -Directory | ForEach-Object { $_.FullName })
$lock = @{ Stream = $null }
$lockBackup = {
    if (-not $lock.Stream -and (Test-Path -LiteralPath "$config\init.lua")) {
        $new = Get-ChildItem -LiteralPath $backupRoot -Directory | Where-Object { $_.FullName -notin $known }
        $file = if ($new) { "$($new.FullName)\config\init.lua" }
        if ($file -and (Test-Path -LiteralPath $file)) {
            $lock.Stream = [System.IO.File]::Open($file, 'Open', 'Read', 'None')
        }
    }
    return $false
}
try {
    $stuck = Invoke-Bootstrapper -SourcePath $brokenSource -ResultPath $ResultPath -Name '3-rollback-fails' `
        -ArgumentList '-Force' -StopWhen $lockBackup
}
finally {
    if ($lock.Stream) { $lock.Stream.Dispose() }
}
$problems += @(
    if (-not $lock.Stream) { 'No file of the backup was locked.' }
    Get-RunProblem -Run $stuck -Name 'run whose rollback fails' -ExitCode 2 -Match 'Rollback failed', 'The backup is at', 'Log: '
)

$recovered = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '4-recovered' -ArgumentList '-Force'
$problems += @(
    Get-RunProblem -Run $recovered -Name 'run after the failed rollback' -ExitCode 0 -Match 'recovered'
    Get-InstallProblem -SourcePath $source
    foreach ($file in Get-LostFile -Snapshot $original -ConfigPath $config -DataPath "$env:LOCALAPPDATA\nvim-data" `
            -BackupRoot $backupRoot) {
        "$file was lost."
    }
)

# Not a check, but a record for ROLLBACK.md: what WinGet does when asked for the older version.
$winget = @(& winget.exe install --id $oldNeovim.WinGetId --exact --version $oldNeovim.Version --source winget --silent `
        --scope machine --disable-interactivity --accept-source-agreements --accept-package-agreements)
$downgradeCode = $LASTEXITCODE
$nvim = Get-MachineCommand -Name 'nvim'
$version = if ($nvim) { @(& $nvim --version)[0] } else { 'not installed' }
[System.IO.File]::WriteAllText("$ResultPath\5-winget-downgrade.txt", (@(
            "winget install of Neovim $($oldNeovim.Version) over $($newNeovim.Version)"
            "Exit code: $downgradeCode (0x$('{0:X8}' -f $downgradeCode))"
            "Neovim afterwards: $version"
        ) + $winget) -join "`r`n")

[pscustomobject] @{ ExitCode = $recovered.ExitCode; Problems = $problems }
