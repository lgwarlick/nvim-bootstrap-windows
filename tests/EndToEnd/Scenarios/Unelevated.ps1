#Requires -Version 5.1
# The bootstrapper creates files from an elevated session. Afterwards, a Neovim without administrator rights loads the
# configuration and uses the plugins, a Mason tool, and a parser, and the user may write all of them (ADR-006, NFR-02).
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$install = Invoke-Bootstrapper -SourcePath "$RepositoryPath\src" -ResultPath $ResultPath -Name '1-install'
$problems = @(Get-RunProblem -Run $install -Name 'install' -ExitCode 0 -Match 'Neovim starts with no errors')
if ($install.ExitCode -eq 0) {
    $check = Invoke-Unelevated -ScriptPath "$RepositoryPath\tests\EndToEnd\Test-UnelevatedNeovim.ps1" `
        -ResultPath $ResultPath -Name '2-unelevated'
    $problems += @($check.Problems)
}
[pscustomobject] @{ ExitCode = $install.ExitCode; Problems = $problems }
