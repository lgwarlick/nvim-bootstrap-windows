#Requires -Version 5.1
# A fake machine for integration tests, dot-sourced in BeforeAll after Import-ModuleUnderTest. Everything of the module
# runs, with real files in a sandbox, except Invoke-ExternalProgram: WinGet, Neovim, Git, and the version commands are
# faked there. The fake Neovim installs small stand-ins for plugins, Mason tools, and parsers at their pinned versions,
# so steps 7 and 8 also run for real.
#
# The machine installs the release that is in the folder of the imported module. Changing that release later changes what
# the next run installs (Upgrade.Tests.ps1).
#
# $script:machine describes the machine and injects failures:
#   Versions       WinGet ID -> installed version
#   Unoffered      '<ID> <version>' that WinGet no longer offers
#   FailingInstall WinGet IDs whose install fails
#   RefusesOlder   WinGet refuses to install an older version over a newer one
#   Running        a Neovim window is open
#   Closes         the user closes Neovim when asked; otherwise the user cancels
#   Hooks          event -> script block, run after the fake did its work. What it returns replaces the program's
#                  result. Events: 'install <ID>', plugins, mason, parsers, start.
#   Calls          the winget install and uninstall calls so far

function New-ProgramResult {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only creates an object.')]
    param([string[]] $Output = @(), [string[]] $ErrorOutput = @(), [int] $ExitCode = 0)

    [pscustomobject] @{ Output = $Output; ErrorOutput = $ErrorOutput; ExitCode = $ExitCode }
}

function Write-MachineFile {
    param([string] $Path, [string] $Content)

    [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [System.IO.File]::WriteAllText($Path, $Content)
}

function Enter-FakeMachine {
    # Creates the sandbox and the machine: every program installed at the release's version, no configuration.
    # Older Neovim: change $script:machine.Versions afterwards.
    $release = InModuleScope NeovimBootstrap { Get-ReleaseManifest }
    $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
    $script:machine = @{
        Sandbox        = $sandbox
        SavedPath      = $env:PATH
        SavedPrograms  = $env:ProgramFiles
        Bin            = Join-Path $sandbox.Root 'bin'
        Paths          = InModuleScope NeovimBootstrap { Get-NeovimPath }
        BackupRoot     = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups'
        Release        = $release
        Commands       = @{ $release.Neovim.WinGetId = 'nvim'; $release.TreeSitterCli.WinGetId = 'tree-sitter' }
        Versions       = @{
            $release.Neovim.WinGetId        = $release.Neovim.Version
            $release.TreeSitterCli.WinGetId = $release.TreeSitterCli.Version
        }
        Unoffered      = @()
        FailingInstall = @()
        RefusesOlder   = $false
        Running        = $false
        Closes         = $true
        Hooks          = @{}
        Calls          = New-Object System.Collections.Generic.List[string]
        Locks          = New-Object System.Collections.Generic.List[System.IO.FileStream]
        Moved          = 0
    }
    foreach ($dependency in $release.Dependencies) {
        $script:machine.Commands[$dependency.WinGetId] = $dependency.Command
        $script:machine.Versions[$dependency.WinGetId] = $dependency.TestedVersion
    }
    Assert-TestSandbox -TestDrivePath $TestDrive -Path $machine.Paths.Config, $machine.Paths.Data, $machine.BackupRoot
    # Programs are looked up on PATH as real, empty files. Neovim is also looked for under Program Files.
    $env:PATH = $script:machine.Bin
    $env:ProgramFiles = Join-Path $sandbox.Root 'Program Files'
    foreach ($id in @($script:machine.Versions.Keys)) { Install-MachineProgram -Id $id }

    Mock -ModuleName NeovimBootstrap Invoke-ExternalProgram {
        $name = [System.IO.Path]::GetFileNameWithoutExtension($FilePath)
        switch ($name) {
            'winget' { return Invoke-MachineWinGet -ArgumentList $ArgumentList }
            'nvim' { return Invoke-MachineNeovim -ArgumentList $ArgumentList }
        }
        if ($name -eq 'git' -and $ArgumentList -contains 'rev-parse') {
            $commit = Join-Path $ArgumentList[1] 'commit'
            if (-not (Test-Path -LiteralPath $commit)) { return New-ProgramResult -ExitCode 128 }
            return New-ProgramResult -Output ([System.IO.File]::ReadAllText($commit))
        }
        $id = @($script:machine.Commands.Keys | Where-Object { $script:machine.Commands[$_] -eq $name })
        if ($id.Count -ne 1) { throw "Unexpected program: $FilePath $ArgumentList" }
        New-ProgramResult -Output $script:machine.Versions[$id[0]]
    }
    Mock -ModuleName NeovimBootstrap Update-SessionPath { }
    Mock -ModuleName NeovimBootstrap Test-IsElevated { $true }
    Mock -ModuleName NeovimBootstrap Test-SupportedArchitecture { $true }
    Mock -ModuleName NeovimBootstrap Test-WinGetAvailable { $true }
    Mock -ModuleName NeovimBootstrap Test-SmartAppControl { $false }
    Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $true }
    Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $script:machine.Running }
    Mock -ModuleName NeovimBootstrap Confirm-NeovimClosed {
        if ($script:machine.Closes) { $script:machine.Running = $false }
        $script:machine.Closes
    }
    Mock -ModuleName NeovimBootstrap Confirm-ConfigurationReplace { $true }
    Mock -ModuleName NeovimBootstrap Confirm-InterruptedRunRecovery { $true }
}

function Exit-FakeMachine {
    Unlock-MachineFile
    $env:PATH = $script:machine.SavedPath
    $env:ProgramFiles = $script:machine.SavedPrograms
    Exit-TestSandbox -Sandbox $script:machine.Sandbox
}

function Install-MachineProgram {
    param([string] $Id)

    Write-MachineFile -Path (Join-Path $script:machine.Bin "$($script:machine.Commands[$Id]).exe") -Content ''
}

function Move-MachineFileAside {
    # Tests delete nothing: a file that must be missing is moved out of the way.
    param([string] $Path)

    $script:machine.Moved++
    $aside = Join-Path $script:machine.Sandbox.Root "aside\$($script:machine.Moved)"
    [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $aside))
    [System.IO.File]::Move($Path, $aside)
}

function Uninstall-MachineProgram {
    param([string] $Id)

    $script:machine.Versions.Remove($Id)
    Move-MachineFileAside -Path (Join-Path $script:machine.Bin "$($script:machine.Commands[$Id]).exe")
}

function Lock-MachineFile {
    # Keeps a file open, as a program that uses it would. Share: None also stops it from being read.
    param([string] $Path, [System.IO.FileShare] $Share = 'None')

    $script:machine.Locks.Add([System.IO.File]::Open($Path, 'Open', 'Read', $Share))
}

function Unlock-MachineFile {
    foreach ($lock in $script:machine.Locks) { $lock.Dispose() }
    $script:machine.Locks.Clear()
}

function Add-MachineUserSetup {
    # The user's own setup: every backup item, and history, which no run may touch.
    $config = $script:machine.Paths.Config
    $data = $script:machine.Paths.Data
    Write-MachineFile -Path "$config\init.lua" -Content "-- my config`n"
    Write-MachineFile -Path "$config\lua\me\keys.lua" -Content "-- my keys`n"
    Write-MachineFile -Path "$data\lazy\mine\init.lua" -Content 'my plugin'
    Write-MachineFile -Path "$data\mason\packages\mine\tool.txt" -Content 'my tool'
    Write-MachineFile -Path "$data\site\parser\lua.so" -Content 'my parser'
    # The same name as a file that every run writes.
    Write-MachineFile -Path "$data\site\parser-info\yaml.revision" -Content 'my revision'
    Write-MachineFile -Path "$data\site\queries\lua\highlights.scm" -Content 'my queries'
    Write-MachineFile -Path "$data\shada\main.shada" -Content 'my history'
}

function Invoke-MachineHook {
    # Runs the hook for an event, and returns its result or the default one.
    param([string] $Name, [pscustomobject] $Default = (New-ProgramResult))

    if ($script:machine.Hooks.ContainsKey($Name)) {
        $result = & $script:machine.Hooks[$Name]
        if ($result) { return $result }
    }
    return $Default
}

function Invoke-MachineWinGet {
    param([string[]] $ArgumentList)

    $command = $ArgumentList[0]
    $id = $ArgumentList[2]
    $installed = $script:machine.Versions[$id]
    $version = $null
    if ($ArgumentList -contains '--version') { $version = $ArgumentList[[array]::IndexOf($ArgumentList, '--version') + 1] }
    $offered = "$id $version" -notin $script:machine.Unoffered

    if ($command -eq 'show') {
        $fixture = if ($offered) { 'winget-show-neovim-offered' } else { 'winget-show-version-not-offered' }
        return Get-FixtureOutput -Name $fixture | Add-Member -NotePropertyName ErrorOutput -NotePropertyValue @() -PassThru
    }
    if ($command -eq 'list') {
        if (-not $installed) {
            $result = Get-FixtureOutput -Name 'winget-list-not-installed'
            return New-ProgramResult -Output $result.Output -ExitCode $result.ExitCode
        }
        $lines = (Get-FixtureOutput -Name 'winget-list-neovim-same-no-update').Output
        return New-ProgramResult -Output @($lines -replace '0\.12\.6', $installed)
    }

    $script:machine.Calls.Add("$command $id $version".Trim())
    if ($command -eq 'uninstall') {
        Uninstall-MachineProgram -Id $id
        return New-ProgramResult
    }
    if (-not $offered -or $id -in $script:machine.FailingInstall) {
        return New-ProgramResult -Output 'The download failed.' -ExitCode -2147012889
    }
    if ($script:machine.RefusesOlder -and $installed -and [version] $installed -gt [version] $version) {
        return New-ProgramResult -Output 'A higher version is already installed.' -ExitCode -1978334962
    }
    $script:machine.Versions[$id] = $version
    Install-MachineProgram -Id $id
    Invoke-MachineHook -Name "install $id"
}

function Invoke-MachineNeovim {
    param([string[]] $ArgumentList)

    $data = $script:machine.Paths.Data
    $source = Join-Path (Get-Module -Name NeovimBootstrap).ModuleBase 'config'
    $pinPath = "$source\lua\config\pins.lua"
    $text = $ArgumentList -join ' '
    # Parser revisions follow the nvim-treesitter commit.
    $lock = [System.IO.File]::ReadAllText("$source\lazy-lock.json") | ConvertFrom-Json
    $revision = $lock.'nvim-treesitter'.commit.Substring(0, 8)

    if ($ArgumentList -contains '--version') {
        $lines = (Get-FixtureOutput -Name 'nvim-version-same').Output
        return New-ProgramResult -Output @($lines -replace '0\.12\.6', $script:machine.Versions[$script:machine.Release.Neovim.WinGetId])
    }
    if ($ArgumentList -contains '--clean') {
        return New-ProgramResult -Output $script:machine.Paths.Config, $data
    }
    if ($text -match '\+Lazy! restore ([^+]+) \+qa!') {
        foreach ($name in $Matches[1].Split(' ')) {
            Write-MachineFile -Path "$data\lazy\$name\.git\commit" -Content $lock.$name.commit
        }
        # blink.cmp's matcher, and nvim-treesitter's list of parser revisions.
        $matcher = "$data\lazy\blink.cmp\target\release"
        Write-MachineFile -Path "$matcher\libblink_cmp_fuzzy.dll" -Content 'matcher'
        $hash = (Get-FileHash -LiteralPath "$matcher\libblink_cmp_fuzzy.dll" -Algorithm SHA256).Hash
        Write-MachineFile -Path "$matcher\libblink_cmp_fuzzy.dll.sha256" -Content "$hash  matcher"
        Write-MachineFile -Path "$matcher\version" -Content 'v1.0.0'
        $parsers = InModuleScope NeovimBootstrap -Parameters @{ Path = $pinPath } {
            param($Path) Get-TreeSitterParserPin -Path $Path
        }
        Write-MachineFile -Path "$data\lazy\nvim-treesitter\lua\nvim-treesitter\parsers.lua" -Content (
            @($parsers | ForEach-Object { "  $_ = {`n      revision = '$revision-$_',`n  }," }) -join "`n")
        return Invoke-MachineHook -Name 'plugins'
    }
    if ($ArgumentList -contains '+MasonUpdate') {
        $pins = InModuleScope NeovimBootstrap -Parameters @{ Path = $pinPath } { param($Path) Get-MasonPin -Path $Path }
        $registry = "$data\mason\registries\github\$($pins.Registry.Repository.Replace('/', '\'))"
        Write-MachineFile -Path "$registry\registry.json" -Content '[]'
        Write-MachineFile -Path "$registry\info.json" -Content "{ `"version`": `"$($pins.Registry.Version)`" }"
        foreach ($match in [regex]::Matches($text, '([\w-]+)@(\S+)')) {
            Write-MachineFile -Path "$data\mason\packages\$($match.Groups[1].Value)\mason-receipt.json" `
                -Content "{ `"source`": { `"id`": `"pkg:generic/x@$($match.Groups[2].Value)`" } }"
        }
        return Invoke-MachineHook -Name 'mason'
    }
    if ($text -match "nvim-treesitter'\)\.install\(\{ '([^}]+)' \}") {
        foreach ($name in $Matches[1] -split "', '") {
            Write-MachineFile -Path "$data\site\parser\$name.so" -Content 'parser'
            Write-MachineFile -Path "$data\site\parser-info\$name.revision" -Content "$revision-$name"
            Write-MachineFile -Path "$data\site\queries\$name\highlights.scm" -Content 'queries'
        }
        return Invoke-MachineHook -Name 'parsers'
    }
    if ($text -like '*+autocmd VimEnter*') {
        return Invoke-MachineHook -Name 'start'
    }
    throw "Unexpected nvim $text"
}

function Wait-NextSecond {
    # Each run's log and backup are named by the second it started; neither is ever overwritten.
    $start = (Get-Date).ToString('s')
    while ((Get-Date).ToString('s') -eq $start) { Start-Sleep -Milliseconds 50 }
}
