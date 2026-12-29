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

function Set-KeepAwake {
    <#
    .SYNOPSIS
        Keeps this machine and its display on while a scenario runs. Standby would pause the sandbox.

    .DESCRIPTION
        A request to Windows, not a setting: it ends with -Enabled $false or with this PowerShell session.

    .PARAMETER Enabled
        $true to stay awake, $false to take the request back.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Changes no setting; Windows drops the request when the session ends.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [bool] $Enabled
    )

    $type = Add-Type -Namespace NvimBootstrap -Name Power -PassThru -MemberDefinition (
        '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);')
    # ES_CONTINUOUS, and with it ES_SYSTEM_REQUIRED and ES_DISPLAY_REQUIRED.
    $flags = if ($Enabled) { 0x80000003L } else { 0x80000000L }
    $script:PreviousPowerRequest = $type::SetThreadExecutionState([uint32] $flags)
    if ($script:PreviousPowerRequest -eq 0) {
        throw 'Windows refused the request to stay awake.'
    }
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

function Update-CodeIntegrityPolicy {
    <#
    .SYNOPSIS
        Makes Windows apply a changed Smart App Control state without a restart.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Works only in Windows Sandbox, which is discarded anyway.')]
    [CmdletBinding()]
    param()

    Assert-Sandbox
    $output = & "$env:SystemRoot\System32\CiTool.exe" --refresh --json
    if ($LASTEXITCODE -ne 0) {
        throw "CiTool.exe --refresh failed with exit code ${LASTEXITCODE}: $output"
    }
}

function Disable-SmartAppControl {
    <#
    .SYNOPSIS
        Turns Smart App Control off in the sandbox, and returns the state it had: Off, On, or Evaluation.

    .DESCRIPTION
        The state differs between sandboxes. When it is on, Windows can block Git, and the install of Git never ends
        (#195). The release compatibility check runs with it off too (COMPATIBILITY.md). This changes the registry of the
        sandbox, which is discarded; it never runs on the host.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Assert-Sandbox
    $key = @{ LiteralPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy'; Name = 'VerifiedAndReputablePolicyState' }
    $value = Get-ItemProperty @key -ErrorAction SilentlyContinue
    if (-not $value -or $value.VerifiedAndReputablePolicyState -eq 0) {
        return 'Off'
    }
    Set-ItemProperty @key -Value 0
    Update-CodeIntegrityPolicy
    if ($value.VerifiedAndReputablePolicyState -eq 1) { 'On' } else { 'Evaluation' }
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

function Get-StoredPath {
    # Returns the PATH that Windows stores for the machine, or for the machine and the user, as a new session gets it.
    param([Parameter(Mandatory)] [ValidateSet('Machine', 'Session')] [string] $Scope)

    $path = [string] [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($Scope -eq 'Session') {
        $path += ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    }
    return $path
}

function Get-MachineCommand {
    <#
    .SYNOPSIS
        Returns the full path of a program that every user of the machine finds on PATH (ADR-031), or nothing.

    .PARAMETER Name
        The program, without .exe.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Name
    )

    foreach ($folder in (Get-StoredPath -Scope Machine).Split(';')) {
        if ($folder.Trim()) {
            # Not Join-Path, which fails for a drive that does not exist.
            $path = [System.IO.Path]::Combine($folder.Trim(), "$Name.exe")
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                return $path
            }
        }
    }
}

function Invoke-Bootstrapper {
    <#
    .SYNOPSIS
        Runs bootstrap.ps1 in the sandbox as a new session would, without prompts. Returns its ExitCode and Output, and
        saves the output in the result folder.

    .PARAMETER SourcePath
        The folder of bootstrap.ps1: src in the repository, or another release.

    .PARAMETER ResultPath
        The result folder.

    .PARAMETER ArgumentList
        Arguments of bootstrap.ps1.

    .PARAMETER Name
        The name of the output file, without .txt.

    .PARAMETER TimeoutMinutes
        How long the run may take.

    .PARAMETER StopWhen
        Called every second during the run. When it returns $true, the run is killed, as by a power loss.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $SourcePath,
        [Parameter(Mandatory)] [string] $ResultPath,
        [string[]] $ArgumentList = @(),
        [string] $Name = 'bootstrap',
        [int] $TimeoutMinutes = 90,
        [scriptblock] $StopWhen = { $false }
    )

    Assert-Sandbox
    $output = Join-Path $ResultPath "$Name.txt"
    $errorOutput = Join-Path $ResultPath "$Name-errors.txt"
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$SourcePath\bootstrap.ps1") +
        $ArgumentList
    $savedPath = $env:PATH
    try {
        # The new process inherits this PATH. Without it, a run would not find what an earlier one installed.
        $env:PATH = Get-StoredPath -Scope Session
        $process = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
            -ArgumentList $arguments -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $output -RedirectStandardError $errorOutput
    }
    finally {
        $env:PATH = $savedPath
    }
    # Without reading Handle first, ExitCode is empty after the process ends.
    [void] $process.Handle
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while (-not $process.WaitForExit(1000)) {
        $late = (Get-Date) -gt $deadline
        if ($late -or (& $StopWhen)) {
            $process.Kill()
            [void] $process.WaitForExit(30000)
        }
        if ($late) {
            throw "bootstrap.ps1 did not finish within $TimeoutMinutes minutes. Its output is in $Name.txt."
        }
    }
    [pscustomobject] @{
        ExitCode = $process.ExitCode
        Output   = [System.IO.File]::ReadAllText($output) + [System.IO.File]::ReadAllText($errorOutput)
    }
}

function Get-RunProblem {
    <#
    .SYNOPSIS
        Returns a text for each way in which a run differs from what is expected, or nothing.

    .PARAMETER Run
        The result of Invoke-Bootstrapper.

    .PARAMETER Name
        What to call the run.

    .PARAMETER ExitCode
        The expected exit code.

    .PARAMETER Match
        Regular expressions that the output must match.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [pscustomobject] $Run,
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [int] $ExitCode,
        [string[]] $Match = @()
    )

    if ($Run.ExitCode -ne $ExitCode) {
        "The $Name exited with code $($Run.ExitCode), not $ExitCode."
    }
    foreach ($pattern in $Match) {
        if ($Run.Output -notmatch $pattern) { "The output of the $Name does not match '$pattern'." }
    }
}

function Get-InstallProblem {
    <#
    .SYNOPSIS
        Returns a text for each part of a release that is missing or at another version, or nothing. Looks at the
        programs and files themselves, without the bootstrapper's own checks.

    .PARAMETER SourcePath
        The release: the folder of ReleaseManifest.psd1.

    .PARAMETER LocalAppData
        The folder that holds nvim and nvim-data.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $SourcePath,
        [string] $LocalAppData = $env:LOCALAPPDATA
    )

    # Programs, installed for the whole machine (ADR-031).
    $release = Import-PowerShellDataFile -LiteralPath (Join-Path $SourcePath 'ReleaseManifest.psd1')
    $programs = [ordered] @{ nvim = $release.Neovim.Version; 'tree-sitter' = $release.TreeSitterCli.Version }
    foreach ($dependency in $release.Dependencies) { $programs[$dependency.Command] = $dependency.TestedVersion }
    foreach ($name in $programs.Keys) {
        $path = Get-MachineCommand -Name $name
        if (-not $path) {
            "$name is not on the PATH of the machine."
            continue
        }
        if ($path.StartsWith("$env:USERPROFILE\", [System.StringComparison]::OrdinalIgnoreCase)) {
            "$name is in the user profile: $path."
        }
        $argument = if ($name -eq 'zig') { 'version' } else { '--version' }
        $version = @(& $path $argument) -join ' '
        if ($version -notmatch "(?<![\d.])$([regex]::Escape($programs[$name]))(?!\d)") {
            "$path reports '$version', not $($programs[$name])."
        }
    }

    # Configuration, byte for byte.
    $source = (Get-Item -LiteralPath (Join-Path $SourcePath 'config')).FullName
    foreach ($file in Get-ChildItem -LiteralPath $source -Recurse -File) {
        $relative = $file.FullName.Substring($source.Length + 1)
        $live = Join-Path $LocalAppData "nvim\$relative"
        if (-not (Test-Path -LiteralPath $live) -or
            (Get-FileHash -LiteralPath $live).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            "The configuration file $relative is missing or different."
        }
    }

    # Plugins, Mason tools, and parsers.
    $data = Join-Path $LocalAppData 'nvim-data'
    $git = Get-MachineCommand -Name 'git'
    $lock = [System.IO.File]::ReadAllText("$source\lazy-lock.json") | ConvertFrom-Json
    foreach ($plugin in $lock.PSObject.Properties) {
        $folder = "$data\lazy\$($plugin.Name)\.git"
        $commit = if ($git -and (Test-Path -LiteralPath $folder)) { & $git --git-dir $folder rev-parse HEAD }
        if ($commit -ne $plugin.Value.commit) { "The plugin $($plugin.Name) is at '$commit', not $($plugin.Value.commit)." }
    }
    $pins = [System.IO.File]::ReadAllText("$source\lua\config\pins.lua")
    foreach ($match in [regex]::Matches($pins, "(?m)^\s*\['([^']+)'\] = '([^']+)',")) {
        $name = $match.Groups[1].Value
        $version = $match.Groups[2].Value
        $receipt = "$data\mason\packages\$name\mason-receipt.json"
        if (-not (Test-Path -LiteralPath $receipt) -or -not [System.IO.File]::ReadAllText($receipt).Contains("@$version")) {
            "The Mason tool $name is not installed at $version."
        }
    }
    foreach ($match in [regex]::Matches($pins, "(?m)^\s*'([^']+)',")) {
        $name = $match.Groups[1].Value
        if (-not (Test-Path -LiteralPath "$data\site\parser\$name.so")) { "The parser $name is missing." }
    }
}

function Set-MediumIntegrity {
    <#
    .SYNOPSIS
        Lowers this process, and every process it starts afterwards, to the medium integrity level of a normal session.

    .DESCRIPTION
        runas.exe /trustlevel denies the administrator rights, but in Windows Sandbox it keeps the high integrity level.
        This cannot be undone for the process.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Works only in Windows Sandbox, and only takes rights away from this process.')]
    [CmdletBinding()]
    param()

    Assert-Sandbox
    $type = Add-Type -Namespace NvimBootstrap -Name Token -PassThru -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Label { public IntPtr Sid; public uint Attributes; }
[DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
[DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
[DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr memory);
[DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
[DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool ConvertStringSidToSid(string text, out IntPtr sid);
[DllImport("advapi32.dll", SetLastError = true)] static extern bool SetTokenInformation(IntPtr token, int kind, ref Label label, int size);
static void Check(bool ok) { if (!ok) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error()); }
public static void SetIntegrity(string level) {
    IntPtr token = IntPtr.Zero, sid = IntPtr.Zero;
    try {
        Check(OpenProcessToken(GetCurrentProcess(), 0x0088, out token)); // TOKEN_QUERY, TOKEN_ADJUST_DEFAULT
        Check(ConvertStringSidToSid(level, out sid));
        Label label = new Label { Sid = sid, Attributes = 0x20 };        // SE_GROUP_INTEGRITY
        Check(SetTokenInformation(token, 25, ref label, Marshal.SizeOf(label))); // TokenIntegrityLevel
    }
    finally {
        if (sid != IntPtr.Zero) LocalFree(sid);
        if (token != IntPtr.Zero) CloseHandle(token);
    }
}
'@
    # Add-Type also returns the nested type.
    @($type | Where-Object { $_.Name -eq 'Token' })[0]::SetIntegrity('S-1-16-8192')
}

function Get-ElevationProblem {
    <#
    .SYNOPSIS
        Returns a text for each sign that a process is elevated, or nothing.

    .PARAMETER GroupLine
        What whoami /groups /fo csv /nh wrote in that process.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $GroupLine
    )

    $groups = @($GroupLine | Where-Object { $_ -match '\S' } | ConvertFrom-Csv -Header Name, Type, Sid, Attributes)
    $administrators = @($groups | Where-Object { $_.Sid -eq 'S-1-5-32-544' })
    if ($administrators | Where-Object { $_.Attributes -notmatch 'deny only' }) {
        'The process has administrator rights.'
    }
    $level = @($groups | Where-Object { $_.Sid -like 'S-1-16-*' } | ForEach-Object { $_.Sid })
    if (($level -join ', ') -ne 'S-1-16-8192') {
        "The process does not have the medium integrity level S-1-16-8192, but '$($level -join ', ')'."
    }
}

function Test-FolderWritable {
    <#
    .SYNOPSIS
        Tries whether this process may add a file to a folder and to every folder in it, and write every file in them.

    .DESCRIPTION
        Changes no content. Its own test files are deleted when they are closed. A file with the read-only attribute,
        such as those of Git, loses it for the test and gets it back.

        Returns Path, Checked (the number of files and folders), and Problems.

    .PARAMETER Path
        The folder.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $result = [pscustomobject] @{ Path = $Path; Checked = 0; Problems = @() }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        $result.Problems = @("$Path does not exist.")
        return $result
    }
    # The prefix allows paths over 260 characters, which Mason tools have.
    $root = [System.IO.DirectoryInfo] ('\\?\' + [System.IO.Path]::GetFullPath($Path))
    $failed = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($root) + @($root.EnumerateFileSystemInfos('*', 'AllDirectories'))) {
        $result.Checked++
        $attributes = $item.Attributes
        $readOnly = $item -is [System.IO.FileInfo] -and ($attributes -band [System.IO.FileAttributes]::ReadOnly)
        try {
            if ($item -is [System.IO.DirectoryInfo]) {
                $file = [System.IO.Path]::Combine($item.FullName, [guid]::NewGuid().ToString('N'))
                [System.IO.File]::Create($file, 1, [System.IO.FileOptions]::DeleteOnClose).Dispose()
            }
            else {
                if ($readOnly) { $item.Attributes = [System.IO.FileAttributes]::Normal }
                try { $item.Open('Open', 'Write', 'ReadWrite').Dispose() }
                finally { if ($readOnly) { $item.Attributes = $attributes } }
            }
        }
        catch {
            $failed.Add("$($item.FullName.Substring(4)): $($_.Exception.GetBaseException().Message)")
        }
    }
    if ($failed.Count) {
        $result.Problems = @("$($failed.Count) of $($result.Checked) files and folders in $Path are not writable. First: $($failed[0])")
    }
    return $result
}

function Invoke-Unelevated {
    <#
    .SYNOPSIS
        Runs a script in the sandbox without administrator rights, waits for it, and returns the object it wrote.

    .DESCRIPTION
        UAC is off in Windows Sandbox, so every normal way to start a program, also a scheduled task with limited rights,
        gives an elevated process. runas.exe /trustlevel denies the administrator rights. The script itself must call
        Set-MediumIntegrity and check the result (Get-ElevationProblem).

    .PARAMETER ScriptPath
        The script. It gets -OutputPath, the JSON file to write, which must appear only when it is complete.

    .PARAMETER ResultPath
        The result folder.

    .PARAMETER Name
        The name of the JSON file, without .json.

    .PARAMETER TimeoutSeconds
        How long the script may take.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $ScriptPath,
        [Parameter(Mandatory)] [string] $ResultPath,
        [Parameter(Mandatory)] [string] $Name,
        [int] $TimeoutSeconds = 900
    )

    Assert-Sandbox
    $output = Join-Path $ResultPath "$Name.json"
    $command = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive " +
        "-ExecutionPolicy Bypass -File $ScriptPath -OutputPath $output"
    # 0x20000 is a normal user. runas.exe does not wait for the script.
    $runas = Start-Process -FilePath "$env:SystemRoot\System32\runas.exe" -PassThru -Wait -WindowStyle Hidden `
        -ArgumentList '/trustlevel:0x20000', "`"$command`""
    if ($runas.ExitCode -ne 0) {
        throw "runas.exe failed with exit code $($runas.ExitCode)."
    }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $output)) {
        if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw "$ScriptPath wrote no result within $TimeoutSeconds seconds."
        }
        Start-Sleep -Seconds 1
    }
    return ([System.IO.File]::ReadAllText($output) | ConvertFrom-Json)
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
    Test-SandboxOpen, Wait-SandboxClosed, Wait-SandboxResult, Assert-Sandbox, Install-WinGetPackage, Get-MachineCommand,
    Invoke-Bootstrapper, Get-RunProblem, Get-InstallProblem, Write-SandboxResult, Stop-Sandbox, Set-KeepAwake,
    Disable-SmartAppControl, Invoke-Unelevated, Set-MediumIntegrity, Get-ElevationProblem, Test-FolderWritable
