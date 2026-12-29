#Requires -Version 5.1
<#
.SYNOPSIS
    Runs one end-to-end scenario in Windows Sandbox and shows its result (ADR-021).

.DESCRIPTION
    Downloads the pinned WinGet once, writes a Windows Sandbox configuration file, opens the sandbox, and waits for the
    result. Nothing is installed on this machine. Everything written is in the repository's folder
    TestResults\EndToEnd, which Git ignores. See README.md in this folder.

    Exit codes: 0 the scenario passed; 1 it failed; 2 it could not run, or there was no result in time.

.PARAMETER Scenario
    The scenario to run: a file name in the folder Scenarios, without .ps1.

.PARAMETER KeepOpen
    Leave the sandbox open afterwards, to look at it. Closing its window discards it.

.PARAMETER TimeoutMinutes
    How long to wait for the result.

.EXAMPLE
    tests\EndToEnd\Invoke-EndToEndTest.ps1 -Scenario WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $Scenario,
    [switch] $KeepOpen,
    [ValidateRange(1, 240)] [int] $TimeoutMinutes = 120
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    Import-Module (Join-Path $PSScriptRoot 'EndToEnd.psm1') -Force
    $repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $root = Join-Path $repository 'TestResults\EndToEnd'
    $cache = Join-Path $root 'cache'
    $results = Join-Path $root "$((Get-Date).ToString('yyyy-MM-ddTHH-mm-ss'))-$Scenario"
    $configuration = New-SandboxConfiguration -RepositoryPath $repository -CachePath $cache -ResultPath $results `
        -Scenario $Scenario -KeepOpen:$KeepOpen

    $program = Join-Path $env:SystemRoot 'System32\WindowsSandbox.exe'
    if (-not (Test-Path -LiteralPath $program)) {
        throw 'Windows Sandbox is not enabled on this machine (docs/COMPATIBILITY.md, "Reference test device").'
    }
    # Only one sandbox can be open at a time.
    if (Test-SandboxOpen) {
        throw 'Windows Sandbox is already open. Close it, then run this again.'
    }

    Save-WinGetPackage -CachePath $cache
    if (-not $PSCmdlet.ShouldProcess($Scenario, 'Run the scenario in Windows Sandbox')) {
        exit 0
    }
    [void] [System.IO.Directory]::CreateDirectory($results)
    $file = Join-Path $results 'sandbox.wsb'
    [System.IO.File]::WriteAllText($file, $configuration)
    Write-Information -MessageData "Running $Scenario in Windows Sandbox. Results: $results" -InformationAction Continue
    Set-KeepAwake -Enabled $true
    Start-Process -FilePath $program -ArgumentList "`"$file`""
    $result = Wait-SandboxResult -ResultPath $results -TimeoutSeconds ($TimeoutMinutes * 60)
    # Wait for the shutdown too, so that the next run can start at once.
    if (-not $KeepOpen -and -not (Wait-SandboxClosed -TimeoutSeconds 120)) {
        Write-Warning 'The result is here, but Windows Sandbox is still open. Close its window before the next run.'
    }
}
catch {
    $Host.UI.WriteErrorLine($_.Exception.Message)
    exit 2
}
finally {
    if (Get-Command -Name Set-KeepAwake -ErrorAction SilentlyContinue) {
        Set-KeepAwake -Enabled $false
    }
}

Write-Information -MessageData ($result | Format-List | Out-String).Trim() -InformationAction Continue
exit $(if ($result.Passed) { 0 } else { 1 })
