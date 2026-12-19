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

function Get-UnofferedPackage {
    <#
    .SYNOPSIS
        Returns the packages whose exact version WinGet no longer offers (COMPATIBILITY.md, known issue 4).

    .DESCRIPTION
        Asks winget show for every package, so all missing versions are reported together, before anything is
        installed. A package WinGet does not know at all also counts as not offered. Any other WinGet failure is an
        error, as it says nothing about the version. Changes nothing.

    .PARAMETER Package
        The packages this run would install, each with WinGetId and Version.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Package
    )

    foreach ($item in $Package) {
        $result = Invoke-WinGet -Command show -Id $item.WinGetId -Version $item.Version
        if ($result.ExitCode -ne 0) {
            [pscustomobject] @{
                WinGetId = $item.WinGetId
                Version  = $item.Version
            }
        }
    }
}

# --- Detection ------------------------------------------------------------------------------------------------------
# Read-only: finds programs and their versions (PHASE-03-installation.md, "Detection").

# Arguments that make each Tier B program print its version. Programs not listed use --version.
$script:VersionArguments = @{
    zig  = @('version')
    '7z' = @()
}

# Install folders checked when a program is not on PATH. The 7-Zip installer does not add itself to PATH
# (COMPATIBILITY.md, known issue 1).
$script:KnownInstallFolder = @{
    '7z' = { Join-Path $env:ProgramFiles '7-Zip' }
}

function Find-Executable {
    <#
    .SYNOPSIS
        Returns the full path of <Name>.exe in the first PATH folder that has it, or nothing.

    .DESCRIPTION
        App Execution Aliases in %LOCALAPPDATA%\Microsoft\WindowsApps are ignored: there, python.exe can be a stub
        that opens the Microsoft Store instead of running Python (COMPATIBILITY.md, known issue 2). Nothing is run.

    .PARAMETER Name
        The program name without .exe, as in the release manifest's Command.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Name
    )

    $aliasFolder = $null
    if ($env:LOCALAPPDATA) {
        $aliasFolder = [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps')).TrimEnd('\')
    }

    foreach ($entry in ([string] $env:PATH).Split(';')) {
        $folder = $entry.Trim().Trim('"')
        if (-not $folder) {
            continue
        }
        try {
            $fullFolder = [System.IO.Path]::GetFullPath($folder).TrimEnd('\')
        }
        catch [System.ArgumentException], [System.NotSupportedException] {
            continue
        }
        if ($aliasFolder -and $fullFolder -eq $aliasFolder) {
            continue
        }
        $candidate = Join-Path $fullFolder "$Name.exe"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
}

function Get-ExecutableVersion {
    <#
    .SYNOPSIS
        Runs a program with its version argument and returns the first version in its output.

    .DESCRIPTION
        Looks in the standard output first, then the error output. A run that fails or prints no version is an error;
        the version is never guessed.

    .PARAMETER Path
        The full path of the program.

    .PARAMETER Command
        The program's name in the release manifest; selects the version argument.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Command
    )

    $arguments = @('--version')
    if ($script:VersionArguments.ContainsKey($Command)) {
        $arguments = @($script:VersionArguments[$Command])
    }
    $description = (@($Path) + $arguments) -join ' '

    $result = Invoke-ExternalProgram -FilePath $Path -ArgumentList $arguments -TimeoutSeconds 60
    if ($result.ExitCode -ne 0) {
        throw "$description failed with exit code $($result.ExitCode)."
    }
    foreach ($line in @($result.Output) + @($result.ErrorOutput)) {
        $match = [regex]::Match([string] $line, '(?<![\d.])(\d+)\.(\d+)(?:\.(\d+))?')
        if ($match.Success) {
            return [version] $match.Value
        }
    }
    throw "No version found in the output of $description."
}

function Get-WinGetListVersion {
    <#
    .SYNOPSIS
        Returns the installed version of a package from the lines of winget list, or nothing when the output says
        no package is installed.

    .DESCRIPTION
        Finds the row whose Id column is the package ID and reads the next column, Version. Output that has no such
        row, or a version that does not parse, is an error.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param(
        [Parameter(Mandatory)] [pscustomobject] $Result,
        [Parameter(Mandatory)] [string] $WinGetId
    )

    if ($Result.ExitCode -eq -1978335212) {
        return
    }
    foreach ($line in @($Result.Output)) {
        $tokens = @(([string] $line).Trim() -split '\s+')
        $index = [array]::IndexOf([string[]] $tokens, $WinGetId)
        if ($index -ge 0 -and $index + 1 -lt $tokens.Count) {
            $parsed = $null
            if ([version]::TryParse($tokens[$index + 1], [ref] $parsed)) {
                return $parsed
            }
            throw "winget list shows $WinGetId with a version that is not understood: '$($tokens[$index + 1])'."
        }
    }
    throw "winget list output has no row for $WinGetId. Output: $(@($Result.Output) -join ' / ')"
}

function Add-NeovimToSessionPath {
    <#
    .SYNOPSIS
        Makes nvim.exe reachable in this session when WinGet lists Neovim but PATH lacks it, and returns its path,
        or nothing if it cannot be found.

    .DESCRIPTION
        First rebuilds the session PATH from the stored machine and user values (COMPATIBILITY.md, known issue 3).
        If nvim.exe is still not found, and it exists in the Neovim MSI's install folder (%ProgramFiles%\Neovim\bin),
        adds that folder to the end of this session's PATH and warns that the Neovim installation may need repair
        for new sessions. Every action is logged.

        Only this process's PATH changes; the stored machine and user values are never written. This also happens
        in a -WhatIf run, because step 0 detection runs nvim --version through PATH and must give the same answer
        as a real run.

    .PARAMETER LogPath
        The run log (New-BootstrapLog), or empty for a run without a log.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string] $LogPath
    )

    Update-SessionPath -WhatIf:$false -Confirm:$false
    $path = Find-Executable -Name 'nvim'
    if ($path) {
        Write-BootstrapLog -Path $LogPath -Message "nvim.exe was not on PATH; rebuilt the session PATH and found $path."
        return $path
    }

    if (-not $env:ProgramFiles) {
        return
    }
    $folder = Join-Path $env:ProgramFiles 'Neovim\bin'
    if (-not (Test-Path -LiteralPath (Join-Path $folder 'nvim.exe') -PathType Leaf)) {
        return
    }
    $env:PATH = ([string] $env:PATH).TrimEnd(';') + ';' + $folder
    $message = ("nvim.exe was not on PATH, even after rebuilding it; added $folder to the PATH of this session " +
        'only. Neovim may not start in new sessions; repair the Neovim installation if it does not.')
    Write-BootstrapLog -Path $LogPath -Message $message -Level Warning
    Write-Warning $message
    return Find-Executable -Name 'nvim'
}

function Get-InstalledNeovimVersion {
    <#
    .SYNOPSIS
        Returns the installed Neovim version, or nothing when Neovim is not installed (FR-11).

    .DESCRIPTION
        Neovim counts as installed only when WinGet lists the package and nvim.exe on PATH reports the same version.
        Neovim on PATH that WinGet did not install is an error (FR-13), as is any disagreement between the two.

        When WinGet lists Neovim but nvim.exe is not on PATH, Add-NeovimToSessionPath tries to make it reachable in
        this session first; the run stops only if that fails.

    .PARAMETER WinGetId
        The Neovim package ID from the release manifest.

    .PARAMETER LogPath
        The run log (New-BootstrapLog), or empty for a run without a log.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param(
        [Parameter(Mandatory)] [string] $WinGetId,
        [string] $LogPath
    )

    $path = Find-Executable -Name 'nvim'
    $listed = Get-WinGetListVersion -Result (Invoke-WinGet -Command list -Id $WinGetId) -WinGetId $WinGetId

    if ($listed -and -not $path) {
        $path = Add-NeovimToSessionPath -LogPath $LogPath
    }
    if (-not $path -and -not $listed) {
        return
    }
    if (-not $listed) {
        throw ("Neovim at $path was not installed by WinGet ($WinGetId). The bootstrapper only manages the WinGet " +
            'package, so it stops without changing anything. Uninstall that Neovim, then run the bootstrapper again.')
    }
    if (-not $path) {
        throw ("WinGet lists $WinGetId $listed, but nvim.exe is not on PATH. Open a new PowerShell session so PATH " +
            'is current, or repair the Neovim installation, then run the bootstrapper again.')
    }

    $result = Invoke-NeovimHeadless -ArgumentList '--version' -TimeoutSeconds 60
    $line = @($result.Output | Where-Object { $_ -match '^NVIM v(\d+\.\d+\.\d+)' } | Select-Object -First 1)
    if ($line.Count -eq 0) {
        throw "nvim --version printed no 'NVIM v<version>' line. Output: $(@($result.Output) -join ' / ')"
    }
    $reported = [version] ([regex]::Match($line[0], '^NVIM v(\d+\.\d+\.\d+)').Groups[1].Value)
    if ($reported -ne $listed) {
        throw ("nvim.exe on PATH ($path) reports $reported, but WinGet lists $WinGetId $listed. Another Neovim may " +
            'be earlier on PATH; remove it, then run the bootstrapper again.')
    }
    return $reported
}

function Get-DependencyStatus {
    <#
    .SYNOPSIS
        Returns whether a Tier B dependency is Missing, Ok, or BelowMinimum, with the version found (FR-21, FR-22).

    .DESCRIPTION
        Looks on PATH (Store alias stubs ignored), then in the program's known install folder, if it has one.
        Changes nothing.

    .PARAMETER Dependency
        One entry of the release manifest's Dependencies.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [hashtable] $Dependency
    )

    $command = $Dependency.Command
    $path = Find-Executable -Name $command
    if (-not $path -and $script:KnownInstallFolder.ContainsKey($command)) {
        $candidate = Join-Path (& $script:KnownInstallFolder[$command]) "$command.exe"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $path = $candidate
        }
    }

    $minimum = $null
    if ($Dependency.MinimumVersion) {
        $minimum = [version] $Dependency.MinimumVersion
    }
    $found = $null
    $status = 'Missing'
    if ($path) {
        $found = Get-ExecutableVersion -Path $path -Command $command
        $status = 'Ok'
        if ($minimum -and $found -lt $minimum) {
            $status = 'BelowMinimum'
        }
    }

    [pscustomobject] @{
        Name           = $Dependency.Name
        WinGetId       = $Dependency.WinGetId
        Command        = $command
        Status         = $status
        FoundVersion   = $found
        MinimumVersion = $minimum
        TestedVersion  = [version] $Dependency.TestedVersion
        Path           = $path
    }
}

# --- Installation ---------------------------------------------------------------------------------------------------
# Steps 1-3 (ARCHITECTURE.md, Execution flow). Every install goes through ShouldProcess.

function ConvertTo-ComparableVersion {
    <#
    .SYNOPSIS
        Returns a version with missing parts set to 0, so 26.06 and 26.6.0 compare as equal.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param(
        [Parameter(Mandatory)] [version] $Version
    )

    return New-Object System.Version $Version.Major, $Version.Minor, ([Math]::Max($Version.Build, 0)),
        ([Math]::Max($Version.Revision, 0))
}

function Get-PersistentPath {
    <#
    .SYNOPSIS
        Returns the PATH value Windows stores for the machine or the user. Only reads.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [ValidateSet('Machine', 'User')] [string] $Scope
    )

    return [string] [Environment]::GetEnvironmentVariable('Path', $Scope)
}

function Update-SessionPath {
    <#
    .SYNOPSIS
        Rebuilds this session's PATH from the stored machine and user values, so programs installed during the run
        are found (COMPATIBILITY.md, known issue 3).

    .DESCRIPTION
        The new PATH is the machine entries, then the user entries, then any entries that were only in this
        session's PATH. Empty entries and duplicates (ignoring case and a trailing backslash) are dropped. Only this
        process's environment changes; the stored values are never written.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $entries = New-Object System.Collections.Generic.List[string]
    $sources = @((Get-PersistentPath -Scope Machine), (Get-PersistentPath -Scope User), [string] $env:PATH)
    foreach ($source in $sources) {
        foreach ($entry in ([string] $source).Split(';')) {
            $trimmed = $entry.Trim()
            if (-not $trimmed) {
                continue
            }
            $key = $trimmed.TrimEnd('\')
            if ($seen.Add($key)) {
                $entries.Add($trimmed.TrimEnd('\'))
            }
        }
    }

    $newPath = $entries -join ';'
    if ($PSCmdlet.ShouldProcess('PATH of this PowerShell session', 'Rebuild from the machine and user values')) {
        $env:PATH = $newPath
    }
}

function Install-Dependency {
    <#
    .SYNOPSIS
        Installs the tested version of a Tier B dependency if it is missing (FR-21), and returns what was done.

    .DESCRIPTION
        Missing: installs the tested version with WinGet, refreshes the session PATH, and requires the program to be
        found at that version afterwards. Ok: changes nothing. BelowMinimum is an error, because step 0 stops before
        that case and a shared dependency is never upgraded or downgraded (ADR-007).

        Returns Name, WinGetId, Version (the tested version), and Action: Installed, Unchanged, or WouldInstall
        (-WhatIf). The orchestrator lists installed dependencies in its summary (ADR-020).

    .PARAMETER Dependency
        One entry of the release manifest's Dependencies.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [hashtable] $Dependency
    )

    $name = $Dependency.Name
    $tested = [version] $Dependency.TestedVersion
    $result = [pscustomobject] @{
        Name     = $name
        WinGetId = $Dependency.WinGetId
        Version  = $tested
        Action   = 'Unchanged'
    }

    $before = Get-DependencyStatus -Dependency $Dependency
    if ($before.Status -eq 'Ok') {
        return $result
    }
    if ($before.Status -ne 'Missing') {
        throw ("$name $($before.FoundVersion) is below the minimum; shared dependencies are never upgraded or " +
            'downgraded (ADR-007).')
    }

    if (-not $PSCmdlet.ShouldProcess("$name $($Dependency.TestedVersion) ($($Dependency.WinGetId))", 'Install with WinGet')) {
        $result.Action = 'WouldInstall'
        return $result
    }
    Invoke-WinGet -Command install -Id $Dependency.WinGetId -Version $Dependency.TestedVersion -Confirm:$false | Out-Null
    Update-SessionPath -Confirm:$false

    $after = Get-DependencyStatus -Dependency $Dependency
    if ($after.Status -eq 'Missing') {
        throw "$name was installed by WinGet but its program was not found afterwards."
    }
    if ((ConvertTo-ComparableVersion $after.FoundVersion) -ne (ConvertTo-ComparableVersion $tested)) {
        throw "$name was installed, but the program found reports $($after.FoundVersion) instead of $tested."
    }
    $result.Action = 'Installed'
    return $result
}

function Install-Neovim {
    <#
    .SYNOPSIS
        Installs the pinned Neovim with WinGet when it is absent or older, or newer with approval (FR-10 to FR-12),
        and returns what was done.

    .DESCRIPTION
        Same version: changes nothing. Newer: installs the pinned (older) version only with -AllowDowngrade, which the
        orchestrator passes after the approval in step 0; otherwise fails without changing anything. After an install,
        refreshes the session PATH and requires Neovim to report the pinned version.

        Returns Name, WinGetId, PreviousVersion (for rollback, FR-61), Version, and Action: Installed, Unchanged, or
        WouldInstall (-WhatIf).

    .PARAMETER WinGetId
        The Neovim package ID from the release manifest.

    .PARAMETER Version
        The pinned Neovim version from the release manifest.

    .PARAMETER AllowDowngrade
        The downgrade was approved (prompt or -AllowNeovimDowngrade). -Force never sets it.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $WinGetId,
        [Parameter(Mandatory)] [string] $Version,
        [switch] $AllowDowngrade
    )

    $pinned = [version] $Version
    $current = Get-InstalledNeovimVersion -WinGetId $WinGetId
    $result = [pscustomobject] @{
        Name            = 'Neovim'
        WinGetId        = $WinGetId
        PreviousVersion = $current
        Version         = $pinned
        Action          = 'Unchanged'
    }

    if ($current -and (ConvertTo-ComparableVersion $current) -eq (ConvertTo-ComparableVersion $pinned)) {
        return $result
    }
    if ($current -and $current -gt $pinned -and -not $AllowDowngrade) {
        throw ("Neovim $current is newer than this release's $pinned. Installing $pinned needs approval (the prompt " +
            'or -AllowNeovimDowngrade); nothing was changed.')
    }

    $description = if ($current) { "Neovim $pinned over $current ($WinGetId)" } else { "Neovim $pinned ($WinGetId)" }
    if (-not $PSCmdlet.ShouldProcess($description, 'Install with WinGet')) {
        $result.Action = 'WouldInstall'
        return $result
    }
    Invoke-WinGet -Command install -Id $WinGetId -Version $Version -Confirm:$false | Out-Null
    Update-SessionPath -Confirm:$false

    $after = Get-InstalledNeovimVersion -WinGetId $WinGetId
    if (-not $after) {
        throw "Neovim $pinned was installed by WinGet but was not found afterwards."
    }
    if ((ConvertTo-ComparableVersion $after) -ne (ConvertTo-ComparableVersion $pinned)) {
        throw "Neovim was installed, but it reports $after instead of $pinned."
    }
    $result.Action = 'Installed'
    return $result
}

function Install-TreeSitterCli {
    <#
    .SYNOPSIS
        Installs the pinned tree-sitter-cli with WinGet unless tree-sitter on PATH already reports that version
        (FR-20), and returns what was done.

    .DESCRIPTION
        After an install, refreshes the session PATH and requires tree-sitter to be found at the pinned version, so
        another tree-sitter earlier on PATH is reported instead of silently used.

        Returns Name, WinGetId, PreviousVersion, Version, and Action: Installed, Unchanged, or WouldInstall (-WhatIf).

    .PARAMETER WinGetId
        The tree-sitter-cli package ID from the release manifest.

    .PARAMETER Version
        The pinned tree-sitter-cli version from the release manifest.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $WinGetId,
        [Parameter(Mandatory)] [string] $Version
    )

    $pinned = [version] $Version
    $current = $null
    $path = Find-Executable -Name 'tree-sitter'
    if ($path) {
        $current = Get-ExecutableVersion -Path $path -Command 'tree-sitter'
    }
    $result = [pscustomobject] @{
        Name            = 'tree-sitter-cli'
        WinGetId        = $WinGetId
        PreviousVersion = $current
        Version         = $pinned
        Action          = 'Unchanged'
    }

    if ($current -and (ConvertTo-ComparableVersion $current) -eq (ConvertTo-ComparableVersion $pinned)) {
        return $result
    }
    if (-not $PSCmdlet.ShouldProcess("tree-sitter-cli $pinned ($WinGetId)", 'Install with WinGet')) {
        $result.Action = 'WouldInstall'
        return $result
    }
    Invoke-WinGet -Command install -Id $WinGetId -Version $Version -Confirm:$false | Out-Null
    Update-SessionPath -Confirm:$false

    $path = Find-Executable -Name 'tree-sitter'
    if (-not $path) {
        throw "tree-sitter-cli $pinned was installed by WinGet but tree-sitter was not found afterwards."
    }
    $after = Get-ExecutableVersion -Path $path -Command 'tree-sitter'
    if ((ConvertTo-ComparableVersion $after) -ne (ConvertTo-ComparableVersion $pinned)) {
        throw ("tree-sitter-cli was installed, but tree-sitter at $path reports $after instead of $pinned. Another " +
            'tree-sitter may be earlier on PATH.')
    }
    $result.Action = 'Installed'
    return $result
}

# --- Run log --------------------------------------------------------------------------------------------------------
# One log file per run under %LOCALAPPDATA%\nvim-bootstrap\logs (FR-80; ARCHITECTURE.md, "Run log"). A -WhatIf run
# has no log, and logs are never deleted or overwritten.

function New-BootstrapLog {
    <#
    .SYNOPSIS
        Creates this run's empty log file and returns its path, or returns nothing with -WhatIf.

    .DESCRIPTION
        The file is %LOCALAPPDATA%\nvim-bootstrap\logs\<timestamp>.log, named by local time without ':' characters
        (ROLLBACK.md, "Backup layout"). An existing file is never overwritten: a name already in use is an error.

    .PARAMETER StartedAt
        When the run started. The backup of the same run uses the same timestamp. Defaults to now.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [datetime] $StartedAt = (Get-Date)
    )

    if (-not $env:LOCALAPPDATA) {
        throw 'Cannot create the run log: the LOCALAPPDATA environment variable is not set.'
    }
    $folder = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\logs'
    $path = Join-Path $folder ($StartedAt.ToString('yyyy-MM-ddTHH-mm-ss') + '.log')

    if (-not $PSCmdlet.ShouldProcess($path, 'Create run log')) {
        return
    }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        New-Item -ItemType Directory -Path $folder -Confirm:$false | Out-Null
    }
    try {
        # CreateNew fails if the file exists, so an earlier log is never replaced.
        $stream = New-Object System.IO.FileStream $path, ([System.IO.FileMode]::CreateNew),
            ([System.IO.FileAccess]::Write)
        $stream.Dispose()
    }
    catch [System.IO.IOException] {
        throw "Cannot create the run log ${path}: $($_.Exception.Message)"
    }
    return $path
}

function Write-BootstrapLog {
    <#
    .SYNOPSIS
        Appends a message to the run log as UTF-8 without a BOM. Does nothing when the run has no log (-WhatIf).

    .DESCRIPTION
        Each line is "<yyyy-MM-dd HH:mm:ss> <LEVEL> <text>"; every line of a multi-line message gets the prefix. The
        file must already exist (New-BootstrapLog), so a wrong path is an error rather than a new stray file.

    .PARAMETER Path
        The path New-BootstrapLog returned. Empty for a run without a log.

    .PARAMETER Message
        The text to record.

    .PARAMETER Level
        Info, Warning, or Error.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()] [AllowNull()] [string] $Path,
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Message,
        [ValidateSet('Info', 'Warning', 'Error')] [string] $Level = 'Info'
    )

    if (-not $Path) {
        return
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Cannot write to the run log ${Path}: the file does not exist."
    }

    $prefix = '{0} {1,-7} ' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Level.ToUpperInvariant()
    $builder = New-Object System.Text.StringBuilder
    foreach ($line in ($Message -split "\r?\n")) {
        [void] $builder.Append($prefix).Append($line).Append("`r`n")
    }
    [System.IO.File]::AppendAllText($Path, $builder.ToString(), (New-Object System.Text.UTF8Encoding $false))
}
