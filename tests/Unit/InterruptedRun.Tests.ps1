#Requires -Version 5.1
# Unit tests for the recovery from an interrupted run (FR-63, ADR-032; ROLLBACK.md, "Recovery from an interrupted
# run"). The orchestrator, backup, and restore are real and work on files in a sandbox; WinGet, Neovim, and the
# installing functions of steps 1, 3, 7, and 8 are faked. No test deletes a file.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    $script:repoConfig = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'src\config'

    function Write-TestFile {
        param([string] $Root, [string] $RelativePath, [string] $Content)

        $path = Join-Path $Root $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, $Content)
    }

    function Get-TreeSnapshot {
        # Relative path and hash of every file under a folder; nothing if the folder does not exist.
        param([string] $Path)

        if (-not (Test-Path -LiteralPath $Path)) { return @() }
        $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\')
        @(Get-ChildItem -LiteralPath $root -Recurse -Force -File | Sort-Object -Property FullName | ForEach-Object {
                '{0}|{1}' -f $_.FullName.Substring($root.Length + 1),
                    (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
            })
    }

    function Add-UserSetup {
        # The user's setup before the interrupted run: a configuration, plugins, and a parser; no Mason or queries.
        Write-TestFile -Root $paths.Config -RelativePath 'init.lua' -Content "-- mine`n"
        Write-TestFile -Root $paths.Data -RelativePath 'lazy\plugin\init.lua' -Content 'plugin'
        Write-TestFile -Root $paths.Data -RelativePath 'site\parser\lua.dll' -Content 'parser'
    }

    function Add-Backup {
        # The backup of an earlier run: real, verified, and without runCompleted. Returns its path.
        param([datetime] $At = '2026-11-25T14:03:07', [string] $PreviousNeovimVersion = '0.11.5')

        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths; At = $At; Previous = $PreviousNeovimVersion } {
            param($Paths, $At, $Previous)
            (New-ConfigurationBackup -Paths $Paths -StartedAt $At -ReleaseVersion '1.0.0' -PreviousNeovimVersion $Previous).Path
        }
    }

    function Add-PartialState {
        # What the interrupted run had written: part of the release, a plugin, and a Mason tool.
        Write-TestFile -Root $paths.Config -RelativePath 'init.lua' -Content "-- partial`n"
        Write-TestFile -Root $paths.Data -RelativePath 'lazy\new\init.lua' -Content 'partial plugin'
        Write-TestFile -Root $paths.Data -RelativePath 'mason\tool.txt' -Content 'partial tool'
    }

    function Read-Manifest {
        param([string] $Path)

        [System.IO.File]::ReadAllText((Join-Path $Path 'manifest.json')) | ConvertFrom-Json
    }

    function Add-ManifestField {
        param([string] $Path, [string] $Name, $Value)

        $manifest = Read-Manifest -Path $Path
        $manifest | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
        [System.IO.File]::WriteAllText((Join-Path $Path 'manifest.json'), (ConvertTo-Json $manifest -Depth 8))
    }

    function Find-InterruptedBackup {
        InModuleScope NeovimBootstrap { Get-InterruptedBackup }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Get-InterruptedBackup' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        $backups = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups'
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns nothing when there are no backups' {
        Find-InterruptedBackup | Should -BeNullOrEmpty
    }

    It 'returns the newest backup when its run never finished' {
        Add-UserSetup
        Add-Backup -At '2026-11-24T09:00:00' | Out-Null
        Add-UserSetup
        $newest = Add-Backup

        $found = Find-InterruptedBackup

        $found.Path | Should -Be $newest
        $found.Manifest.previousNeovimVersion | Should -Be '0.11.5'
    }

    It 'returns nothing when the newest backup has <Field>, even if an older one has not' -ForEach @(
        @{ Field = 'runCompleted' }
        @{ Field = 'resolvedAt' }
    ) {
        Add-UserSetup
        Add-Backup -At '2026-11-24T09:00:00' | Out-Null
        Add-UserSetup
        Add-ManifestField -Path (Add-Backup) -Name $Field -Value '2026-11-25T14:10:00'

        Find-InterruptedBackup | Should -BeNullOrEmpty
    }

    It 'ignores <Case>' -ForEach @(
        @{ Case = 'a -recovery folder'; Folder = '2026-11-26T09-10-11-recovery'; File = 'manifest.json'; Content = '{}' }
        @{ Case = 'a folder that is not a backup'; Folder = 'old stuff'; File = 'manifest.json'; Content = '{}' }
        @{ Case = 'a folder without a manifest or backed-up files'; Folder = '2026-11-26T09-10-11'; File = $null }
        @{ Case = 'a damaged manifest without backed-up files'; Folder = '2026-11-26T09-10-11'; File = 'manifest.json'; Content = '{ "sch' }
    ) {
        Add-UserSetup
        $backup = Add-Backup
        New-Item -ItemType Directory -Path (Join-Path $backups $Folder) | Out-Null
        if ($File) { Write-TestFile -Root (Join-Path $backups $Folder) -RelativePath $File -Content $Content }

        (Find-InterruptedBackup).Path | Should -Be $backup
    }

    It 'fails, naming the backup, when its manifest is <State> but it holds backed-up files' -ForEach @(
        @{ State = 'missing' }
        @{ State = 'damaged' }
        @{ State = 'empty' }
    ) {
        Add-UserSetup
        $backup = Add-Backup
        $manifestPath = Join-Path $backup 'manifest.json'
        [System.IO.File]::Move($manifestPath, (Join-Path $sandbox.Root 'manifest-aside.json'))
        if ($State -eq 'damaged') { [System.IO.File]::WriteAllText($manifestPath, '{ "sch') }
        if ($State -eq 'empty') { [System.IO.File]::WriteAllText($manifestPath, '') }

        { Find-InterruptedBackup } | Should -Throw "*$backup*manifest*"
    }
}

Describe 'Confirm-InterruptedRunRecovery' {
    It 'declines without asking in a non-interactive session (FR-33)' {
        Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $false }

        InModuleScope NeovimBootstrap { Confirm-InterruptedRunRecovery -BackupPath 'X:\backup' } | Should -BeFalse
    }
}

Describe 'Invoke-NeovimBootstrap after an interrupted run' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        $script:paths = $paths
        $backups = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups'

        # The interrupted run upgraded Neovim from 0.11.5 to the pinned 0.12.6.
        $script:neovim = [version] '0.12.6'
        $script:unoffered = @()
        $script:winget = New-Object System.Collections.Generic.List[string]
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'show') {
                $exitCode = if ($Version -in $script:unoffered) { 1 } else { 0 }
                return [pscustomobject] @{ Output = [string[]] @(); ExitCode = $exitCode }
            }
            $script:winget.Add("$Command $Id $Version".Trim())
            if ($Command -eq 'install' -and $Id -eq 'Neovim.Neovim') { $script:neovim = [version] $Version }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:neovim }
        Mock -ModuleName NeovimBootstrap Get-NeovimPath { $script:paths }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { throw 'Unexpected Invoke-NeovimHeadless call.' }
        Mock -ModuleName NeovimBootstrap Test-IsElevated { $true }
        Mock -ModuleName NeovimBootstrap Test-SupportedArchitecture { $true }
        Mock -ModuleName NeovimBootstrap Test-WinGetAvailable { $true }
        Mock -ModuleName NeovimBootstrap Get-ReleaseManifest { Get-SampleReleaseManifest }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = $Dependency.Name; Status = 'Ok'; FoundVersion = [version] $Dependency.TestedVersion }
        }
        Mock -ModuleName NeovimBootstrap Find-Executable { 'X:\tree-sitter.exe' }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { [version] '0.27.2' }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
        Mock -ModuleName NeovimBootstrap Test-SmartAppControl { $false }
        $script:running = $false
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $script:running }
        $script:recoverAnswer = $true
        Mock -ModuleName NeovimBootstrap Confirm-InterruptedRunRecovery { $script:recoverAnswer }
        $script:replaceAnswer = $true
        Mock -ModuleName NeovimBootstrap Confirm-ConfigurationReplace { $script:replaceAnswer }
        Mock -ModuleName NeovimBootstrap Confirm-NeovimDowngrade { $false }
        Mock -ModuleName NeovimBootstrap Test-PluginDataCurrent { $true }
        Mock -ModuleName NeovimBootstrap Invoke-PluginRestore { [pscustomobject] @{ Status = 'Unchanged'; Plugins = @() } }
        Mock -ModuleName NeovimBootstrap Install-MasonTools { [pscustomobject] @{ Status = 'Unchanged'; Tools = @() } }
        Mock -ModuleName NeovimBootstrap Install-TreeSitterParsers {
            [pscustomobject] @{ Status = 'Unchanged'; Parsers = @(); Blocked = @() }
        }
        Mock -ModuleName NeovimBootstrap Test-NeovimSetup { [pscustomobject] @{ Verified = $true; Problems = @() } }

        Add-UserSetup
        $original = @{}
        foreach ($item in $paths.BackupItems) { $original[$item.Name] = Get-TreeSnapshot -Path $item.Path }

        function Assert-UserSetup {
            # Every item is as it was before the interrupted run: live, or in the given backup.
            param([string] $Backup)

            foreach ($item in $paths.BackupItems) {
                $path = if ($Backup) { Join-Path $Backup $item.BackupPath } else { $item.Path }
                Get-TreeSnapshot -Path $path | Should -Be $original[$item.Name] -Because $item.Name
            }
        }

        function Invoke-Run {
            param([hashtable] $Switches = @{})

            InModuleScope NeovimBootstrap -Parameters @{ Switches = $Switches } {
                param($Switches) Invoke-NeovimBootstrap @Switches
            }
        }

        function Get-NewBackup {
            # The recovery folder, or the backup that the run after the recovery made.
            param([switch] $Recovery)

            @(Get-ChildItem -LiteralPath $backups -Directory | Where-Object {
                    $_.FullName -ne $interrupted -and ($_.Name -like '*-recovery') -eq [bool] $Recovery
                } | ForEach-Object { $_.FullName })
        }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'that stopped after the backup' {
        BeforeEach {
            $interrupted = Add-Backup
            Add-PartialState
            $partial = @{}
            foreach ($item in $paths.BackupItems) { $partial[$item.Name] = Get-TreeSnapshot -Path $item.Path }
        }

        It 'keeps the partial state, restores the backup and Neovim, and then continues, <Case>' -ForEach @(
            @{ Case = 'after both prompts'; Switches = @{}; Prompts = 1 }
            @{ Case = 'with -Force'; Switches = @{ Force = $true }; Prompts = 0 }
        ) {
            $result = Invoke-Run -Switches $Switches

            $result.ExitCode | Should -Be 0 -Because $result.Message
            Should -Invoke -ModuleName NeovimBootstrap Confirm-InterruptedRunRecovery -Times $Prompts -Exactly
            Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times $Prompts -Exactly

            $recovery = @(Get-NewBackup -Recovery)
            $recovery.Count | Should -Be 1
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path (Join-Path $recovery[0] $item.BackupPath) | Should -Be $partial[$item.Name]
            }
            (Read-Manifest -Path $recovery[0]).previousNeovimVersion | Should -Be '0.12.6'
            # The interrupted run's backup stays complete, and this run's own backup holds the recovered state.
            Assert-UserSetup -Backup $interrupted
            $own = @(Get-NewBackup)
            $own.Count | Should -Be 1
            Assert-UserSetup -Backup $own[0]
            $ownManifest = Read-Manifest -Path $own[0]
            $ownManifest.previousNeovimVersion | Should -Be '0.11.5'
            $ownManifest.runCompleted | Should -Not -BeNullOrEmpty

            $script:winget | Should -Be 'install Neovim.Neovim 0.11.5', 'install Neovim.Neovim 0.12.6'
        }

        It 'marks the interrupted backup resolved, so that the next run does not recover again' {
            Invoke-Run | Out-Null

            $manifest = Read-Manifest -Path $interrupted
            $manifest.status | Should -Be 'restored'
            [datetimeoffset]::Parse($manifest.resolvedAt) | Should -BeGreaterThan ([datetimeoffset]::Parse($manifest.createdAt))
            $manifest.PSObject.Properties['runCompleted'] | Should -BeNullOrEmpty
            Find-InterruptedBackup | Should -BeNullOrEmpty
        }

        It 'reports the interrupted run and what it recovered, in the summary and the log (FR-80)' {
            $result = Invoke-Run

            $log = [System.IO.File]::ReadAllText($result.LogPath)
            foreach ($text in $result.Message, $log) {
                $text | Should -BeLike "*recovered*$interrupted*"
                $text | Should -BeLike '*-recovery*'
                $text | Should -BeLike '*recovered*Neovim 0.11.5*'
            }
            $log | Should -BeLike "*interrupted*$interrupted*approved at the prompt*"
        }

        It 'exits 3 and changes nothing when the recovery is not approved' {
            $script:recoverAnswer = $false

            $result = Invoke-Run

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike "*interrupted*$interrupted*-Force*"
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $partial[$item.Name]
            }
            @(Get-ChildItem -LiteralPath $backups).Count | Should -Be 1
            $script:winget.Count | Should -Be 0
        }

        It 'exits 3 before recovering when <Case>' -ForEach @(
            @{ Case = 'Neovim is running'; Set = { $script:running = $true } }
            @{ Case = 'replacing the configuration is declined'; Set = { $script:replaceAnswer = $false } }
            @{ Case = 'WinGet no longer offers the pinned Neovim'; Set = { $script:unoffered = @('0.12.6') } }
        ) {
            . $Set

            $result = Invoke-Run

            $result.ExitCode | Should -Be 3
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $partial[$item.Name]
            }
            @(Get-ChildItem -LiteralPath $backups).Count | Should -Be 1
            $script:winget.Count | Should -Be 0
        }

        It 'exits 3 and changes nothing when the backup is damaged' {
            [System.IO.File]::WriteAllText((Join-Path $interrupted 'config\init.lua'), '-- other content')

            $result = Invoke-Run

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike "*$interrupted*init.lua*"
            Get-TreeSnapshot -Path $paths.Config | Should -Be $partial['config']
            Should -Invoke -ModuleName NeovimBootstrap Confirm-InterruptedRunRecovery -Times 0 -Exactly
        }

        It 'keeps the installed Neovim, says so, and continues when WinGet no longer offers the previous one' {
            $script:neovim = [version] '0.12.5'
            $script:unoffered = @('0.11.5')

            $result = Invoke-Run

            $result.ExitCode | Should -Be 0 -Because $result.Message
            $result.Message | Should -BeLike '*kept*Neovim 0.12.5*no longer offers*0.11.5*'
            $script:winget | Should -Be 'install Neovim.Neovim 0.12.6'
            (Read-Manifest -Path $interrupted).resolvedAt | Should -Not -BeNullOrEmpty
            (Read-Manifest -Path @(Get-NewBackup)[0]).previousNeovimVersion | Should -Be '0.12.5'
        }

        It 'asks for the Neovim downgrade that the recovered version needs (FR-12)' {
            Add-ManifestField -Path $interrupted -Name 'previousNeovimVersion' -Value '0.13.0'

            $result = Invoke-Run

            $result.ExitCode | Should -Be 3
            Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimDowngrade -Times 1 -Exactly -ParameterFilter {
                $InstalledVersion -eq [version] '0.13.0'
            }
            $script:winget.Count | Should -Be 0
        }

        It 'returns to the recovered state, and keeps the recovery, when a later step fails (ADR-032)' {
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 1 -Because $result.Message
            Assert-UserSetup
            $script:neovim | Should -Be ([version] '0.11.5')
            $result.Message | Should -BeLike "*recovery*interrupted run*kept*"
            Find-InterruptedBackup | Should -BeNullOrEmpty
        }

        It 'exits 2, names both folders and the log, and recovers in the next run when restoring <Part> fails' -ForEach @(
            @{ Part = 'the files'; Function = 'Copy-BackupDirectory' }
            @{ Part = 'Neovim'; Function = 'Restore-NeovimVersion' }
        ) {
            $script:failing = $true
            $real = InModuleScope NeovimBootstrap -Parameters @{ Name = $Function } { param($Name) Get-Command $Name }
            $script:realFunction = $real.ScriptBlock
            Mock -ModuleName NeovimBootstrap $Function {
                if ($script:failing) { throw 'sample failure' }
                & $script:realFunction @PesterBoundParameters
            }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 2
            $recovery = @(Get-NewBackup -Recovery)
            $recovery.Count | Should -Be 1
            $result.Message | Should -BeLike "*sample failure*$interrupted*"
            $result.Message | Should -BeLike "*$($recovery[0])*"
            $result.Message | Should -BeLike "*Log: $($result.LogPath)*"
            Assert-UserSetup -Backup $interrupted
            (Find-InterruptedBackup).Path | Should -Be $interrupted

            # The next run recovers from the same backup, and keeps the first recovery folder.
            $script:failing = $false
            $start = (Get-Date).ToString('s')
            while ((Get-Date).ToString('s') -eq $start) { Start-Sleep -Milliseconds 50 }
            $firstRecovery = Get-TreeSnapshot -Path $recovery[0]

            $second = Invoke-Run

            $second.ExitCode | Should -Be 0 -Because $second.Message
            Get-TreeSnapshot -Path $recovery[0] | Should -Be $firstRecovery
            Assert-UserSetup -Backup @(Get-NewBackup)[0]
            Find-InterruptedBackup | Should -BeNullOrEmpty
        }

        It 'exits 2 and moves nothing when Neovim was opened after step 0 in an unattended run (ADR-025)' {
            Mock -ModuleName NeovimBootstrap Wait-NeovimClosed { throw 'Neovim is running.' }

            $result = Invoke-Run -Switches @{ Force = $true }

            $result.ExitCode | Should -Be 2
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $partial[$item.Name]
            }
            @(Get-ChildItem -LiteralPath $backups).Count | Should -Be 1
        }

        It 'reports the recovery in a -WhatIf run, asks nothing, and changes nothing (FR-71)' {
            $before = Get-TreeSnapshot -Path $env:LOCALAPPDATA

            $result = Invoke-Run -Switches @{ WhatIf = $true }

            $result.ExitCode | Should -Be 0 -Because $result.Message
            Get-TreeSnapshot -Path $env:LOCALAPPDATA | Should -Be $before
            $script:winget.Count | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Confirm-InterruptedRunRecovery -Times 0 -Exactly
            $result.Message | Should -BeLike "*would recover*$interrupted*"
            $result.Message | Should -BeLike '*would recover*Neovim 0.11.5*would install*Neovim 0.12.6*'
            $result.Message | Should -BeLike '*would back up*config, lazy, parser*'
            $result.Message | Should -BeLike '*Recovering*needs approval*-Force*'
        }
    }

    It 'previews and recovers a run that stopped between the backup and the deployment' {
        $interrupted = Add-Backup

        $preview = Invoke-Run -Switches @{ WhatIf = $true }
        $result = Invoke-Run

        $preview.ExitCode | Should -Be 0 -Because $preview.Message
        $preview.Message | Should -BeLike '*would back up*config, lazy, parser*'
        $result.ExitCode | Should -Be 0 -Because $result.Message
        Get-NewBackup -Recovery | Should -BeNullOrEmpty
        Assert-UserSetup -Backup @(Get-NewBackup)[0]
    }

    It 'does not reinstall Neovim when the previous version <Case>' -ForEach @(
        @{ Case = 'is still installed'; Previous = '0.12.6' }
        @{ Case = 'was none'; Previous = '' }
    ) {
        $interrupted = Add-Backup -PreviousNeovimVersion $Previous
        Add-PartialState

        $result = Invoke-Run

        $result.ExitCode | Should -Be 0 -Because $result.Message
        $script:winget.Count | Should -Be 0
        (Read-Manifest -Path $interrupted).resolvedAt | Should -Not -BeNullOrEmpty
    }

    It 'changes nothing after the recovery when the recovered state is the current release (FR-70)' {
        [System.IO.Directory]::Move($paths.Config, "$($paths.Config)-aside")
        Copy-Item -Path $script:repoConfig -Destination $paths.Config -Recurse
        $interrupted = Add-Backup -PreviousNeovimVersion '0.12.6'
        Add-PartialState

        $result = Invoke-Run

        $result.ExitCode | Should -Be 0 -Because $result.Message
        Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 0 -Exactly
        Get-NewBackup | Should -BeNullOrEmpty
        $result.Message | Should -Not -BeLike '*Nothing to change*'
    }

    Context 'that stopped during the backup' {
        BeforeEach {
            # The configuration was moved, the plugin data was not.
            $interrupted = Add-Backup
            Add-ManifestField -Path $interrupted -Name 'status' -Value 'created'
            foreach ($item in $paths.BackupItems | Where-Object { $_.Name -in 'lazy', 'parser' }) {
                New-Item -ItemType Directory -Path (Split-Path -Parent $item.Path) -Force | Out-Null
                [System.IO.Directory]::Move((Join-Path $interrupted $item.BackupPath), $item.Path)
            }
        }

        It 'leaves an item that was never moved where it is, and restores the others' {
            $result = Invoke-Run

            $result.ExitCode | Should -Be 0 -Because $result.Message
            Get-NewBackup -Recovery | Should -BeNullOrEmpty
            Assert-UserSetup -Backup @(Get-NewBackup)[0]
            $items = (Read-Manifest -Path $interrupted).items
            @($items | Where-Object { $_.PSObject.Properties['leftInPlace'] } | ForEach-Object { $_.name }) |
                Should -Be 'lazy', 'mason', 'parser', 'parser-info', 'queries'
        }
    }

    It 'does not ask or recover when the newest backup belongs to a finished run' {
        $interrupted = Add-Backup
        Add-ManifestField -Path $interrupted -Name 'runCompleted' -Value '2026-11-25T14:10:00'
        Copy-Item -Path $script:repoConfig -Destination $paths.Config -Recurse

        $result = Invoke-Run

        $result.ExitCode | Should -Be 0 -Because $result.Message
        $result.Message | Should -BeLike '*Nothing to change*'
        Should -Invoke -ModuleName NeovimBootstrap Confirm-InterruptedRunRecovery -Times 0 -Exactly
        @(Get-ChildItem -LiteralPath $backups).Count | Should -Be 1
    }
}
