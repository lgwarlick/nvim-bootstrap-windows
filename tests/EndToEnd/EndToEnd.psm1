#Requires -Version 5.1
# The Windows Sandbox harness for end-to-end tests (ADR-021; see README.md in this folder). Invoke-EndToEndTest.ps1 uses
# this module on the host, and Initialize-Sandbox.ps1 uses it in the sandbox. Every function that installs, runs the
# bootstrapper, or shuts down stops when it is not in Windows Sandbox.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Where the host's folders appear in the sandbox.
$script:SandboxFolders = @{ Repository = 'C:\e2e\repo'; Cache = 'C:\e2e\cache'; Results = 'C:\e2e\results' }
$script:ResultFile = 'result.json'

function Get-SandboxFolder {
    <#
    .SYNOPSIS
        Returns the folders of the sandbox: Repository, Cache, and Results.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    return $script:SandboxFolders.Clone()
}

function Get-ScenarioPath {
    <#
    .SYNOPSIS
        Returns the script of a scenario, or throws with the names of the scenarios that exist.

    .PARAMETER Name
        The scenario: a file name in the folder Scenarios, without .ps1.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Name
    )

    $scripts = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'Scenarios') -Filter '*.ps1' -File)
    $found = @($scripts | Where-Object { $_.BaseName -eq $Name })
    if ($found.Count -ne 1) {
        throw "There is no scenario '$Name'. Scenarios: $(@($scripts | ForEach-Object { $_.BaseName }) -join ', ')."
    }
    return $found[0].FullName
}

# --- Host -----------------------------------------------------------------------------------------------------------

function New-SandboxConfiguration {
    <#
    .SYNOPSIS
        Returns the text of a Windows Sandbox configuration file (.wsb) that runs one scenario at logon.

    .DESCRIPTION
        The file needs full paths of the host, so it is created for each run. The repository and the downloads are mapped
        read-only; the sandbox can write only to the result folder.

    .PARAMETER RepositoryPath
        The repository on the host.

    .PARAMETER CachePath
        The folder with the downloaded WinGet (Save-WinGetPackage).

    .PARAMETER ResultPath
        The folder on the host that receives the results.

    .PARAMETER Scenario
        The scenario to run.

    .PARAMETER KeepOpen
        Leave the sandbox open after the scenario.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only returns text.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $RepositoryPath,
        [Parameter(Mandatory)] [string] $CachePath,
        [Parameter(Mandatory)] [string] $ResultPath,
        [Parameter(Mandatory)] [string] $Scenario,
        [switch] $KeepOpen
    )

    $name = [System.IO.Path]::GetFileNameWithoutExtension((Get-ScenarioPath -Name $Scenario))
    $command = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File ' +
        "$($script:SandboxFolders.Repository)\tests\EndToEnd\Initialize-Sandbox.ps1 -Scenario $name"
    if ($KeepOpen) {
        $command += ' -KeepOpen'
    }
    $folders = foreach ($folder in @(
            @{ Source = $RepositoryPath; Target = $script:SandboxFolders.Repository; ReadOnly = 'true' }
            @{ Source = $CachePath; Target = $script:SandboxFolders.Cache; ReadOnly = 'true' }
            @{ Source = $ResultPath; Target = $script:SandboxFolders.Results; ReadOnly = 'false' }
        )) {
        @"
    <MappedFolder>
      <HostFolder>$([System.Security.SecurityElement]::Escape($folder.Source))</HostFolder>
      <SandboxFolder>$($folder.Target)</SandboxFolder>
      <ReadOnly>$($folder.ReadOnly)</ReadOnly>
    </MappedFolder>
"@
    }
    return @"
<Configuration>
  <Networking>Enable</Networking>
  <VGpu>Disable</VGpu>
  <AudioInput>Disable</AudioInput>
  <VideoInput>Disable</VideoInput>
  <PrinterRedirection>Disable</PrinterRedirection>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <MemoryInMB>8192</MemoryInMB>
  <MappedFolders>
$($folders -join "`r`n")
  </MappedFolders>
  <LogonCommand>
    <Command>$command</Command>
  </LogonCommand>
</Configuration>
"@
}

function Invoke-Download {
    # Downloads a file with curl.exe, which is much faster than Invoke-WebRequest in Windows PowerShell 5.1.
    param(
        [Parameter(Mandatory)] [string] $Url,
        [Parameter(Mandatory)] [string] $Path
    )

    & curl.exe --fail --location --silent --show-error --retry 3 --output $Path $Url
    if ($LASTEXITCODE -ne 0) {
        throw "Downloading $Url failed: curl.exe exited with code $LASTEXITCODE."
    }
}

function Save-WinGetPackage {
    <#
    .SYNOPSIS
        Downloads the pinned WinGet (WinGet.psd1) to a folder, and checks its hashes. Installs nothing. A file that is
        already there with the right hash is kept.

    .PARAMETER CachePath
        The folder.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [string] $CachePath
    )

    $package = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'WinGet.psd1')
    foreach ($file in $package.Files) {
        $path = Join-Path $CachePath $file.Name
        if ((Test-Path -LiteralPath $path) -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $file.Sha256) {
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($path, "Download $($file.Url)")) {
            continue
        }
        [void] [System.IO.Directory]::CreateDirectory($CachePath)
        # Under another name until it is checked, so an interrupted download is never used.
        Invoke-Download -Url $file.Url -Path "$path.partial"
        $hash = (Get-FileHash -LiteralPath "$path.partial" -Algorithm SHA256).Hash
        if ($hash -ne $file.Sha256) {
            throw "$($file.Name) has the SHA-256 hash $hash, not $($file.Sha256) (WinGet.psd1). It is not used."
        }
        Move-Item -LiteralPath "$path.partial" -Destination $path -Force
    }
}

function Test-SandboxOpen {
    <#
    .SYNOPSIS
        Returns $true while a Windows Sandbox is open. WindowsSandboxServer does not count: it keeps running in the
        background after the sandbox is closed.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $names = 'WindowsSandboxRemoteSession', 'WindowsSandboxClient'
    return (@(Get-Process -Name $names -ErrorAction SilentlyContinue).Count -gt 0)
}

function Wait-SandboxClosed {
    <#
    .SYNOPSIS
        Waits until no Windows Sandbox is open. Returns $false if one still is after the timeout.

    .PARAMETER TimeoutSeconds
        How long to wait.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [int] $TimeoutSeconds
    )

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while (Test-SandboxOpen) {
        if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            return $false
        }
        Start-Sleep -Seconds 1
    }
    return $true
}

function Wait-SandboxResult {
    <#
    .SYNOPSIS
        Waits until the sandbox has written its result, and returns it. Throws after the timeout.

    .PARAMETER ResultPath
        The result folder on the host.

    .PARAMETER TimeoutSeconds
        How long to wait.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $ResultPath,
        [Parameter(Mandatory)] [int] $TimeoutSeconds
    )

    $path = Join-Path $ResultPath $script:ResultFile
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $path)) {
        if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw "Windows Sandbox wrote no result within $TimeoutSeconds seconds. See $ResultPath for what it did."
        }
        Start-Sleep -Seconds 2
    }
    return ([System.IO.File]::ReadAllText($path) | ConvertFrom-Json)
}

# --- Sandbox --------------------------------------------------------------------------------------------------------

function Assert-Sandbox {
    <#
    .SYNOPSIS
        Throws unless this session runs in Windows Sandbox, which always uses the account WDAGUtilityAccount and has the
        folders of the harness.
    #>
    [CmdletBinding()]
    param()

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $account = $identity.Name.Split('\')[-1]
    }
    finally {
        $identity.Dispose()
    }
    if ($account -ne 'WDAGUtilityAccount' -or -not (Test-Path -LiteralPath $script:SandboxFolders.Results)) {
        throw 'This runs only in Windows Sandbox (ADR-021). Start it on the host with Invoke-EndToEndTest.ps1.'
    }
}

function Install-WinGetPackage {
    <#
    .SYNOPSIS
        Installs the downloaded WinGet in the sandbox, and returns its version.

    .PARAMETER CachePath
        The folder with the downloads (Save-WinGetPackage).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $CachePath
    )

    Assert-Sandbox
    $package = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'WinGet.psd1')
    $folder = Join-Path $env:TEMP 'winget-dependencies'
    Expand-Archive -LiteralPath (Join-Path $CachePath $package.Dependencies) -DestinationPath $folder
    $dependencies = @(Get-ChildItem -LiteralPath (Join-Path $folder 'x64') -File | ForEach-Object { $_.FullName })
    # The progress bar makes the install much slower.
    $ProgressPreference = 'SilentlyContinue'
    Add-AppxPackage -Path (Join-Path $CachePath $package.Bundle) -DependencyPath $dependencies

    # The alias winget.exe appears shortly after the install.
    $winget = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $winget)) {
        if ($watch.Elapsed.TotalSeconds -ge 60) {
            throw "WinGet was installed, but $winget did not appear."
        }
        Start-Sleep -Seconds 1
    }
    $version = & $winget --version
    if ($LASTEXITCODE -ne 0 -or $version -ne $package.Version) {
        throw "WinGet reports version '$version' (exit code $LASTEXITCODE), not $($package.Version)."
    }
    return $version
}

function Invoke-Bootstrapper {
    <#
    .SYNOPSIS
        Runs bootstrap.ps1 in a new Windows PowerShell in the sandbox. Returns its ExitCode and Output, and saves the
        output in the result folder.

    .PARAMETER RepositoryPath
        The repository.

    .PARAMETER ResultPath
        The result folder.

    .PARAMETER ArgumentList
        Arguments of bootstrap.ps1.

    .PARAMETER Name
        The name of the output file, without .txt.

    .PARAMETER TimeoutMinutes
        How long the run may take.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $RepositoryPath,
        [Parameter(Mandatory)] [string] $ResultPath,
        [string[]] $ArgumentList = @(),
        [string] $Name = 'bootstrap',
        [int] $TimeoutMinutes = 45
    )

    Assert-Sandbox
    $output = Join-Path $ResultPath "$Name.txt"
    $errorOutput = Join-Path $ResultPath "$Name-errors.txt"
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$RepositoryPath\src\bootstrap.ps1") + $ArgumentList
    $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput $output -RedirectStandardError $errorOutput
    # Without reading Handle first, ExitCode is empty after the process ends.
    [void] $process.Handle
    if (-not $process.WaitForExit($TimeoutMinutes * 60000)) {
        $process.Kill()
        throw "bootstrap.ps1 did not finish within $TimeoutMinutes minutes. Its output is in $Name.txt."
    }
    [pscustomobject] @{
        ExitCode = $process.ExitCode
        Output   = [System.IO.File]::ReadAllText($output) + [System.IO.File]::ReadAllText($errorOutput)
    }
}

function Write-SandboxResult {
    <#
    .SYNOPSIS
        Writes the result for the host. This ends the host's wait, so everything else must be written before it.

    .PARAMETER ResultPath
        The result folder.

    .PARAMETER Result
        The result. Problems, a list of texts, is required: the scenario passed when it is empty.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ResultPath,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Result
    )

    $content = [ordered] @{ Passed = (@($Result.Problems).Count -eq 0) }
    foreach ($key in $Result.Keys) { $content[$key] = $Result[$key] }
    $content.Problems = @($Result.Problems)
    $path = Join-Path $ResultPath $script:ResultFile
    # Renamed when complete, so the host never reads half a file.
    [System.IO.File]::WriteAllText("$path.partial", (ConvertTo-Json -InputObject $content -Depth 5))
    [System.IO.File]::Move("$path.partial", $path)
}

function Stop-Sandbox {
    <#
    .SYNOPSIS
        Shuts Windows Sandbox down, which discards it.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Works only in Windows Sandbox, which is discarded anyway.')]
    [CmdletBinding()]
    param()

    Assert-Sandbox
    Stop-Computer -Force
}

Export-ModuleMember -Function Get-SandboxFolder, Get-ScenarioPath, New-SandboxConfiguration, Save-WinGetPackage,
    Test-SandboxOpen, Wait-SandboxClosed, Wait-SandboxResult, Assert-Sandbox, Install-WinGetPackage, Invoke-Bootstrapper, Write-SandboxResult, Stop-Sandbox
