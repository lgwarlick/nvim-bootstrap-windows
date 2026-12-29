#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Neovim and this release's tested configuration on Windows 11.

.DESCRIPTION
    Imports the NeovimBootstrap module from this folder, runs Invoke-NeovimBootstrap, prints its summary, and exits
    with its code (ARCHITECTURE.md, "Exit codes"): 0 success, 1 failed and rolled back (shared dependencies kept),
    2 failed and rollback failed, or recovery from an interrupted run failed, 3 stopped before changing anything.

.PARAMETER Force
    Approves recovering from an interrupted run and replacing an existing configuration without a prompt.
    Never approves a Neovim downgrade.

.PARAMETER AllowNeovimDowngrade
    Approves replacing a newer Neovim with this release's version without a prompt. The newer one is uninstalled first.

.EXAMPLE
    .\bootstrap.ps1 -WhatIf
    Reports what would change, and changes nothing.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch] $Force,
    [switch] $AllowNeovimDowngrade
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'NeovimBootstrap.psd1') -Force
$result = Invoke-NeovimBootstrap @PSBoundParameters
Write-Information -MessageData $result.Message -InformationAction Continue
exit $result.ExitCode
