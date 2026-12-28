#Requires -Version 5.1
# Integration tests for steps 0-6 (PHASE-03-installation.md and PHASE-04-configuration.md, "Test Requirements"; FR-70
# for these steps). Runs the real orchestrator, release manifest, detection, installing, backup, and deployment
# functions with real files in a sandbox. Only the edges are faked: WinGet, the programs it would install, Neovim's
# answers, and the machine checks. A fake WinGet records each install, and the fake programs then report the installed
# version, so a second run sees the first run's result. Steps 7-8 need the real Neovim and the network, so they are
# faked here and tested in tests\Compatibility\Invoke-NeovimBootstrap.Tests.ps1.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    function Initialize-FakeMachine {
        # Fakes WinGet, the programs, and Neovim for a machine with nothing installed. Call in BeforeAll, after
        # Enter-TestSandbox.
        $manifest = InModuleScope NeovimBootstrap { Get-ReleaseManifest }
        # Command name -> WinGet ID and the version the program reports once installed.
        $script:programs = @{
            nvim          = @{ Id = $manifest.Neovim.WinGetId; Version = $manifest.Neovim.Version }
            'tree-sitter' = @{ Id = $manifest.TreeSitterCli.WinGetId; Version = $manifest.TreeSitterCli.Version }
        }
        foreach ($dependency in $manifest.Dependencies) {
            $script:programs[$dependency.Command] = @{ Id = $dependency.WinGetId; Version = $dependency.TestedVersion }
        }
        $script:installed = New-Object 'System.Collections.Generic.HashSet[string]'
        $script:installCalls = New-Object System.Collections.Generic.List[string]
        $script:computedPaths = InModuleScope NeovimBootstrap { Get-NeovimPath }

        Mock -ModuleName NeovimBootstrap Test-IsElevated { $true }
        Mock -ModuleName NeovimBootstrap Test-SupportedArchitecture { $true }
        Mock -ModuleName NeovimBootstrap Test-WinGetAvailable { $true }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
        Mock -ModuleName NeovimBootstrap Test-SmartAppControl { $false }
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $false }
        Mock -ModuleName NeovimBootstrap Test-PluginDataCurrent { $true }
        Mock -ModuleName NeovimBootstrap Invoke-PluginRestore { [pscustomobject] @{ Status = 'Unchanged'; Plugins = @() } }
        Mock -ModuleName NeovimBootstrap Install-MasonTools { [pscustomobject] @{ Status = 'Unchanged'; Tools = @() } }
        Mock -ModuleName NeovimBootstrap Install-TreeSitterParsers {
            [pscustomobject] @{ Status = 'Unchanged'; Parsers = @(); Blocked = @() }
        }
        Mock -ModuleName NeovimBootstrap Test-NeovimSetup { [pscustomobject] @{ Verified = $true; Problems = @() } }
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            switch ($Command) {
                'show' { return Get-FixtureOutput -Name 'winget-show-neovim-offered' }
                'list' {
                    if ($script:installed.Contains($Id)) { return Get-FixtureOutput -Name 'winget-list-neovim-same' }
                    return Get-FixtureOutput -Name 'winget-list-not-installed'
                }
                'install' {
                    $script:installCalls.Add($Id)
                    [void] $script:installed.Add($Id)
                    return [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
                }
            }
            throw "Unexpected winget $Command."
        }
        Mock -ModuleName NeovimBootstrap Find-Executable {
            $program = $script:programs[$Name]
            if ($program -and $script:installed.Contains($program.Id)) { return "X:\fake\$Name.exe" }
        }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { [version] $script:programs[$Command].Version }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
            if ($ArgumentList -contains '--clean') {
                # stdpath('config') and stdpath('data'), as Neovim answers for this environment.
                return [pscustomobject] @{
                    Output      = [string[]] @($script:computedPaths.Config, $script:computedPaths.Data)
                    ErrorOutput = [string[]] @()
                    ExitCode    = 0
                }
            }
            Get-FixtureOutput -Name 'nvim-version-same'
        }
    }

    function Add-UserSetup {
        # A user's own configuration and plugin data, as found before the first run.
        $files = @{
            (Join-Path $script:computedPaths.Config 'init.lua')                   = "-- my config`n"
            (Join-Path $script:computedPaths.Config 'lua\me\keys.lua')            = "-- my keys`n"
            (Join-Path $script:computedPaths.Data 'lazy\plugin\lua\plugin.lua')   = 'plugin'
            (Join-Path $script:computedPaths.Data 'site\parser\lua.dll')          = 'parser'
        }
        foreach ($path in $files.Keys) {
            New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
            [System.IO.File]::WriteAllText($path, $files[$path])
        }
    }

    function Get-TreeSnapshot {
        # Relative path, size, and hash of every file under a folder; nothing if it does not exist.
        param([string] $Path)

        if (-not (Test-Path -LiteralPath $Path)) { return @() }
        $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\')
        @(Get-ChildItem -LiteralPath $root -Recurse -Force -File | Sort-Object -Property FullName | ForEach-Object {
                '{0}|{1}|{2}' -f $_.FullName.Substring($root.Length + 1), $_.Length,
                    (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
            })
    }

    function Test-ReleaseConfiguration {
        InModuleScope NeovimBootstrap -Parameters @{ Config = $script:computedPaths.Config } {
            param($Config) Test-ConfigurationCurrent -ConfigPath $Config
        }
    }

    function Get-BackupFolder {
        $root = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups'
        if (-not (Test-Path -LiteralPath $root)) { return @() }
        @(Get-ChildItem -LiteralPath $root -Directory)
    }

    function Wait-NextSecond {
        # Each run's log and backup are named by the second it started; neither is ever overwritten.
        $start = (Get-Date).ToString('yyyyMMddHHmmss')
        while ((Get-Date).ToString('yyyyMMddHHmmss') -eq $start) {
            Start-Sleep -Milliseconds 50
        }
    }

    function Enter-FakeMachine {
        # Sandbox and environment for one Describe block. Returns what Exit-FakeMachine needs.
        $state = [pscustomobject] @{
            Path         = $env:PATH
            ProgramFiles = $env:ProgramFiles
            Sandbox      = Enter-TestSandbox -TestDrivePath $TestDrive
        }
        Assert-TestSandbox -TestDrivePath $TestDrive
        # Neovim is also looked for under Program Files; keep that lookup inside the sandbox.
        $env:ProgramFiles = Join-Path $state.Sandbox.Root 'Program Files'
        $env:PATH = ''
        return $state
    }

    function Exit-FakeMachine {
        param($State)

        $env:PATH = $State.Path
        $env:ProgramFiles = $State.ProgramFiles
        Exit-TestSandbox -Sandbox $State.Sandbox
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-NeovimBootstrap on a fresh machine' {
    BeforeAll {
        $state = Enter-FakeMachine
        Initialize-FakeMachine

        $first = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false }
        $firstInstalls = @($script:installCalls)
        $firstConfigurationCurrent = Test-ReleaseConfiguration
        Wait-NextSecond
        $script:installCalls.Clear()
        $second = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false }
        $secondInstalls = @($script:installCalls)
    }

    AfterAll {
        Exit-FakeMachine -State $state
    }

    It 'the first run exits 0 and installs every component once' {
        $first.ExitCode | Should -Be 0
        $expected = @($script:programs.Values | ForEach-Object { $_.Id } | Sort-Object)
        @($firstInstalls | Sort-Object) -join ',' | Should -Be ($expected -join ',')
    }

    It 'the first run deploys the configuration and makes no backup (FR-30)' {
        $firstConfigurationCurrent | Should -BeTrue
        @(Get-BackupFolder).Count | Should -Be 0
        $first.Message | Should -BeLike '*no backup needed*'
    }

    It 'the second run exits 0, changes nothing, and reports no changes (FR-70)' {
        $second.ExitCode | Should -Be 0
        $secondInstalls.Count | Should -Be 0
        $second.Message | Should -BeLike '*Nothing to change*'
        @(Get-BackupFolder).Count | Should -Be 0
    }

    It 'each run wrote its own log inside the sandbox' {
        $first.LogPath | Should -Exist
        $second.LogPath | Should -Exist
        $first.LogPath | Should -Not -Be $second.LogPath
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $first.LogPath, $second.LogPath
    }
}

Describe 'Invoke-NeovimBootstrap over an existing configuration and plugin data' {
    BeforeAll {
        $state = Enter-FakeMachine
        Initialize-FakeMachine
        Add-UserSetup
        $before = @{}
        foreach ($item in $script:computedPaths.BackupItems) { $before[$item.Name] = Get-TreeSnapshot -Path $item.Path }
        Mock -ModuleName NeovimBootstrap Confirm-ConfigurationReplace { $true }

        $first = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false }
        $backups = @(Get-BackupFolder)
        $firstConfigurationCurrent = Test-ReleaseConfiguration
        Wait-NextSecond
        $second = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false }
    }

    AfterAll {
        Exit-FakeMachine -State $state
    }

    It 'asks for approval, backs up, and deploys (FR-32, FR-33)' {
        $first.ExitCode | Should -Be 0
        Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 1 -Exactly -Scope Describe
        $backups.Count | Should -Be 1
        $firstConfigurationCurrent | Should -BeTrue
    }

    It 'leaves a verified backup with every original file in it' {
        $backup = $backups[0].FullName
        $manifestText = [System.IO.File]::ReadAllText((Join-Path $backup 'manifest.json'))
        $manifest = $manifestText | ConvertFrom-Json
        $verification = InModuleScope NeovimBootstrap -Parameters @{ Backup = $backup } {
            param($Backup) Test-ConfigurationBackup -Path $Backup
        }
        # Shown in the test output as the phase's completion evidence (PHASE-04-configuration.md).
        Write-Information -MessageData "manifest.json:`n$manifestText`nVerified: $($verification.Verified)" -InformationAction Continue

        $manifest.status | Should -Be 'verified'
        # The run finished, so the next run does not recover from it (FR-63).
        $manifest.runCompleted | Should -Not -BeNullOrEmpty
        $verification.Verified | Should -BeTrue
        foreach ($item in $script:computedPaths.BackupItems) {
            Get-TreeSnapshot -Path (Join-Path $backup $item.BackupPath) | Should -Be $before[$item.Name]
        }
    }

    It 'a rerun changes nothing and makes no new backup (FR-70)' {
        $second.ExitCode | Should -Be 0
        $second.Message | Should -BeLike '*Nothing to change*'
        @(Get-BackupFolder).Count | Should -Be 1
    }
}

Describe 'Invoke-NeovimBootstrap when replacing the configuration is declined' {
    BeforeAll {
        $state = Enter-FakeMachine
        Initialize-FakeMachine
        Add-UserSetup
        $before = Get-TreeSnapshot -Path $script:computedPaths.Config
        Mock -ModuleName NeovimBootstrap Confirm-ConfigurationReplace { $false }

        $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false }
    }

    AfterAll {
        Exit-FakeMachine -State $state
    }

    It 'exits 3 from step 0 with nothing moved and nothing installed (FR-33)' {
        $result.ExitCode | Should -Be 3
        Get-TreeSnapshot -Path $script:computedPaths.Config | Should -Be $before
        $script:installCalls.Count | Should -Be 0
        @(Get-BackupFolder).Count | Should -Be 0
    }
}

Describe 'Invoke-NeovimBootstrap when the backup cannot be verified' {
    BeforeAll {
        $state = Enter-FakeMachine
        Initialize-FakeMachine
        Add-UserSetup
        $before = @{}
        foreach ($item in $script:computedPaths.BackupItems) { $before[$item.Name] = Get-TreeSnapshot -Path $item.Path }
        Mock -ModuleName NeovimBootstrap Test-ConfigurationBackup {
            [pscustomobject] @{ Verified = $false; Problems = @('config: init.lua has different content.') }
        }

        $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false -Force }
    }

    AfterAll {
        Exit-FakeMachine -State $state
    }

    It 'exits 1 with every item moved back and nothing deployed (ROLLBACK.md)' {
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeLike '*could not be verified*moved back*'
        foreach ($item in $script:computedPaths.BackupItems) {
            Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
        }
    }

    It 'removes the empty backup folder (ADR-028)' {
        @(Get-BackupFolder).Count | Should -Be 0
    }
}

Describe 'Invoke-NeovimBootstrap when the plugin install fails after the backup' {
    BeforeAll {
        $state = Enter-FakeMachine
        Initialize-FakeMachine
        Add-UserSetup
        $before = @{}
        foreach ($item in $script:computedPaths.BackupItems) { $before[$item.Name] = Get-TreeSnapshot -Path $item.Path }
        Mock -ModuleName NeovimBootstrap Invoke-PluginRestore {
            $plugin = Join-Path $DataPath 'lazy\partial\init.lua'
            New-Item -ItemType Directory -Path (Split-Path -Parent $plugin) -Force | Out-Null
            [System.IO.File]::WriteAllText($plugin, 'partial')
            throw 'Lazy! restore failed.'
        }

        $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Confirm:$false -Force }
        $backup = @(Get-BackupFolder)[0].FullName
    }

    AfterAll {
        Exit-FakeMachine -State $state
    }

    It 'exits 1 with the previous configuration and plugin data back in place (FR-60)' {
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeLike '*Lazy! restore failed*Rolled back*'
        foreach ($item in $script:computedPaths.BackupItems) {
            Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
        }
    }

    It 'keeps the backup and the files of the failed run (FR-62, NFR-04)' {
        foreach ($item in $script:computedPaths.BackupItems) {
            Get-TreeSnapshot -Path (Join-Path $backup $item.BackupPath) | Should -Be $before[$item.Name]
        }
        @(Get-ChildItem -LiteralPath (Join-Path $backup 'failed') -Recurse -Filter 'init.lua' |
                Where-Object { $_.FullName -like '*\lazy\partial\init.lua' }).Count | Should -Be 1
    }

    It 'records the restore and the end of the run in the manifest (FR-63)' {
        $manifest = [System.IO.File]::ReadAllText((Join-Path $backup 'manifest.json')) | ConvertFrom-Json
        $manifest.status | Should -Be 'restored'
        [datetimeoffset]::Parse($manifest.runCompleted) | Should -BeGreaterThan ([datetimeoffset]::Parse($manifest.createdAt))
    }
}
