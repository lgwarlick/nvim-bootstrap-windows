#Requires -Version 5.1
# A clean machine: the first run installs every program for the whole machine, the configuration, and the plugin data
# (FR-10, FR-20, ADR-031). A rerun changes nothing (FR-70). Both exit 0.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$source = "$RepositoryPath\src"
$backupRoot = "$env:LOCALAPPDATA\nvim-bootstrap\backups"

$first = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '1-install'
$problems = @(
    Get-RunProblem -Run $first -Name 'install' -ExitCode 0 -Match 'no backup needed', 'Neovim starts with no errors'
    Get-InstallProblem -SourcePath $source
)
if ($first.ExitCode -eq 0) {
    $rerun = Invoke-Bootstrapper -SourcePath $source -ResultPath $ResultPath -Name '2-rerun'
    $problems += @(
        Get-RunProblem -Run $rerun -Name 'rerun' -ExitCode 0 -Match 'Nothing to change\.'
        if (Test-Path -LiteralPath $backupRoot) { "A backup was made: $backupRoot exists." }
    )
}
[pscustomobject] @{ ExitCode = $first.ExitCode; Problems = $problems }
