#Requires -Version 5.1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Wrappers -------------------------------------------------------------------------------------------------------
# Invoke-WinGet and Invoke-NeovimHeadless are the only callers of winget.exe and nvim.exe (ARCHITECTURE.md, design
# principle 4). Both start the program through Invoke-ExternalProgram.

# WinGet exit codes that are a normal answer for a command, not a failure (ARCHITECTURE.md, Error handling). Values are
# the signed 32-bit exit codes Windows reports.
$script:WinGetBenignExitCode = @{
    list    = @{
        -1978335212 = 'No installed package found (0x8A150014)'
    }
    show    = @{
        -1978335212 = 'No package found (0x8A150014)'
        -1978335209 = 'Version not offered (0x8A150017)'
    }
    install = @{
        -1978335135 = 'Package already installed (0x8A150061)'
    }
}

function ConvertTo-CommandLineArgument {
    <#
    .SYNOPSIS
        Quotes one argument for a Windows command line so the program receives it unchanged.

    .DESCRIPTION
        Follows the rules the Microsoft C runtime uses to split a command line: an argument with a space, tab, or
        double quote, or an empty argument, is enclosed in double quotes; embedded double quotes are escaped with a
        backslash; backslashes are doubled only where they precede a double quote.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Value
    )

    if ($Value -ne '' -and $Value -notmatch '[\s"]') {
        return $Value
    }
    $escaped = [regex]::Replace($Value, '(\\*)"', { param($m) $m.Groups[1].Value * 2 + '\"' })
    $escaped = [regex]::Replace($escaped, '(\\+)$', { param($m) $m.Groups[1].Value * 2 })
    return '"' + $escaped + '"'
}

function Invoke-ExternalProgram {
    <#
    .SYNOPSIS
        Starts a program, waits for it, and returns its output lines, error output lines, and exit code.

    .DESCRIPTION
        Output is read as UTF-8. Called only by the wrappers. A program that cannot be started, or that runs longer
        than TimeoutSeconds, is a terminating error; a program that runs too long is stopped first.

    .PARAMETER FilePath
        The program: a full path, or a name found on PATH.

    .PARAMETER ArgumentList
        The arguments, each passed to the program unchanged.

    .PARAMETER TimeoutSeconds
        How long the program may run. 0 (the default) waits without a limit.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $FilePath,
        [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $ArgumentList = @(),
        [ValidateRange(0, [int]::MaxValue)] [int] $TimeoutSeconds = 0
    )

    $utf8 = New-Object System.Text.UTF8Encoding $false
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = (@($ArgumentList | ForEach-Object { ConvertTo-CommandLineArgument -Value $_ }) -join ' ')
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = $utf8
    $startInfo.StandardErrorEncoding = $utf8

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        try {
            $process.Start() | Out-Null
        }
        catch {
            throw "$FilePath could not be started: $($_.Exception.InnerException.Message)"
        }
        $process.StandardInput.Close()
        # Both streams are read at the same time, so a full buffer on one cannot block the program.
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()

        $timeoutMilliseconds = if ($TimeoutSeconds -gt 0) { $TimeoutSeconds * 1000 } else { -1 }
        if (-not $process.WaitForExit($timeoutMilliseconds)) {
            $process.Kill()
            $process.WaitForExit()
            throw "$FilePath did not finish within $TimeoutSeconds seconds and was stopped."
        }
        $process.WaitForExit()

        $split = {
            param([string] $Text)
            if ($Text -eq '') { return , [string[]] @() }
            return , [string[]] ($Text.TrimEnd("`r", "`n") -split '\r?\n')
        }
        [pscustomobject] @{
            Output      = & $split $outputTask.Result
            ErrorOutput = & $split $errorTask.Result
            ExitCode    = $process.ExitCode
        }
    }
    finally {
        $process.Dispose()
    }
}

function Invoke-WinGet {
    <#
    .SYNOPSIS
        Runs winget.exe for one package and returns its Output lines and ExitCode.

    .DESCRIPTION
        Always passes --exact, --disable-interactivity, and --accept-source-agreements; install also passes
        --accept-package-agreements and --silent. An exit code other than 0 is a terminating error unless it is a
        benign code for that command (such as "already installed"); a benign code is returned for the caller to act
        on. Only install changes the system, so only install is skipped by -WhatIf.

    .PARAMETER Command
        The WinGet command: list, show, or install.

    .PARAMETER Id
        The exact WinGet package ID.

    .PARAMETER Version
        The exact package version. Required for show and install.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('list', 'show', 'install')]
        [string] $Command,

        [Parameter(Mandatory)]
        [string] $Id,

        [string] $Version
    )

    $arguments = @($Command, '--id', $Id, '--exact')
    if ($Command -ne 'list') {
        if (-not $Version) {
            throw "Invoke-WinGet $Command needs a Version for $Id."
        }
        $arguments += @('--version', $Version)
    }
    $arguments += @('--disable-interactivity', '--accept-source-agreements')
    if ($Command -eq 'install') {
        $arguments += @('--accept-package-agreements', '--silent')
        if (-not $PSCmdlet.ShouldProcess("$Id $Version", 'Install with WinGet')) {
            return
        }
    }

    $result = Invoke-ExternalProgram -FilePath 'winget.exe' -ArgumentList $arguments
    if ($result.ExitCode -ne 0 -and -not $script:WinGetBenignExitCode[$Command].ContainsKey($result.ExitCode)) {
        $lastLines = @($result.Output | Where-Object { $_ -match '\S' } | Select-Object -Last 3) -join ' / '
        throw ("winget {0} {1} failed with exit code 0x{2:X8}. {3}" -f $Command, $Id, $result.ExitCode, $lastLines).Trim()
    }

    [pscustomobject] @{
        Output   = $result.Output
        ExitCode = $result.ExitCode
    }
}

function Invoke-NeovimHeadless {
    <#
    .SYNOPSIS
        Runs nvim.exe with --headless and the given arguments, and returns its Output lines and ExitCode.

    .DESCRIPTION
        A non-zero exit code is a terminating error that includes Neovim's error output. Neovim running longer than
        TimeoutSeconds is stopped and the call fails.

    .PARAMETER ArgumentList
        The arguments passed to nvim.exe after --headless.

    .PARAMETER TimeoutSeconds
        How long Neovim may run before the call fails. Every caller chooses its own limit.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string[]] $ArgumentList,

        [Parameter(Mandatory)]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $TimeoutSeconds
    )

    $result = Invoke-ExternalProgram -FilePath 'nvim.exe' -ArgumentList (@('--headless') + $ArgumentList) `
        -TimeoutSeconds $TimeoutSeconds
    if ($result.ExitCode -ne 0) {
        throw ("nvim {0} failed with exit code {1}. {2}" -f ($ArgumentList -join ' '), $result.ExitCode,
            (@($result.ErrorOutput) -join ' / ')).Trim()
    }

    [pscustomobject] @{
        Output      = $result.Output
        ErrorOutput = $result.ErrorOutput
        ExitCode    = $result.ExitCode
    }
}

# --- Preflight ------------------------------------------------------------------------------------------------------
# Checks that change nothing (ARCHITECTURE.md, Execution flow, step 0).

function Test-IsElevated {
    <#
    .SYNOPSIS
        Returns $true when this session runs elevated, as an administrator (NFR-02).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal $identity
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    finally {
        $identity.Dispose()
    }
}

function Test-SupportedArchitecture {
    <#
    .SYNOPSIS
        Returns $true when the machine is x64 (NFR-08).

    .DESCRIPTION
        Reads the machine's architecture from the environment Windows sets for each process. In a 32-bit process,
        PROCESSOR_ARCHITECTURE is x86 and the machine's architecture is in PROCESSOR_ARCHITEW6432.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $architecture = $env:PROCESSOR_ARCHITEW6432
    if (-not $architecture) {
        $architecture = $env:PROCESSOR_ARCHITECTURE
    }
    return ($architecture -eq 'AMD64')
}

function Test-WinGetAvailable {
    <#
    .SYNOPSIS
        Returns $true when winget.exe is on PATH.

    .DESCRIPTION
        WinGet is normally an App Execution Alias in %LOCALAPPDATA%\Microsoft\WindowsApps, which counts. Nothing is
        run; whether WinGet works shows in the first Invoke-WinGet call.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    foreach ($folder in ([string] $env:PATH).Split(';')) {
        $folder = $folder.Trim().Trim('"')
        if ($folder -and (Test-Path -LiteralPath (Join-Path $folder 'winget.exe') -PathType Leaf)) {
            return $true
        }
    }
    return $false
}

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
