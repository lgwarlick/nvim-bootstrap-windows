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
    uninstall = @{}
}

# Failures of winget install that mean the version that is already installed is in the way, not that the package could
# not be fetched (Restore-NeovimVersion). WinGet downloads and checks the installer before it runs it.
$script:WinGetRefusedExitCode = @{
    -1978335226 = 'The installer ran and failed (0x8A150006)'
    -1978335189 = 'No applicable update (0x8A15002B)'
    -1978334963 = 'Another version is already installed (0x8A15010D)'
    -1978334962 = 'A higher version is already installed (0x8A15010E)'
    -1978334956 = 'The installer does not support upgrading (0x8A150114)'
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
        Always passes --exact, --disable-interactivity, and --accept-source-agreements; show and install also pass
        --source winget, because nothing comes from the Microsoft Store (REQUIREMENTS.md); install also passes
        --accept-package-agreements, --silent, and --scope machine (ADR-031). An exit code other than 0 is a
        terminating error unless it is a benign code for that command (such as "already installed"); a benign code is
        returned for the caller to act on; the exception for any other code has it in Data['ExitCode']. Only install and
        uninstall change the system, so only they are skipped by -WhatIf.

    .PARAMETER Command
        The WinGet command: list, show, install, or uninstall. Only Install-OlderNeovim uninstalls (ADR-036).

    .PARAMETER Id
        The exact WinGet package ID.

    .PARAMETER Version
        The exact package version. Required for show and install.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('list', 'show', 'install', 'uninstall')]
        [string] $Command,

        [Parameter(Mandatory)]
        [string] $Id,

        [string] $Version
    )

    $arguments = @($Command, '--id', $Id, '--exact')
    if ($Command -in 'show', 'install') {
        if (-not $Version) {
            throw "Invoke-WinGet $Command needs a Version for $Id."
        }
        # Without a source, WinGet also searches the Microsoft Store, and fails when the Store does not work.
        $arguments += @('--version', $Version, '--source', 'winget')
    }
    $arguments += @('--disable-interactivity', '--accept-source-agreements')
    if ($Command -eq 'install') {
        $arguments += @('--accept-package-agreements', '--silent', '--scope', 'machine')
        if (-not $PSCmdlet.ShouldProcess("$Id $Version", 'Install with WinGet')) {
            return
        }
    }
    if ($Command -eq 'uninstall') {
        $arguments += '--silent'
        if (-not $PSCmdlet.ShouldProcess($Id, 'Uninstall with WinGet')) {
            return
        }
    }

    $result = Invoke-ExternalProgram -FilePath 'winget.exe' -ArgumentList $arguments
    if ($result.ExitCode -ne 0 -and -not $script:WinGetBenignExitCode[$Command].ContainsKey($result.ExitCode)) {
        $lastLines = @($result.Output | Where-Object { $_ -match '\S' } | Select-Object -Last 3) -join ' / '
        $message = ("winget {0} {1} failed with exit code 0x{2:X8}. {3}" -f $Command, $Id, $result.ExitCode, $lastLines).Trim()
        $exception = New-Object System.InvalidOperationException $message
        $exception.Data['ExitCode'] = $result.ExitCode
        throw $exception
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
    zig = @('version')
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

    $before = $env:PATH
    Update-SessionPath -WhatIf:$false -Confirm:$false
    if ($env:PATH -cne $before) {
        Write-BootstrapMessage 'Rebuilt the PATH of this session from the machine and user values to look for nvim.exe.'
    }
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
        Looks on PATH (Store alias stubs ignored). Changes nothing.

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

# --- Paths ----------------------------------------------------------------------------------------------------------
# Step 4 and the step 0 path checks (ARCHITECTURE.md, "Path resolution"; ADR-023). Read-only.

# What a run backs up and replaces, as one set (ROLLBACK.md, "What is backed up"; ADR-028, ADR-033). Root is the stdpath the
# item is under; Relative is the part below it; BackupPath is where it goes in a backup folder.
$script:BackupItemDefinitions = @(
    @{ Name = 'config'; Root = 'Config'; Relative = ''; BackupPath = 'config'; IsConfiguration = $true }
    @{ Name = 'lazy'; Root = 'Data'; Relative = 'lazy'; BackupPath = 'data\lazy'; IsConfiguration = $false }
    @{ Name = 'mason'; Root = 'Data'; Relative = 'mason'; BackupPath = 'data\mason'; IsConfiguration = $false }
    @{ Name = 'parser'; Root = 'Data'; Relative = 'site\parser'; BackupPath = 'data\site\parser'; IsConfiguration = $false }
    @{ Name = 'parser-info'; Root = 'Data'; Relative = 'site\parser-info'; BackupPath = 'data\site\parser-info'; IsConfiguration = $false }
    @{ Name = 'queries'; Root = 'Data'; Relative = 'site\queries'; BackupPath = 'data\site\queries'; IsConfiguration = $false }
)

function Get-NeovimPath {
    <#
    .SYNOPSIS
        Returns Neovim's configuration and data folders, and the items a run backs up (FR-30). Changes nothing.

    .DESCRIPTION
        With -UseInstalledNeovim, asks the installed Neovim for stdpath('config') and stdpath('data'), with --clean so
        a broken existing configuration cannot interfere. Otherwise computes them as Neovim does on Windows
        (ADR-023): the application name is NVIM_APPNAME or nvim; the configuration is under XDG_CONFIG_HOME, and the
        data (name-data) under XDG_DATA_HOME, each falling back to LOCALAPPDATA.

        Returns Config, Data, Source (Neovim or Environment), and BackupItems: Name, Path (live location),
        BackupPath (relative path inside a backup folder), and IsConfiguration (configuration files are hashed).

    .PARAMETER UseInstalledNeovim
        Neovim is installed: use its own answer.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [switch] $UseInstalledNeovim
    )

    if ($UseInstalledNeovim) {
        $result = Invoke-NeovimHeadless -TimeoutSeconds 60 -ArgumentList '--clean',
            "+lua io.stdout:write(vim.fn.stdpath('config') .. '\n' .. vim.fn.stdpath('data'))", '+qa'
        $lines = @($result.Output | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim().Replace('/', '\') })
        if ($lines.Count -ne 2 -or @($lines | Where-Object { -not [System.IO.Path]::IsPathRooted($_) }).Count -gt 0) {
            throw ("Neovim did not print two full paths for stdpath('config') and stdpath('data'). Output: " +
                "'$(@($result.Output) -join ' / ')'")
        }
        $config = $lines[0]
        $data = $lines[1]
        $source = 'Neovim'
    }
    else {
        if (-not $env:LOCALAPPDATA) {
            throw 'Cannot work out the Neovim folders: the LOCALAPPDATA environment variable is not set.'
        }
        $name = if ($env:NVIM_APPNAME) { $env:NVIM_APPNAME } else { 'nvim' }
        $configRoot = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { $env:LOCALAPPDATA }
        $dataRoot = if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { $env:LOCALAPPDATA }
        $config = Join-Path $configRoot $name
        $data = Join-Path $dataRoot "$name-data"
        $source = 'Environment'
    }

    $roots = @{ Config = $config; Data = $data }
    $items = foreach ($definition in $script:BackupItemDefinitions) {
        $path = $roots[$definition.Root]
        if ($definition.Relative) {
            $path = Join-Path $path $definition.Relative
        }
        [pscustomobject] @{
            Name            = $definition.Name
            Path            = $path
            BackupPath      = $definition.BackupPath
            IsConfiguration = $definition.IsConfiguration
        }
    }

    [pscustomobject] @{
        Config      = $config
        Data        = $data
        Source      = $source
        BackupItems = @($items)
    }
}

function ConvertTo-LongPath {
    <#
    .SYNOPSIS
        Returns a full path with the prefix \\?\, which turns off the limit of 260 characters.

    .DESCRIPTION
        Without it, Windows PowerShell 5.1 does not find files with longer paths. Mason packages have deep folders, and
        a backup folder is longer than the data folder, so such paths occur in backups.

    .PARAMETER Path
        A full path of a drive or a network share. A path that already has the prefix is returned as it is.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if ($Path.StartsWith('\\?\')) {
        return $Path
    }
    # Windows does not resolve . and .. in a path with the prefix.
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.StartsWith('\\')) {
        return '\\?\UNC\' + $full.Substring(2)
    }
    return '\\?\' + $full
}

function Get-FileHashList {
    <#
    .SYNOPSIS
        Returns every file under a folder with its relative path, size, and SHA-256 hash, sorted by path. Reads only.

    .DESCRIPTION
        Hidden files are included; empty folders are not listed. Used to compare a configuration with the release
        and to record and verify backups (ROLLBACK.md, "manifest.json").

    .PARAMETER Path
        The folder to list.

    .PARAMETER SizeOnly
        Skip the hashes (Sha256 is empty), for large folders whose files are checked by size only.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [switch] $SizeOnly
    )

    $root = (ConvertTo-LongPath -Path $Path).TrimEnd('\')
    $files = @(Get-ChildItem -LiteralPath $root -File -Recurse -Force)
    $entries = foreach ($file in $files) {
        [pscustomobject] @{
            RelativePath = $file.FullName.Substring($root.Length + 1)
            Size         = $file.Length
            Sha256       = if ($SizeOnly) { $null } else { (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash }
        }
    }
    @($entries) | Sort-Object -Property RelativePath
}

function Test-ConfigurationCurrent {
    <#
    .SYNOPSIS
        Returns $true when the live configuration is exactly the release's: the same files, with the same SHA-256
        hashes, as src\config (FR-31, FR-70). Reads only.

    .DESCRIPTION
        A missing configuration folder, an extra or missing file, or any changed byte (line endings included) means
        not current. Empty folders are ignored. File names are compared without case, as Windows does.

    .PARAMETER ConfigPath
        The live configuration folder, stdpath('config') (Get-NeovimPath).

    .PARAMETER SourcePath
        The release configuration. Default: the config folder next to this module.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $ConfigPath,
        [string] $SourcePath = (Join-Path $PSScriptRoot 'config')
    )

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Container)) {
        return $false
    }
    $live = @{}
    foreach ($entry in Get-FileHashList -Path $ConfigPath) {
        $live[$entry.RelativePath.ToUpperInvariant()] = $entry.Sha256
    }
    $release = @(Get-FileHashList -Path $SourcePath)
    if ($release.Count -ne $live.Count) {
        return $false
    }
    foreach ($entry in $release) {
        $key = $entry.RelativePath.ToUpperInvariant()
        if (-not $live.ContainsKey($key) -or $live[$key] -ne $entry.Sha256) {
            return $false
        }
    }
    return $true
}

# --- Backup ---------------------------------------------------------------------------------------------------------
# Step 5 (ROLLBACK.md, "How backup works"; ADR-028): record, move, verify; on any failure move everything back.
# Nothing is deleted, and backups are never deleted (FR-62), except the empty folder of a failed backup (ADR-028).

function Get-BackupRoot {
    <#
    .SYNOPSIS
        Returns the folder that holds all backups (ADR-016).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (-not $env:LOCALAPPDATA) {
        throw 'Cannot work out the backup folder: the LOCALAPPDATA environment variable is not set.'
    }
    return (Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups')
}

function Get-BackupFolderPath {
    <#
    .SYNOPSIS
        Returns the path of a run's backup folder, named by the run's start; with -Recovery, of the folder for the
        partial state that an earlier, interrupted run left (ROLLBACK.md, "Backup layout").
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [datetime] $StartedAt,
        [switch] $Recovery
    )

    $name = $StartedAt.ToString('yyyy-MM-ddTHH-mm-ss')
    if ($Recovery) {
        $name += '-recovery'
    }
    return (Join-Path (Get-BackupRoot) $name)
}

function Move-BackupDirectory {
    <#
    .SYNOPSIS
        Moves a folder, creating the destination's parent first. A move on the same drive is a rename; across drives
        it fails rather than copying (the different-drive check in step 0 prevents that case).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Source,
        [Parameter(Mandatory)] [string] $Destination
    )

    $parent = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        [void] [System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.Directory]::Move($Source, $Destination)
}

function Write-BackupManifest {
    <#
    .SYNOPSIS
        Writes a backup's manifest.json as UTF-8 without a BOM.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [object] $Manifest
    )

    $json = ConvertTo-Json -InputObject $Manifest -Depth 8
    [System.IO.File]::WriteAllText($Path, $json + "`r`n", (New-Object System.Text.UTF8Encoding $false))
}

function Read-BackupManifest {
    <#
    .SYNOPSIS
        Reads a backup's manifest.json.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $manifestPath = Join-Path $Path 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "The backup $Path has no manifest.json."
    }
    return ([System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json)
}

function Write-BackupRunCompleted {
    <#
    .SYNOPSIS
        Records in a backup's manifest that the run that made it finished: it succeeded, or its rollback completed.
        A backup without this belongs to an interrupted run (FR-63; ROLLBACK.md, "manifest.json").
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $manifest = Read-BackupManifest -Path $Path
    $manifest | Add-Member -NotePropertyName runCompleted -NotePropertyValue ((Get-Date).ToString('o')) -Force
    Write-BackupManifest -Path (Join-Path $Path 'manifest.json') -Manifest $manifest
}

function Write-BackupResolved {
    <#
    .SYNOPSIS
        Records in an interrupted run's backup that a later run recovered from it, so that it no longer counts as
        interrupted (FR-63; ROLLBACK.md, "manifest.json"). Restore-ConfigurationBackup has set the status.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $manifest = Read-BackupManifest -Path $Path
    $manifest | Add-Member -NotePropertyName resolvedAt -NotePropertyValue ((Get-Date).ToString('o')) -Force
    Write-BackupManifest -Path (Join-Path $Path 'manifest.json') -Manifest $manifest
}

function Get-BackupFileProblem {
    <#
    .SYNOPSIS
        Compares the files of one manifest item with a folder and returns a message for each missing or different
        file: size for every file, and SHA-256 where the manifest has a hash.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $ItemName,
        [Parameter(Mandatory)] [string] $Root,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Files
    )

    $longRoot = (ConvertTo-LongPath -Path $Root).TrimEnd('\')
    foreach ($file in $Files) {
        $path = "$longRoot\$($file.path)"
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            "${ItemName}: $($file.path) is missing."
            continue
        }
        if ((Get-Item -LiteralPath $path -Force).Length -ne [long] $file.size) {
            "${ItemName}: $($file.path) has a different size."
            continue
        }
        $hash = $file.PSObject.Properties['sha256']
        if ($hash -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $hash.Value) {
            "${ItemName}: $($file.path) has different content."
        }
    }
}

function Test-ConfigurationBackup {
    <#
    .SYNOPSIS
        Checks a backup against its manifest: every recorded file is present with its size, and configuration files
        with their SHA-256 hash (ROLLBACK.md, "How backup works", step 4). Changes nothing.

    .DESCRIPTION
        Returns Verified ($true when nothing is wrong) and Problems (one message per missing or different file).

    .PARAMETER Path
        The backup folder.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $manifest = Read-BackupManifest -Path $Path
    $problems = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($manifest.items)) {
        if (-not $item.existed) {
            continue
        }
        $definition = $script:BackupItemDefinitions | Where-Object { $_.Name -eq $item.name }
        if (-not $definition) {
            $problems.Add("The manifest lists an unknown item '$($item.name)'.")
            continue
        }
        $root = Join-Path $Path $definition.BackupPath
        foreach ($problem in Get-BackupFileProblem -ItemName $item.name -Root $root -Files @($item.files)) {
            $problems.Add($problem)
        }
    }
    [pscustomobject] @{
        Verified = ($problems.Count -eq 0)
        Problems = $problems.ToArray()
    }
}

function Remove-EmptyBackupFolder {
    <#
    .SYNOPSIS
        Removes the folder of a failed backup after everything was moved back and verified, if it holds nothing but
        manifest.json and empty folders (ADR-028). Returns $true when removed, $false when kept.

    .DESCRIPTION
        The only place the bootstrapper deletes anything. Removes the manifest and each empty folder one by one,
        deepest first, never recursively: a folder that is not empty cannot be removed. Any other file, or a link
        inside the folder, keeps the whole folder.

    .PARAMETER Path
        The backup folder this run created.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $manifestPath = Join-Path $Path 'manifest.json'
    $entries = @(Get-ChildItem -LiteralPath $Path -Recurse -Force)
    $files = @($entries | Where-Object { -not $_.PSIsContainer })
    $links = @($entries | Where-Object { $_.Attributes -band [System.IO.FileAttributes]::ReparsePoint })
    if ($links.Count -gt 0 -or $files.Count -ne 1 -or $files[0].FullName -ne $manifestPath) {
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess($Path, 'Remove the empty folder of a failed backup')) {
        return $false
    }

    [System.IO.File]::Delete($manifestPath)
    $folders = @($entries | Where-Object { $_.PSIsContainer } | Sort-Object -Property { $_.FullName.Length } -Descending)
    foreach ($folder in $folders) {
        [System.IO.Directory]::Delete($folder.FullName)
    }
    [System.IO.Directory]::Delete($Path)
    return $true
}

function New-ConfigurationBackup {
    <#
    .SYNOPSIS
        Backs up every existing backup item by moving it into a new backup folder, then verifies the backup
        (ROLLBACK.md, "How backup works"; FR-32). On any failure, moves everything back and verifies it.

    .DESCRIPTION
        The folder is %LOCALAPPDATA%\nvim-bootstrap\backups\<timestamp>, named by the run's start like the run log
        (ADR-016). It must not exist yet. The manifest is written before anything moves (status created) and set to
        verified at the end. Approval and the different-drive check happen in step 0, before this is called.

        Returns Path, Status (verified, or WouldBackUp with -WhatIf), and Items (the names moved), or nothing when no
        backup item exists. A failure throws an error whose exception Data holds MoveBackFailed ($true when some item
        could not be moved back, so manual recovery is needed) and BackupPath.

    .PARAMETER Paths
        The result of Get-NeovimPath.

    .PARAMETER StartedAt
        When the run started; names the backup folder.

    .PARAMETER ReleaseVersion
        The release making the backup (bootstrapperRelease).

    .PARAMETER PreviousNeovimVersion
        The Neovim version found in step 0, or empty if none was installed.

    .PARAMETER Recovery
        Keep what an interrupted run left: the folder name ends in -recovery, so it is never taken for the backup of
        a run (FR-63).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [pscustomobject] $Paths,
        [datetime] $StartedAt = (Get-Date),
        [Parameter(Mandatory)] [string] $ReleaseVersion,
        [AllowNull()] [AllowEmptyString()] [string] $PreviousNeovimVersion,
        [switch] $Recovery
    )

    $existing = @($Paths.BackupItems | Where-Object { Test-Path -LiteralPath $_.Path -PathType Container })
    if ($existing.Count -eq 0) {
        return
    }
    if (-not $env:LOCALAPPDATA) {
        throw 'Cannot create the backup: the LOCALAPPDATA environment variable is not set.'
    }
    $backup = Get-BackupFolderPath -StartedAt $StartedAt -Recovery:$Recovery
    $names = @($existing | ForEach-Object { $_.Name })
    $result = [pscustomobject] @{
        Path   = $backup
        Status = 'WouldBackUp'
        Items  = $names
    }
    if (-not $PSCmdlet.ShouldProcess($backup, "Move $($names -join ', ') into a new backup")) {
        return $result
    }
    if (Test-Path -LiteralPath $backup) {
        throw "Cannot create the backup: $backup already exists. Backups are never overwritten; nothing was moved."
    }

    # 1. Record.
    $items = foreach ($item in $Paths.BackupItems) {
        $existed = Test-Path -LiteralPath $item.Path -PathType Container
        $files = @()
        if ($existed) {
            $files = @(Get-FileHashList -Path $item.Path -SizeOnly:(-not $item.IsConfiguration) | ForEach-Object {
                    $entry = [ordered] @{ path = $_.RelativePath; size = $_.Size }
                    if ($item.IsConfiguration) {
                        $entry.sha256 = $_.Sha256
                    }
                    $entry
                })
        }
        [ordered] @{ name = $item.Name; originalPath = $item.Path; existed = $existed; files = $files }
    }
    $previous = $null
    if ($PreviousNeovimVersion) {
        $previous = $PreviousNeovimVersion
    }
    $manifest = [ordered] @{
        schemaVersion         = 1
        createdAt             = $StartedAt.ToString('o')
        bootstrapperRelease   = $ReleaseVersion
        previousNeovimVersion = $previous
        items                 = @($items)
        status                = 'created'
    }
    [void] [System.IO.Directory]::CreateDirectory($backup)
    $manifestPath = Join-Path $backup 'manifest.json'
    Write-BackupManifest -Path $manifestPath -Manifest $manifest

    # 2. Move, then 3. verify. Any failure moves back what was moved.
    $moved = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($item in $existing) {
            Move-BackupDirectory -Source $item.Path -Destination (Join-Path $backup $item.BackupPath)
            $moved.Add($item)
        }
        $verification = Test-ConfigurationBackup -Path $backup
        if (-not $verification.Verified) {
            throw ('The backup could not be verified: ' + ($verification.Problems -join ' '))
        }
    }
    catch {
        $reason = $_.Exception.Message
        $failures = New-Object System.Collections.Generic.List[string]
        for ($index = $moved.Count - 1; $index -ge 0; $index--) {
            $item = $moved[$index]
            try {
                Move-BackupDirectory -Source (Join-Path $backup $item.BackupPath) -Destination $item.Path
            }
            catch {
                $failures.Add("$($item.Name) could not be moved back: $($_.Exception.Message)")
            }
        }
        if ($failures.Count -eq 0) {
            $recorded = Read-BackupManifest -Path $backup
            foreach ($item in $moved) {
                $entry = @($recorded.items) | Where-Object { $_.name -eq $item.Name }
                foreach ($problem in Get-BackupFileProblem -ItemName $item.Name -Root $item.Path -Files @($entry.files)) {
                    $failures.Add("after moving back, $problem")
                }
            }
        }

        if ($failures.Count -gt 0) {
            $message = ("Backup failed: $reason Moving the items back also failed: $($failures -join ' ') Nothing was " +
                "deleted; the backup is at $backup. Recover with ROLLBACK.md, Manual recovery.")
        }
        else {
            $message = "Backup failed: $reason Everything that was moved was moved back and verified; nothing was changed."
            # The folder now holds only the manifest and empty folders; it is not a backup (ADR-028).
            try {
                if (Remove-EmptyBackupFolder -Path $backup -Confirm:$false) {
                    $message += ' The empty backup folder was removed.'
                }
                else {
                    $message += " The backup folder $backup was kept because it holds other files."
                }
            }
            catch {
                $message += " The empty backup folder $backup could not be removed: $($_.Exception.Message)"
            }
        }
        $exception = New-Object System.InvalidOperationException $message
        $exception.Data['MoveBackFailed'] = ($failures.Count -gt 0)
        $exception.Data['BackupPath'] = $backup
        throw $exception
    }

    $manifest.status = 'verified'
    Write-BackupManifest -Path $manifestPath -Manifest $manifest
    $result.Status = 'verified'
    return $result
}

# --- Restore --------------------------------------------------------------------------------------------------------
# ROLLBACK.md, "How restore works", steps 1-3 and 5 (FR-60; ADR-028): set the failed state aside, copy the backup back,
# verify, record. Nothing is deleted, and the backup stays complete.

function Copy-BackupDirectory {
    <#
    .SYNOPSIS
        Copies a folder with everything in it, empty folders included (Git needs them). Never overwrites a file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Source,
        [Parameter(Mandatory)] [string] $Destination
    )

    # Join-Path and Split-Path do not accept the prefix.
    $Source = ConvertTo-LongPath -Path $Source
    $Destination = ConvertTo-LongPath -Path $Destination
    [void] [System.IO.Directory]::CreateDirectory($Destination)
    foreach ($file in [System.IO.Directory]::GetFiles($Source)) {
        [System.IO.File]::Copy($file, "$Destination\$([System.IO.Path]::GetFileName($file))", $false)
    }
    foreach ($folder in [System.IO.Directory]::GetDirectories($Source)) {
        Copy-BackupDirectory -Source $folder -Destination "$Destination\$([System.IO.Path]::GetFileName($folder))"
    }
}

function Get-RestorePlan {
    <#
    .SYNOPSIS
        Checks a backup and returns what a restore does with each item. Throws if the backup cannot be restored.
        Changes nothing.

    .DESCRIPTION
        Returns one object per manifest item: Entry (the manifest item), Path (live location), BackupPath (full path in
        the backup), and Action:

        - Restore: replace the live folder with the copy in the backup.
        - Clear: the item did not exist before the run; set aside what is there now.
        - Leave: the run was interrupted during the backup, before this item was moved. The live folder is the user's
          original (ROLLBACK.md, "Recovery from an interrupted run").

    .PARAMETER Path
        The backup folder.

    .PARAMETER Manifest
        Its manifest (Read-BackupManifest).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [pscustomobject] $Manifest
    )

    if ($Manifest.schemaVersion -ne 1) {
        throw "Cannot restore ${Path}: its manifest has schemaVersion $($Manifest.schemaVersion), and only 1 is supported."
    }
    $problems = New-Object System.Collections.Generic.List[string]
    $plan = foreach ($entry in @($Manifest.items)) {
        $definition = $script:BackupItemDefinitions | Where-Object { $_.Name -eq $entry.name }
        if (-not $definition) {
            $problems.Add("The manifest lists an unknown item '$($entry.name)'.")
            continue
        }
        $root = Join-Path $Path $definition.BackupPath
        $inBackup = Test-Path -LiteralPath $root -PathType Container
        # A first restore sets the status to restored, so it marks these items for the next one (leftInPlace).
        $neverMoved = -not $inBackup -and ($Manifest.status -eq 'created' -or $entry.PSObject.Properties['leftInPlace'])
        if ($neverMoved) {
            $action = 'Leave'
            if ($entry.existed -and -not (Test-Path -LiteralPath $entry.originalPath -PathType Container)) {
                $problems.Add("$($entry.name): the folder is missing from the backup and from $($entry.originalPath).")
            }
        }
        elseif (-not $entry.existed) {
            $action = 'Clear'
        }
        else {
            $action = 'Restore'
            if (-not $inBackup) {
                $problems.Add("$($entry.name): the folder is missing from the backup.")
            }
            else {
                foreach ($problem in Get-BackupFileProblem -ItemName $entry.name -Root $root -Files @($entry.files)) {
                    $problems.Add($problem)
                }
            }
        }
        [pscustomobject] @{
            Entry      = $entry
            Path       = $entry.originalPath
            BackupPath = $definition.BackupPath
            Action     = $action
        }
    }
    if ($problems.Count -gt 0) {
        throw "Cannot restore ${Path}: $($problems -join ' ') Nothing was changed."
    }
    return $plan
}

function Restore-ConfigurationBackup {
    <#
    .SYNOPSIS
        Restores the configuration and plugin data from a backup (ROLLBACK.md, "How restore works"; FR-60).

    .DESCRIPTION
        Checks the backup first, and changes nothing if it is damaged or if Neovim is running. Then moves what is in
        each live location into a new folder, failed\<timestamp>, inside the backup, copies the backup back, verifies
        the copies against the manifest, and sets the manifest's status to restored. Nothing is deleted and the backup
        stays complete, so it can be restored again with the same result.

        It does not change the installed Neovim version (Restore-NeovimVersion).

        Returns Path, Status (Restored, or WouldRestore with -WhatIf), Items (the names copied back), and FailedPath
        (where the replaced files are; empty if there were none). A failure after the first change throws an error
        whose exception Data holds BackupPath and FailedPath. Fix the cause and run the restore again.

    .PARAMETER Path
        The backup folder, for example %LOCALAPPDATA%\nvim-bootstrap\backups\2026-11-25T14-03-07.

    .EXAMPLE
        Restore-ConfigurationBackup -Path "$env:LOCALAPPDATA\nvim-bootstrap\backups\2026-11-25T14-03-07" -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    # .NET resolves a relative path against the process's folder, not PowerShell's location.
    $backup = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path).TrimEnd('\')
    if (Test-NeovimRunning) {
        throw 'Cannot restore the backup: Neovim is running. Close every Neovim window and try again. Nothing was changed.'
    }
    $manifest = Read-BackupManifest -Path $backup
    $plan = @(Get-RestorePlan -Path $backup -Manifest $manifest)
    $restore = @($plan | Where-Object { $_.Action -eq 'Restore' })
    $setAside = @($plan | Where-Object { $_.Action -ne 'Leave' -and (Test-Path -LiteralPath $_.Path) })

    $failedPath = $null
    if ($setAside.Count -gt 0) {
        # One folder per restore: an earlier one keeps its files.
        $base = Join-Path $backup ('failed\' + (Get-Date).ToString('yyyy-MM-ddTHH-mm-ss'))
        $failedPath = $base
        for ($number = 2; Test-Path -LiteralPath $failedPath; $number++) {
            $failedPath = "$base-$number"
        }
    }
    $result = [pscustomobject] @{
        Path       = $backup
        Status     = 'WouldRestore'
        Items      = @($restore | ForEach-Object { $_.Entry.name })
        FailedPath = $failedPath
    }
    $actions = @(
        if ($setAside.Count -gt 0) { "Move the current $(@($setAside | ForEach-Object { $_.Entry.name }) -join ', ') to $failedPath" }
        if ($restore.Count -gt 0) { "Copy back $($result.Items -join ', ')" }
        if ($setAside.Count -eq 0 -and $restore.Count -eq 0) { 'Mark as restored' }
    )
    if (-not $PSCmdlet.ShouldProcess($backup, $actions -join '; ')) {
        return $result
    }

    try {
        foreach ($item in $setAside) {
            Move-BackupDirectory -Source $item.Path -Destination (Join-Path $failedPath $item.BackupPath)
        }
        foreach ($item in $restore) {
            Copy-BackupDirectory -Source (Join-Path $backup $item.BackupPath) -Destination $item.Path
        }
        $problems = @(foreach ($item in $restore) {
                Get-BackupFileProblem -ItemName $item.Entry.name -Root $item.Path -Files @($item.Entry.files)
            })
        if ($problems.Count -gt 0) {
            throw "The restored files do not match the backup: $($problems -join ' ')"
        }

        foreach ($item in $plan | Where-Object { $_.Action -eq 'Leave' }) {
            $item.Entry | Add-Member -NotePropertyName leftInPlace -NotePropertyValue $true -Force
        }
        $manifest.status = 'restored'
        Write-BackupManifest -Path (Join-Path $backup 'manifest.json') -Manifest $manifest
    }
    catch {
        $message = "Restore failed: $($_.Exception.Message) Nothing was deleted; the backup is at $backup"
        if ($failedPath) {
            $message += ", and files that were already moved out of the way are in $failedPath"
        }
        $exception = New-Object System.InvalidOperationException "$message.", $_.Exception
        $exception.Data['BackupPath'] = $backup
        $exception.Data['FailedPath'] = $failedPath
        throw $exception
    }

    $result.Status = 'Restored'
    return $result
}

# --- Interrupted run ------------------------------------------------------------------------------------------------
# FR-63, ADR-032 (ROLLBACK.md, "Recovery from an interrupted run"): step 0 finds and checks the backup; the recovery
# itself is Invoke-InterruptedRunRecovery.

function Get-InterruptedBackup {
    <#
    .SYNOPSIS
        Returns the Path and Manifest of the newest backup if its run never finished, or nothing. Reads only.

    .DESCRIPTION
        Only folders named like a run count, so -recovery folders are left out. A run is unfinished when its manifest
        has neither runCompleted nor resolvedAt. A folder without a readable manifest and without backed-up files is
        from a run that stopped before it moved anything, so the one before it is checked. If such a folder does hold
        backed-up files, nothing says where they belong: that is an error.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $root = Get-BackupRoot
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        return
    }
    $folders = @(Get-ChildItem -LiteralPath $root -Directory -Force |
            Where-Object { $_.Name -match '^\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}$' } |
            Sort-Object -Property Name -Descending)
    foreach ($folder in $folders) {
        $path = $folder.FullName
        $manifest = $null
        $problem = 'it is empty.'
        try {
            $manifest = Read-BackupManifest -Path $path
        }
        catch {
            $problem = $_.Exception.Message
        }
        if ($manifest) {
            if ($manifest.PSObject.Properties['runCompleted'] -or $manifest.PSObject.Properties['resolvedAt']) {
                return
            }
            return [pscustomobject] @{ Path = $path; Manifest = $manifest }
        }
        if ((Test-Path -LiteralPath (Join-Path $path 'config')) -or (Test-Path -LiteralPath (Join-Path $path 'data'))) {
            throw ("The backup $path holds files, but its manifest.json cannot be read: $problem See ROLLBACK.md, " +
                "Manual recovery. To go on without this backup, move its folder out of $root.")
        }
    }
}

function Get-InterruptedRunRecovery {
    <#
    .SYNOPSIS
        Returns what a recovery from an interrupted run would do, or nothing if there is no interrupted run. Throws if
        its backup cannot be restored. Changes nothing.

    .DESCRIPTION
        Returns BackupPath, PreviousNeovimVersion (empty if none was installed), Items (Get-RestorePlan), and
        NeovimAction with InstalledNeovimVersion, which step 0 sets once it knows the installed version: None, Restore,
        or Keep (WinGet no longer offers the previous version).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $interrupted = Get-InterruptedBackup
    if (-not $interrupted) {
        return
    }
    $root = Get-BackupRoot
    try {
        $items = @(Get-RestorePlan -Path $interrupted.Path -Manifest $interrupted.Manifest)
    }
    catch {
        throw ("An earlier run was interrupted, and its backup cannot be used to recover: $($_.Exception.Message) See " +
            "ROLLBACK.md, Manual recovery. To go on without this backup, move its folder out of $root.")
    }
    # The partial state is moved next to the backup, and a move works only on the same drive.
    $elsewhere = @($items | Where-Object {
            $_.Action -ne 'Leave' -and (Test-Path -LiteralPath $_.Path) -and
            -not (Test-SameVolume -Path $_.Path -OtherPath $root)
        } | ForEach-Object { $_.Path })
    if ($elsewhere.Count -gt 0) {
        throw ("An earlier run was interrupted; its backup is at $($interrupted.Path). The recovery cannot move these " +
            "folders, because they are on a different drive from ${root}: $($elsewhere -join ', '). Move them to " +
            'another place yourself, then run the bootstrapper again.')
    }
    [pscustomobject] @{
        BackupPath             = $interrupted.Path
        PreviousNeovimVersion  = [string] $interrupted.Manifest.previousNeovimVersion
        Items                  = $items
        NeovimAction           = 'None'
        InstalledNeovimVersion = $null
    }
}

function Get-RecoveredItemPath {
    <#
    .SYNOPSIS
        Returns where the content that a backup item will have after the recovery is now: in the interrupted run's
        backup, or in the live location if the recovery does not touch it. Returns nothing if the item will not exist.

    .PARAMETER Item
        A backup item (Get-NeovimPath).

    .PARAMETER Recovery
        The recovery (Get-InterruptedRunRecovery), or empty if there is none.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [pscustomobject] $Item,
        [AllowNull()] [pscustomobject] $Recovery
    )

    $planned = $null
    if ($Recovery) {
        $planned = $Recovery.Items | Where-Object { $_.Path -eq $Item.Path } | Select-Object -First 1
    }
    if (-not $planned -or $planned.Action -eq 'Leave') {
        return $Item.Path
    }
    if ($planned.Action -eq 'Restore') {
        return (Join-Path $Recovery.BackupPath $planned.BackupPath)
    }
}

# --- Deployment -----------------------------------------------------------------------------------------------------
# Step 6 (PHASE-04-configuration.md, "Step 6 - Deployment").

function Install-NeovimConfiguration {
    <#
    .SYNOPSIS
        Copies the release configuration into the configuration folder byte for byte, then verifies it by SHA-256
        (FR-30). Returns Path, Status (Deployed, or WouldDeploy with -WhatIf), and Files (the number copied).

    .DESCRIPTION
        The folder must be new or empty: step 5 has moved any existing configuration into a backup, so anything in it
        is an error and nothing is written. With -WhatIf the folder is not checked, because the backup that would empty
        it did not happen either. Files are copied with [IO.File]::Copy, never re-encoded, and never
        overwrite a file. Empty folders in the release are not copied.

    .PARAMETER ConfigPath
        The configuration folder, stdpath('config') (Get-NeovimPath).

    .PARAMETER SourcePath
        The release configuration. Default: the config folder next to this module.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $ConfigPath,
        [string] $SourcePath = (Join-Path $PSScriptRoot 'config')
    )

    $files = @(Get-FileHashList -Path $SourcePath -SizeOnly)
    $result = [pscustomobject] @{
        Path   = $ConfigPath
        Status = 'WouldDeploy'
        Files  = $files.Count
    }
    # Reported before the emptiness check: in a -WhatIf run the backup that would empty the folder did not happen.
    if (-not $PSCmdlet.ShouldProcess($ConfigPath, "Copy the release configuration ($($files.Count) files)")) {
        return $result
    }
    if (Test-Path -LiteralPath $ConfigPath) {
        if (-not (Test-Path -LiteralPath $ConfigPath -PathType Container) -or
            @(Get-ChildItem -LiteralPath $ConfigPath -Force).Count -gt 0) {
            throw "Cannot deploy the configuration: $ConfigPath is not empty. Nothing was written."
        }
    }

    $sourceRoot = [System.IO.Path]::GetFullPath($SourcePath).TrimEnd('\')
    foreach ($file in $files) {
        $destination = Join-Path $ConfigPath $file.RelativePath
        [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
        [System.IO.File]::Copy((Join-Path $sourceRoot $file.RelativePath), $destination, $false)
    }
    if (-not (Test-ConfigurationCurrent -ConfigPath $ConfigPath -SourcePath $SourcePath)) {
        throw "The deployed configuration in $ConfigPath does not match the release."
    }
    $result.Status = 'Deployed'
    return $result
}

# --- Plugins and tools ----------------------------------------------------------------------------------------------
# Step 7 (PHASE-05-plugins.md, "Step 7"). Each function checks what is there first, installs only what is missing or
# wrong, and verifies the result. The caller has made sure that Neovim is closed (FR-34).

# blink.cmp's prebuilt matcher, below stdpath('data').
$script:MatcherFolder = 'lazy\blink.cmp\target\release'

# Waits until blink.cmp has chosen its matcher, which includes downloading it. blink.cmp defines its highlight groups
# only after that. Its setup first loads the download module: when that has not happened within 5 seconds, a startup
# error has stopped the setup, and there is nothing to wait for.
$script:MatcherWaitCommand = '+lua ' +
    "if vim.wait(5000, function() return package.loaded['blink.cmp.fuzzy.download'] ~= nil end, 50) then " +
    "vim.wait({0}, function() return vim.fn.hlexists('BlinkCmpMenu') == 1 end, 50) end"

function Invoke-NeovimInstall {
    <#
    .SYNOPSIS
        Runs headless Neovim as the installer: with NVIM_BOOTSTRAP_INSTALL set, which the configuration needs before it
        downloads anything (lua/config/lazy.lua). Returns the result of Invoke-NeovimHeadless.

    .PARAMETER ArgumentList
        The arguments passed to nvim.exe after --headless.

    .PARAMETER TimeoutSeconds
        How long Neovim may run before the call fails.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string[]] $ArgumentList,
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $TimeoutSeconds
    )

    $original = $env:NVIM_BOOTSTRAP_INSTALL
    $env:NVIM_BOOTSTRAP_INSTALL = '1'
    try {
        Invoke-NeovimHeadless -ArgumentList $ArgumentList -TimeoutSeconds $TimeoutSeconds
    }
    finally {
        $env:NVIM_BOOTSTRAP_INSTALL = $original
    }
}

function Get-NeovimReport {
    <#
    .SYNOPSIS
        Returns the first lines of Neovim's error output as a sentence to add to an error message, or an empty string.

    .PARAMETER Run
        The result of Invoke-NeovimInstall.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [pscustomobject] $Run
    )

    $text = @($Run.ErrorOutput | Where-Object { $_ -match '\S' } | Select-Object -First 5) -join ' / '
    if ($text) { return " Neovim reported: $text" }
    return ''
}

function Get-PluginLock {
    <#
    .SYNOPSIS
        Returns the Name and locked Commit of every plugin in a lazy-lock.json file. Reads only.

    .PARAMETER Path
        The lockfile.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $lock = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($Path))
    foreach ($entry in $lock.PSObject.Properties) {
        $commit = $entry.Value.PSObject.Properties['commit']
        if (-not $commit -or [string] $commit.Value -notmatch '^[0-9a-f]{40}$') {
            throw "$Path has no commit for $($entry.Name)."
        }
        [pscustomobject] @{ Name = $entry.Name; Commit = $commit.Value }
    }
}

function Get-PluginCommit {
    <#
    .SYNOPSIS
        Returns the commit a plugin folder is at, or nothing if the plugin is missing or incomplete. Reads only.

    .DESCRIPTION
        lazy.nvim keeps a file named <plugin>.cloning next to the folder while it clones, so a folder with that file
        is an interrupted clone, which lazy.nvim clones again. A folder that is not a Git clone did not come from
        lazy.nvim, which cannot restore it either: that is an error, and the folder is left alone.

    .PARAMETER Path
        The plugin's folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path) -or (Test-Path -LiteralPath "$Path.cloning")) {
        return
    }
    $gitFolder = Join-Path $Path '.git'
    if (-not (Test-Path -LiteralPath $gitFolder)) {
        throw "$Path is not a Git clone, so the plugin cannot be installed there. Move it to another place and run again."
    }
    # --git-dir: without it, Git would look for a repository in the parent folders.
    $result = Invoke-ExternalProgram -FilePath 'git.exe' -TimeoutSeconds 60 -ArgumentList '--git-dir', $gitFolder,
        'rev-parse', '--verify', 'HEAD'
    if ($result.ExitCode -eq 0) {
        return ([string] @($result.Output)[0]).Trim()
    }
}

function Get-OutdatedPlugin {
    <#
    .SYNOPSIS
        Returns the plugins that are not at their locked commit: Name, Commit (locked), and Found (empty if missing).
        Reads only.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).

    .PARAMETER Lock
        The locked plugins (Get-PluginLock).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $DataPath,
        [Parameter(Mandatory)] [object[]] $Lock
    )

    foreach ($plugin in $Lock) {
        $found = Get-PluginCommit -Path (Join-Path $DataPath "lazy\$($plugin.Name)")
        if ($found -ne $plugin.Commit) {
            [pscustomobject] @{ Name = $plugin.Name; Commit = $plugin.Commit; Found = $found }
        }
    }
}

function Test-CompletionMatcher {
    <#
    .SYNOPSIS
        Returns $true when blink.cmp's prebuilt matcher is completely downloaded and matches its checksum. Reads only.

    .DESCRIPTION
        blink.cmp writes the version v0.0.0 before a download and the real version after it.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $DataPath
    )

    $folder = Join-Path $DataPath $script:MatcherFolder
    $library = Join-Path $folder 'libblink_cmp_fuzzy.dll'
    $versionPath = Join-Path $folder 'version'
    foreach ($path in $library, "$library.sha256", $versionPath) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            return $false
        }
    }
    if ([System.IO.File]::ReadAllText($versionPath).Trim() -eq 'v0.0.0') {
        return $false
    }
    $expected = ([System.IO.File]::ReadAllText("$library.sha256").Trim() -split '\s+')[0]
    return ((Get-FileHash -LiteralPath $library -Algorithm SHA256).Hash -eq $expected)
}

function Invoke-PluginRestore {
    <#
    .SYNOPSIS
        Installs every plugin at its locked commit with lazy.nvim, downloads blink.cmp's prebuilt matcher, and verifies
        both (FR-40, FR-41). Returns Status (Unchanged, Restored, or WouldRestore with -WhatIf) and Plugins (the names
        that were missing or at another commit).

    .DESCRIPTION
        Only `Lazy! restore` is run (ADR-008), and only for the plugins that need it. When it starts with
        NVIM_BOOTSTRAP_INSTALL set, lazy.nvim first installs missing plugins at their locked commits, because restore
        itself skips a plugin that is not installed.

        lazy.nvim rewrites lazy-lock.json with the commits it finds, so the file is put back after every start. When a
        plugin is missing and another is at the wrong commit, lazy.nvim records the wrong commit before it restores,
        and leaves that plugin where it is; a second start with the original file corrects it.

    .PARAMETER ConfigPath
        The deployed configuration folder, stdpath('config') (Get-NeovimPath).

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).

    .PARAMETER LockPath
        The release lockfile. Default: config\lazy-lock.json next to this module.

    .PARAMETER TimeoutSeconds
        How long each Neovim start may take.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $ConfigPath,
        [Parameter(Mandatory)] [string] $DataPath,
        [string] $LockPath = (Join-Path $PSScriptRoot 'config\lazy-lock.json'),
        [ValidateRange(10, 86400)] [int] $TimeoutSeconds = 900
    )

    $lock = @(Get-PluginLock -Path $LockPath)
    $outdated = @(Get-OutdatedPlugin -DataPath $DataPath -Lock $lock)
    $result = [pscustomobject] @{
        Status  = 'Unchanged'
        Plugins = @($outdated | ForEach-Object { $_.Name })
    }
    if ($outdated.Count -eq 0 -and (Test-CompletionMatcher -DataPath $DataPath)) {
        return $result
    }
    $target = if ($outdated.Count -gt 0) { $result.Plugins -join ', ' } else { "blink.cmp's prebuilt matcher" }
    if (-not $PSCmdlet.ShouldProcess($target, 'Install at the locked version')) {
        $result.Status = 'WouldRestore'
        return $result
    }

    $liveLockPath = Join-Path $ConfigPath 'lazy-lock.json'
    $liveLock = [System.IO.File]::ReadAllBytes($liveLockPath)
    try {
        for ($pass = 1; $pass -le 2 -and $outdated.Count -gt 0; $pass++) {
            Write-BootstrapMessage "Installing $($outdated.Count) plugin(s). This can take a few minutes."
            $names = @($outdated | ForEach-Object { $_.Name }) -join ' '
            $run = Invoke-NeovimInstall -ArgumentList "+Lazy! restore $names", '+qa!' -TimeoutSeconds $TimeoutSeconds
            [System.IO.File]::WriteAllBytes($liveLockPath, $liveLock)
            $outdated = @(Get-OutdatedPlugin -DataPath $DataPath -Lock $lock)
        }
        if ($outdated.Count -gt 0) {
            $problems = foreach ($plugin in $outdated) {
                $found = if ($plugin.Found) { "found $($plugin.Found)" } else { 'missing' }
                "$($plugin.Name) ($found, locked $($plugin.Commit))"
            }
            throw "Plugins are not at their locked commits: $($problems -join '; ').$(Get-NeovimReport -Run $run)"
        }

        if (-not (Test-CompletionMatcher -DataPath $DataPath)) {
            Write-BootstrapMessage "Downloading blink.cmp's prebuilt matcher."
            # Both waits together end 5 seconds before the limit of the wrapper, so that the message below is shown.
            $wait = $script:MatcherWaitCommand -f (($TimeoutSeconds - 10) * 1000)
            $run = Invoke-NeovimInstall -ArgumentList $wait, '+qa!' -TimeoutSeconds $TimeoutSeconds
            if (-not (Test-CompletionMatcher -DataPath $DataPath)) {
                throw "The prebuilt matcher of blink.cmp was not downloaded.$(Get-NeovimReport -Run $run)"
            }
        }
    }
    finally {
        [System.IO.File]::WriteAllBytes($liveLockPath, $liveLock)
    }
    $result.Status = 'Restored'
    return $result
}

function Get-MasonPin {
    <#
    .SYNOPSIS
        Returns the pinned Mason registry (Repository, Version) and Tools (Name, Version) from pins.lua. Reads only.

    .DESCRIPTION
        Reads the file line by line, without running Lua, in the format that validation enforces.

    .PARAMETER Path
        The pins.lua file.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $registry = $null
    $tools = New-Object System.Collections.Generic.List[object]
    $inTools = $false
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($inTools) {
            if ($line -cmatch "^    \['([^']+)'\] = '([^']+)',$") {
                $tools.Add([pscustomobject] @{ Name = $Matches[1]; Version = $Matches[2] })
            }
            elseif ($line -ceq '  },') {
                $inTools = $false
            }
            elseif ($line -match '\S') {
                throw "$Path has a Mason tool in an unknown format: $($line.Trim())"
            }
        }
        elseif ($line -cmatch "^  mason_registry = 'github:([^'@]+)@([^']+)',$") {
            $registry = [pscustomobject] @{ Repository = $Matches[1]; Version = $Matches[2] }
        }
        elseif ($line -ceq '  mason_tools = {') {
            $inTools = $true
        }
    }
    if (-not $registry -or $tools.Count -eq 0) {
        throw "$Path does not list a Mason registry and Mason tools (pins.lua)."
    }
    [pscustomobject] @{ Registry = $registry; Tools = $tools.ToArray() }
}

function Read-MasonFile {
    <#
    .SYNOPSIS
        Returns the contents of one of Mason's JSON files, or nothing if it is missing or damaged. Reads only.

    .DESCRIPTION
        A damaged file counts as missing: a stopped install can leave one, and installing again replaces it.

    .PARAMETER Path
        The JSON file.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return
    }
    $text = [System.IO.File]::ReadAllText($Path)
    try {
        ConvertFrom-Json -InputObject $text
    }
    catch [System.ArgumentException] {
        Write-Verbose "$Path is damaged: $($_.Exception.Message)"
    }
}

function Test-MasonRegistry {
    <#
    .SYNOPSIS
        Returns $true when the pinned registry is downloaded. Reads only.

    .PARAMETER MasonPath
        Mason's folder, stdpath('data')\mason.

    .PARAMETER Registry
        The pinned registry (Get-MasonPin).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $MasonPath,
        [Parameter(Mandatory)] [pscustomobject] $Registry
    )

    $folder = Join-Path $MasonPath "registries\github\$($Registry.Repository.Replace('/', '\'))"
    if (-not (Test-Path -LiteralPath (Join-Path $folder 'registry.json') -PathType Leaf)) {
        return $false
    }
    # Mason writes info.json last.
    $info = Read-MasonFile -Path (Join-Path $folder 'info.json')
    return [bool] ($info -and $info.PSObject.Properties['version'] -and $info.version -ceq $Registry.Version)
}

function Get-OutdatedMasonTool {
    <#
    .SYNOPSIS
        Returns the tools that are not installed at their pinned version: Name, Version (pinned), and Found (empty if
        missing or incomplete). Reads only.

    .DESCRIPTION
        Mason writes a tool's receipt as the last step of its install, so a tool without one is incomplete. The receipt
        has the installed version after the last @ of its source ID, such as pkg:npm/prettier@3.10.1.

    .PARAMETER MasonPath
        Mason's folder, stdpath('data')\mason.

    .PARAMETER Tool
        The pinned tools (Get-MasonPin).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $MasonPath,
        [Parameter(Mandatory)] [object[]] $Tool
    )

    foreach ($item in $Tool) {
        $found = $null
        $receipt = Read-MasonFile -Path (Join-Path $MasonPath "packages\$($item.Name)\mason-receipt.json")
        if ($receipt -and $receipt.PSObject.Properties['source'] -and $receipt.source.PSObject.Properties['id'] -and
            $receipt.source.id -match '@([^@?#]+)(?:[?#].*)?$') {
            $found = [uri]::UnescapeDataString($Matches[1])
        }
        if ($found -cne $item.Version) {
            [pscustomobject] @{ Name = $item.Name; Version = $item.Version; Found = $found }
        }
    }
}

function Install-MasonTools {
    <#
    .SYNOPSIS
        Downloads the pinned Mason registry, installs every Mason tool at its pinned version, and verifies both (FR-20,
        ADR-009). Returns Status (Unchanged, Installed, or WouldInstall with -WhatIf) and Tools (the names that were
        missing or at another version).

    .DESCRIPTION
        Installs only the tools that need it. The configuration turns off Mason's own registry refresh, so the registry
        is downloaded with MasonUpdate, which gets the pinned version.

        --force replaces what a stopped install leaves behind: a lock file and command links, which make Mason refuse
        the tool. It is safe because no other Neovim is running (FR-34). It also skips Mason's check that the version
        exists; a version that does not exist then fails to download. --quiet leaves only the reason for a failure in
        the output.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).

    .PARAMETER PinPath
        The release's pins. Default: config\lua\config\pins.lua next to this module.

    .PARAMETER TimeoutSeconds
        How long Neovim may take.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'The name is given in ARCHITECTURE.md (Components); it installs the whole set of tools.')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $DataPath,
        [string] $PinPath = (Join-Path $PSScriptRoot 'config\lua\config\pins.lua'),
        [ValidateRange(1, 86400)] [int] $TimeoutSeconds = 900
    )

    $pins = Get-MasonPin -Path $PinPath
    $masonPath = Join-Path $DataPath 'mason'
    $outdated = @(Get-OutdatedMasonTool -MasonPath $masonPath -Tool $pins.Tools)
    $result = [pscustomobject] @{
        Status = 'Unchanged'
        Tools  = @($outdated | ForEach-Object { $_.Name })
    }
    if ($outdated.Count -eq 0 -and (Test-MasonRegistry -MasonPath $masonPath -Registry $pins.Registry)) {
        return $result
    }
    $packages = @($outdated | ForEach-Object { "$($_.Name)@$($_.Version)" })
    $target = if ($packages) { $packages -join ', ' } else { "Mason registry $($pins.Registry.Version)" }
    if (-not $PSCmdlet.ShouldProcess($target, 'Install with Mason')) {
        $result.Status = 'WouldInstall'
        return $result
    }

    $arguments = @('+MasonUpdate')
    if ($packages) {
        Write-BootstrapMessage "Installing $($packages.Count) Mason tool(s). This can take a few minutes."
        $arguments += "+MasonInstall --force --quiet $($packages -join ' ')"
    }
    else {
        Write-BootstrapMessage 'Downloading the Mason registry.'
    }
    $run = Invoke-NeovimInstall -ArgumentList ($arguments + '+qa!') -TimeoutSeconds $TimeoutSeconds

    if (-not (Test-MasonRegistry -MasonPath $masonPath -Registry $pins.Registry)) {
        throw "The Mason registry is not at its pinned version $($pins.Registry.Version).$(Get-NeovimReport -Run $run)"
    }
    $outdated = @(Get-OutdatedMasonTool -MasonPath $masonPath -Tool $pins.Tools)
    if ($outdated.Count -gt 0) {
        $problems = foreach ($tool in $outdated) {
            $found = if ($tool.Found) { "found $($tool.Found)" } else { 'missing' }
            "$($tool.Name) ($found, pinned $($tool.Version))"
        }
        throw "Mason tools are not at their pinned versions: $($problems -join '; ').$(Get-NeovimReport -Run $run)"
    }
    $result.Status = 'Installed'
    return $result
}

function Get-TreeSitterParserPin {
    <#
    .SYNOPSIS
        Returns the names of the pinned tree-sitter parsers from pins.lua. Reads only.

    .DESCRIPTION
        Reads the file line by line, without running Lua, in the format that validation enforces.

    .PARAMETER Path
        The pins.lua file.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $names = New-Object System.Collections.Generic.List[string]
    $inParsers = $false
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if (-not $inParsers) {
            $inParsers = $line -ceq '  treesitter_parsers = {'
        }
        elseif ($line -cmatch "^    '([a-z0-9_]+)',$") {
            $names.Add($Matches[1])
        }
        elseif ($line -ceq '  },') {
            $inParsers = $false
        }
        elseif ($line -match '\S') {
            throw "$Path has a tree-sitter parser in an unknown format: $($line.Trim())"
        }
    }
    if ($names.Count -eq 0) {
        throw "$Path does not list tree-sitter parsers (pins.lua)."
    }
    return $names.ToArray()
}

function Get-TreeSitterParserRevision {
    <#
    .SYNOPSIS
        Returns a hashtable with the revision of each named parser, or nothing if nvim-treesitter is not installed.
        Reads only.

    .DESCRIPTION
        The revisions are in the parser list of nvim-treesitter, whose commit is locked, so they are pinned with it
        (PLUGINS.md). The list is read line by line, without running Lua.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).

    .PARAMETER Name
        The parsers.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)] [string] $DataPath,
        [Parameter(Mandatory)] [string[]] $Name
    )

    $path = Join-Path $DataPath 'lazy\nvim-treesitter\lua\nvim-treesitter\parsers.lua'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return
    }
    $revisions = @{}
    $parser = ''
    foreach ($line in [System.IO.File]::ReadAllLines($path)) {
        if ($line -cmatch '^  (\w+) = \{$') {
            $parser = $Matches[1]
        }
        elseif ($line -cmatch "^      revision = '([^']+)',$" -and $parser -cin $Name) {
            $revisions[$parser] = $Matches[1]
        }
    }
    $unknown = @($Name | Where-Object { -not $revisions.ContainsKey($_) })
    if ($unknown) {
        throw "$path has no revision for: $($unknown -join ', ')."
    }
    return $revisions
}

function Test-TreeSitterParser {
    <#
    .SYNOPSIS
        Returns $true when a parser is completely installed at its revision. Reads only.

    .DESCRIPTION
        nvim-treesitter writes the library, then the revision, then the link to the queries, so an interrupted install
        lacks one of them.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).

    .PARAMETER Name
        The parser.

    .PARAMETER Revision
        The revision it must have (Get-TreeSitterParserRevision).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $DataPath,
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Revision
    )

    $site = Join-Path $DataPath 'site'
    $library = Join-Path $site "parser\$Name.so"
    $revisionPath = Join-Path $site "parser-info\$Name.revision"
    foreach ($path in $library, $revisionPath, (Join-Path $site "queries\$Name\highlights.scm")) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            return $false
        }
    }
    return ((Get-Item -LiteralPath $library).Length -gt 0 -and
        [System.IO.File]::ReadAllText($revisionPath).Trim() -ceq $Revision)
}

function Test-SmartAppControl {
    <#
    .SYNOPSIS
        Returns $true when Smart App Control is on. Reads only.

    .DESCRIPTION
        Smart App Control blocks unsigned programs and libraries that it does not trust, which can include a
        tree-sitter parser that was just built (ADR-030). The state is 0 (off), 1 (on), or 2 (evaluation, which blocks
        nothing). It is read from the registry because Get-MpComputerStatus needs a running Microsoft Defender.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy'
    if (-not (Test-Path -LiteralPath $key)) {
        return $false
    }
    $state = (Get-ItemProperty -LiteralPath $key).PSObject.Properties['VerifiedAndReputablePolicyState']
    return [bool] ($state -and $state.Value -eq 1)
}

function Get-BlockedParser {
    <#
    .SYNOPSIS
        Returns the parsers that were built but that Windows did not allow tree-sitter-cli to load. Reads only.

    .DESCRIPTION
        tree-sitter-cli loads each library after it builds it. nvim-treesitter starts a parser's error with
        [nvim-treesitter/install/<name>] and the reason is on a later line.

    .PARAMETER Name
        The parsers that are not installed.

    .PARAMETER ErrorOutput
        Neovim's error output.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string[]] $Name,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $ErrorOutput
    )

    $current = ''
    foreach ($line in $ErrorOutput) {
        if ($line -match '^\[nvim-treesitter/install/(\w+)\]') {
            $current = $Matches[1]
        }
        if ($current -cin $Name -and $line -match 'LoadLibraryExW failed') {
            $current
            $current = ''
        }
    }
}

function Get-OutdatedParser {
    <#
    .SYNOPSIS
        Returns the names of the pinned tree-sitter parsers that are missing, incomplete, or at another revision; all of
        them when nvim-treesitter is not installed. Reads only.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).

    .PARAMETER PinPath
        The release's pins. Default: config\lua\config\pins.lua next to this module.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $DataPath,
        [string] $PinPath = (Join-Path $PSScriptRoot 'config\lua\config\pins.lua')
    )

    $names = @(Get-TreeSitterParserPin -Path $PinPath)
    $revisions = Get-TreeSitterParserRevision -DataPath $DataPath -Name $names
    $names | Where-Object {
        -not $revisions -or -not (Test-TreeSitterParser -DataPath $DataPath -Name $_ -Revision $revisions[$_])
    }
}

function Install-TreeSitterParsers {
    <#
    .SYNOPSIS
        Downloads and builds every pinned tree-sitter parser with nvim-treesitter, and verifies each one (FR-50).
        Returns Status (Unchanged, Installed, Incomplete, or WouldInstall with -WhatIf), Parsers (the names that were
        missing, incomplete, or at another revision), and Blocked (the names that Smart App Control blocked).

    .DESCRIPTION
        nvim-treesitter must be installed first (Invoke-PluginRestore). Only the parsers that need it are named, and
        they are installed with force, because nvim-treesitter takes a parser that has only a library or only queries
        for installed. nvim-treesitter adds the parsers that a named one requires, such as hcl for terraform.

        tree-sitter-cli does not find Zig by itself, so CC names zig-cc.cmd for this one start (ADR-014;
        COMPATIBILITY.md, known issue 6). The user's own CC is put back afterwards.

        XDG_CACHE_HOME names a new, empty folder for the same start. nvim-treesitter always builds a parser in the same
        folder of Neovim's cache, and cannot replace it when an earlier build left files there whose paths pass 260
        characters (COMPATIBILITY.md, known issue 8). The new folder is not deleted afterwards (ADR-028).

        A parser that Smart App Control blocks is not a failure (FR-50, ADR-030): it is reported with a warning, the
        status is Incomplete, and the next run tries it again. Every other missing parser is a failure.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).

    .PARAMETER PinPath
        The release's pins. Default: config\lua\config\pins.lua next to this module.

    .PARAMETER TimeoutSeconds
        How long Neovim may take.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'The name is given in ARCHITECTURE.md (Components); it installs the whole set of parsers.')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $DataPath,
        [string] $PinPath = (Join-Path $PSScriptRoot 'config\lua\config\pins.lua'),
        [ValidateRange(10, 86400)] [int] $TimeoutSeconds = 900
    )

    $outdated = @(Get-OutdatedParser -DataPath $DataPath -PinPath $PinPath)
    $result = [pscustomobject] @{ Status = 'Unchanged'; Parsers = $outdated; Blocked = @() }
    if ($outdated.Count -eq 0) {
        return $result
    }
    if (-not $PSCmdlet.ShouldProcess($outdated -join ', ', 'Build tree-sitter parser')) {
        $result.Status = 'WouldInstall'
        return $result
    }
    if (-not (Get-TreeSitterParserRevision -DataPath $DataPath -Name $outdated)) {
        throw "nvim-treesitter is not installed in $DataPath, so no tree-sitter parser can be built."
    }

    Write-BootstrapMessage "Building $($outdated.Count) tree-sitter parser(s). This can take a few minutes."
    # Neovim's own time limit is a little shorter than the wrapper's, so that Neovim can report what happened.
    $command = "+lua require('nvim-treesitter').install({{ '{0}' }}, {{ force = true }}):wait({1})" -f
        ($outdated -join "', '"), (($TimeoutSeconds - 5) * 1000)
    $originalCompiler = $env:CC
    $originalCache = $env:XDG_CACHE_HOME
    $cacheRoot = if ($originalCache) { $originalCache } else { [System.IO.Path]::GetTempPath() }
    # The name is short because a longer one makes more of the parsers' files pass 260 characters.
    do {
        $cache = Join-Path $cacheRoot ('nvb-{0:x4}' -f (Get-Random -Maximum 0x10000))
    } while (Test-Path -LiteralPath $cache)
    New-Item -ItemType Directory -Path $cache | Out-Null
    $env:CC = Join-Path $PSScriptRoot 'zig-cc.cmd'
    $env:XDG_CACHE_HOME = $cache
    try {
        $run = Invoke-NeovimInstall -ArgumentList $command, '+qa!' -TimeoutSeconds $TimeoutSeconds
    }
    finally {
        $env:CC = $originalCompiler
        $env:XDG_CACHE_HOME = $originalCache
    }

    $outdated = @(Get-OutdatedParser -DataPath $DataPath -PinPath $PinPath)
    if ($outdated.Count -gt 0 -and (Test-SmartAppControl)) {
        $result.Blocked = @(Get-BlockedParser -Name $outdated -ErrorOutput @($run.ErrorOutput))
        $outdated = @($outdated | Where-Object { $_ -cnotin $result.Blocked })
    }
    if ($outdated.Count -gt 0) {
        # nvim-treesitter also writes its progress to the error output, which would hide the reason.
        $run.ErrorOutput = @($run.ErrorOutput | Where-Object { $_ -notmatch '^\[nvim-treesitter[^\]]*\]: ' })
        throw "Tree-sitter parsers are not installed: $($outdated -join ', ').$(Get-NeovimReport -Run $run)"
    }
    if ($result.Blocked.Count -gt 0) {
        Write-Warning ("Smart App Control blocked these tree-sitter parsers: $($result.Blocked -join ', '). Their files " +
            'keep the standard highlighting of Neovim. Run the bootstrapper again to retry.')
        $result.Status = 'Incomplete'
        return $result
    }
    $result.Status = 'Installed'
    return $result
}

function Test-PluginDataCurrent {
    <#
    .SYNOPSIS
        Returns $true when every plugin, blink.cmp's matcher, the Mason registry and tools, and every parser are installed
        at their pinned versions, so that step 7 has nothing to do. Reads only.

    .PARAMETER DataPath
        Neovim's data folder, stdpath('data') (Get-NeovimPath).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $DataPath
    )

    $configSource = Join-Path $PSScriptRoot 'config'
    $lock = @(Get-PluginLock -Path (Join-Path $configSource 'lazy-lock.json'))
    if (@(Get-OutdatedPlugin -DataPath $DataPath -Lock $lock).Count -gt 0 -or
        -not (Test-CompletionMatcher -DataPath $DataPath)) {
        return $false
    }
    $pins = Get-MasonPin -Path (Join-Path $configSource 'lua\config\pins.lua')
    $masonPath = Join-Path $DataPath 'mason'
    if (@(Get-OutdatedMasonTool -MasonPath $masonPath -Tool $pins.Tools).Count -gt 0 -or
        -not (Test-MasonRegistry -MasonPath $masonPath -Registry $pins.Registry)) {
        return $false
    }
    return (@(Get-OutdatedParser -DataPath $DataPath).Count -eq 0)
}

function Get-PluginDataSummary {
    <#
    .SYNOPSIS
        Returns the summary lines for one part of step 7, each as a label and a text.

    .PARAMETER Status
        The Status that the installing function returned.

    .PARAMETER Kind
        What was installed, such as plugins.

    .PARAMETER Name
        The names that were installed.

    .PARAMETER Blocked
        The names that Smart App Control blocked.

    .PARAMETER Otherwise
        What was installed when there are no names.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Status,
        [Parameter(Mandatory)] [string] $Kind,
        [AllowEmptyCollection()] [string[]] $Name = @(),
        [AllowEmptyCollection()] [string[]] $Blocked = @(),
        [string] $Otherwise = ''
    )

    if ($Status -eq 'Unchanged') {
        return [pscustomobject] @{ Label = 'unchanged'; Text = $Kind }
    }
    $label = if ($Status -like 'Would*') { 'would install' } else { 'installed' }
    $done = @($Name | Where-Object { $_ -cnotin $Blocked }) -join ', '
    if (-not $done) { $done = $Otherwise }
    if ($done) {
        [pscustomobject] @{ Label = $label; Text = "${Kind}: $done" }
    }
    if ($Blocked.Count -gt 0) {
        [pscustomobject] @{
            Label = 'blocked'
            Text  = "${Kind}: $($Blocked -join ', ') (by Smart App Control; the next run tries again)"
        }
    }
}

# --- Verification ---------------------------------------------------------------------------------------------------
# Step 8 (ARCHITECTURE.md, Execution flow).

function Test-NeovimSetup {
    <#
    .SYNOPSIS
        Starts headless Neovim with the deployed configuration and checks that it reports nothing. Installs nothing and
        changes no configuration or plugin file.

    .DESCRIPTION
        Returns Verified ($true when nothing was reported) and Problems (the lines that Neovim reported). A start that
        fails or takes too long is a terminating error.

        Neovim is started as the user starts it, without NVIM_BOOTSTRAP_INSTALL. The release configuration shows no
        message on a clean start, so every message counts: headless Neovim writes errors, deprecation warnings, and
        the message about missing plugins to its error output, and exits with 0 after most of them.

        Neovim stays open for a second after startup, so that errors in work scheduled for later are reported too.

    .PARAMETER TimeoutSeconds
        How long Neovim may take.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [ValidateRange(10, 86400)] [int] $TimeoutSeconds = 120
    )

    # A command given with + runs before startup has finished, so it only arranges the exit.
    $exitCommand = "+autocmd VimEnter * ++once lua vim.defer_fn(function() vim.cmd('qa!') end, 1000)"
    $original = $env:NVIM_BOOTSTRAP_INSTALL
    $env:NVIM_BOOTSTRAP_INSTALL = $null
    try {
        # -i NONE: neither read nor write the user's history file (ShaDa).
        $run = Invoke-NeovimHeadless -ArgumentList '-i', 'NONE', $exitCommand -TimeoutSeconds $TimeoutSeconds
    }
    finally {
        $env:NVIM_BOOTSTRAP_INSTALL = $original
    }

    $problems = @($run.ErrorOutput | Where-Object { $_ -match '\S' })
    [pscustomobject] @{
        Verified = ($problems.Count -eq 0)
        Problems = $problems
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
        (-WhatIf). The orchestrator lists installed dependencies in its summary (ADR-028).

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

function Install-OlderNeovim {
    <#
    .SYNOPSIS
        Installs a Neovim version that is older than the installed one, and refreshes the session PATH. Returns $true
        if the newer version had to be uninstalled first.

    .DESCRIPTION
        WinGet refuses to install an older version over a newer one (ROLLBACK.md, "Observed behavior: Neovim
        downgrade"). The newer Neovim is then uninstalled and the older one installed. This is the only place that
        uninstalls Neovim (ADR-036). Nothing is uninstalled when the install fails for another reason (such as a failed
        download), or when the installed Neovim is not the newer one.

        The caller has the approval (FR-12) or is rolling back (FR-61), has made sure that Neovim is closed (FR-34), and
        has checked that WinGet offers the version.

        When the install fails after the uninstall, the exception's Data holds NeovimMissing ($true).

    .PARAMETER WinGetId
        The Neovim package ID from the release manifest.

    .PARAMETER Version
        The version to install.

    .PARAMETER Current
        The installed version, or empty if there is none any more.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Its callers ask ShouldProcess.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $WinGetId,
        [Parameter(Mandatory)] [string] $Version,
        [AllowNull()] [version] $Current
    )

    $target = ConvertTo-ComparableVersion ([version] $Version)
    $uninstalled = $false
    try {
        Invoke-WinGet -Command install -Id $WinGetId -Version $Version -Confirm:$false | Out-Null
    }
    catch {
        $refused = $script:WinGetRefusedExitCode.ContainsKey([int] $_.Exception.Data['ExitCode'])
        if (-not $refused -or ($Current -and (ConvertTo-ComparableVersion $Current) -lt $target)) {
            throw "$($_.Exception.Message) Nothing was uninstalled."
        }
        Write-Verbose "WinGet refused to install Neovim $Version over ${Current}: $($_.Exception.Message)"
    }
    Update-SessionPath -Confirm:$false
    $after = Get-InstalledNeovimVersion -WinGetId $WinGetId

    # Refused, or reported as already installed, with the newer version still there.
    if (-not $after -or (ConvertTo-ComparableVersion $after) -gt $target) {
        if ($after) {
            Invoke-WinGet -Command uninstall -Id $WinGetId -Confirm:$false | Out-Null
            $uninstalled = $true
        }
        try {
            Invoke-WinGet -Command install -Id $WinGetId -Version $Version -Confirm:$false | Out-Null
        }
        catch {
            $exception = New-Object System.InvalidOperationException (
                "$($_.Exception.Message) Neovim is now not installed."), $_.Exception
            $exception.Data['NeovimMissing'] = $true
            throw $exception
        }
        Update-SessionPath -Confirm:$false
    }
    return $uninstalled
}

function Install-Neovim {
    <#
    .SYNOPSIS
        Installs the pinned Neovim with WinGet when it is absent or older, or newer with approval (FR-10 to FR-12),
        and returns what was done.

    .DESCRIPTION
        Same version: changes nothing. Newer: installs the pinned (older) version only with -AllowDowngrade, which the
        orchestrator passes after the approval in step 0; otherwise fails without changing anything. When WinGet refuses
        that, the newer version is uninstalled first (Install-OlderNeovim, ADR-036). After an install, refreshes the
        session PATH and requires Neovim to report the pinned version.

        Returns Name, WinGetId, PreviousVersion (for rollback, FR-61), Version, Uninstalled ($true if the newer Neovim
        was uninstalled first), and Action: Installed, Unchanged, or WouldInstall (-WhatIf).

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
        Uninstalled     = $false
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
    $downgrade = $current -and $current -gt $pinned
    $action = 'Install with WinGet'
    if ($downgrade) {
        $action += '; if it refuses to replace the newer version, uninstall that version first'
    }
    if (-not $PSCmdlet.ShouldProcess($description, $action)) {
        $result.Action = 'WouldInstall'
        return $result
    }
    if ($downgrade) {
        # Step 0 checked this too, but minutes may have passed, and the newer version may be uninstalled next.
        if (@(Get-UnofferedPackage -Package @{ WinGetId = $WinGetId; Version = $Version }).Count -gt 0) {
            throw "WinGet no longer offers $WinGetId $Version. Neovim $current was not changed."
        }
        $result.Uninstalled = Install-OlderNeovim -WinGetId $WinGetId -Version $Version -Current $current
    }
    else {
        Invoke-WinGet -Command install -Id $WinGetId -Version $Version -Confirm:$false | Out-Null
        Update-SessionPath -Confirm:$false
    }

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

function Restore-NeovimVersion {
    <#
    .SYNOPSIS
        Reinstalls the Neovim version that was installed before a failed run (ROLLBACK.md, "How restore works", step 4;
        FR-61).

    .DESCRIPTION
        Installs the previous version over the current one. If WinGet or the installer refuses because the current
        Neovim is newer, uninstalls it and installs the previous version (Install-OlderNeovim, ADR-036). Nothing is uninstalled when WinGet no longer offers the previous version, when the install
        fails for another reason (such as a failed download), or when the current Neovim is not the newer one.

        The caller has made sure that Neovim is closed (FR-34, ADR-025).

        Returns Name, WinGetId, Version (the previous version), ReplacedVersion (what was installed before this call),
        Uninstalled ($true if Neovim had to be uninstalled first), and Action: Restored, Unchanged (the previous version
        is already installed), LeftInPlace (no Neovim was installed before the run), or WouldRestore (-WhatIf).

    .PARAMETER WinGetId
        The Neovim package ID from the release manifest.

    .PARAMETER PreviousVersion
        The version found before the run (previousNeovimVersion), or empty if none was installed.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $WinGetId,
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyString()] [string] $PreviousVersion
    )

    $result = [pscustomobject] @{
        Name            = 'Neovim'
        WinGetId        = $WinGetId
        Version         = $null
        ReplacedVersion = $null
        Uninstalled     = $false
        Action          = 'LeftInPlace'
    }
    if (-not $PreviousVersion) {
        return $result
    }

    $previous = [version] $PreviousVersion
    $target = ConvertTo-ComparableVersion $previous
    $current = Get-InstalledNeovimVersion -WinGetId $WinGetId
    $result.Version = $previous
    $result.ReplacedVersion = $current
    if ($current -and (ConvertTo-ComparableVersion $current) -eq $target) {
        $result.Action = 'Unchanged'
        return $result
    }
    if (@(Get-UnofferedPackage -Package @{ WinGetId = $WinGetId; Version = $PreviousVersion }).Count -gt 0) {
        throw ("Cannot restore Neovim ${previous}: WinGet no longer offers $WinGetId $previous. Nothing was installed " +
            'or uninstalled.')
    }
    $action = 'Install with WinGet; if it refuses to replace a newer version, uninstall that version first'
    if (-not $PSCmdlet.ShouldProcess("Neovim $previous ($WinGetId)", $action)) {
        $result.Action = 'WouldRestore'
        return $result
    }

    try {
        $result.Uninstalled = Install-OlderNeovim -WinGetId $WinGetId -Version $PreviousVersion -Current $current
    }
    catch {
        $message = "Cannot restore Neovim ${previous}: $($_.Exception.Message)"
        if ($_.Exception.Data['NeovimMissing']) {
            $message += (" To install it: winget install --id $WinGetId --exact --version $PreviousVersion " +
                '--source winget --scope machine')
        }
        throw $message
    }
    $after = Get-InstalledNeovimVersion -WinGetId $WinGetId
    if (-not $after) {
        throw "Neovim $previous was installed by WinGet but was not found afterwards."
    }
    if ((ConvertTo-ComparableVersion $after) -ne $target) {
        throw "Neovim was reinstalled, but it reports $after instead of $previous."
    }
    $result.Action = 'Restored'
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

# --- Neovim running (FR-34) -----------------------------------------------------------------------------------------
# Nothing is written while Neovim is open. Step 0 stops (exit 3); the recheck before the first write waits for the
# user to close it, or fails when it cannot ask (ADR-025).

function Test-NeovimRunning {
    <#
    .SYNOPSIS
        Returns $true when any Neovim (nvim.exe) process is running (FR-34). Changes nothing.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # No such process is the normal answer, not an error.
    $processes = @(Get-Process -Name 'nvim' -ErrorAction SilentlyContinue)
    return ($processes.Count -gt 0)
}

function Confirm-NeovimClosed {
    <#
    .SYNOPSIS
        Asks the user to close Neovim and returns $true when they choose to continue, $false when they cancel. In a
        session that cannot answer a prompt, returns $false without asking.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidShouldContinueWithoutForce', '',
        Justification = 'ADR-025: -Force never waits for Neovim to close; Wait-NeovimClosed fails instead of asking.')]
    [OutputType([bool])]
    param()

    if (-not (Test-InteractiveSession)) {
        return $false
    }
    return $PSCmdlet.ShouldContinue(('Neovim is running. Close every Neovim window, then choose Yes to continue, ' +
        'or No to stop.'), 'Close Neovim')
}

function Wait-NeovimClosed {
    <#
    .SYNOPSIS
        The FR-34 recheck before the first write to the configuration or data folders: returns once Neovim is not
        running, and fails if it cannot wait (ADR-025).

    .DESCRIPTION
        Neovim not running: returns at once. Running in an interactive run: asks the user to close it, checks again,
        and repeats until it is closed. Fails when the user cancels, in a non-interactive session, or with -Force,
        which never waits.

    .PARAMETER Force
        The run is unattended (-Force): fail instead of asking.
    #>
    [CmdletBinding()]
    param(
        [switch] $Force
    )

    while (Test-NeovimRunning) {
        if ($Force -or -not (Test-InteractiveSession)) {
            throw 'Neovim is running. Close every Neovim window, then run the bootstrapper again.'
        }
        if (-not (Confirm-NeovimClosed)) {
            throw 'Neovim is still running, and waiting for it to close was cancelled.'
        }
    }
}

# --- Orchestration --------------------------------------------------------------------------------------------------
# Steps 0-3 of the execution flow (ARCHITECTURE.md, "Execution flow" and "Exit codes"). Later phases add steps 4-8.

function Write-BootstrapMessage {
    <#
    .SYNOPSIS
        Shows a message on the console. It goes to the information stream, so it is never mixed into the output.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Message
    )

    Write-Information -MessageData $Message -InformationAction Continue
}

function Test-InteractiveSession {
    <#
    .SYNOPSIS
        Returns $true when a prompt can be answered: the session is interactive and was not started with
        -NonInteractive.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not [Environment]::UserInteractive) {
        return $false
    }
    foreach ($argument in [Environment]::GetCommandLineArgs()) {
        if ($argument -like '-noni*') {
            return $false
        }
    }
    return $true
}

function Confirm-NeovimDowngrade {
    <#
    .SYNOPSIS
        Asks whether to install the release's older Neovim over the newer one installed (FR-12). Returns $true only
        when the user agrees.

    .DESCRIPTION
        Always asks, even with -Force: -Force never approves a downgrade (ARCHITECTURE.md, "-WhatIf, approval, and
        -Force"). In a session that cannot answer a prompt, returns $false without asking.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidShouldContinueWithoutForce', '',
        Justification = 'FR-12: -Force must never approve a Neovim downgrade; -AllowNeovimDowngrade is the bypass.')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [version] $InstalledVersion,
        [Parameter(Mandatory)] [version] $PinnedVersion
    )

    if (-not (Test-InteractiveSession)) {
        return $false
    }
    $query = ("Neovim $InstalledVersion is installed, and this release uses Neovim $PinnedVersion. Install " +
        "$PinnedVersion? The newer version is uninstalled first.")
    return $PSCmdlet.ShouldContinue($query, 'Install an older Neovim')
}

function Confirm-ConfigurationReplace {
    <#
    .SYNOPSIS
        Asks whether the existing Neovim configuration and plugin data may be backed up and replaced (FR-33). Returns
        $true only when the user agrees; in a session that cannot answer a prompt, returns $false without asking.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidShouldContinueWithoutForce', '',
        Justification = 'FR-33: Invoke-BootstrapPreflight approves with -Force and does not call this prompt then.')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (-not (Test-InteractiveSession)) {
        return $false
    }
    $query = ("The existing Neovim configuration at $Path, and its plugin data, will be moved into a backup and " +
        "replaced with this release's configuration. Continue?")
    return $PSCmdlet.ShouldContinue($query, 'Replace the Neovim configuration')
}

function Confirm-InterruptedRunRecovery {
    <#
    .SYNOPSIS
        Asks whether to recover from an interrupted run (FR-63). Returns $true only when the user agrees; in a session
        that cannot answer a prompt, returns $false without asking.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidShouldContinueWithoutForce', '',
        Justification = 'FR-63: Invoke-BootstrapPreflight approves with -Force and does not call this prompt then.')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $BackupPath
    )

    if (-not (Test-InteractiveSession)) {
        return $false
    }
    $query = ("An earlier run was interrupted. Its backup is at $BackupPath. The configuration, plugin data, and Neovim " +
        'version from before that run will be restored, and what is there now will be kept in a new backup folder. ' +
        'Then this run continues. Recover?')
    return $PSCmdlet.ShouldContinue($query, 'Recover from an interrupted run')
}

function Confirm-SmartAppControl {
    <#
    .SYNOPSIS
        Asks whether to continue while Smart App Control is on (FR-51). Returns $true only when the user agrees.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidShouldContinueWithoutForce', '',
        Justification = 'FR-51: Invoke-BootstrapPreflight continues with -Force and does not call this prompt then.')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $Message
    )

    $query = "$Message Continue? Answer No to stop and turn it off first."
    return $PSCmdlet.ShouldContinue($query, 'Smart App Control is on')
}

function Test-SameVolume {
    <#
    .SYNOPSIS
        Returns $true when two paths have the same root (drive letter or network share), so a move between them is
        a rename rather than a copy and delete (ROLLBACK.md, "Different drives").
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $OtherPath
    )

    $root = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($Path))
    $otherRoot = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($OtherPath))
    return [string]::Equals($root.TrimEnd('\'), $otherRoot.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)
}

function Invoke-BootstrapPreflight {
    <#
    .SYNOPSIS
        Step 0: runs every check and approval that does not depend on an install, and returns what the steps need.
        Changes nothing; any failure is an error.

    .DESCRIPTION
        After an interrupted run (FR-63), the configuration, plugin data, and Neovim version are judged as the recovery
        will restore them. DataPath is where the plugin data is now: in the interrupted run's backup, or the live one.

    .PARAMETER LogPath
        The run log, or empty for a run without a log.

    .PARAMETER AllowNeovimDowngrade
        Approves installing the pinned Neovim over a newer one without a prompt (FR-12).

    .PARAMETER Force
        Approves recovering from an interrupted run (FR-63), and backing up and replacing an existing configuration
        (FR-33), without a prompt. Never approves a Neovim downgrade.

    .PARAMETER Preview
        A -WhatIf run: an approval that would be needed (recovery, downgrade, configuration) is reported in Notes instead of
        asked, and nothing stops.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string] $LogPath,
        [switch] $AllowNeovimDowngrade,
        [switch] $Force,
        [switch] $Preview
    )

    if (-not (Test-IsElevated)) {
        throw 'This session is not elevated. Open PowerShell with "Run as administrator", then run the bootstrapper again.'
    }
    if (-not (Test-SupportedArchitecture)) {
        throw 'This machine is not x64. The bootstrapper supports only Windows 11 on x64.'
    }
    if (-not (Test-WinGetAvailable)) {
        throw 'WinGet (winget.exe) was not found on PATH. Install or repair WinGet, then run the bootstrapper again.'
    }
    $manifest = Get-ReleaseManifest
    Write-BootstrapLog -Path $LogPath -Message "Release $($manifest.ReleaseVersion)"

    # Interrupted run (FR-63): approved here, recovered after step 0. The checks below judge what the recovery restores.
    $notes = New-Object System.Collections.Generic.List[string]
    $recovery = Get-InterruptedRunRecovery
    if ($recovery) {
        Write-BootstrapLog -Path $LogPath -Message "An earlier run was interrupted; its backup is at $($recovery.BackupPath)."
        if ($Force) {
            Write-BootstrapLog -Path $LogPath -Message 'Recovering from the interrupted run approved by -Force.'
        }
        elseif ($Preview) {
            $notes.Add('Recovering from the interrupted run needs approval: answer the prompt in a real run, or use -Force.')
        }
        elseif (Confirm-InterruptedRunRecovery -BackupPath $recovery.BackupPath) {
            Write-BootstrapLog -Path $LogPath -Message 'Recovering from the interrupted run approved at the prompt.'
        }
        else {
            throw ("An earlier run was interrupted; its backup is at $($recovery.BackupPath). Recovering from it was not " +
                'approved. Approve it at the prompt, or run again with -Force.')
        }
    }

    # Shared dependencies (Tier B): all are detected first, so every one below its minimum is reported together.
    $dependencies = New-Object System.Collections.Generic.List[object]
    $belowMinimum = New-Object System.Collections.Generic.List[string]
    foreach ($dependency in $manifest.Dependencies) {
        $status = Get-DependencyStatus -Dependency $dependency
        Write-BootstrapLog -Path $LogPath -Message ("Detected {0}: {1} {2}" -f $dependency.Name, $status.Status,
            $status.FoundVersion).TrimEnd()
        if ($status.Status -eq 'BelowMinimum') {
            $belowMinimum.Add("$($dependency.Name) $($status.FoundVersion) is below the minimum $($dependency.MinimumVersion).")
        }
        $dependencies.Add([pscustomobject] @{ Dependency = $dependency; Status = $status })
    }
    if ($belowMinimum.Count -gt 0) {
        throw ("The bootstrapper never upgrades shared dependencies. Upgrade these yourself, then run it again:`n  " +
            ($belowMinimum -join "`n  "))
    }

    # Neovim (Tier A). Detection fails for Neovim not installed by WinGet (FR-13).
    $neovimWarnings = @()
    $pinnedNeovim = [version] $manifest.Neovim.Version
    $neovim = Get-InstalledNeovimVersion -WinGetId $manifest.Neovim.WinGetId -LogPath $LogPath `
        -WarningVariable neovimWarnings
    $neovimText = if ($neovim) { [string] $neovim } else { 'not installed' }
    Write-BootstrapLog -Path $LogPath -Message "Detected Neovim: $neovimText"
    $neovimInstalled = [bool] $neovim
    if ($recovery -and $recovery.PreviousNeovimVersion) {
        $previous = [version] $recovery.PreviousNeovimVersion
        $recovery.InstalledNeovimVersion = $neovim
        if (-not $neovim -or (ConvertTo-ComparableVersion $neovim) -ne (ConvertTo-ComparableVersion $previous)) {
            $package = @{ WinGetId = $manifest.Neovim.WinGetId; Version = $recovery.PreviousNeovimVersion }
            if (@(Get-UnofferedPackage -Package $package).Count -gt 0) {
                # Not a reason to stop (ADR-032): step 2 replaces that version anyway.
                $recovery.NeovimAction = 'Keep'
            }
            else {
                $recovery.NeovimAction = 'Restore'
                $neovim = $previous
            }
        }
    }
    elseif ($recovery) {
        $recovery.InstalledNeovimVersion = $neovim
    }
    $needsNeovim = -not $neovim -or
        (ConvertTo-ComparableVersion $neovim) -ne (ConvertTo-ComparableVersion $pinnedNeovim)
    $allowDowngrade = $false
    if ($neovim -and (ConvertTo-ComparableVersion $neovim) -gt (ConvertTo-ComparableVersion $pinnedNeovim)) {
        if ($AllowNeovimDowngrade) {
            $allowDowngrade = $true
            Write-BootstrapLog -Path $LogPath -Message "Installing Neovim $pinnedNeovim over $neovim approved by -AllowNeovimDowngrade."
        }
        elseif ($Preview) {
            # Nothing is installed in a preview, so the install step only reports; the approval is not asked.
            $allowDowngrade = $true
            $notes.Add(("Installing Neovim $pinnedNeovim over $neovim needs approval: answer the prompt in a real " +
                'run, or use -AllowNeovimDowngrade.'))
        }
        elseif (Confirm-NeovimDowngrade -InstalledVersion $neovim -PinnedVersion $pinnedNeovim) {
            $allowDowngrade = $true
            Write-BootstrapLog -Path $LogPath -Message "Installing Neovim $pinnedNeovim over $neovim approved at the prompt."
        }
        else {
            throw ("Neovim $neovim is newer than this release's $pinnedNeovim, and installing $pinnedNeovim was not " +
                'approved. Approve it at the prompt, or run again with -AllowNeovimDowngrade.')
        }
    }

    # tree-sitter-cli (Tier A).
    $pinnedTreeSitter = [version] $manifest.TreeSitterCli.Version
    $treeSitter = $null
    $treeSitterPath = Find-Executable -Name 'tree-sitter'
    if ($treeSitterPath) {
        $treeSitter = Get-ExecutableVersion -Path $treeSitterPath -Command 'tree-sitter'
    }
    $treeSitterText = if ($treeSitter) { [string] $treeSitter } else { 'not installed' }
    Write-BootstrapLog -Path $LogPath -Message "Detected tree-sitter-cli: $treeSitterText"
    $needsTreeSitter = -not $treeSitter -or
        (ConvertTo-ComparableVersion $treeSitter) -ne (ConvertTo-ComparableVersion $pinnedTreeSitter)

    # Every version this run would install must still be offered (COMPATIBILITY.md, known issue 4).
    $packages = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $dependencies) {
        if ($entry.Status.Status -eq 'Missing') {
            $packages.Add([pscustomobject] @{ WinGetId = $entry.Dependency.WinGetId; Version = $entry.Dependency.TestedVersion })
        }
    }
    if ($needsNeovim) {
        $packages.Add([pscustomobject] @{ WinGetId = $manifest.Neovim.WinGetId; Version = $manifest.Neovim.Version })
    }
    if ($needsTreeSitter) {
        $packages.Add([pscustomobject] @{ WinGetId = $manifest.TreeSitterCli.WinGetId; Version = $manifest.TreeSitterCli.Version })
    }
    if ($packages.Count -gt 0) {
        $unoffered = @(Get-UnofferedPackage -Package $packages.ToArray())
        if ($unoffered.Count -gt 0) {
            $names = @($unoffered | ForEach-Object { "$($_.WinGetId) $($_.Version)" }) -join ', '
            throw ("WinGet no longer offers a version this release installs: $names. Nothing was changed; a newer " +
                'release of the bootstrapper is needed.')
        }
    }

    # Configuration (Phase 04): paths, whether a backup is needed, the drive check, and approval (FR-33).
    $paths = if ($neovimInstalled) { Get-NeovimPath -UseInstalledNeovim } else { Get-NeovimPath }
    Write-BootstrapLog -Path $LogPath -Message "Configuration folder: $($paths.Config); data folder: $($paths.Data)"
    $configurationCurrent = $false
    $dataPath = $paths.Data
    $existing = @(foreach ($item in $paths.BackupItems) {
            $source = Get-RecoveredItemPath -Item $item -Recovery $recovery
            if (-not $item.IsConfiguration -and $source -ne $item.Path) {
                # The recovery restores plugin data; until then it is in the backup, in the same layout.
                $dataPath = Join-Path $recovery.BackupPath 'data'
            }
            if ($source -and (Test-Path -LiteralPath $source -PathType Container)) {
                $item
                if ($item.IsConfiguration) {
                    $configurationCurrent = Test-ConfigurationCurrent -ConfigPath $source
                }
            }
        })
    $existingNames = @($existing | ForEach-Object { $_.Name }) -join ', '
    Write-BootstrapLog -Path $LogPath -Message ("Configuration current: {0}; existing backup items: {1}" -f
        $configurationCurrent, $(if ($existingNames) { $existingNames } else { 'none' }))
    $backupNeeded = (-not $configurationCurrent) -and $existing.Count -gt 0
    $warnings = New-Object System.Collections.Generic.List[object]
    foreach ($warning in $neovimWarnings) {
        $warnings.Add($warning)
    }

    # Smart App Control (FR-51, ADR-030): matters only when this run builds a parser. A new configuration always does,
    # because existing plugin data is moved into the backup.
    if ((Test-SmartAppControl) -and
        (-not $configurationCurrent -or @(Get-OutdatedParser -DataPath $dataPath).Count -gt 0)) {
        $message = ('Smart App Control is on. It can block the tree-sitter parsers that this run builds. Files of a ' +
            'blocked language keep the standard highlighting of Neovim.')
        if ($Preview) {
            $notes.Add("$message A real run asks whether to continue.")
        }
        elseif ($Force -or -not (Test-InteractiveSession)) {
            Write-Warning $message
            $warnings.Add($message)
            Write-BootstrapLog -Path $LogPath -Message $message -Level Warning
        }
        elseif (Confirm-SmartAppControl -Message $message) {
            Write-BootstrapLog -Path $LogPath -Message 'Smart App Control is on; the user chose to continue at the prompt.'
        }
        else {
            throw ('Smart App Control is on, and you chose to stop. To turn it off, open Windows Security, then App & ' +
                'browser control, then Smart App Control settings. This lowers the protection of the whole PC. Then ' +
                'run the bootstrapper again.')
        }
    }

    $backupApproved = $false
    if ($backupNeeded) {
        $backupRoot = Get-BackupRoot
        # Every item, not only existing ones: a rollback moves what the run created into the backup too (FR-60).
        $elsewhere = @($paths.BackupItems | Where-Object {
                -not (Test-SameVolume -Path $_.Path -OtherPath $backupRoot)
            })
        if ($elsewhere.Count -gt 0) {
            throw ("These folders are on a different drive from the backup folder ${backupRoot}: " +
                "$(@($elsewhere | ForEach-Object { $_.Path }) -join ', '). A backup or a rollback could not " +
                'move them, so nothing was changed. Put them on the same drive (check XDG_CONFIG_HOME and ' +
                'XDG_DATA_HOME), then run the bootstrapper again.')
        }
        if ($Force) {
            $backupApproved = $true
            Write-BootstrapLog -Path $LogPath -Message "Backing up and replacing $existingNames approved by -Force."
        }
        elseif ($Preview) {
            # Nothing is moved in a preview, so the approval is not asked.
            $notes.Add(("Backing up and replacing the existing configuration ($existingNames) needs approval: " +
                'answer the prompt in a real run, or use -Force.'))
        }
        elseif (Confirm-ConfigurationReplace -Path $paths.Config) {
            $backupApproved = $true
            Write-BootstrapLog -Path $LogPath -Message "Backing up and replacing $existingNames approved at the prompt."
        }
        else {
            throw ('Replacing the existing Neovim configuration was not approved, so nothing was changed. Approve it ' +
                'at the prompt, or run again with -Force.')
        }
    }

    # Neovim running (FR-34): checked on every run, even when nothing would change.
    if (Test-NeovimRunning) {
        throw 'Neovim is running. Close every Neovim window, then run the bootstrapper again.'
    }

    [pscustomobject] @{
        Manifest       = $manifest
        Dependencies   = $dependencies.ToArray()
        Recovery       = $recovery
        NeovimVersion  = $neovim
        NeovimNeeded   = $needsNeovim
        AllowDowngrade = $allowDowngrade
        Warnings       = $warnings.ToArray()
        Notes          = $notes.ToArray()
        Paths          = $paths
        DataPath       = $dataPath
        ExistingItems  = @($existing | ForEach-Object { $_.Name })
        ConfigurationCurrent = $configurationCurrent
        BackupNeeded   = $backupNeeded
        BackupApproved = $backupApproved
    }
}

function Add-RunChange {
    <#
    .SYNOPSIS
        Adds a line to the summary of a run and writes it to the run log at once, so that the log also has the changes
        made before a step that fails (FR-80).

    .PARAMETER Summary
        The summary lines so far.

    .PARAMETER LogPath
        The run log. Empty for a run without a log.

    .PARAMETER Label
        What happened, such as installed.

    .PARAMETER Text
        What it happened to.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.List[string]] $Summary,
        [AllowEmptyString()] [AllowNull()] [string] $LogPath,
        [Parameter(Mandatory)] [string] $Label,
        [Parameter(Mandatory)] [string] $Text
    )

    $Summary.Add(('  {0,-14} {1}' -f $Label, $Text))
    Write-BootstrapLog -Path $LogPath -Message "$Label $Text"
}

function Add-RunFailure {
    <#
    .SYNOPSIS
        Adds a line about a failed run or its rollback to the summary and the run log. A log that cannot be written
        (such as on a full disk) gives a warning instead of an error, because it must not stop the rollback.

    .PARAMETER Lines
        The summary lines so far.

    .PARAMETER LogPath
        The run log. Empty for a run without a log.

    .PARAMETER Text
        What happened.

    .PARAMETER Level
        The log level.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.List[string]] $Lines,
        [AllowEmptyString()] [AllowNull()] [string] $LogPath,
        [Parameter(Mandatory)] [string] $Text,
        [ValidateSet('Info', 'Warning', 'Error')] [string] $Level = 'Info'
    )

    $Lines.Add($Text)
    try {
        Write-BootstrapLog -Path $LogPath -Message $Text -Level $Level
    }
    catch {
        Write-Warning "Could not write to the run log: $($_.Exception.Message)"
    }
}

function Invoke-BootstrapRollback {
    <#
    .SYNOPSIS
        Undoes what a failed run changed (ARCHITECTURE.md, "On failure"; ROLLBACK.md, "How restore works") and returns
        $true, or $false when the rollback itself failed (exit code 2).

    .DESCRIPTION
        Restores the backup, then the previous Neovim version, each only if the run changed it. Before the first
        change, Neovim must be closed: an interactive run waits, an unattended one fails (ADR-025). The first failure
        stops the rollback. A completed rollback is recorded in the backup's manifest (runCompleted, FR-63). Every
        action is added to the summary and the log (FR-80).

    .PARAMETER BackupPath
        The backup folder this run made, or empty.

    .PARAMETER RestoreBackup
        The backup was completed, so the live folders are restored from it. Without it, the backup failed and its items
        were already moved back.

    .PARAMETER NeovimChanged
        This run installed another Neovim version.

    .PARAMETER PreviousNeovimVersion
        The Neovim version found in step 0, or empty if none was installed.

    .PARAMETER WinGetId
        The Neovim package ID from the release manifest.

    .PARAMETER Force
        The run is unattended: never wait for Neovim to close.

    .PARAMETER Lines
        The summary lines so far.

    .PARAMETER LogPath
        The run log.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()] [AllowNull()] [string] $BackupPath,
        [switch] $RestoreBackup,
        [switch] $NeovimChanged,
        [AllowEmptyString()] [AllowNull()] [string] $PreviousNeovimVersion,
        [Parameter(Mandatory)] [string] $WinGetId,
        [switch] $Force,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.List[string]] $Lines,
        [AllowEmptyString()] [AllowNull()] [string] $LogPath
    )

    $report = @{ Lines = $Lines; LogPath = $LogPath }
    $restoreNeovim = $NeovimChanged -and $PreviousNeovimVersion
    if ($NeovimChanged -and -not $PreviousNeovimVersion) {
        Add-RunFailure @report -Text 'Neovim was not installed before this run; the new one was left in place.'
    }

    try {
        # Rollback was not asked for separately, so -Confirm does not ask again: a declined part would leave the machine
        # half restored.
        if ($RestoreBackup -or $restoreNeovim) {
            Wait-NeovimClosed -Force:$Force
        }
        if ($RestoreBackup) {
            $restored = Restore-ConfigurationBackup -Path $BackupPath -Confirm:$false
            $text = "Rolled back: configuration and plugin data ($($restored.Items -join ', ')) restored from $BackupPath."
            if ($restored.FailedPath) {
                $text += " The files of the failed run are in $($restored.FailedPath)."
            }
            Add-RunFailure @report -Text $text
        }
        if ($restoreNeovim) {
            $neovim = Restore-NeovimVersion -WinGetId $WinGetId -PreviousVersion $PreviousNeovimVersion -Confirm:$false
            $text = "Rolled back: Neovim $($neovim.Version) reinstalled."
            if ($neovim.Uninstalled) {
                $text += ' The newer version was uninstalled first, because WinGet could not install over it.'
            }
            Add-RunFailure @report -Text $text
        }
        # The folder of a failed backup is normally gone (ADR-028).
        if ($RestoreBackup -or ($BackupPath -and (Test-Path -LiteralPath (Join-Path $BackupPath 'manifest.json')))) {
            Write-BackupRunCompleted -Path $BackupPath
        }
        return $true
    }
    catch {
        Add-RunFailure @report -Text "Rollback failed: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Invoke-InterruptedRunRecovery {
    <#
    .SYNOPSIS
        Recovers from an interrupted run (FR-63; ROLLBACK.md, "Recovery from an interrupted run"). Any failure is an
        error (exit code 2); the next run then recovers again from the same backup.

    .DESCRIPTION
        Moves what the interrupted run left into a new folder, <timestamp>-recovery, restores its backup and the
        previous Neovim version, and marks the backup resolved. Approval and all other checks are in step 0. Neovim must
        be closed: an interactive run waits, an unattended one fails (ADR-025). Every action is added to the summary and
        the log (FR-80). With -WhatIf, only reports.

    .PARAMETER Recovery
        The recovery that step 0 checked (Get-InterruptedRunRecovery).

    .PARAMETER StartedAt
        When this run started; names the recovery folder.

    .PARAMETER ReleaseVersion
        The release that recovers.

    .PARAMETER WinGetId
        The Neovim package ID from the release manifest.

    .PARAMETER Force
        The run is unattended: never wait for Neovim to close.

    .PARAMETER Summary
        The summary lines so far.

    .PARAMETER LogPath
        The run log. Empty for a run without a log.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [pscustomobject] $Recovery,
        [Parameter(Mandatory)] [datetime] $StartedAt,
        [Parameter(Mandatory)] [string] $ReleaseVersion,
        [Parameter(Mandatory)] [string] $WinGetId,
        [switch] $Force,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.List[string]] $Summary,
        [AllowEmptyString()] [AllowNull()] [string] $LogPath
    )

    $record = @{ Summary = $Summary; LogPath = $LogPath }
    $backup = $Recovery.BackupPath
    $previous = $Recovery.PreviousNeovimVersion
    $installed = if ($Recovery.InstalledNeovimVersion) { "Neovim $($Recovery.InstalledNeovimVersion)" } else { 'no Neovim' }
    # An item that the interrupted backup had not moved yet is the user's own: it stays where it is.
    $partial = @($Recovery.Items | Where-Object { $_.Action -ne 'Leave' } | ForEach-Object {
            [pscustomobject] @{
                Name            = $_.Entry.name
                Path            = $_.Path
                BackupPath      = $_.BackupPath
                IsConfiguration = $_.Entry.name -eq 'config'
            }
        })

    if (-not $PSCmdlet.ShouldProcess($backup, 'Keep what the interrupted run left, and restore its backup')) {
        $left = @($partial | Where-Object { Test-Path -LiteralPath $_.Path -PathType Container } | ForEach-Object { $_.Name })
        if ($left.Count -gt 0) {
            Add-RunChange @record -Label 'would keep' -Text ("what the interrupted run left ($($left -join ', ')) in " +
                (Get-BackupFolderPath -StartedAt $StartedAt -Recovery))
        }
        $names = @($Recovery.Items | Where-Object { $_.Action -eq 'Restore' } | ForEach-Object { $_.Entry.name })
        Add-RunChange @record -Label 'would recover' -Text "configuration and plugin data ($($names -join ', ')) from $backup"
        if ($Recovery.NeovimAction -eq 'Restore') {
            Add-RunChange @record -Label 'would recover' -Text "Neovim $previous"
        }
        elseif ($Recovery.NeovimAction -eq 'Keep') {
            Add-RunChange @record -Label 'would keep' -Text "${installed}: WinGet no longer offers $previous"
        }
        return
    }

    # The recovery was approved as a whole in step 0, so -Confirm does not ask again for its parts.
    Wait-NeovimClosed -Force:$Force
    $kept = New-ConfigurationBackup -Paths ([pscustomobject] @{ BackupItems = $partial }) -StartedAt $StartedAt `
        -ReleaseVersion $ReleaseVersion -PreviousNeovimVersion ([string] $Recovery.InstalledNeovimVersion) -Recovery `
        -Confirm:$false
    if ($kept) {
        Add-RunChange @record -Label 'kept' -Text "what the interrupted run left ($($kept.Items -join ', ')) in $($kept.Path)"
    }
    $restored = Restore-ConfigurationBackup -Path $backup -Confirm:$false
    Add-RunChange @record -Label 'recovered' `
        -Text "configuration and plugin data ($($restored.Items -join ', ')) from $backup"
    if ($Recovery.NeovimAction -eq 'Restore') {
        $neovim = Restore-NeovimVersion -WinGetId $WinGetId -PreviousVersion $previous -Confirm:$false
        $text = "Neovim $($neovim.Version)"
        if ($neovim.Uninstalled) {
            $text += ' (the newer version was uninstalled first, because WinGet could not install over it)'
        }
        Add-RunChange @record -Label 'recovered' -Text $text
    }
    elseif ($Recovery.NeovimAction -eq 'Keep') {
        Add-RunChange @record -Label 'kept' -Text "${installed}: WinGet no longer offers $previous"
    }
    Write-BackupResolved -Path $backup
}

function Invoke-NeovimBootstrap {
    <#
    .SYNOPSIS
        Runs the bootstrapper's steps in order and returns the exit code, the summary message, and the run state.

    .DESCRIPTION
        Steps 0-8 (ARCHITECTURE.md, "Execution flow"): preflight; the recovery, if an earlier run was interrupted
        (FR-63); shared dependencies, Neovim, and tree-sitter-cli;
        the paths, the Neovim recheck, the backup approved in step 0, and deployment; plugins, Mason tools, and
        tree-sitter parsers; and a check that Neovim starts with no errors. When the configuration is current and the
        plugin data is not, only the plugin data is repaired, after the Neovim recheck. Exit codes (NFR-09): 0
        success, including -WhatIf and "nothing to change"; 1 a step failed and what the run changed was rolled back
        (shared dependencies installed earlier in the run are kept and listed, ADR-028); 2 a step failed and so did the
        rollback, or the recovery failed (the backup and log paths are printed for ROLLBACK.md, Manual recovery); 3
        stopped in step 0 before changing anything.

        Each run except -WhatIf writes a log (FR-80) and names it in the summary. A -WhatIf run leaves the session
        PATH as it found it, and says so if detection had changed it.

        Returns ExitCode, Message, LogPath, PreviousNeovimVersion (for rollback, FR-61), Results (what each
        installing function did), and the step 0 configuration state for steps 4-6: Paths (Get-NeovimPath),
        ConfigurationCurrent, BackupNeeded, and BackupApproved (FR-33).

    .PARAMETER Force
        Approves recovering from an interrupted run (FR-63), and backing up and replacing an existing configuration
        (FR-33), without a prompt. It never approves a Neovim downgrade.

    .PARAMETER AllowNeovimDowngrade
        Approves installing the pinned Neovim over a newer one without a prompt (FR-12).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [switch] $Force,
        [switch] $AllowNeovimDowngrade
    )

    $isWhatIf = [bool] $WhatIfPreference
    $savedPath = $env:PATH
    $run = [pscustomobject] @{
        ExitCode              = 0
        Message               = ''
        LogPath               = $null
        PreviousNeovimVersion = $null
        Results               = @()
        Paths                 = $null
        ConfigurationCurrent  = $false
        BackupNeeded          = $false
        BackupApproved        = $false
    }
    $lines = New-Object System.Collections.Generic.List[string]
    $results = New-Object System.Collections.Generic.List[object]
    $warnings = New-Object System.Collections.Generic.List[object]
    # Summary lines for steps 1-8. Add-RunChange also writes each one to the log.
    $changes = New-Object System.Collections.Generic.List[string]
    $labels = @{ Installed = 'installed'; WouldInstall = 'would install'; Unchanged = 'unchanged' }
    # The run log and the backup are named by the same start time.
    $startedAt = Get-Date
    $backupPath = $null
    # What rollback has to undo. $neovimUnknown: step 2 started and did not finish.
    $neovimChanged = $false
    $neovimUnknown = $false
    $treeSitterInstalled = $null
    # Files are written that no backup covers: a first install, or a repair.
    $writesWithoutBackup = $false

    try {
        try {
            $run.LogPath = New-BootstrapLog -StartedAt $startedAt -Confirm:$false
            $preflight = Invoke-BootstrapPreflight -LogPath $run.LogPath -AllowNeovimDowngrade:$AllowNeovimDowngrade `
                -Force:$Force -Preview:$isWhatIf
        }
        catch {
            $run.ExitCode = 3
            $lines.Add("Stopped before changing anything: $($_.Exception.Message)")
            Write-BootstrapLog -Path $run.LogPath -Message "Stopped in step 0: $($_.Exception.Message)" -Level Error
            return $run
        }
        $run.PreviousNeovimVersion = $preflight.NeovimVersion
        $run.Paths = $preflight.Paths
        $run.ConfigurationCurrent = $preflight.ConfigurationCurrent
        $run.BackupNeeded = $preflight.BackupNeeded
        $run.BackupApproved = $preflight.BackupApproved
        foreach ($warning in $preflight.Warnings) {
            $warnings.Add($warning)
        }
        $manifest = $preflight.Manifest
        $record = @{ Summary = $changes; LogPath = $run.LogPath }

        if ($preflight.Recovery) {
            try {
                Invoke-InterruptedRunRecovery -Recovery $preflight.Recovery -StartedAt $startedAt -Force:$Force `
                    -ReleaseVersion $manifest.ReleaseVersion -WinGetId $manifest.Neovim.WinGetId `
                    -WhatIf:$isWhatIf -Confirm:$false @record
            }
            catch {
                $run.ExitCode = 2
                $report = @{ Lines = $lines; LogPath = $run.LogPath; Level = 'Error' }
                Add-RunFailure @report -Text "The recovery from an interrupted run failed: $($_.Exception.Message)"
                $where = "Nothing was deleted. The backup of the interrupted run is at $($preflight.Recovery.BackupPath)."
                $recoveryFolder = Get-BackupFolderPath -StartedAt $startedAt -Recovery
                if (Test-Path -LiteralPath $recoveryFolder) {
                    $where += " What that run left is in $recoveryFolder."
                }
                Add-RunFailure @report -Text ("$where Run the bootstrapper again to repeat the recovery. If it fails " +
                    'again, see ROLLBACK.md, Manual recovery.')
                return $run
            }
        }

        $step = 'step 1 (shared dependencies)'
        $kept = New-Object System.Collections.Generic.List[string]
        try {
            foreach ($entry in $preflight.Dependencies) {
                $result = Install-Dependency -Dependency $entry.Dependency
                $results.Add($result)
                if ($entry.Status.Status -eq 'Missing' -and -not $isWhatIf) {
                    $kept.Add("$($entry.Dependency.Name) $($entry.Dependency.TestedVersion)")
                }
                # The summary shows the version found for an unchanged dependency, and the manifest's spelling
                # (26.06, not 26.6) for one that is installed.
                if ($result -and $result.Action -eq 'Unchanged' -and $entry.Status.FoundVersion) {
                    $result.Version = $entry.Status.FoundVersion
                }
                elseif ($result) {
                    $result.Version = $entry.Dependency.TestedVersion
                }
                if ($result) {
                    Add-RunChange @record -Label $labels[$result.Action] -Text "$($result.Name) $($result.Version)"
                }
            }

            $step = 'step 2 (Neovim)'
            $installWarnings = @()
            $neovimUnknown = $true
            if ($isWhatIf -and $preflight.Recovery -and $preflight.Recovery.NeovimAction -eq 'Restore') {
                # The preview did not restore the previous version, so Install-Neovim would judge the wrong one.
                $action = if ($preflight.NeovimNeeded) { 'WouldInstall' } else { 'Unchanged' }
                $result = [pscustomobject] @{
                    Name            = 'Neovim'
                    WinGetId        = $manifest.Neovim.WinGetId
                    PreviousVersion = $preflight.NeovimVersion
                    Version         = [version] $manifest.Neovim.Version
                    Uninstalled     = $false
                    Action          = $action
                }
            }
            else {
                $result = Install-Neovim -WinGetId $manifest.Neovim.WinGetId -Version $manifest.Neovim.Version `
                    -AllowDowngrade:$preflight.AllowDowngrade -WarningVariable installWarnings
            }
            $neovimUnknown = $false
            $neovimChanged = [bool] ($result -and $result.Action -eq 'Installed')
            $results.Add($result)
            if ($result) {
                $text = "$($result.Name) $($result.Version)"
                if ($result.Uninstalled) {
                    $text += " (the newer $($result.PreviousVersion) was uninstalled first)"
                }
                Add-RunChange @record -Label $labels[$result.Action] -Text $text
            }
            foreach ($warning in $installWarnings) {
                $warnings.Add($warning)
            }

            $step = 'step 3 (tree-sitter-cli)'
            $result = Install-TreeSitterCli -WinGetId $manifest.TreeSitterCli.WinGetId -Version $manifest.TreeSitterCli.Version
            $results.Add($result)
            if ($result) {
                if ($result.Action -eq 'Installed') {
                    $treeSitterInstalled = $result.Version
                }
                Add-RunChange @record -Label $labels[$result.Action] -Text "$($result.Name) $($result.Version)"
            }

            # Step 4: the installed Neovim's own paths (ADR-023). They must be the ones checked in step 0.
            $step = 'step 4 (paths)'
            $paths = $preflight.Paths
            if (-not $isWhatIf) {
                $paths = Get-NeovimPath -UseInstalledNeovim
                if ($paths.Config -ne $preflight.Paths.Config -or $paths.Data -ne $preflight.Paths.Data) {
                    throw ("After the install, Neovim reports its folders as $($paths.Config) and $($paths.Data), but " +
                        "step 0 checked $($preflight.Paths.Config) and $($preflight.Paths.Data). The configuration " +
                        'was not changed.')
                }
            }
            $run.Paths = $paths

            if ($preflight.ConfigurationCurrent) {
                Add-RunChange @record -Label 'unchanged' -Text "configuration $($paths.Config)"
            }
            else {
                # Step 5: Neovim must be closed before the first write (FR-34, ADR-025), then the backup approved in
                # step 0 (ROLLBACK.md, "How backup works").
                $step = 'step 5 (existing configuration)'
                if (-not $isWhatIf) {
                    Wait-NeovimClosed -Force:$Force
                }
                if ($preflight.BackupNeeded) {
                    if (-not $preflight.BackupApproved -and -not $isWhatIf) {
                        throw 'Backing up the existing configuration was not approved in step 0.'
                    }
                    if ($isWhatIf -and $preflight.Recovery) {
                        # The preview did not restore the items, so they may not be in the live folders.
                        $backup = [pscustomobject] @{
                            Path   = Get-BackupFolderPath -StartedAt $startedAt
                            Status = 'WouldBackUp'
                            Items  = $preflight.ExistingItems
                        }
                    }
                    else {
                        $backup = New-ConfigurationBackup -Paths $paths -StartedAt $startedAt `
                            -ReleaseVersion $manifest.ReleaseVersion `
                            -PreviousNeovimVersion ([string] $preflight.NeovimVersion) -WhatIf:$isWhatIf
                    }
                    $label = 'would back up'
                    if ($backup.Status -eq 'verified') {
                        $label = 'backed up'
                        $backupPath = $backup.Path
                    }
                    Add-RunChange @record -Label $label `
                        -Text "configuration and plugin data ($($backup.Items -join ', ')) to $($backup.Path)"
                }

                # Step 6: deploy into the now empty or new configuration folder.
                $step = 'step 6 (deployment)'
                $writesWithoutBackup = -not $preflight.BackupNeeded -and -not $isWhatIf
                $deployment = Install-NeovimConfiguration -ConfigPath $paths.Config -WhatIf:$isWhatIf
                $label = if ($deployment.Status -eq 'Deployed') { 'deployed' } else { 'would deploy' }
                $suffix = if ($preflight.BackupNeeded) { '' } else { ' (no backup needed)' }
                Add-RunChange @record -Label $label -Text "configuration to $($paths.Config)$suffix"
            }

            # Step 7: plugins and tools. Each function installs only what is missing or at another version.
            $step = 'step 7 (plugins and tools)'
            $dataPath = $paths.Data
            if ($isWhatIf -and $preflight.BackupNeeded) {
                # A real run would have moved the plugin data into the backup, so the preview uses a data folder that
                # does not exist: the planned backup.
                $dataPath = $backup.Path
            }
            elseif ($isWhatIf) {
                # After an interrupted run, the plugin data that the recovery would restore is still in its backup.
                $dataPath = $preflight.DataPath
            }
            elseif ($preflight.ConfigurationCurrent -and -not (Test-PluginDataCurrent -DataPath $dataPath)) {
                # Repair mode. Nothing was written yet, so Neovim is checked here (FR-34, ADR-025).
                Write-BootstrapLog -Path $run.LogPath -Message 'Plugin data is missing or incomplete; repairing it.'
                Wait-NeovimClosed -Force:$Force
                $writesWithoutBackup = $true
            }
            $plugins = Invoke-PluginRestore -ConfigPath $paths.Config -DataPath $dataPath -WhatIf:$isWhatIf
            foreach ($line in Get-PluginDataSummary -Status $plugins.Status -Kind 'plugins' -Name $plugins.Plugins `
                    -Otherwise "blink.cmp's prebuilt matcher") {
                Add-RunChange @record -Label $line.Label -Text $line.Text
            }
            $tools = Install-MasonTools -DataPath $dataPath -WhatIf:$isWhatIf
            foreach ($line in Get-PluginDataSummary -Status $tools.Status -Kind 'Mason tools' -Name $tools.Tools `
                    -Otherwise 'the registry') {
                Add-RunChange @record -Label $line.Label -Text $line.Text
            }
            $parsers = Install-TreeSitterParsers -DataPath $dataPath -WhatIf:$isWhatIf
            foreach ($line in Get-PluginDataSummary -Status $parsers.Status -Kind 'tree-sitter parsers' `
                    -Name $parsers.Parsers -Blocked $parsers.Blocked) {
                Add-RunChange @record -Label $line.Label -Text $line.Text
            }
            $pluginData = @($plugins, $tools, $parsers)

            # Step 8: skipped when step 7 was only previewed, or declined with -Confirm.
            $step = 'step 8 (verification)'
            if (-not @($pluginData | Where-Object { $_.Status -like 'Would*' }) -and -not $isWhatIf) {
                $setup = Test-NeovimSetup
                if (-not $setup.Verified) {
                    throw "Neovim reported problems when it started: $($setup.Problems -join ' / ')"
                }
                Add-RunChange @record -Label 'verified' -Text 'Neovim starts with no errors'
            }
            if ($backupPath) {
                $step = 'recording in the backup that the run finished'
                Write-BackupRunCompleted -Path $backupPath
            }
        }
        catch {
            $run.ExitCode = 1
            $failure = $_.Exception
            $report = @{ Lines = $lines; LogPath = $run.LogPath }
            Add-RunFailure @report -Text "Failed in ${step}: $($failure.Message)" -Level Error

            # A failed backup names its folder and whether its items could not be moved back (New-ConfigurationBackup).
            $moveBackFailed = $failure.Data -and $failure.Data['MoveBackFailed'] -eq $true
            $keptBackup = $backupPath
            if (-not $keptBackup -and $failure.Data -and $failure.Data['BackupPath']) {
                $keptBackup = $failure.Data['BackupPath']
            }
            $previous = [string] $preflight.NeovimVersion
            if ($neovimUnknown -and -not $isWhatIf) {
                # The failed install may or may not have changed Neovim. When that cannot be determined, assume it did.
                try {
                    $current = [string] (Get-InstalledNeovimVersion -WinGetId $manifest.Neovim.WinGetId)
                    $neovimChanged = $current -ne $previous
                }
                catch {
                    $neovimChanged = $true
                    Add-RunFailure @report -Text "Could not check Neovim after the failure: $($_.Exception.Message)" -Level Warning
                }
            }

            if ($moveBackFailed) {
                # Part of the user's setup is in the backup and part in place: nothing more is changed.
                $run.ExitCode = 2
                if ($neovimChanged -and $previous) {
                    Add-RunFailure @report -Text "Neovim $previous was not restored." -Level Error
                }
            }
            elseif (-not $isWhatIf) {
                $rolledBack = Invoke-BootstrapRollback -BackupPath $keptBackup -RestoreBackup:([bool] $backupPath) `
                    -NeovimChanged:$neovimChanged -PreviousNeovimVersion $previous -WinGetId $manifest.Neovim.WinGetId `
                    -Force:$Force @report
                if (-not $rolledBack) {
                    $run.ExitCode = 2
                }
            }

            if ($run.ExitCode -eq 2) {
                $text = 'This run made no backup. See ROLLBACK.md, Manual recovery.'
                if ($keptBackup) {
                    # The backup has no runCompleted, so the next run recovers from it (FR-63).
                    $text = ("The backup is at $keptBackup. Run the bootstrapper again to recover from it. If that also " +
                        'fails, see ROLLBACK.md, Manual recovery.')
                }
                Add-RunFailure @report -Text $text -Level Error
            }
            if ($writesWithoutBackup) {
                Add-RunFailure @report -Text ('There was nothing to replace, so this run made no backup. The configuration ' +
                    'and plugin data it had already installed were left in place; the next run continues from there.')
            }
            if ($preflight.Recovery -and -not $isWhatIf) {
                Add-RunFailure @report -Text ('The recovery from the interrupted run was completed and is kept (backup ' +
                    "$($preflight.Recovery.BackupPath)).")
            }
            if ($treeSitterInstalled) {
                Add-RunFailure @report -Text "tree-sitter-cli $treeSitterInstalled, installed in this run, was kept."
            }
            if ($kept.Count -gt 0) {
                Add-RunFailure @report -Text "Shared dependencies installed in this run were kept: $($kept -join ', ')."
            }
            return $run
        }

        $lines.Add("Release $($manifest.ReleaseVersion)")
        $lines.AddRange($changes)
        if ($preflight.ConfigurationCurrent -and -not $preflight.Recovery -and
            -not @($results | Where-Object { $_ -and $_.Action -ne 'Unchanged' }) -and
            -not @($pluginData | Where-Object { $_.Status -ne 'Unchanged' })) {
            $lines.Add('Nothing to change.')
        }
        foreach ($note in $preflight.Notes) {
            $lines.Add($note)
        }
        if (@($warnings | Where-Object { [string] $_ -like '*this session only*' })) {
            $lines.Add(('Neovim was added to the PATH of this session only and may not start in new sessions; ' +
                'repair the Neovim installation if it does not.'))
        }
        return $run
    }
    finally {
        $run.Results = $results.ToArray()
        if ($run.LogPath) {
            $lines.Add("Log: $($run.LogPath)")
        }
        $run.Message = $lines -join "`n"
        if ($isWhatIf -and $env:PATH -cne $savedPath) {
            $env:PATH = $savedPath
            Write-BootstrapMessage 'Restored the PATH of this session to what it was before this -WhatIf run.'
        }
    }
}
