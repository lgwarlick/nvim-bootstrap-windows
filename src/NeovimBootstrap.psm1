#Requires -Version 5.1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Wrappers -------------------------------------------------------------------------------------------------------
# The only functions that call external programs (ARCHITECTURE.md, design principle 4).

function Invoke-WinGet {
    <#
    .SYNOPSIS
        Runs winget.exe for one package. Not implemented yet (Phase 03).

    .PARAMETER Command
        The WinGet command: list, show, or install. Only install changes the system.

    .PARAMETER Id
        The exact WinGet package ID.

    .PARAMETER Version
        The exact package version, for show and install.
    #>
    # Stub (Phase 03 implements it and removes these suppressions).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
        Justification = 'Stub: the parameters define the interface that tests mock.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Stub: Phase 03 decides how -WhatIf reaches this wrapper.')]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('list', 'show', 'install')]
        [string] $Command,

        [Parameter(Mandatory)]
        [string] $Id,

        [string] $Version
    )

    throw 'Invoke-WinGet is not implemented.'
}

function Invoke-NeovimHeadless {
    <#
    .SYNOPSIS
        Runs nvim.exe without a user interface. Not implemented yet (Phase 03).

    .PARAMETER ArgumentList
        The arguments passed to nvim.exe.

    .PARAMETER TimeoutSeconds
        How long Neovim may run before the call fails. Every caller chooses its own limit.
    #>
    # Stub (Phase 03 implements it and removes this suppression).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
        Justification = 'Stub: the parameters define the interface that tests mock.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]] $ArgumentList,

        [Parameter(Mandatory)]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $TimeoutSeconds
    )

    throw 'Invoke-NeovimHeadless is not implemented.'
}

# --- Preflight ------------------------------------------------------------------------------------------------------
# Checks that change nothing (ARCHITECTURE.md, Execution flow, step 0).

function Get-ReleaseManifest {
    <#
    .SYNOPSIS
        Loads the release manifest and checks that every required field is present and every version parses.

    .DESCRIPTION
        The manifest holds the Tier A and Tier B versions and WinGet IDs (ADR-018). All problems found are reported
        together in one error. MinimumVersion may be $null (no documented minimum) but must be present.

    .PARAMETER Path
        The manifest file. Default: ReleaseManifest.psd1 next to this module.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string] $Path = (Join-Path $PSScriptRoot 'ReleaseManifest.psd1')
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Release manifest not found: $Path"
    }
    try {
        $manifest = Import-PowerShellDataFile -LiteralPath $Path
    }
    catch {
        throw "Release manifest '$Path' could not be read: $($_.Exception.Message)"
    }

    $problems = New-Object System.Collections.Generic.List[string]
    $checkVersion = {
        param([string] $Label, [object] $Value)
        $parsed = $null
        if (-not [version]::TryParse([string] $Value, [ref] $parsed)) {
            $problems.Add("$Label is not a version: '$Value'.")
        }
    }
    $checkField = {
        param([hashtable] $Table, [string] $Key, [string] $Label, [bool] $IsVersion, [bool] $AllowNull)
        if (-not $Table.ContainsKey($Key)) {
            $problems.Add("$Label is missing.")
        }
        elseif ($null -eq $Table[$Key] -or [string] $Table[$Key] -eq '') {
            if (-not $AllowNull) {
                $problems.Add("$Label is missing.")
            }
        }
        elseif ($IsVersion) {
            & $checkVersion $Label $Table[$Key]
        }
    }

    & $checkField $manifest 'ReleaseVersion' 'ReleaseVersion' $true $false
    foreach ($package in 'Neovim', 'TreeSitterCli') {
        if ($manifest[$package] -isnot [hashtable]) {
            $problems.Add("$package is missing.")
            continue
        }
        & $checkField $manifest[$package] 'WinGetId' "$package.WinGetId" $false $false
        & $checkField $manifest[$package] 'Version' "$package.Version" $true $false
    }

    $dependencies = @($manifest['Dependencies'] | Where-Object { $null -ne $_ })
    if (-not $manifest.ContainsKey('Dependencies') -or $dependencies.Count -eq 0) {
        $problems.Add('Dependencies is missing or empty.')
    }
    $index = 0
    foreach ($dependency in $dependencies) {
        $index++
        if ($dependency -isnot [hashtable]) {
            $problems.Add("Dependencies entry $index is not a table.")
            continue
        }
        $label = if ($dependency['Name']) { [string] $dependency['Name'] } else { "Dependencies entry $index" }
        & $checkField $dependency 'Name' "${label}: Name" $false $false
        & $checkField $dependency 'WinGetId' "${label}: WinGetId" $false $false
        & $checkField $dependency 'Command' "${label}: Command" $false $false
        & $checkField $dependency 'MinimumVersion' "${label}: MinimumVersion" $true $true
        & $checkField $dependency 'TestedVersion' "${label}: TestedVersion" $true $false
    }

    if ($problems.Count -gt 0) {
        throw ("Release manifest '{0}' is not valid:`n  {1}" -f $Path, ($problems -join "`n  "))
    }
    return $manifest
}
