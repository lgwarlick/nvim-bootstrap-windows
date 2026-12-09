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
