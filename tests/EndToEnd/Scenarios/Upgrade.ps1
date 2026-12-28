#Requires -Version 5.1
# An upgrade (FR-02): a real install of the earlier release in tests\Fixtures\PreviousRelease.psd1, then a run of the
# current release over it, which also replaces the older machine-wide tree-sitter-cli and Neovim. A rerun changes
# nothing (FR-70).
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$source = "$RepositoryPath\src"
$backupRoot = "$env:LOCALAPPDATA\nvim-bootstrap\backups"
$previousSource = 'C:\e2e\previous\src'
$config = "$env:LOCALAPPDATA\nvim"
Import-Module "$RepositoryPath\tests\TestHelpers.psm1" -Force
New-PreviousRelease -Path $previousSource

$previous = Invoke-Bootstrapper -SourcePath $previousSource -ResultPath $ResultPath -Name '1-earlier-release'
$problems = @(
    Get-RunProblem -Run $previous -Name 'install of the earlier release' -ExitCode 0
    Get-InstallProblem -SourcePath $previousSource
)
$exitCode = $previous.ExitCode
if (-not $problems) {
    $original = @(Get-FileSnapshot -Path $config)
    $release = Import-PowerShellDataFile -LiteralPath "$source\ReleaseManifest.psd1"
    $upgrade = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '2-upgrade' -ArgumentList '-Force'
    $exitCode = $upgrade.ExitCode
    $rerun = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '3-rerun'
    $backups = @(Get-ChildItem -LiteralPath $backupRoot -Directory -ErrorAction SilentlyContinue)
    $problems = @(
        Get-RunProblem -Run $upgrade -Name 'upgrade' -ExitCode 0 -Match @(
            "installed\s+Neovim $([regex]::Escape($release.Neovim.Version))"
            "installed\s+tree-sitter-cli $([regex]::Escape($release.TreeSitterCli.Version))"
            'backed up'
        )
        Get-InstallProblem -SourcePath $source
        Get-RunProblem -Run $rerun -Name 'rerun' -ExitCode 0 -Match 'Nothing to change\.'
        if ($backups.Count -ne 1) { "There are $($backups.Count) backups, not 1." }
        foreach ($file in Get-LostFile -Snapshot $original -ConfigPath $config -DataPath "$env:LOCALAPPDATA\nvim-data" `
                -BackupRoot $backupRoot) {
            "$file was lost."
        }
        foreach ($folder in $backups) {
            foreach ($item in 'lazy\gitsigns.nvim', 'mason\packages\prettier', 'site\parser') {
                if (-not (Test-Path -LiteralPath (Join-Path $folder.FullName "data\$item"))) {
                    "The backup does not have data\$item of the earlier release."
                }
            }
        }
    )
}
[pscustomobject] @{ ExitCode = $exitCode; Problems = $problems }
