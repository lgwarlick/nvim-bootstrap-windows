#Requires -Version 5.1
# Unit tests for the backup (ROLLBACK.md, "How backup works"; PHASE-04-configuration.md, "Step 5"; FR-32, FR-62).
# Real files in a sandbox: a user configuration and plugin data, backed up into the sandbox's LOCALAPPDATA. No test
# deletes a file; a "missing" file is moved aside.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    $script:StartedAt = Get-Date -Year 2026 -Month 11 -Day 25 -Hour 14 -Minute 3 -Second 7

    function Write-TestFile {
        param([string] $Root, [string] $RelativePath, [string] $Content)

        $path = Join-Path $Root $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, $Content)
    }

    function Get-TreeSnapshot {
        # Relative path, size, and hash of every file under a folder; nothing if the folder does not exist.
        param([string] $Path)

        if (-not (Test-Path -LiteralPath $Path)) { return @() }
        $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\')
        @(Get-ChildItem -LiteralPath $root -Recurse -Force -File | Sort-Object -Property FullName | ForEach-Object {
                '{0}|{1}|{2}' -f $_.FullName.Substring($root.Length + 1), $_.Length,
                    (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
            })
    }

    function Invoke-Backup {
        param([hashtable] $Extra = @{})

        InModuleScope NeovimBootstrap -Parameters @{ Paths = $paths; At = $script:StartedAt; Extra = $Extra } {
            param($Paths, $At, $Extra)
            New-ConfigurationBackup -Paths $Paths -StartedAt $At -ReleaseVersion '1.0.0' -PreviousNeovimVersion '0.11.5' @Extra
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'New-ConfigurationBackup' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data

        # The user's setup: a configuration, plugins, and parsers. No Mason tools and no queries.
        Write-TestFile -Root $paths.Config -RelativePath 'init.lua' -Content "-- mine`n"
        Write-TestFile -Root $paths.Config -RelativePath 'lua\me\keys.lua' -Content "-- my keys`n"
        Write-TestFile -Root $paths.Data -RelativePath 'lazy\plugin\init.lua' -Content 'plugin'
        Write-TestFile -Root $paths.Data -RelativePath 'site\parser\lua.dll' -Content 'parser'
        # Other user data is never touched (ROLLBACK.md).
        Write-TestFile -Root $paths.Data -RelativePath 'shada\main.shada' -Content 'history'

        $backupRoot = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups'
        $backup = Join-Path $backupRoot '2026-11-25T14-03-07'
        $before = @{}
        foreach ($item in $paths.BackupItems) { $before[$item.Name] = Get-TreeSnapshot -Path $item.Path }
        $shadaBefore = Get-TreeSnapshot -Path (Join-Path $paths.Data 'shada')
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'when everything works' {
        BeforeEach {
            $result = Invoke-Backup
            $manifest = Get-Content -LiteralPath (Join-Path $backup 'manifest.json') -Raw | ConvertFrom-Json
        }

        It 'moves every existing item into the backup folder for this run (FR-32)' {
            $result.Path | Should -Be $backup
            foreach ($item in $paths.BackupItems) {
                $item.Path | Should -Not -Exist
                Get-TreeSnapshot -Path (Join-Path $backup $item.BackupPath) | Should -Be $before[$item.Name]
            }
        }

        It 'creates nothing for items that did not exist' {
            Join-Path $backup 'data\mason' | Should -Not -Exist
            Join-Path $backup 'data\site\queries' | Should -Not -Exist
        }

        It 'leaves other user data alone' {
            Get-TreeSnapshot -Path (Join-Path $paths.Data 'shada') | Should -Be $shadaBefore
        }

        It 'writes the manifest fields from ROLLBACK.md and marks it verified' {
            $manifest.schemaVersion | Should -Be 1
            [datetimeoffset]::Parse($manifest.createdAt).DateTime | Should -Be $script:StartedAt
            $manifest.bootstrapperRelease | Should -Be '1.0.0'
            $manifest.previousNeovimVersion | Should -Be '0.11.5'
            $manifest.status | Should -Be 'verified'
            $result.Status | Should -Be 'verified'
        }

        It 'records every item, whether it existed, and its original path' {
            @($manifest.items | ForEach-Object { $_.name }) | Should -Be @('config', 'lazy', 'mason', 'parser', 'parser-info', 'queries')
            @($manifest.items | ForEach-Object { $_.existed }) | Should -Be @($true, $true, $false, $true, $false, $false)
            @($manifest.items | ForEach-Object { $_.originalPath }) | Should -Be @($paths.BackupItems | ForEach-Object { $_.Path })
        }

        It 'records each file with its size, and a SHA-256 hash for configuration files only' {
            $config = $manifest.items | Where-Object { $_.name -eq 'config' }
            @($config.files | ForEach-Object { $_.path }) | Should -Be @('init.lua', 'lua\me\keys.lua')
            @($config.files)[0].size | Should -Be 8
            @($config.files)[0].sha256 | Should -Match '^[0-9A-F]{64}$'

            $lazy = $manifest.items | Where-Object { $_.name -eq 'lazy' }
            @($lazy.files)[0].path | Should -Be 'plugin\init.lua'
            @($lazy.files)[0].PSObject.Properties.Name | Should -Not -Contain 'sha256'
        }

        It 'writes the manifest as UTF-8 without a byte order mark' {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $backup 'manifest.json'))
            ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) | Should -BeFalse
        }
    }

    It 'moves nothing and creates no folder with -WhatIf (FR-71)' {
        $result = Invoke-Backup -Extra @{ WhatIf = $true }

        $result.Status | Should -Be 'WouldBackUp'
        Join-Path $env:LOCALAPPDATA 'nvim-bootstrap' | Should -Not -Exist
        foreach ($item in $paths.BackupItems) {
            Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
        }
    }

    It 'returns nothing and creates nothing when no item exists' {
        foreach ($item in $paths.BackupItems | Where-Object { Test-Path -LiteralPath $_.Path }) {
            [System.IO.Directory]::Move($item.Path, "$($item.Path)-aside")
        }

        Invoke-Backup | Should -BeNullOrEmpty
        Join-Path $env:LOCALAPPDATA 'nvim-bootstrap' | Should -Not -Exist
    }

    It 'fails before moving anything when the backup folder already exists (FR-62)' {
        New-Item -ItemType Directory -Path $backup | Out-Null
        Write-TestFile -Root $backup -RelativePath 'manifest.json' -Content 'an earlier backup'

        { Invoke-Backup } | Should -Throw '*2026-11-25T14-03-07*'
        Get-Content -LiteralPath (Join-Path $backup 'manifest.json') -Raw | Should -Be 'an earlier backup'
        foreach ($item in $paths.BackupItems) {
            Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
        }
    }

    Context 'when a step fails' {
        It 'moves back what was already moved when a move fails, and says so' {
            Mock -ModuleName NeovimBootstrap Move-BackupDirectory {
                if ($Source -like '*\lazy') { throw 'The folder is in use.' }
                [System.IO.Directory]::Move($Source, $Destination)
            }

            $failure = { Invoke-Backup } | Should -Throw -PassThru

            $failure.Exception.Message | Should -BeLike '*in use*moved back*'
            $failure.Exception.Data['MoveBackFailed'] | Should -BeFalse
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
            }
        }

        It 'removes the empty backup folder after a verified move back, and says so (ADR-028)' {
            Mock -ModuleName NeovimBootstrap Move-BackupDirectory {
                if ($Source -like '*\lazy') { throw 'The folder is in use.' }
                [System.IO.Directory]::Move($Source, $Destination)
            }

            { Invoke-Backup } | Should -Throw '*empty backup folder was removed*'

            $backup | Should -Not -Exist
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
            }
        }

        It 'keeps the backup folder when it holds anything besides the manifest (ADR-028)' {
            Mock -ModuleName NeovimBootstrap Move-BackupDirectory {
                if ($Source -like '*\lazy') {
                    [System.IO.File]::WriteAllText((Join-Path (Split-Path -Parent (Split-Path -Parent $Destination)) 'note.txt'), 'kept')
                    throw 'The folder is in use.'
                }
                [System.IO.Directory]::Move($Source, $Destination)
            }

            { Invoke-Backup } | Should -Throw '*kept*'

            Join-Path $backup 'note.txt' | Should -Exist
            Join-Path $backup 'manifest.json' | Should -Exist
        }

        It 'moves everything back when verification fails' {
            Mock -ModuleName NeovimBootstrap Test-ConfigurationBackup {
                [pscustomobject] @{ Verified = $false; Problems = @('config: init.lua is missing.') }
            }

            { Invoke-Backup } | Should -Throw '*init.lua is missing*moved back*'
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
            }
        }

        It 'reports a failed move back, with the backup folder, for manual recovery' {
            Mock -ModuleName NeovimBootstrap Test-ConfigurationBackup {
                [pscustomobject] @{ Verified = $false; Problems = @('changed') }
            }
            Mock -ModuleName NeovimBootstrap Move-BackupDirectory {
                if ($Source -like '*nvim-bootstrap\backups*config') { throw 'Access denied.' }
                [System.IO.Directory]::Move($Source, $Destination)
            }

            $failure = { Invoke-Backup } | Should -Throw -PassThru

            $failure.Exception.Data['MoveBackFailed'] | Should -BeTrue
            $failure.Exception.Message | Should -BeLike "*$backup*"
            $backup | Should -Exist
            # Nothing is lost: the configuration is still in the backup.
            Get-TreeSnapshot -Path (Join-Path $backup 'config') | Should -Be $before['config']
        }
    }
}

Describe 'Test-ConfigurationBackup' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Write-TestFile -Root $paths.Config -RelativePath 'init.lua' -Content "-- mine`n"
        Write-TestFile -Root $paths.Data -RelativePath 'lazy\plugin\init.lua' -Content 'plugin'
        $backup = (Invoke-Backup).Path

        function Test-Backup {
            InModuleScope NeovimBootstrap -Parameters @{ Backup = $backup } {
                param($Backup) Test-ConfigurationBackup -Path $Backup
            }
        }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'verifies an intact backup' {
        (Test-Backup).Verified | Should -BeTrue
    }

    It 'catches a missing file' {
        [System.IO.File]::Move((Join-Path $backup 'data\lazy\plugin\init.lua'), (Join-Path $backup 'aside.lua'))

        $result = Test-Backup

        $result.Verified | Should -BeFalse
        $result.Problems -join ' ' | Should -BeLike '*plugin\init.lua*'
    }

    It 'catches a configuration file whose content changed but not its size' {
        [System.IO.File]::WriteAllText((Join-Path $backup 'config\init.lua'), "-- MINE`n")

        $result = Test-Backup

        $result.Verified | Should -BeFalse
        $result.Problems -join ' ' | Should -BeLike '*init.lua*'
    }

    It 'catches a plugin file whose size changed' {
        [System.IO.File]::WriteAllText((Join-Path $backup 'data\lazy\plugin\init.lua'), 'plugin, changed')

        (Test-Backup).Verified | Should -BeFalse
    }
}

Describe 'Restore-ConfigurationBackup' {
    # ROLLBACK.md, "How restore works" steps 1-3 and 5 (FR-60, FR-62, FR-71, NFR-04).
    BeforeAll {
        function Invoke-Restore {
            param([hashtable] $Extra = @{})

            InModuleScope NeovimBootstrap -Parameters @{ Backup = $backup; Extra = $Extra } {
                param($Backup, $Extra) Restore-ConfigurationBackup -Path $Backup @Extra
            }
        }

        function Read-Manifest {
            Get-Content -LiteralPath (Join-Path $backup 'manifest.json') -Raw | ConvertFrom-Json
        }

        function Write-ManifestStatus {
            param([string] $Status)

            $file = Join-Path $backup 'manifest.json'
            $text = [System.IO.File]::ReadAllText($file) -replace '("status":\s*)"\w+"', "`$1`"$Status`""
            [System.IO.File]::WriteAllText($file, $text)
        }
    }

    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $false }

        # The user's setup: no Mason tools and no queries.
        Write-TestFile -Root $paths.Config -RelativePath 'init.lua' -Content "-- mine`n"
        Write-TestFile -Root $paths.Config -RelativePath 'lua\me\keys.lua' -Content "-- my keys`n"
        Write-TestFile -Root $paths.Data -RelativePath 'lazy\plugin\init.lua' -Content 'plugin'
        # Git needs its empty folders.
        New-Item -ItemType Directory -Path (Join-Path $paths.Data 'lazy\plugin\.git\refs\tags') | Out-Null
        Write-TestFile -Root $paths.Data -RelativePath 'site\parser\lua.dll' -Content 'parser'
        Write-TestFile -Root $paths.Data -RelativePath 'shada\main.shada' -Content 'history'
        $before = @{}
        foreach ($item in $paths.BackupItems) { $before[$item.Name] = Get-TreeSnapshot -Path $item.Path }
        $shadaBefore = Get-TreeSnapshot -Path (Join-Path $paths.Data 'shada')

        $backup = (Invoke-Backup).Path
        $backupBefore = @{}
        foreach ($item in $paths.BackupItems) {
            $backupBefore[$item.Name] = Get-TreeSnapshot -Path (Join-Path $backup $item.BackupPath)
        }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'after a failed run' {
        BeforeEach {
            # What the failed run left: a new configuration, plugins, and Mason tools, but no parsers yet.
            Write-TestFile -Root $paths.Config -RelativePath 'init.lua' -Content "-- release`n"
            Write-TestFile -Root $paths.Data -RelativePath 'lazy\other\init.lua' -Content 'other plugin'
            Write-TestFile -Root $paths.Data -RelativePath 'mason\tool.exe' -Content 'tool'
            $failedRun = @{}
            foreach ($item in $paths.BackupItems) { $failedRun[$item.Name] = Get-TreeSnapshot -Path $item.Path }
        }

        It 'puts back exactly what was there before the run, including what did not exist (FR-60)' {
            $result = Invoke-Restore

            $result.Status | Should -Be 'Restored'
            $result.Path | Should -Be $backup
            $result.Items | Should -Be @('config', 'lazy', 'parser')
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
            }
            Join-Path $paths.Data 'mason' | Should -Not -Exist
            Join-Path $paths.Data 'lazy\plugin\.git\refs\tags' | Should -Exist
        }

        It 'keeps the files of the failed run in the failed folder of the backup (NFR-04)' {
            $result = Invoke-Restore

            Split-Path -Parent $result.FailedPath | Should -Be (Join-Path $backup 'failed')
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path (Join-Path $result.FailedPath $item.BackupPath) | Should -Be $failedRun[$item.Name]
            }
        }

        It 'leaves the backup complete and other user data alone (FR-62)' {
            Invoke-Restore | Out-Null

            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path (Join-Path $backup $item.BackupPath) | Should -Be $backupBefore[$item.Name]
            }
            Get-TreeSnapshot -Path (Join-Path $paths.Data 'shada') | Should -Be $shadaBefore
        }

        It 'sets the status to restored and keeps the rest of the manifest' {
            $old = Read-Manifest
            Invoke-Restore | Out-Null
            $new = Read-Manifest

            $new.status | Should -Be 'restored'
            $old.status = 'restored'
            ConvertTo-Json $new -Depth 8 | Should -Be (ConvertTo-Json $old -Depth 8)
        }

        It 'gives the same result when run again, and keeps what each restore replaced' {
            $first = Invoke-Restore
            Write-TestFile -Root $paths.Config -RelativePath 'later.lua' -Content 'added later'

            $second = Invoke-Restore

            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
            }
            $second.FailedPath | Should -Not -Be $first.FailedPath
            Get-TreeSnapshot -Path (Join-Path $first.FailedPath 'config') | Should -Be $failedRun['config']
            Join-Path $second.FailedPath 'config\later.lua' | Should -Exist
            (Read-Manifest).status | Should -Be 'restored'
        }

        It 'changes nothing with -WhatIf (FR-71)' {
            $treeBefore = Get-TreeSnapshot -Path $TestDrive

            $result = Invoke-Restore -Extra @{ WhatIf = $true }

            $result.Status | Should -Be 'WouldRestore'
            Get-TreeSnapshot -Path $TestDrive | Should -Be $treeBefore
            Join-Path $backup 'failed' | Should -Not -Exist
        }

        It 'changes nothing while Neovim is running (FR-34)' {
            Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $true }
            $treeBefore = Get-TreeSnapshot -Path $TestDrive

            { Invoke-Restore } | Should -Throw '*Neovim is running*'

            Get-TreeSnapshot -Path $TestDrive | Should -Be $treeBefore
        }

        It 'changes nothing when the backup is damaged: <Case>' -ForEach @(
            @{ Case = 'a changed file'; Damage = { [System.IO.File]::WriteAllText((Join-Path $backup 'config\init.lua'), "-- MINE`n") }; Message = '*init.lua has different content*' }
            @{ Case = 'a missing item'; Damage = { [System.IO.Directory]::Move((Join-Path $backup 'data\lazy'), (Join-Path $backup 'aside')) }; Message = '*lazy*missing*' }
            @{ Case = 'an unknown item'; Damage = {
                    $file = Join-Path $backup 'manifest.json'
                    [System.IO.File]::WriteAllText($file, ([System.IO.File]::ReadAllText($file) -replace '"mason"', '"surprise"'))
                }; Message = "*unknown item 'surprise'*" }
            @{ Case = 'an unknown format'; Damage = {
                    $file = Join-Path $backup 'manifest.json'
                    [System.IO.File]::WriteAllText($file, ([System.IO.File]::ReadAllText($file) -replace '("schemaVersion":\s*)1', '${1}2'))
                }; Message = '*schemaVersion*' }
        ) {
            . $Damage
            $treeBefore = Get-TreeSnapshot -Path $TestDrive

            { Invoke-Restore } | Should -Throw $Message

            Get-TreeSnapshot -Path $TestDrive | Should -Be $treeBefore
        }

        It 'reports a failed-run file that is in use, loses nothing, and works when run again' {
            $lock = [System.IO.File]::Open((Join-Path $paths.Data 'lazy\other\init.lua'), 'Open', 'Read', 'None')
            try {
                $failure = { Invoke-Restore } | Should -Throw -PassThru
            }
            finally {
                $lock.Dispose()
            }

            $failure.Exception.Message | Should -BeLike "*$backup*"
            $failure.Exception.Data['BackupPath'] | Should -Be $backup
            $failedPath = $failure.Exception.Data['FailedPath']
            Get-TreeSnapshot -Path (Join-Path $failedPath 'config') | Should -Be $failedRun['config']
            Get-TreeSnapshot -Path (Join-Path $paths.Data 'lazy') | Should -Be $failedRun['lazy']
            (Read-Manifest).status | Should -Be 'verified'

            (Invoke-Restore).Status | Should -Be 'Restored'
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
            }
        }

        It 'reports a copy that fails partway, and leaves the backup and the failed folder intact' {
            Mock -ModuleName NeovimBootstrap Copy-BackupDirectory { throw 'The disk is full.' } -ParameterFilter {
                $Source -like '*\data\lazy'
            }

            $failure = { Invoke-Restore } | Should -Throw '*disk is full*' -PassThru

            $failedPath = $failure.Exception.Data['FailedPath']
            foreach ($item in $paths.BackupItems) {
                Get-TreeSnapshot -Path (Join-Path $backup $item.BackupPath) | Should -Be $backupBefore[$item.Name]
                Get-TreeSnapshot -Path (Join-Path $failedPath $item.BackupPath) | Should -Be $failedRun[$item.Name]
            }
            (Read-Manifest).status | Should -Be 'verified'
        }

        It 'fails when the restored files do not match the manifest' {
            Mock -ModuleName NeovimBootstrap Copy-BackupDirectory { }

            { Invoke-Restore } | Should -Throw '*init.lua is missing*'
            (Read-Manifest).status | Should -Be 'verified'
        }
    }

    It 'restores when nothing is in the live locations, and creates no failed folder' {
        $result = Invoke-Restore

        $result.FailedPath | Should -BeNullOrEmpty
        Join-Path $backup 'failed' | Should -Not -Exist
        foreach ($item in $paths.BackupItems) {
            Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name]
        }
    }

    Context 'when the run was interrupted during the backup (status created)' {
        BeforeEach {
            # Only the configuration was moved. The plugins and parsers never left their live location.
            foreach ($item in $paths.BackupItems | Where-Object { $_.Name -in 'lazy', 'parser' }) {
                [System.IO.Directory]::Move((Join-Path $backup $item.BackupPath), $item.Path)
            }
            Write-ManifestStatus -Status 'created'
        }

        It 'restores the moved item and leaves the others where they are, also when run again' {
            foreach ($attempt in 1..2) {
                $result = Invoke-Restore

                $result.Items | Should -Be @('config')
                foreach ($item in $paths.BackupItems) {
                    Get-TreeSnapshot -Path $item.Path | Should -Be $before[$item.Name] -Because "attempt $attempt"
                }
                (Read-Manifest).status | Should -Be 'restored'
            }
        }

        It 'changes nothing when an item is neither in the backup nor in its live location' {
            [System.IO.Directory]::Move((Join-Path $paths.Data 'lazy'), (Join-Path $paths.Data 'aside'))
            $treeBefore = Get-TreeSnapshot -Path $TestDrive

            { Invoke-Restore } | Should -Throw '*lazy*'

            Get-TreeSnapshot -Path $TestDrive | Should -Be $treeBefore
        }
    }

    It 'can be called directly for manual recovery' {
        (Get-Module NeovimBootstrap).ExportedFunctions.Keys | Should -Contain 'Restore-ConfigurationBackup'
    }
}

Describe 'A backup with paths over 260 characters' {
    # Mason packages contain deep folders. Their paths fit in the data folder, but not in the longer backup folder.
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $false }

        # The live folder is as long as it can be without the prefix (247 characters); the backup is over the limit.
        $mason = ($paths.BackupItems | Where-Object { $_.Name -eq 'mason' }).Path
        $folder = 'packages\' + ('d' * 60)
        $folder += '\' + ('e' * (247 - "$mason\$folder\".Length))
        Write-TestFile -Root $mason -RelativePath "$folder\a.js" -Content 'module'
        Write-TestFile -Root $paths.Config -RelativePath 'init.lua' -Content "-- mine`n"
        $before = Get-TreeSnapshot -Path $mason

        $backup = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups\2026-11-25T14-03-07'
        $longFile = "$backup\data\mason\$folder\a.js"
        $longFile.Length | Should -BeGreaterThan 260
    }

    AfterEach {
        # Pester cannot delete paths this long; the prefix \\?\ turns the limit off.
        $created = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap'
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $created
        if (Test-Path -LiteralPath $created) {
            [System.IO.Directory]::Delete("\\?\$created", $true)
        }
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'is made and verified (FR-32)' {
        (Invoke-Backup).Status | Should -Be 'verified'

        [System.IO.File]::ReadAllText("\\?\$longFile") | Should -Be 'module'
        $mason | Should -Not -Exist
    }

    It 'is found damaged when such a file changed size' {
        Invoke-Backup | Out-Null
        [System.IO.File]::WriteAllText("\\?\$longFile", 'changed module')

        $check = InModuleScope NeovimBootstrap -Parameters @{ Backup = $backup } {
            param($Backup) Test-ConfigurationBackup -Path $Backup
        }

        $check.Verified | Should -BeFalse
        $check.Problems | Should -Be "mason: $folder\a.js has a different size."
    }

    It 'is restored, also when run again (FR-60)' {
        Invoke-Backup | Out-Null

        foreach ($run in 1, 2) {
            (Restore-ConfigurationBackup -Path $backup).Status | Should -Be 'Restored'
            Get-TreeSnapshot -Path $mason | Should -Be $before
        }
        [System.IO.File]::Exists("\\?\$longFile") | Should -BeTrue
    }

    It 'lists such files with their relative path, size, and hash' {
        Invoke-Backup | Out-Null

        $files = @(InModuleScope NeovimBootstrap -Parameters @{ Root = "$backup\data\mason" } {
                param($Root) Get-FileHashList -Path $Root
            })

        '{0}|{1}|{2}' -f $files[0].RelativePath, $files[0].Size, $files[0].Sha256 | Should -Be $before
    }
}

Describe 'ConvertTo-LongPath' {
    It 'turns <Path> into <Expected>' -ForEach @(
        @{ Path = 'C:\data\nvim'; Expected = '\\?\C:\data\nvim' }
        @{ Path = 'C:\data\.\nvim\..\mason'; Expected = '\\?\C:\data\mason' }
        @{ Path = '\\server\share\nvim'; Expected = '\\?\UNC\server\share\nvim' }
        @{ Path = '\\?\C:\data'; Expected = '\\?\C:\data' }
    ) {
        InModuleScope NeovimBootstrap -Parameters @{ Path = $Path } {
            param($Path) ConvertTo-LongPath -Path $Path
        } | Should -Be $Expected
    }
}
