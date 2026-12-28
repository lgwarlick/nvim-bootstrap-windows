#Requires -Version 5.1
# Integration tests for an upgrade from an earlier release (FR-02) and for a rerun without changes (FR-70). The earlier
# release is a copy of src\ with other pins (New-PreviousRelease). It is installed by a real run, the current release is
# then put over it, and the next run upgrades. Each scenario first runs with -WhatIf, which must change nothing (FR-71).
# Only external programs are faked (FakeMachine.ps1).

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    . (Join-Path $PSScriptRoot 'FakeMachine.ps1')
    $previousPins = Import-PowerShellDataFile -LiteralPath (
        Join-Path (Split-Path -Parent $PSScriptRoot) 'Fixtures\PreviousRelease.psd1')

    function Invoke-Run {
        param([switch] $Preview)

        InModuleScope NeovimBootstrap -Parameters @{ Preview = $Preview } {
            param($Preview) Invoke-NeovimBootstrap -WhatIf:$Preview -Confirm:$false
        }
    }

    function Get-Snapshot {
        # Path and hash of each file.
        param([string[]] $Path)
        @(Get-FileSnapshot -Path $Path | ForEach-Object { "$($_.Path)|$($_.Hash)" })
    }

    function Get-LiveSnapshot { Get-Snapshot -Path $machine.Paths.Config, $machine.Paths.Data }

    function Invoke-Preview {
        # A -WhatIf run, with what it changed anywhere on the machine: files, and winget installs.
        $before = Get-Snapshot -Path $machine.Sandbox.Root
        $calls = $machine.Calls.Count
        $run = Invoke-Run -Preview
        [pscustomobject] @{
            ExitCode = $run.ExitCode
            Message  = $run.Message
            Changes  = @(Compare-Object $before (Get-Snapshot -Path $machine.Sandbox.Root) | ForEach-Object { $_.InputObject })
            Calls    = $machine.Calls.Count - $calls
        }
    }

    function Test-ReleaseInstalled {
        # Whether the configuration, the plugin data, and the programs are those of the release in the module's folder.
        InModuleScope NeovimBootstrap -Parameters @{ Paths = $machine.Paths; Versions = $machine.Versions } {
            param($Paths, $Versions)
            $release = Get-ReleaseManifest
            (Test-ConfigurationCurrent -ConfigPath $Paths.Config) -and (Test-PluginDataCurrent -DataPath $Paths.Data) -and
            $Versions[$release.Neovim.WinGetId] -eq $release.Neovim.Version -and
            $Versions[$release.TreeSitterCli.WinGetId] -eq $release.TreeSitterCli.Version
        }
    }

    function Get-BackupFolder {
        if (Test-Path -LiteralPath $machine.BackupRoot) { Get-ChildItem -LiteralPath $machine.BackupRoot -Directory }
    }

    function Get-LostReleaseFile {
        Get-LostFile -Snapshot $original -ConfigPath $machine.Paths.Config -DataPath $machine.Paths.Data `
            -BackupRoot $machine.BackupRoot
    }

    function Enter-UpgradeMachine {
        # A machine on which the earlier release was installed by its own run and used, and on which the next run is one
        # of the current release. Sets $script:first, $script:previousInstalled, $script:currentInstalled, and
        # $script:original.
        $releasePath = Join-Path $TestDrive 'release'
        New-PreviousRelease -Path $releasePath
        Import-ModuleUnderTest -SourcePath $releasePath
        Enter-FakeMachine
        $script:first = Invoke-Run
        $script:previousInstalled = Test-ReleaseInstalled
        Write-MachineFile -Path "$($machine.Paths.Data)\shada\main.shada" -Content 'my history'
        $script:original = @(Get-FileSnapshot -Path $machine.Paths.Config, $machine.Paths.Data)

        Copy-CurrentRelease -Path $releasePath
        $script:currentInstalled = Test-ReleaseInstalled
        $machine.Calls.Clear()
        Wait-NextSecond
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Upgrade from an earlier release, and a rerun' {
    BeforeAll {
        Enter-UpgradeMachine
        $preview = Invoke-Preview
        $upgrade = Invoke-Run
        $upgradeCalls = @($machine.Calls)
        $installedAfterUpgrade = Test-ReleaseInstalled
        $backups = @(Get-BackupFolder)

        $live = Get-LiveSnapshot
        $machine.Calls.Clear()
        Wait-NextSecond
        $rerunPreview = Invoke-Preview
        $backupFiles = Get-Snapshot -Path $machine.BackupRoot
        $rerun = Invoke-Run
    }

    AfterAll {
        Exit-FakeMachine
    }

    It 'starts from an installed earlier release that differs from the current one' {
        $first.ExitCode | Should -Be 0 -Because $first.Message
        $previousInstalled | Should -BeTrue
        $currentInstalled | Should -BeFalse
    }

    It 'changes nothing with -WhatIf, and says what would change (FR-71)' {
        $preview.ExitCode | Should -Be 0 -Because $preview.Message
        $preview.Changes | Should -BeNullOrEmpty
        $preview.Calls | Should -Be 0
        $preview.Message | Should -BeLike '*would install*Neovim*would back up*would deploy*'
    }

    It 'moves to the current pins (FR-02)' {
        $upgrade.ExitCode | Should -Be 0 -Because $upgrade.Message
        $installedAfterUpgrade | Should -BeTrue
        $currentPins = InModuleScope NeovimBootstrap { Get-ReleaseManifest }
        $upgradeCalls | Should -Be @(
            "install $($currentPins.Neovim.WinGetId) $($currentPins.Neovim.Version)"
            "install $($currentPins.TreeSitterCli.WinGetId) $($currentPins.TreeSitterCli.Version)"
        )
    }

    It 'backs up every file of the earlier release (FR-32, NFR-04)' {
        $backups.Count | Should -Be 1
        $manifest = [System.IO.File]::ReadAllText((Join-Path $backups[0].FullName 'manifest.json')) | ConvertFrom-Json
        $manifest.status | Should -Be 'verified'
        $manifest.previousNeovimVersion | Should -Be $previousPins.Neovim
        Get-LostReleaseFile | Should -BeNullOrEmpty
        # The backup is the earlier release: its own files, at its own pins.
        $lock = [System.IO.File]::ReadAllText((Join-Path $backups[0].FullName 'config\lazy-lock.json')) | ConvertFrom-Json
        foreach ($name in $previousPins.Plugins.Keys) {
            $lock.$name.commit | Should -Be $previousPins.Plugins[$name]
            [System.IO.File]::ReadAllText((Join-Path $backups[0].FullName "data\lazy\$name\.git\commit")) |
                Should -Be $previousPins.Plugins[$name]
        }
    }

    It 'a rerun changes nothing with -WhatIf (FR-70, FR-71)' {
        $rerunPreview.ExitCode | Should -Be 0 -Because $rerunPreview.Message
        $rerunPreview.Changes | Should -BeNullOrEmpty
        $rerunPreview.Calls | Should -Be 0
        $rerunPreview.Message | Should -Not -BeLike '*would *'
    }

    It 'a rerun changes nothing (FR-70)' {
        $rerun.ExitCode | Should -Be 0 -Because $rerun.Message
        $rerun.Message | Should -BeLike '*Nothing to change*'
        $machine.Calls.Count | Should -Be 0
        Get-LiveSnapshot | Should -Be $live
        Get-Snapshot -Path $machine.BackupRoot | Should -Be $backupFiles
    }
}

Describe 'Failed upgrade from an earlier release' {
    BeforeAll {
        Enter-UpgradeMachine
        $live = Get-LiveSnapshot
        $machine.Hooks['parsers'] = { New-ProgramResult -ErrorOutput 'error: the compiler failed' -ExitCode 1 }
        $preview = Invoke-Preview
        $failed = Invoke-Run
        $liveAfterFailure = Get-LiveSnapshot
        $neovimAfterFailure = $machine.Versions[$machine.Release.Neovim.WinGetId]
        $lostAfterFailure = @(Get-LostReleaseFile)

        $machine.Hooks.Clear()
        Wait-NextSecond
        $next = Invoke-Run
    }

    AfterAll {
        Exit-FakeMachine
    }

    It 'changes nothing with -WhatIf (FR-71)' {
        $preview.ExitCode | Should -Be 0 -Because $preview.Message
        $preview.Changes | Should -BeNullOrEmpty
        $preview.Calls | Should -Be 0
    }

    It 'restores the earlier release and its Neovim (FR-60, FR-61)' {
        $failed.ExitCode | Should -Be 1 -Because $failed.Message
        $failed.Message | Should -BeLike '*step 7*compiler failed*Rolled back*'
        $liveAfterFailure | Should -Be $live
        $neovimAfterFailure | Should -Be $previousPins.Neovim
        $lostAfterFailure | Should -BeNullOrEmpty
    }

    It 'upgrades on the next run, once the cause is gone' {
        $next.ExitCode | Should -Be 0 -Because $next.Message
        Test-ReleaseInstalled | Should -BeTrue
        Get-LostReleaseFile | Should -BeNullOrEmpty
    }
}
