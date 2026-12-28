#Requires -Version 5.1
# A -WhatIf run on a clean machine: it exits 0, says what it would install, and changes nothing (FR-71). It also shows
# that the harness works. A -WhatIf run writes no run log, so its evidence is the output, bootstrap.txt.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $RepositoryPath,
    [Parameter(Mandatory)] [string] $ResultPath
)

$run = Invoke-Bootstrapper -SourcePath "$RepositoryPath\src" -ResultPath $ResultPath -ArgumentList '-WhatIf'

$release = Import-PowerShellDataFile -LiteralPath "$RepositoryPath\src\ReleaseManifest.psd1"
$problems = @(
    if ($run.ExitCode -ne 0) { "bootstrap.ps1 -WhatIf exited with code $($run.ExitCode), not 0." }
    if ($run.Output -notmatch "would install\s+Neovim $([regex]::Escape($release.Neovim.Version))") {
        "The output does not say that Neovim $($release.Neovim.Version) would be installed."
    }
    foreach ($path in "$env:LOCALAPPDATA\nvim", "$env:LOCALAPPDATA\nvim-data", "$env:LOCALAPPDATA\nvim-bootstrap",
        "$env:ProgramFiles\Neovim") {
        if (Test-Path -LiteralPath $path) { "The -WhatIf run created $path." }
    }
)
[pscustomobject] @{ ExitCode = $run.ExitCode; Problems = $problems }
