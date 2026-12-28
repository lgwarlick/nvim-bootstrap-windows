#Requires -Version 5.1
# Integration tests for rollback and recovery: every row of the recovery table (PHASE-06-validation.md, "Recovery
# scenarios") and of the failure table (ARCHITECTURE.md, "On failure"), with its exit code. Each scenario first runs
# with -WhatIf, which must change nothing, and then for real. After it, every original file must still exist, in its
# live location or in a backup (NFR-04). Only external programs are faked (FakeMachine.ps1).

BeforeDiscovery {
    # Every scenario starts with the user's own setup and Neovim 0.11.5, unless Arrange changes that.
    #   Arrange  changes the machine and injects the failure
    #   Force    run unattended
    #   Code     the expected exit code
    #   Live     Original: the user's files are back, or never moved. Release: the release is installed.
    #            Failed: the failed run's files are still there
    #   Neovim   the installed version afterwards
    #   Backups  how many backup folders exist afterwards
    #   Message  patterns for the summary
    $script:recoveryScenarios = @(
        @{
            Name    = 'Broken configuration'
            Arrange = { $script:machine.Hooks['start'] = { New-ProgramResult -ErrorOutput 'E5113: Error while calling lua chunk' } }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*step 8*E5113*Rolled back*'
        }
        @{
            Name    = 'Failed plugin install'
            Arrange = { $script:machine.Hooks['plugins'] = { New-ProgramResult -ErrorOutput 'fatal: no network' -ExitCode 1 } }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*step 7*fatal: no network*Rolled back*'
        }
        @{
            Name    = 'Plugin install that times out'
            Arrange = { $script:machine.Hooks['plugins'] = { throw 'nvim.exe did not finish within 900 seconds.' } }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*step 7*900 seconds*Rolled back*'
        }
        @{
            Name    = 'Failed Mason install'
            Arrange = {
                $script:machine.Hooks['mason'] = {
                    Move-MachineFileAside -Path "$($script:machine.Paths.Data)\mason\packages\prettier\mason-receipt.json"
                }
            }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*step 7*prettier (missing*Rolled back*'
        }
        @{
            Name    = 'Failed parser build'
            Arrange = {
                $script:machine.Hooks['parsers'] = {
                    Move-MachineFileAside -Path "$($script:machine.Paths.Data)\site\parser\yaml.so"
                    New-ProgramResult -ErrorOutput 'error: the compiler failed'
                }
            }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*step 7*yaml*compiler failed*Rolled back*'
        }
        @{
            Name    = 'Neovim changed, later failure, and WinGet does not install an older version over a newer one'
            Arrange = {
                $script:machine.RefusesOlder = $true
                $script:machine.Hooks['mason'] = { New-ProgramResult -ExitCode 1 }
            }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*Neovim 0.11.5 reinstalled*uninstalled first*'
            Calls = 'install Neovim.Neovim 0.12.6', 'install Neovim.Neovim 0.11.5', 'uninstall Neovim.Neovim', 'install Neovim.Neovim 0.11.5'
        }
        @{
            Name    = 'Restore fails because a file in the backup is locked'
            Arrange = {
                $script:machine.Hooks['mason'] = {
                    Lock-MachineFile -Path "$((Get-ChildItem $script:machine.BackupRoot).FullName)\data\lazy\mine\init.lua"
                    New-ProgramResult -ExitCode 1
                }
            }
            Code = 2; Live = $null; Neovim = '0.12.6'; Backups = 1; Message = '*Rollback failed*backup is at*Log: *'
            FailedFolder = $true; Recovers = $true
        }
        @{
            Name    = 'Previous Neovim no longer offered'
            Arrange = {
                $script:machine.Unoffered = @('Neovim.Neovim 0.11.5')
                $script:machine.Hooks['mason'] = { New-ProgramResult -ExitCode 1 }
            }
            Code = 2; Live = 'Original'; Neovim = '0.12.6'; Backups = 1; Message = '*Rollback failed*no longer offers*0.11.5*backup is at*'
            Calls = @('install Neovim.Neovim 0.12.6'); Recovers = $true
        }
        @{
            Name    = 'Neovim opened mid-run, closed when asked'
            Arrange = { $script:machine.Hooks['install Neovim.Neovim'] = { $script:machine.Running = $true } }
            Code = 0; Live = 'Release'; Neovim = '0.12.6'; Backups = 1; Message = '*verified*'
        }
        @{
            Name    = 'Neovim opened mid-run, unattended'
            Arrange = {
                $script:machine.Versions['Neovim.Neovim'] = '0.12.6'
                Uninstall-MachineProgram -Id 'tree-sitter.tree-sitter-cli'
                $script:machine.Hooks['install tree-sitter.tree-sitter-cli'] = { $script:machine.Running = $true }
            }
            Force = $true
            Code = 1; Live = 'Original'; Neovim = '0.12.6'; Backups = 0; Message = '*step 5*Neovim is running*'
        }
        @{
            Name    = 'Neovim open at rollback, closed when asked'
            Arrange = { $script:machine.Hooks['plugins'] = { $script:machine.Running = $true; New-ProgramResult -ExitCode 1 } }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*step 7*Rolled back*'
        }
        @{
            Name    = 'Neovim open at rollback, unattended'
            Arrange = { $script:machine.Hooks['plugins'] = { $script:machine.Running = $true; New-ProgramResult -ExitCode 1 } }
            Force = $true
            Code = 2; Live = 'Failed'; Neovim = '0.12.6'; Backups = 1; Message = '*Rollback failed*Neovim is running*backup is at*Log: *'
            Recovers = $true
        }
    )

    # The rows of the failure table that the recovery table does not cover.
    $script:failureScenarios = @(
        @{
            Name    = 'Step 0: a check fails (Neovim is running)'
            Arrange = { $script:machine.Running = $true }
            WhatIfCode = 3
            Code = 3; Live = 'Original'; Neovim = '0.11.5'; Backups = 0; Message = '*Stopped before changing anything*'; Calls = @()
        }
        @{
            Name    = 'Step 0: replacing the configuration is declined'
            Arrange = { Mock -ModuleName NeovimBootstrap Confirm-ConfigurationReplace { $false } }
            Code = 3; Live = 'Original'; Neovim = '0.11.5'; Backups = 0; Message = '*not approved*'; Calls = @()
        }
        @{
            Name    = 'Step 1: a shared dependency cannot be installed'
            Arrange = {
                Uninstall-MachineProgram -Id 'Git.Git'
                Uninstall-MachineProgram -Id 'zig.zig'
                $script:machine.FailingInstall = @('zig.zig')
            }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 0; Message = '*step 1*were kept: Git 2.56.1.*'
        }
        @{
            Name    = 'Step 2: Neovim cannot be installed'
            Arrange = { $script:machine.FailingInstall = @('Neovim.Neovim') }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 0; Message = '*step 2*'; Calls = @('install Neovim.Neovim 0.12.6')
        }
        @{
            Name    = 'Step 3: tree-sitter-cli cannot be installed'
            Arrange = {
                Uninstall-MachineProgram -Id 'tree-sitter.tree-sitter-cli'
                $script:machine.FailingInstall = @('tree-sitter.tree-sitter-cli')
            }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 0; Message = '*step 3*Neovim 0.11.5 reinstalled*'
        }
        @{
            Name    = 'Step 3, and the previous Neovim cannot be restored'
            Arrange = {
                Uninstall-MachineProgram -Id 'tree-sitter.tree-sitter-cli'
                $script:machine.FailingInstall = @('tree-sitter.tree-sitter-cli')
                $script:machine.Unoffered = @('Neovim.Neovim 0.11.5')
            }
            Code = 2; Live = 'Original'; Neovim = '0.12.6'; Backups = 0; Message = '*step 3*Rollback failed*Manual recovery*'
        }
        @{
            Name    = 'Step 5: the user does not close Neovim, and Neovim was not changed'
            Arrange = {
                $script:machine.Versions['Neovim.Neovim'] = '0.12.6'
                Uninstall-MachineProgram -Id 'tree-sitter.tree-sitter-cli'
                $script:machine.Closes = $false
                $script:machine.Hooks['install tree-sitter.tree-sitter-cli'] = { $script:machine.Running = $true }
            }
            Code = 1; Live = 'Original'; Neovim = '0.12.6'; Backups = 0; Message = '*step 5*cancelled*'
        }
        @{
            Name    = 'Step 5: unattended with Neovim open, and Neovim was changed'
            Arrange = { $script:machine.Hooks['install Neovim.Neovim'] = { $script:machine.Running = $true } }
            Force = $true
            Code = 2; Live = 'Original'; Neovim = '0.12.6'; Backups = 0; Message = '*step 5*Rollback failed*Neovim is running*'
        }
        @{
            Name    = 'Step 5: a folder in use cannot be backed up'
            Arrange = { Lock-MachineFile -Path "$($script:machine.Paths.Data)\mason\packages\mine\tool.txt" -Share 'Read' }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 0; Message = '*step 5*moved back and verified*'
        }
        @{
            Name    = 'Step 5: the backup fails, and so does moving it back'
            Arrange = {
                Mock -ModuleName NeovimBootstrap Test-ConfigurationBackup {
                    # Another program writes to the configuration folder in the meantime.
                    Write-MachineFile -Path "$($script:machine.Paths.Config)\other.lua" -Content '-- other'
                    [pscustomobject] @{ Verified = $false; Problems = @('sample problem.') }
                }
            }
            Code = 2; Live = $null; Neovim = '0.12.6'; Backups = 1; Message = '*step 5*sample problem*could not be moved back*backup is at*'
        }
        @{
            Name    = 'Step 6: the deployment fails'
            Arrange = {
                Mock -ModuleName NeovimBootstrap Install-NeovimConfiguration -ParameterFilter { -not $WhatIf } {
                    Write-MachineFile -Path "$ConfigPath\init.lua" -Content '-- partial'
                    throw 'The disk is full.'
                }
            }
            Code = 1; Live = 'Original'; Neovim = '0.11.5'; Backups = 1; Message = '*step 6*disk is full*Rolled back*'
        }
    )
}

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
    . (Join-Path $PSScriptRoot 'FakeMachine.ps1')

    function Invoke-Run {
        param([switch] $Force, [switch] $Preview)

        InModuleScope NeovimBootstrap -Parameters @{ Force = $Force; Preview = $Preview } {
            param($Force, $Preview)
            Invoke-NeovimBootstrap -Force:$Force -WhatIf:$Preview -Confirm:$false
        }
    }

    function Get-LiveSnapshot {
        # The user's files and what a run replaces: path and hash of each file.
        @(Get-FileSnapshot -Path $machine.Paths.Config, $machine.Paths.Data | ForEach-Object { "$($_.Path)|$($_.Hash)" })
    }

    function Get-LostUserFile {
        Get-LostFile -Snapshot $original -ConfigPath $machine.Paths.Config -DataPath $machine.Paths.Data `
            -BackupRoot $machine.BackupRoot
    }

    function Test-ReleaseConfiguration {
        InModuleScope NeovimBootstrap -Parameters @{ Path = $machine.Paths.Config } {
            param($Path) Test-ConfigurationCurrent -ConfigPath $Path
        }
    }

    function Get-BackupFolder {
        if (Test-Path -LiteralPath $machine.BackupRoot) { Get-ChildItem -LiteralPath $machine.BackupRoot -Directory }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe '<Table>: <Name>' -ForEach @(
    $recoveryScenarios | ForEach-Object { $_ + @{ Table = 'Recovery table' } }
    $failureScenarios | ForEach-Object { $_ + @{ Table = 'Failure table' } }
) {
    BeforeAll {
        Enter-FakeMachine
        $machine.Versions['Neovim.Neovim'] = '0.11.5'
        Add-MachineUserSetup
        $original = @(Get-FileSnapshot -Path $machine.Paths.Config, $machine.Paths.Data)
        $originalLive = Get-LiveSnapshot
        . $Arrange
        $scenario = $_

        $before = @(Get-FileSnapshot -Path $machine.Sandbox.Root | ForEach-Object { "$($_.Path)|$($_.Hash)" })
        $preview = Invoke-Run -Force:([bool] $scenario['Force']) -Preview
        $after = @(Get-FileSnapshot -Path $machine.Sandbox.Root | ForEach-Object { "$($_.Path)|$($_.Hash)" })
        $previewCalls = $machine.Calls.Count

        $result = Invoke-Run -Force:([bool] $scenario['Force'])
        # A locked file cannot be read, so the checks below come after it is closed.
        Unlock-MachineFile
        $calls = @($machine.Calls)
    }

    AfterAll {
        Exit-FakeMachine
    }

    It 'changes nothing with -WhatIf (FR-71)' {
        $expected = if ($scenario['WhatIfCode']) { $scenario.WhatIfCode } else { 0 }
        $preview.ExitCode | Should -Be $expected -Because $preview.Message
        $after | Should -Be $before
        $previewCalls | Should -Be 0
    }

    It 'exits <Code> and says why (NFR-09)' {
        $result.ExitCode | Should -Be $Code -Because $result.Message
        $result.Message | Should -BeLike $Message
        $result.LogPath | Should -Exist
        if ($scenario.ContainsKey('Calls')) { $calls | Should -Be $scenario.Calls }
    }

    It 'loses none of the user''s files (NFR-04)' {
        Get-LostUserFile | Should -BeNullOrEmpty
    }

    It 'leaves the expected files, Neovim version, and backups' {
        $filesNow = Get-LiveSnapshot
        switch ($Live) {
            # parser-info is not part of the backup, so rollback leaves the failed run's files there (#179).
            'Original' { @($filesNow | Where-Object { $_ -notlike '*\site\parser-info\*' }) | Should -Be $originalLive }
            'Release' { Test-ReleaseConfiguration | Should -BeTrue }
            'Failed' {
                Test-ReleaseConfiguration | Should -BeTrue
                $filesNow | Should -Not -Be $originalLive
            }
        }
        $machine.Versions['Neovim.Neovim'] | Should -Be $Neovim
        $folders = @(Get-BackupFolder)
        $folders.Count | Should -Be $Backups
        if ($Code -eq 2 -and $Backups) { $result.Message | Should -BeLike "*$($folders[0].FullName)*" }
        if ($scenario['FailedFolder']) { Join-Path $folders[0].FullName 'failed' | Should -Exist }
    }

    # A run that ends with exit code 2 and a backup counts as interrupted.
    if ($_['Recovers']) {
        It 'is recovered by the next run, once the cause is gone (FR-63)' {
            $machine.Hooks.Clear()
            $machine.Running = $false
            Wait-NextSecond

            $next = Invoke-Run -Force

            $next.ExitCode | Should -Be 0 -Because $next.Message
            $next.Message | Should -BeLike '*recovered*'
            Test-ReleaseConfiguration | Should -BeTrue
            $machine.Versions['Neovim.Neovim'] | Should -Be '0.12.6'
            Get-LostUserFile | Should -BeNullOrEmpty
        }
    }
}

Describe 'Failure table: the recovery from an interrupted run fails' {
    BeforeAll {
        Enter-FakeMachine
        $machine.Versions['Neovim.Neovim'] = '0.11.5'
        Add-MachineUserSetup
        $original = @(Get-FileSnapshot -Path $machine.Paths.Config, $machine.Paths.Data)
        # An unattended run whose rollback could not start: its backup counts as interrupted.
        $machine.Hooks['plugins'] = { $script:machine.Running = $true; New-ProgramResult -ExitCode 1 }
        $first = Invoke-Run -Force
        $interrupted = @(Get-BackupFolder)[0].FullName
        $machine.Hooks.Clear()
        $machine.Running = $false
        Wait-NextSecond
        Lock-MachineFile -Path "$interrupted\data\lazy\mine\init.lua"

        $preview = Invoke-Run -Preview
        $foldersAfterPreview = @(Get-BackupFolder).Count
        $result = Invoke-Run
        Unlock-MachineFile
    }

    AfterAll {
        Exit-FakeMachine
    }

    It 'reports the recovery and changes nothing with -WhatIf (FR-71)' {
        $first.ExitCode | Should -Be 2
        $preview.ExitCode | Should -Be 0 -Because $preview.Message
        $preview.Message | Should -BeLike "*would recover*$interrupted*"
        $foldersAfterPreview | Should -Be 1
    }

    It 'exits 2 and names the backup and the recovery folder, which are both kept' {
        $result.ExitCode | Should -Be 2 -Because $result.Message
        $folders = @(Get-BackupFolder | ForEach-Object { $_.FullName })
        $folders.Count | Should -Be 2
        foreach ($folder in $folders) { $result.Message | Should -BeLike "*$folder*" }
    }

    It 'loses none of the user''s files (NFR-04)' {
        Get-LostUserFile | Should -BeNullOrEmpty
    }
}
