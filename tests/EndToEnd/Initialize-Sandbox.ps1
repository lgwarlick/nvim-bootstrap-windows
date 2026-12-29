#Requires -Version 5.1
<#
.SYNOPSIS
    Runs in Windows Sandbox at logon: installs WinGet, runs one scenario, and writes the results for the host.

.DESCRIPTION
    Started by the configuration file of Invoke-EndToEndTest.ps1. It stops at once anywhere else, because scenarios
    really install and uninstall programs.

.PARAMETER Scenario
    The scenario to run (Scenarios\<name>.ps1).

.PARAMETER KeepOpen
    Leave the sandbox open afterwards, to look at it.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Scenario,
    [switch] $KeepOpen
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'EndToEnd.psm1') -Force
Assert-Sandbox

$folders = Get-SandboxFolder
$result = [ordered] @{
    Scenario     = $Scenario
    ExitCode     = $null
    Problems     = @()
    StartedAt    = (Get-Date).ToString('s')
    Windows      = [Environment]::OSVersion.Version.ToString()
    # Whether the logon command is elevated, as the bootstrapper requires (NFR-02).
    Elevated     = (New-Object Security.Principal.WindowsPrincipal (
            [Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    WinGet       = $null
    # The state before it was turned off.
    SmartAppControl = $null
}
Start-Transcript -Path (Join-Path $folders.Results 'setup.log') | Out-Null
try {
    $result.SmartAppControl = Disable-SmartAppControl
    $result.WinGet = Install-WinGetPackage -CachePath $folders.Cache
    $outcome = & (Get-ScenarioPath -Name $Scenario) -RepositoryPath $folders.Repository -ResultPath $folders.Results
    $result.ExitCode = $outcome.ExitCode
    $result.Problems = @($outcome.Problems)
}
catch {
    $result.Problems = @("The scenario stopped: $($_.Exception.Message)")
    $_ | Out-String | Write-Output
}
finally {
    $logs = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\logs'
    if (Test-Path -LiteralPath $logs) {
        Copy-Item -LiteralPath $logs -Destination $folders.Results -Recurse
    }
    $result.FinishedAt = (Get-Date).ToString('s')
    Stop-Transcript | Out-Null
    Write-SandboxResult -ResultPath $folders.Results -Result $result
}
if (-not $KeepOpen) {
    Stop-Sandbox
}
