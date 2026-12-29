#Requires -Version 5.1
# A machine with a newer Neovim than the release (FR-12, ADR-036). The newer one is the pin of the current release, and
# the run is one of the earlier release (tests\Fixtures\PreviousRelease.psd1). Without -AllowNeovimDowngrade the run
# exits 3 and changes nothing, also with -Force. With it, the newer Neovim is replaced. A rerun changes nothing (FR-70).
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$previousSource = 'C:\e2e\previous\src'
Import-Module "$RepositoryPath\tests\TestHelpers.psm1" -Force
New-PreviousRelease -Path $previousSource
$newNeovim = (Import-PowerShellDataFile -LiteralPath "$RepositoryPath\src\ReleaseManifest.psd1").Neovim
$oldNeovim = (Import-PowerShellDataFile -LiteralPath "$previousSource\ReleaseManifest.psd1").Neovim

$output = @(& winget.exe install --id $newNeovim.WinGetId --exact --version $newNeovim.Version --source winget --silent `
        --scope machine --disable-interactivity --accept-source-agreements --accept-package-agreements)
if ($LASTEXITCODE -ne 0) {
    throw "The newer Neovim could not be installed (exit code $LASTEXITCODE): $($output[-1])"
}

$refused = Invoke-Bootstrapper -SourcePath $previousSource -ResultPath $ResultPath -Name '1-not-approved' `
    -ArgumentList '-Force'
$version = @(& (Get-MachineCommand -Name 'nvim') --version)[0]
$problems = @(
    Get-RunProblem -Run $refused -Name 'run without approval' -ExitCode 3 -Match '-AllowNeovimDowngrade'
    if ($version -notlike "*$($newNeovim.Version)*") { "The run without approval left Neovim '$version'." }
    if (Get-MachineCommand -Name 'git') { 'The run without approval installed Git.' }
)

$approved = Invoke-Bootstrapper -SourcePath $previousSource -ResultPath $ResultPath -Name '2-approved' `
    -ArgumentList '-AllowNeovimDowngrade', '-Force'
$rerun = Invoke-Bootstrapper -SourcePath $previousSource -ResultPath $ResultPath -Name '3-rerun'
$problems += @(
    Get-RunProblem -Run $approved -Name 'approved run' -ExitCode 0 -Match (
        "Neovim $([regex]::Escape($oldNeovim.Version)) \(the newer $([regex]::Escape($newNeovim.Version)) was uninstalled first\)")
    Get-InstallProblem -SourcePath $previousSource
    Get-RunProblem -Run $rerun -Name 'rerun' -ExitCode 0 -Match 'Nothing to change\.'
)
[pscustomobject] @{ ExitCode = $approved.ExitCode; Problems = $problems }
