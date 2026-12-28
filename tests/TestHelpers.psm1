#Requires -Version 5.1
# Helpers shared by the test suites: importing the module under test, the sandbox with its isolation guard, mock
# output built from tests/Fixtures, and snapshots that prove no file was lost.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Variables pointed into the sandbox, and the sandbox folder each one uses. The names are short because Neovim names
# each compiled Lua file in its cache after the full path of the source, and fails when the cache file's own path
# passes the Windows limit of 260 characters.
$script:RedirectedVariables = [ordered] @{
    LOCALAPPDATA    = 'l'
    XDG_CONFIG_HOME = 'x'
    XDG_DATA_HOME   = 'd'
}

# Variables removed in the sandbox. Neovim falls back to LOCALAPPDATA or its default name without them, so a value set
# on the developer's machine cannot lead it out of the sandbox.
$script:ClearedVariables = @('XDG_STATE_HOME', 'NVIM_APPNAME')

# Neovim's cache folder is %TEMP%\nvim without this variable. To stay below the same limit, the variable names the
# sandbox's cache folder through TestDrive's short (8.3) name.
$script:CacheVariable = 'XDG_CACHE_HOME'
$script:CacheFolder = 'c'

function Import-ModuleUnderTest {
    <#
    .SYNOPSIS
        Imports a fresh copy of NeovimBootstrap from this repository.

    .PARAMETER SourcePath
        The folder to import it from. Default: src. The module installs the release that is in its own folder.
    #>
    [CmdletBinding()]
    param(
        [string] $SourcePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'src')
    )

    # -Force replaces only a module that was imported from the same folder.
    Remove-Module -Name NeovimBootstrap -Force -ErrorAction SilentlyContinue
    $manifestPath = Join-Path $SourcePath 'NeovimBootstrap.psd1'
    # -Global: without it, the module would be visible only inside this helper module.
    Import-Module -Name $manifestPath -Force -Global
}

function Get-ShortFolderPath {
    # Returns the short (8.3) path of an existing folder, or its normal path on a drive without short names.
    param([Parameter(Mandatory)] [string] $Path)

    (New-Object -ComObject Scripting.FileSystemObject).GetFolder($Path).ShortPath
}

function Assert-PathInside {
    # Throws unless Path is strictly inside Root and no existing folder between them is a junction or symbolic link.
    param(
        [Parameter(Mandatory)] [string] $Root,
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Path,
        [Parameter(Mandatory)] [string] $Label
    )

    if (-not $Path -or -not [System.IO.Path]::IsPathRooted($Path)) {
        throw "Test isolation guard: $Label is not set to a full path (value: '$Path')."
    }

    $fullRoot = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
    $fullPath = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    # The short name of Root is the same folder, so a path below it is compared by Root's full name.
    if (Test-Path -LiteralPath $fullRoot -PathType Container) {
        $shortRoot = Get-ShortFolderPath -Path $fullRoot
        if ($fullPath.StartsWith("$shortRoot\", [System.StringComparison]::OrdinalIgnoreCase)) {
            $fullPath = $fullRoot + $fullPath.Substring($shortRoot.Length)
        }
    }
    if (-not $fullPath.StartsWith("$fullRoot\", [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Test isolation guard: $Label resolves to '$fullPath', which is outside '$fullRoot'."
    }

    $current = $fullPath
    while ($current.Length -gt $fullRoot.Length) {
        if (Test-Path -LiteralPath $current) {
            $attributes = [System.IO.File]::GetAttributes($current)
            if ($attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                throw "Test isolation guard: $Label goes through the link '$current'."
            }
        }
        $current = [System.IO.Path]::GetDirectoryName($current)
    }
}

function Assert-TestSandbox {
    <#
    .SYNOPSIS
        The isolation guard. Throws unless the environment, and any extra paths, stay inside TestDrive.

    .DESCRIPTION
        Integration tests call this before doing anything. TestDrive itself is below the user profile (in the
        temporary folder), so the guard requires every path to be inside TestDrive rather than only outside the
        profile.

    .PARAMETER TestDrivePath
        The real path of Pester's TestDrive: $TestDrive.

    .PARAMETER Path
        Further paths the test is about to use.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $TestDrivePath,
        [string[]] $Path = @()
    )

    Assert-PathInside -Root ([System.IO.Path]::GetTempPath()) -Path $TestDrivePath -Label 'TestDrive'

    foreach ($name in @($script:RedirectedVariables.Keys) + $script:CacheVariable) {
        $value = [string] [Environment]::GetEnvironmentVariable($name)
        Assert-PathInside -Root $TestDrivePath -Path $value -Label $name
    }
    foreach ($name in $script:ClearedVariables) {
        if ([Environment]::GetEnvironmentVariable($name)) {
            throw "Test isolation guard: $name must not be set in a sandbox."
        }
    }
    foreach ($item in $Path) {
        Assert-PathInside -Root $TestDrivePath -Path $item -Label "path '$item'"
    }
}

function Enter-TestSandbox {
    <#
    .SYNOPSIS
        Creates a new sandbox folder inside TestDrive and points the environment of this process into it.

    .DESCRIPTION
        Returns an object with the sandbox Root. Pass it to Exit-TestSandbox in AfterEach or AfterAll.

    .PARAMETER TestDrivePath
        The real path of Pester's TestDrive: $TestDrive.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $TestDrivePath
    )

    # Checked before anything is created or changed.
    Assert-PathInside -Root ([System.IO.Path]::GetTempPath()) -Path $TestDrivePath -Label 'TestDrive'

    # The first unused number: 1, 2, and so on.
    $number = 1
    while (Test-Path -LiteralPath (Join-Path $TestDrivePath $number)) { $number++ }
    $root = Join-Path $TestDrivePath $number
    $cachePath = Join-Path (Get-ShortFolderPath -Path $TestDrivePath) "$number\$script:CacheFolder"
    $original = @{}
    foreach ($name in @($script:RedirectedVariables.Keys) + $script:CacheVariable + $script:ClearedVariables) {
        $original[$name] = [Environment]::GetEnvironmentVariable($name)
    }
    $sandbox = [pscustomobject] @{ Root = $root; OriginalEnvironment = $original }

    try {
        foreach ($name in $script:RedirectedVariables.Keys) {
            $folder = Join-Path $root $script:RedirectedVariables[$name]
            New-Item -ItemType Directory -Path $folder | Out-Null
            [Environment]::SetEnvironmentVariable($name, $folder)
        }
        New-Item -ItemType Directory -Path $cachePath | Out-Null
        [Environment]::SetEnvironmentVariable($script:CacheVariable, $cachePath)
        foreach ($name in $script:ClearedVariables) {
            [Environment]::SetEnvironmentVariable($name, $null)
        }
        Assert-TestSandbox -TestDrivePath $TestDrivePath
    }
    catch {
        Exit-TestSandbox -Sandbox $sandbox
        throw
    }

    return $sandbox
}

function Exit-TestSandbox {
    <#
    .SYNOPSIS
        Restores the environment saved by Enter-TestSandbox and removes the sandbox's cache folder.

    .DESCRIPTION
        Pester removes the rest with TestDrive. It cannot delete the cache: by the long path of TestDrive, some cache
        files pass 260 characters. The prefix \\?\ used here turns that limit off.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [pscustomobject] $Sandbox
    )

    foreach ($name in $Sandbox.OriginalEnvironment.Keys) {
        [Environment]::SetEnvironmentVariable($name, $Sandbox.OriginalEnvironment[$name])
    }
    $cachePath = Join-Path $Sandbox.Root $script:CacheFolder
    if (Test-Path -LiteralPath $cachePath) {
        Assert-PathInside -Root $Sandbox.Root -Path $cachePath -Label 'the cache folder'
        [System.IO.Directory]::Delete("\\?\$cachePath", $true)
    }
}

function Get-FixtureOutput {
    <#
    .SYNOPSIS
        Returns a fixture as the result of an external program: Output (an array of lines) and ExitCode.

    .PARAMETER Name
        A fixture name from tests\Fixtures\Fixtures.psd1.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Name
    )

    $fixtureRoot = Join-Path $PSScriptRoot 'Fixtures'
    $index = Import-PowerShellDataFile -LiteralPath (Join-Path $fixtureRoot 'Fixtures.psd1')
    if (-not $index.ContainsKey($Name)) {
        throw "Fixture '$Name' is not listed in Fixtures.psd1."
    }
    $fixture = $index[$Name]
    if (-not $fixture.ContainsKey('File')) {
        throw "Fixture '$Name' has no output file."
    }

    # ReadAllLines reads UTF-8 and accepts both LF and CRLF, so git's line ending conversion does not matter.
    [pscustomobject] @{
        Output   = [System.IO.File]::ReadAllLines((Join-Path $fixtureRoot $fixture.File))
        ExitCode = $fixture.ExitCode
    }
}

function Add-StoreAliasStub {
    <#
    .SYNOPSIS
        Creates a stand-in for the Microsoft Store python.exe alias in the current sandbox and returns its path.

    .DESCRIPTION
        The stand-in is an empty file at the alias's usual place below LOCALAPPDATA. It must never be run. The test
        adds its folder to PATH if it needs the alias to be found.

    .PARAMETER TestDrivePath
        The real path of Pester's TestDrive: $TestDrive.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $TestDrivePath
    )

    Assert-TestSandbox -TestDrivePath $TestDrivePath

    $folder = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    $path = Join-Path $folder 'python.exe'
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    New-Item -ItemType File -Path $path | Out-Null
    return $path
}

function Get-SampleReleaseManifest {
    <#
    .SYNOPSIS
        Returns a small release manifest for unit tests, in the shape Get-ReleaseManifest is expected to return.

    .DESCRIPTION
        The versions are test data, not pins. Neovim is 0.12.6 because the fixtures named same, older, and newer
        compare with it.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    return @{
        ReleaseVersion = '1.0.0'
        Neovim         = @{ WinGetId = 'Neovim.Neovim'; Version = '0.12.6' }
        TreeSitterCli  = @{ WinGetId = 'tree-sitter.tree-sitter-cli'; Version = '0.27.2' }
        Dependencies   = @(
            @{ Name = 'Git'; WinGetId = 'Git.Git'; Command = 'git'; MinimumVersion = '2.19.0'; TestedVersion = '2.56.1' }
            @{ Name = 'Python'; WinGetId = 'Python.Python.3.14'; Command = 'python'; MinimumVersion = '3.10'; TestedVersion = '3.14.10' }
        )
    }
}

function Edit-ReleasePin {
    # Replaces the one value in a file that Pattern finds between its groups "before" and "after". Throws if there is
    # not exactly one, or if it already has the new value.
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Pattern,
        [Parameter(Mandatory)] [string] $Value
    )

    $text = [System.IO.File]::ReadAllText($Path)
    $found = [regex]::Matches($text, "(?m)(?<before>$Pattern')(?<value>[^']+)'")
    if ($found.Count -ne 1) {
        throw "PreviousRelease.psd1: $Path has $($found.Count) matches for $Pattern, not 1."
    }
    $current = $found[0].Groups['value']
    if ($current.Value -eq $Value) {
        throw "PreviousRelease.psd1: $Value is also the pin of the current release ($Pattern). Choose an older one."
    }
    # WriteAllText writes UTF-8 without a BOM, and the line endings stay as they are.
    [System.IO.File]::WriteAllText($Path, $text.Remove($current.Index, $current.Length).Insert($current.Index, $Value))
}

function New-PreviousRelease {
    <#
    .SYNOPSIS
        Creates the earlier release of the upgrade tests (FR-02) in a new folder: a copy of src\ with the pins in
        tests\Fixtures\PreviousRelease.psd1.

    .DESCRIPTION
        Only the pins and the release version differ; the code is the current one. Import-ModuleUnderTest -SourcePath
        imports it. Copy-CurrentRelease then turns the folder into the current release.

    .PARAMETER Path
        The folder to create. It must not exist.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Creates a new folder for a test and never replaces one.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (Test-Path -LiteralPath $Path) {
        throw "Cannot create the previous release: $Path already exists."
    }
    $pins = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'Fixtures\PreviousRelease.psd1')
    New-Item -ItemType Directory -Path $Path | Out-Null
    Copy-CurrentRelease -Path $Path

    $manifest = Join-Path $Path 'ReleaseManifest.psd1'
    Edit-ReleasePin -Path $manifest -Pattern '^\s*ReleaseVersion\s*=\s*' -Value $pins.ReleaseVersion
    foreach ($name in 'Neovim', 'TreeSitterCli') {
        Edit-ReleasePin -Path $manifest -Pattern "^\s*$name\s*=.*\bVersion = " -Value $pins[$name]
    }
    $lockPath = Join-Path $Path 'config\lazy-lock.json'
    foreach ($name in $pins.Plugins.Keys) {
        # The lockfile uses double quotes, so it is changed by the current commit instead.
        $lock = [System.IO.File]::ReadAllText($lockPath)
        $current = ($lock | ConvertFrom-Json).$name.commit
        if ($current -eq $pins.Plugins[$name]) {
            throw "PreviousRelease.psd1: $name has the commit of the current release. Choose an older one."
        }
        [System.IO.File]::WriteAllText($lockPath, $lock.Replace($current, $pins.Plugins[$name]))
    }
    foreach ($name in $pins.MasonTools.Keys) {
        Edit-ReleasePin -Path (Join-Path $Path 'config\lua\config\pins.lua') `
            -Pattern "^\s*\['$([regex]::Escape($name))'\] = " -Value $pins.MasonTools[$name]
    }
}

function Copy-CurrentRelease {
    <#
    .SYNOPSIS
        Copies the current release (src\) over an existing folder.

    .PARAMETER Path
        The folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    Copy-Item -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\*') -Destination $Path -Recurse -Force
}

function Get-FileSnapshot {
    <#
    .SYNOPSIS
        Returns the Path and SHA-256 Hash of every file under the given folders, sorted by path. A folder that does not
        exist has no files.

    .PARAMETER Path
        The folders.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string[]] $Path
    )

    foreach ($folder in $Path) {
        if (Test-Path -LiteralPath $folder) {
            Get-ChildItem -LiteralPath $folder -Recurse -Force -File | Sort-Object -Property FullName | ForEach-Object {
                [pscustomobject] @{
                    Path = $_.FullName
                    Hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                }
            }
        }
    }
}

function Get-LostFile {
    <#
    .SYNOPSIS
        Returns the path of every file in a snapshot that no longer exists with the same content, neither where it was
        nor at its place in a backup (NFR-04). Returns nothing when no file was lost.

    .PARAMETER Snapshot
        The files before the run (Get-FileSnapshot of the configuration and data folders).

    .PARAMETER ConfigPath
        The live configuration folder: config in a backup.

    .PARAMETER DataPath
        The live data folder: data in a backup.

    .PARAMETER BackupRoot
        The folder that holds the backups.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Snapshot,
        [Parameter(Mandatory)] [string] $ConfigPath,
        [Parameter(Mandatory)] [string] $DataPath,
        [Parameter(Mandatory)] [string] $BackupRoot
    )

    $backups = @()
    if (Test-Path -LiteralPath $BackupRoot) {
        $backups = @(Get-ChildItem -LiteralPath $BackupRoot -Directory | ForEach-Object { $_.FullName })
    }
    foreach ($file in $Snapshot) {
        $relative = $null
        foreach ($root in @{ Live = $ConfigPath; Name = 'config' }, @{ Live = $DataPath; Name = 'data' }) {
            if ($file.Path.StartsWith("$($root.Live)\", [System.StringComparison]::OrdinalIgnoreCase)) {
                $relative = $root.Name + $file.Path.Substring($root.Live.Length)
            }
        }
        if (-not $relative) {
            throw "$($file.Path) is in neither the configuration nor the data folder."
        }
        $candidates = @($file.Path) + @($backups | ForEach-Object { Join-Path $_ $relative })
        $found = @($candidates | Where-Object {
                (Test-Path -LiteralPath $_ -PathType Leaf) -and
                (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash -eq $file.Hash
            })
        if ($found.Count -eq 0) {
            $file.Path
        }
    }
}

Export-ModuleMember -Function Import-ModuleUnderTest, Assert-TestSandbox, Enter-TestSandbox, Exit-TestSandbox,
    Get-FixtureOutput, Add-StoreAliasStub, Get-SampleReleaseManifest, New-PreviousRelease, Copy-CurrentRelease,
    Get-FileSnapshot, Get-LostFile
