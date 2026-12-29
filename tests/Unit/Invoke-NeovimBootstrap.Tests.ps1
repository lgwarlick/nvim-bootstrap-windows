#Requires -Version 5.1
# Unit tests for the orchestrator, steps 0-8 (ARCHITECTURE.md, "Execution flow" and "Exit codes"; ADR-025). Written
# before the functions exist. The sandbox keeps the run log away from the real user profile.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-NeovimBootstrap' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive

        # The machine: everything is already in the desired state. Each test changes what it needs.
        $script:elevated = $true
        $script:supported = $true
        $script:wingetAvailable = $true
        $script:statuses = @{ Git = 'Ok'; Python = 'Ok' }
        $script:foundVersions = @{ Git = '2.56.1'; Python = '3.14.10' }
        $script:neovim = [version] '0.12.6'
        $script:treeSitterPath = 'X:\tree-sitter.exe'
        $script:downgradeAnswer = $false
        $script:showFixture = 'winget-show-neovim-offered'

        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'show') { return Get-FixtureOutput -Name $script:showFixture }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { throw 'Unexpected Invoke-NeovimHeadless call.' }
        Mock -ModuleName NeovimBootstrap Test-IsElevated { $script:elevated }
        Mock -ModuleName NeovimBootstrap Test-SupportedArchitecture { $script:supported }
        Mock -ModuleName NeovimBootstrap Test-WinGetAvailable { $script:wingetAvailable }
        Mock -ModuleName NeovimBootstrap Get-ReleaseManifest { Get-SampleReleaseManifest }
        Mock -ModuleName NeovimBootstrap Find-Executable { $script:treeSitterPath }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { [version] '0.27.2' }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{
                Name         = $Dependency.Name
                Status       = $script:statuses[$Dependency.Name]
                FoundVersion = [version] $script:foundVersions[$Dependency.Name]
            }
        }
        Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:neovim }
        Mock -ModuleName NeovimBootstrap Confirm-NeovimDowngrade { $script:downgradeAnswer }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
        $script:smartAppControl = $false
        Mock -ModuleName NeovimBootstrap Test-SmartAppControl { $script:smartAppControl }
        $script:continueAnswer = $true
        Mock -ModuleName NeovimBootstrap Confirm-SmartAppControl { $script:continueAnswer }

        # Phase 04 step 0: the configuration folders are in the sandbox, empty unless a test adds files.
        $script:neovimPaths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Mock -ModuleName NeovimBootstrap Get-NeovimPath { $script:neovimPaths }
        $script:neovimRunning = $false
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $script:neovimRunning }
        $script:replaceAnswer = $false
        Mock -ModuleName NeovimBootstrap Confirm-ConfigurationReplace { $script:replaceAnswer }

        # Steps 7-8: the plugin data is current unless a test changes it. $script:calls records the order.
        $script:calls = New-Object System.Collections.Generic.List[string]
        $script:pluginDataCurrent = $true
        $script:pluginResult = [pscustomobject] @{ Status = 'Unchanged'; Plugins = @() }
        $script:masonResult = [pscustomobject] @{ Status = 'Unchanged'; Tools = @() }
        $script:parserResult = [pscustomobject] @{ Status = 'Unchanged'; Parsers = @(); Blocked = @() }
        $script:setupResult = [pscustomobject] @{ Verified = $true; Problems = @() }
        Mock -ModuleName NeovimBootstrap Test-PluginDataCurrent { $script:pluginDataCurrent }
        Mock -ModuleName NeovimBootstrap Invoke-PluginRestore { $script:calls.Add('plugins'); $script:pluginResult }
        Mock -ModuleName NeovimBootstrap Install-MasonTools { $script:calls.Add('mason'); $script:masonResult }
        Mock -ModuleName NeovimBootstrap Install-TreeSitterParsers { $script:calls.Add('parsers'); $script:parserResult }
        Mock -ModuleName NeovimBootstrap Test-NeovimSetup { $script:calls.Add('verify'); $script:setupResult }

        # Puts the release configuration in place, so the configuration needs no change (FR-70).
        $script:repoConfig = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'src\config'
        function Copy-ReleaseConfiguration {
            Copy-Item -Path $script:repoConfig -Destination $script:neovimPaths.Config -Recurse
        }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'with the real installing functions' {
        It 'exits 0 and installs nothing when nothing needs to change' {
            Copy-ReleaseConfiguration

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
                $Command -eq 'install'
            }
        }

        It 'exits 0 and installs nothing with -WhatIf on a fresh machine (FR-71)' {
            $script:statuses = @{ Git = 'Missing'; Python = 'Missing' }
            $script:neovim = $null
            $script:treeSitterPath = $null

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
                $Command -eq 'install'
            }
        }
    }

    Context 'Smart App Control (FR-51)' {
        BeforeEach {
            $script:smartAppControl = $true
            $script:interactive = $true
            Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $script:interactive }
            Mock -ModuleName NeovimBootstrap Install-NeovimConfiguration {
                [pscustomobject] @{ Status = 'deployed'; Path = $ConfigPath }
            }
            Mock -ModuleName NeovimBootstrap Wait-NeovimClosed { }
            $script:outdatedParsers = @('yaml')
            Mock -ModuleName NeovimBootstrap Get-OutdatedParser { $script:outdatedParsers }

            function Invoke-Preflight {
                param([hashtable] $Switches = @{})

                InModuleScope NeovimBootstrap -Parameters @{ Switches = $Switches } {
                    param($Switches) Invoke-BootstrapPreflight @Switches 3>$null
                }
            }
        }

        It 'exits 3, saying where to turn it off, when the user stops' {
            $script:continueAnswer = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*Smart App Control*Windows Security*'
            Should -Invoke -ModuleName NeovimBootstrap Install-NeovimConfiguration -Times 0 -Exactly
        }

        It 'continues, and records the answer in the log, when the user agrees' {
            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            [System.IO.File]::ReadAllText($result.LogPath) | Should -BeLike '*Smart App Control*continue*prompt*'
        }

        It 'warns and continues without asking <Case>' -ForEach @(
            @{ Case = 'with -Force'; Switches = @{ Force = $true }; Interactive = $true }
            @{ Case = 'in a session that cannot answer'; Switches = @{}; Interactive = $false }
        ) {
            $script:interactive = $Interactive

            $preflight = Invoke-Preflight -Switches $Switches

            @($preflight.Warnings) -join ' ' | Should -BeLike '*Smart App Control is on*'
            Should -Invoke -ModuleName NeovimBootstrap Confirm-SmartAppControl -Times 0 -Exactly
        }

        It 'reports it in a -WhatIf run without asking (FR-71)' {
            $preflight = Invoke-Preflight -Switches @{ Preview = $true }

            $preflight.Notes -join ' ' | Should -BeLike '*Smart App Control is on*'
            Should -Invoke -ModuleName NeovimBootstrap Confirm-SmartAppControl -Times 0 -Exactly
        }

        It 'asks when only a parser is missing' {
            Copy-ReleaseConfiguration

            Invoke-Preflight | Out-Null

            Should -Invoke -ModuleName NeovimBootstrap Confirm-SmartAppControl -Times 1 -Exactly
        }

        It 'says nothing when <Case>' -ForEach @(
            @{ Case = 'it is off'; On = $false; Current = $false }
            @{ Case = 'the run builds no parser'; On = $true; Current = $true }
        ) {
            $script:smartAppControl = $On
            if ($Current) {
                Copy-ReleaseConfiguration
                $script:outdatedParsers = @()
            }

            $preflight = Invoke-Preflight

            $preflight.Warnings | Should -BeNullOrEmpty
            Should -Invoke -ModuleName NeovimBootstrap Confirm-SmartAppControl -Times 0 -Exactly
        }
    }

    Context 'summary and run log (FR-80)' {
        It 'reports what a -WhatIf run would install and what it leaves unchanged, and writes no log (FR-71)' {
            $script:statuses.Git = 'Missing'
            $script:treeSitterPath = $null

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf }

            $result.ExitCode | Should -Be 0
            $result.Message | Should -Match 'would install +Git 2\.56\.1'
            $result.Message | Should -Match 'would install +tree-sitter-cli 0\.27\.2'
            $result.Message | Should -Match 'unchanged +Python 3\.14\.10'
            $result.Message | Should -Match 'unchanged +Neovim 0\.12\.6'
            $result.LogPath | Should -BeNullOrEmpty
            Join-Path $env:LOCALAPPDATA 'nvim-bootstrap' | Should -Not -Exist
        }

        It 'shows a version it would install as the release manifest writes it, such as 26.06' {
            Mock -ModuleName NeovimBootstrap Get-ReleaseManifest {
                $manifest = Get-SampleReleaseManifest
                $manifest.Dependencies[0].TestedVersion = '2.56.01'
                $manifest
            }
            $script:statuses.Git = 'Missing'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf }

            $result.Message | Should -Match 'would install +Git 2\.56\.01'
        }

        It 'reports in a -WhatIf run that a downgrade would need approval, without asking (FR-12, FR-71)' {
            $script:neovim = [version] '0.13.0'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimDowngrade -Times 0 -Exactly
            $result.Message | Should -Match 'would install +Neovim 0\.12\.6'
            $result.Message | Should -BeLike '*0.13.0*needs approval*-AllowNeovimDowngrade*'
        }

        It 'adds no approval note to a -WhatIf run with -AllowNeovimDowngrade (FR-12)' {
            $script:neovim = [version] '0.13.0'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf -AllowNeovimDowngrade }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimDowngrade -Times 0 -Exactly
            $result.Message | Should -Match 'would install +Neovim 0\.12\.6'
            $result.Message | Should -Not -BeLike '*needs approval*'
        }

        It 'says so when nothing needs to change' {
            Copy-ReleaseConfiguration

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.Message | Should -BeLike '*Nothing to change*'
        }

        It 'writes a log with the release, detections, and changes, and names it in the summary' {
            $script:statuses.Git = 'Missing'
            Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
                $status = $script:statuses[$Dependency.Name]
                if ($status -eq 'Missing' -and $script:gitInstalled) { $status = 'Ok' }
                [pscustomobject] @{
                    Name         = $Dependency.Name
                    Status       = $status
                    FoundVersion = [version] $script:foundVersions[$Dependency.Name]
                }
            }
            Mock -ModuleName NeovimBootstrap Invoke-WinGet {
                if ($Command -eq 'show') { return Get-FixtureOutput -Name $script:showFixture }
                if ($Command -eq 'install') { $script:gitInstalled = $true }
                [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
            }
            $script:gitInstalled = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $result.LogPath | Should -Exist
            Assert-TestSandbox -TestDrivePath $TestDrive -Path $result.LogPath
            $result.Message | Should -BeLike "*$($result.LogPath)*"
            $log = Get-Content -Path $result.LogPath -Raw
            $log | Should -BeLike '*Release 1.0.0*'
            $log | Should -BeLike '*Python*Ok*3.14.10*'
            $log | Should -BeLike '*Neovim*0.12.6*'
            $log | Should -BeLike '*installed*Git 2.56.1*'
        }

        It 'logs a step 0 failure and names the log' {
            $script:statuses = @{ Git = 'Ok'; Python = 'BelowMinimum' }
            $script:foundVersions.Python = '3.8.1'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            Get-Content -Path $result.LogPath -Raw | Should -BeLike '*ERROR*Python*3.8.1*'
        }

        It 'records the Neovim version found in step 0 for rollback (FR-61)' {
            $script:neovim = [version] '0.11.5'
            Mock -ModuleName NeovimBootstrap Install-Neovim { }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.PreviousNeovimVersion | Should -Be ([version] '0.11.5')
        }

        It 'passes the run log to Neovim detection (#56)' {
            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            Should -Invoke -ModuleName NeovimBootstrap Get-InstalledNeovimVersion -ParameterFilter {
                $LogPath -eq $result.LogPath
            } -Scope It
        }

        It 'repeats in the summary that Neovim may need repair when it was only added to this session (#56)' {
            Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion {
                Write-Warning 'added X:\Neovim\bin to the PATH of this session only. Repair the Neovim installation.'
                $script:neovim
            }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap 3>$null }

            $result.ExitCode | Should -Be 0
            $result.Message | Should -BeLike '*new sessions*repair*'
        }
    }

    Context 'session PATH in a -WhatIf run' {
        BeforeEach {
            $originalPath = $env:PATH
            $script:addedFolder = Join-Path $sandbox.Root 'Neovim\bin'
            Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion {
                $env:PATH = $env:PATH + ';' + $script:addedFolder
                $script:neovim
            }
        }

        AfterEach {
            $env:PATH = $originalPath
        }

        It 'restores the session PATH at the end and says so' {
            $output = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf 6>&1 }

            $env:PATH | Should -Be $originalPath
            @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }) -join ' ' |
                Should -BeLike '*restored*PATH*'
        }

        It 'restores the session PATH when the run stops in step 0' {
            Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion {
                $env:PATH = $env:PATH + ';' + $script:addedFolder
                throw 'nvim.exe reports 0.13.0, but WinGet lists 0.12.6.'
            }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf 6>$null }

            $result.ExitCode | Should -Be 3
            $env:PATH | Should -Be $originalPath
        }

        It 'prints nothing about PATH when it did not change' {
            Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:neovim }

            $output = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf 6>&1 }

            @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }) -join ' ' |
                Should -Not -BeLike '*PATH*'
        }

        It 'keeps the change in a real run' {
            InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap 6>$null } | Out-Null

            @($env:PATH.Split(';')) | Should -Contain $script:addedFolder
        }
    }

    Context 'configuration checks in step 0 (Phase 04)' {
        BeforeEach {
            Mock -ModuleName NeovimBootstrap Install-Dependency { }
            Mock -ModuleName NeovimBootstrap Install-Neovim { }
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli { }
            $configPath = $script:neovimPaths.Config
            $lazyPath = Join-Path $script:neovimPaths.Data 'lazy'
            $repoConfig = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'src\config'

            function Add-UserFile {
                param([string] $Folder)
                New-Item -ItemType Directory -Path $Folder -Force | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $Folder 'mine.lua'), "-- mine`n")
            }

            function Assert-NothingInstalled {
                foreach ($name in 'Install-Dependency', 'Install-Neovim', 'Install-TreeSitterCli') {
                    Should -Invoke -ModuleName NeovimBootstrap $name -Times 0 -Exactly
                }
            }
        }

        It 'asks no approval and needs no backup on a fresh machine' {
            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $result.BackupNeeded | Should -BeFalse
            Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 0 -Exactly
        }

        It 'asks no approval when the configuration is current, even with plugin data (FR-70)' {
            Copy-Item -Path $repoConfig -Destination $configPath -Recurse
            Add-UserFile -Folder $lazyPath

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $result.ConfigurationCurrent | Should -BeTrue
            $result.BackupNeeded | Should -BeFalse
            Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 0 -Exactly
        }

        It 'asks for approval when <Case> exists, and records it when accepted (FR-33)' -ForEach @(
            @{ Case = 'a configuration'; Which = 'config' }
            @{ Case = 'only plugin data'; Which = 'lazy' }
        ) {
            Add-UserFile -Folder $(if ($Which -eq 'config') { $configPath } else { $lazyPath })
            $script:replaceAnswer = $true

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $result.BackupNeeded | Should -BeTrue
            $result.BackupApproved | Should -BeTrue
            Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 1 -Exactly
        }

        It 'exits 3 before any install when the approval is declined or cannot be asked (FR-33)' {
            Add-UserFile -Folder $configPath

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*not approved*-Force*'
            Assert-NothingInstalled
        }

        It 'approves with -Force, without a prompt (FR-33)' {
            Add-UserFile -Folder $configPath

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 0
            $result.BackupApproved | Should -BeTrue
            Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 0 -Exactly
        }

        It 'exits 3 before asking or installing when a live folder is on another drive than the backups (ROLLBACK.md)' {
            Add-UserFile -Folder $configPath
            Mock -ModuleName NeovimBootstrap Test-SameVolume { $false }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*drive*'
            Assert-NothingInstalled
        }

        It 'exits 3 when a folder that does not exist yet would be on another drive than the backups (FR-60)' {
            # Only plugin data exists; the run would create the configuration on the other drive, and a rollback could
            # not move it into the backup.
            Add-UserFile -Folder $lazyPath
            Mock -ModuleName NeovimBootstrap Test-SameVolume { $Path -ne $script:neovimPaths.Config }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike "*different drive*$configPath*"
            $result.Message | Should -Not -BeLike "*$lazyPath*"
            Assert-NothingInstalled
        }

        It 'accepts folders on another drive than the backups when no backup is needed' {
            Mock -ModuleName NeovimBootstrap Test-SameVolume { $false }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $result.BackupNeeded | Should -BeFalse
        }

        It 'exits 3 before any install when Neovim is running, <Case> (FR-34)' -ForEach @(
            @{ Case = 'with a configuration to replace'; Current = $false }
            @{ Case = 'even when nothing would change'; Current = $true }
        ) {
            if ($Current) { Copy-Item -Path $repoConfig -Destination $configPath -Recurse }
            else { Add-UserFile -Folder $configPath }
            $script:neovimRunning = $true

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*Neovim is running*'
            Assert-NothingInstalled
        }

        It 'reports in a -WhatIf run that the backup would need approval, without asking (FR-71)' {
            Add-UserFile -Folder $configPath

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf }

            $result.ExitCode | Should -Be 0
            $result.Message | Should -BeLike '*needs approval*-Force*'
            Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 0 -Exactly
        }

        It "uses the installed Neovim's paths when Neovim is installed, and computed paths when not (ADR-023)" -ForEach @(
            @{ Installed = $true }
            @{ Installed = $false }
        ) {
            if (-not $Installed) { $script:neovim = $null }

            InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap } | Out-Null

            # Step 0 uses the expected source; step 4 always asks the installed Neovim.
            Should -Invoke -ModuleName NeovimBootstrap Get-NeovimPath -Times 1 -ParameterFilter {
                [bool] $UseInstalledNeovim -eq $Installed
            }
            if ($Installed) {
                Should -Invoke -ModuleName NeovimBootstrap Get-NeovimPath -Times 0 -Exactly -ParameterFilter {
                    -not $UseInstalledNeovim
                }
            }
        }
    }

    Context 'steps 4-6 (Phase 04)' {
        BeforeEach {
            Mock -ModuleName NeovimBootstrap Install-Dependency { }
            Mock -ModuleName NeovimBootstrap Install-Neovim { }
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli { }
            Mock -ModuleName NeovimBootstrap Wait-NeovimClosed { }
            $script:backupPath = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups\run'
            Mock -ModuleName NeovimBootstrap New-ConfigurationBackup {
                $status = 'verified'
                [pscustomobject] @{ Path = $script:backupPath; Status = $status; Items = @('config') }
            }
            Mock -ModuleName NeovimBootstrap Install-NeovimConfiguration {
                $status = 'Deployed'
                [pscustomobject] @{ Path = $ConfigPath; Status = $status; Files = 3 }
            }
            # Rollback and the end of a run are covered in the context "rollback".
            Mock -ModuleName NeovimBootstrap Restore-ConfigurationBackup {
                $script:calls.Add('restore')
                [pscustomobject] @{ Path = $Path; Status = 'Restored'; Items = @('config'); FailedPath = "$Path\failed\now" }
            }
            Mock -ModuleName NeovimBootstrap Write-BackupRunCompleted { $script:calls.Add('completed') }
            $configPath = $script:neovimPaths.Config

            function Add-UserConfiguration {
                New-Item -ItemType Directory -Path $configPath -Force | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $configPath 'mine.lua'), "-- mine`n")
            }

            function Assert-NoConfigurationWrite {
                Should -Invoke -ModuleName NeovimBootstrap New-ConfigurationBackup -Times 0 -Exactly
                Should -Invoke -ModuleName NeovimBootstrap Install-NeovimConfiguration -Times 0 -Exactly
            }
        }

        It 'changes nothing in the configuration when it is current (FR-70)' {
            Copy-ReleaseConfiguration

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $result.Message | Should -Match 'unchanged +configuration'
            Assert-NoConfigurationWrite
            Should -Invoke -ModuleName NeovimBootstrap Wait-NeovimClosed -Times 0 -Exactly
        }

        It 'deploys on a fresh machine without a backup, after the Neovim recheck (FR-30, FR-34)' {
            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Wait-NeovimClosed -Times 1 -Exactly
            Should -Invoke -ModuleName NeovimBootstrap New-ConfigurationBackup -Times 0 -Exactly
            Should -Invoke -ModuleName NeovimBootstrap Install-NeovimConfiguration -Times 1 -Exactly -ParameterFilter {
                $ConfigPath -eq $script:neovimPaths.Config
            }
            $result.Message | Should -Match 'deployed +configuration'
            $result.Message | Should -BeLike '*no backup needed*'
        }

        It 'backs up with the approval from step 0, then deploys (FR-32)' {
            Add-UserConfiguration
            $script:replaceAnswer = $true

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap New-ConfigurationBackup -Times 1 -Exactly -ParameterFilter {
                $ReleaseVersion -eq '1.0.0' -and $Paths.Config -eq $script:neovimPaths.Config
            }
            Should -Invoke -ModuleName NeovimBootstrap Install-NeovimConfiguration -Times 1 -Exactly
            $result.Message | Should -Match 'backed up +configuration'
            $result.Message | Should -BeLike "*$($script:backupPath)*"
        }

        It 'names the backup folder after the run, like the log' {
            Add-UserConfiguration

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $logName = [System.IO.Path]::GetFileNameWithoutExtension($result.LogPath)
            Should -Invoke -ModuleName NeovimBootstrap New-ConfigurationBackup -Times 1 -Exactly -ParameterFilter {
                $StartedAt.ToString('yyyy-MM-ddTHH-mm-ss') -eq $logName
            }
        }

        It 'passes -Force to the Neovim recheck, so an unattended run never waits (ADR-025)' {
            InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force } | Out-Null

            Should -Invoke -ModuleName NeovimBootstrap Wait-NeovimClosed -Times 1 -Exactly -ParameterFilter { $Force }
        }

        It 'exits 1 with nothing moved when Neovim is still running at the recheck (ADR-025)' {
            Add-UserConfiguration
            Mock -ModuleName NeovimBootstrap Wait-NeovimClosed { throw 'Neovim is running.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*Neovim is running*'
            Assert-NoConfigurationWrite
        }

        It 'exits <Code> when the backup fails and moving back <Outcome>' -ForEach @(
            @{ Outcome = 'worked'; MoveBackFailed = $false; Code = 1 }
            @{ Outcome = 'failed'; MoveBackFailed = $true; Code = 2 }
        ) {
            Add-UserConfiguration
            $script:moveBackFailed = $MoveBackFailed
            Mock -ModuleName NeovimBootstrap New-ConfigurationBackup {
                $exception = New-Object System.InvalidOperationException 'Backup failed: the folder is in use.'
                $exception.Data['MoveBackFailed'] = $script:moveBackFailed
                $exception.Data['BackupPath'] = $script:backupPath
                throw $exception
            }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be $Code
            $result.Message | Should -BeLike '*Backup failed*'
            Should -Invoke -ModuleName NeovimBootstrap Install-NeovimConfiguration -Times 0 -Exactly
            if ($MoveBackFailed) { $result.Message | Should -BeLike "*$($script:backupPath)*ROLLBACK.md*" }
        }

        It 'exits 1 and prints the backup and log paths when deployment fails after the backup' {
            Add-UserConfiguration
            Mock -ModuleName NeovimBootstrap Install-NeovimConfiguration { throw 'The deployed configuration does not match.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike "*does not match*$($script:backupPath)*"
            $result.Message | Should -BeLike "*Log: $($result.LogPath)*"
        }

        It 'exits 1 when the paths Neovim reports after the install differ from the ones checked in step 0' {
            $script:neovim = $null
            $script:afterInstall = [pscustomobject] @{
                Config      = Join-Path $env:LOCALAPPDATA 'elsewhere'
                Data        = $script:neovimPaths.Data
                Source      = 'Neovim'
                BackupItems = $script:neovimPaths.BackupItems
            }
            Mock -ModuleName NeovimBootstrap Get-NeovimPath {
                if ($UseInstalledNeovim) { $script:afterInstall } else { $script:neovimPaths }
            }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*elsewhere*'
            Assert-NoConfigurationWrite
        }

        It 'reports the backup and deployment in a -WhatIf run without waiting or writing (FR-71)' {
            Add-UserConfiguration
            # What the real functions return with -WhatIf (covered in their own tests).
            Mock -ModuleName NeovimBootstrap New-ConfigurationBackup {
                [pscustomobject] @{ Path = $script:backupPath; Status = 'WouldBackUp'; Items = @('config') }
            }
            Mock -ModuleName NeovimBootstrap Install-NeovimConfiguration {
                [pscustomobject] @{ Path = $ConfigPath; Status = 'WouldDeploy'; Files = 3 }
            }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf -Force }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Wait-NeovimClosed -Times 0 -Exactly
            $result.Message | Should -Match 'would back up +configuration'
            $result.Message | Should -Match "would deploy +configuration to $([regex]::Escape($configPath))"
        }
    }

    Context 'steps 7-8 (Phase 05)' {
        BeforeEach {
            Mock -ModuleName NeovimBootstrap Install-Dependency { }
            Mock -ModuleName NeovimBootstrap Install-Neovim { }
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli { }
            Mock -ModuleName NeovimBootstrap Wait-NeovimClosed { $script:calls.Add('recheck') }
            $script:backupPath = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups\run'
            Mock -ModuleName NeovimBootstrap New-ConfigurationBackup {
                $status = if ($WhatIfPreference) { 'WouldBackUp' } else { 'verified' }
                [pscustomobject] @{ Path = $script:backupPath; Status = $status; Items = @('config', 'lazy') }
            }
            Mock -ModuleName NeovimBootstrap Install-NeovimConfiguration {
                $script:calls.Add('deploy')
                $status = if ($WhatIfPreference) { 'WouldDeploy' } else { 'Deployed' }
                [pscustomobject] @{ Path = $ConfigPath; Status = $status; Files = 3 }
            }

            # Rollback and the end of a run are covered in the context "rollback".
            Mock -ModuleName NeovimBootstrap Restore-ConfigurationBackup {
                $script:calls.Add('restore')
                [pscustomobject] @{ Path = $Path; Status = 'Restored'; Items = @('config'); FailedPath = "$Path\failed\now" }
            }
            Mock -ModuleName NeovimBootstrap Write-BackupRunCompleted { $script:calls.Add('completed') }

            function Use-InstalledResult {
                param([string] $Restored = 'Restored', [string] $Installed = 'Installed')

                $script:pluginResult = [pscustomobject] @{ Status = $Restored; Plugins = @('nui.nvim', 'blink.cmp') }
                $script:masonResult = [pscustomobject] @{ Status = $Installed; Tools = @('tflint') }
                $script:parserResult = [pscustomobject] @{ Status = $Installed; Parsers = @('yaml', 'hcl'); Blocked = @() }
            }

            function Add-UserConfiguration {
                New-Item -ItemType Directory -Path $script:neovimPaths.Config -Force | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $script:neovimPaths.Config 'mine.lua'), "-- mine`n")
            }
        }

        It 'installs plugins, Mason tools, and parsers after the deployment, then verifies the setup' {
            Use-InstalledResult

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $script:calls | Should -Be 'recheck', 'deploy', 'plugins', 'mason', 'parsers', 'verify'
            Should -Invoke -ModuleName NeovimBootstrap Invoke-PluginRestore -Times 1 -Exactly -ParameterFilter {
                $ConfigPath -eq $script:neovimPaths.Config -and $DataPath -eq $script:neovimPaths.Data
            }
            foreach ($name in 'Install-MasonTools', 'Install-TreeSitterParsers') {
                Should -Invoke -ModuleName NeovimBootstrap $name -Times 1 -Exactly -ParameterFilter {
                    $DataPath -eq $script:neovimPaths.Data
                }
            }
        }

        It 'names what it installed in the summary and the log (FR-80)' {
            Use-InstalledResult

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.Message | Should -Match 'installed +plugins: nui\.nvim, blink\.cmp'
            $result.Message | Should -Match 'installed +Mason tools: tflint'
            $result.Message | Should -Match 'installed +tree-sitter parsers: yaml, hcl'
            $result.Message | Should -Match 'verified +Neovim starts with no errors'
            $log = [System.IO.File]::ReadAllText($result.LogPath)
            $log | Should -BeLike '*installed plugins: nui.nvim, blink.cmp*'
            $log | Should -BeLike '*verified Neovim starts with no errors*'
        }

        It 'names the matcher and the Mason registry when only they were downloaded' {
            $script:pluginResult.Status = 'Restored'
            $script:masonResult.Status = 'Installed'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.Message | Should -Match "installed +plugins: blink\.cmp's prebuilt matcher"
            $result.Message | Should -Match 'installed +Mason tools: the registry'
        }

        It 'exits 0 and names a parser that Smart App Control blocked (FR-50)' {
            Use-InstalledResult
            $script:parserResult = [pscustomobject] @{ Status = 'Incomplete'; Parsers = @('yaml', 'hcl'); Blocked = @('hcl') }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $result.Message | Should -Match 'installed +tree-sitter parsers: yaml(\r?\n)'
            $result.Message | Should -Match 'blocked +tree-sitter parsers: hcl'
            $result.Message | Should -BeLike '*Smart App Control*'
        }

        It 'does not list installed parsers when every one of them was blocked' {
            $script:parserResult = [pscustomobject] @{ Status = 'Incomplete'; Parsers = @('hcl'); Blocked = @('hcl') }
            Copy-ReleaseConfiguration

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.Message | Should -Not -Match '  installed '
            $result.Message | Should -Not -BeLike '*Nothing to change*'
        }

        It 'changes nothing, waits for nothing, and still verifies when everything is current (FR-70)' {
            Copy-ReleaseConfiguration

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            $script:calls | Should -Not -Contain 'recheck'
            $script:calls | Should -Contain 'verify'
            $result.Message | Should -Match 'unchanged +plugins'
            $result.Message | Should -Match 'unchanged +Mason tools'
            $result.Message | Should -Match 'unchanged +tree-sitter parsers'
            $result.Message | Should -BeLike '*Nothing to change*'
        }

        Context 'repair mode' {
            BeforeEach {
                Copy-ReleaseConfiguration
                $script:pluginDataCurrent = $false
                Use-InstalledResult
            }

            It 'repairs the plugin data after the Neovim recheck, without a backup or a deployment' {
                $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

                $result.ExitCode | Should -Be 0
                $script:calls | Should -Be 'recheck', 'plugins', 'mason', 'parsers', 'verify'
                Should -Invoke -ModuleName NeovimBootstrap New-ConfigurationBackup -Times 0 -Exactly
                Should -Invoke -ModuleName NeovimBootstrap Confirm-ConfigurationReplace -Times 0 -Exactly
                $result.Message | Should -Match 'unchanged +configuration'
                $result.Message | Should -Not -BeLike '*Nothing to change*'
            }

            It 'writes nothing and exits 1 when Neovim is still running at the recheck (FR-34, ADR-025)' {
                Mock -ModuleName NeovimBootstrap Wait-NeovimClosed { throw 'Neovim is running.' }

                $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeLike '*Neovim is running*'
                $script:calls | Should -BeNullOrEmpty
            }

            It 'passes -Force to the recheck, so an unattended run never waits (ADR-025)' {
                InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force } | Out-Null

                Should -Invoke -ModuleName NeovimBootstrap Wait-NeovimClosed -Times 1 -Exactly -ParameterFilter { $Force }
            }

            It 'uses the real data in a -WhatIf run, without waiting or verifying (FR-71)' {
                Use-InstalledResult -Restored 'WouldRestore' -Installed 'WouldInstall'

                $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf }

                $result.ExitCode | Should -Be 0
                $script:calls | Should -Be 'plugins', 'mason', 'parsers'
                $result.Message | Should -Match 'would install +plugins: nui\.nvim, blink\.cmp'
                $result.Message | Should -Match 'would install +Mason tools: tflint'
                $result.Message | Should -Match 'would install +tree-sitter parsers: yaml, hcl'
                $result.Message | Should -Not -BeLike '*Nothing to change*'
                Should -Invoke -ModuleName NeovimBootstrap Install-MasonTools -Times 1 -Exactly -ParameterFilter {
                    $DataPath -eq $script:neovimPaths.Data
                }
            }
        }

        It 'plans a full install in a -WhatIf run that would move the plugin data into a backup (FR-71)' {
            Add-UserConfiguration

            InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -WhatIf } | Out-Null

            # The data folder would be empty by then, so the functions get a folder that does not exist.
            foreach ($name in 'Invoke-PluginRestore', 'Install-MasonTools', 'Install-TreeSitterParsers') {
                Should -Invoke -ModuleName NeovimBootstrap $name -Times 1 -Exactly -ParameterFilter {
                    $DataPath -ne $script:neovimPaths.Data -and -not (Test-Path -LiteralPath $DataPath)
                }
            }
        }

        It 'exits 1, names step <Step>, and stops there when <Function> fails' -ForEach @(
            @{ Function = 'Invoke-PluginRestore'; Step = 7; Calls = @('recheck', 'deploy') }
            @{ Function = 'Install-MasonTools'; Step = 7; Calls = @('recheck', 'deploy', 'plugins') }
            @{ Function = 'Install-TreeSitterParsers'; Step = 7; Calls = @('recheck', 'deploy', 'plugins', 'mason') }
            @{ Function = 'Test-NeovimSetup'; Step = 8; Calls = @('recheck', 'deploy', 'plugins', 'mason', 'parsers') }
        ) {
            Add-UserConfiguration
            Mock -ModuleName NeovimBootstrap $Function { throw 'sample failure' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike "*Failed in step $Step*sample failure*$($script:backupPath)*"
            # Then rollback: Neovim closed, the backup restored, the run recorded as finished.
            $script:calls | Should -Be ($Calls + @('recheck', 'restore', 'completed'))
        }

        It 'logs each change once, when it is made, also when a later step fails (FR-80, #140)' {
            Add-UserConfiguration
            Use-InstalledResult
            Mock -ModuleName NeovimBootstrap Install-Dependency {
                [pscustomobject] @{ Name = $Dependency.Name; Version = $null; Action = 'Installed' }
            }
            Mock -ModuleName NeovimBootstrap Install-Neovim {
                [pscustomobject] @{ Name = 'Neovim'; Version = [version] '0.12.6'; Uninstalled = $false; Action = 'Installed' }
            }
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli {
                [pscustomobject] @{ Name = 'tree-sitter-cli'; Version = [version] '0.27.2'; Action = 'Installed' }
            }
            # What the log has at the moment that step 7 installs the Mason tools.
            Mock -ModuleName NeovimBootstrap Install-MasonTools {
                $logFile = Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\logs')
                $script:logDuringRun = [System.IO.File]::ReadAllText($logFile.FullName)
                throw 'sample failure'
            }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }

            $result.ExitCode | Should -Be 1
            $log = [System.IO.File]::ReadAllText($result.LogPath)
            $position = 0
            foreach ($change in 'installed Git 2.56.1', 'installed Python', 'installed Neovim 0.12.6',
                'installed tree-sitter-cli 0.27.2', 'backed up configuration and plugin data', 'deployed configuration to',
                'installed plugins: nui.nvim, blink.cmp', 'Failed in step 7') {
                [regex]::Matches($log, [regex]::Escape($change)).Count | Should -Be 1 -Because "'$change' is logged once"
                $log.IndexOf($change) | Should -BeGreaterThan $position -Because "'$change' is logged in order"
                $position = $log.IndexOf($change)
                if ($change -notlike 'Failed*') {
                    $script:logDuringRun | Should -BeLike "*$change*" -Because 'it is logged when it is made'
                }
            }
            $log | Should -Not -BeLike '*Mason tools:*'
        }

        It 'logs each change once in a successful run (FR-80, #140)' {
            Use-InstalledResult

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $log = [System.IO.File]::ReadAllText($result.LogPath)
            foreach ($change in 'deployed configuration to', 'installed plugins:', 'installed Mason tools:',
                'installed tree-sitter parsers:', 'verified Neovim starts') {
                [regex]::Matches($log, [regex]::Escape($change)).Count | Should -Be 1 -Because "'$change' is logged once"
            }
        }

        It 'exits 1 and shows what Neovim reported when the setup is not verified' {
            $script:setupResult = [pscustomobject] @{ Verified = $false; Problems = @('first problem', 'second problem') }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*step 8*first problem*second problem*'
            [System.IO.File]::ReadAllText($result.LogPath) | Should -BeLike '*ERROR*first problem*'
        }
    }

    Context 'rollback (Phase 06)' {
        # ARCHITECTURE.md, "On failure"; ROLLBACK.md, "How restore works" (FR-60, FR-61, NFR-09; ADR-025, ADR-028).
        BeforeEach {
            # The user has a configuration and Neovim 0.11.5; the run upgrades Neovim, backs up, and deploys.
            New-Item -ItemType Directory -Path $script:neovimPaths.Config -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $script:neovimPaths.Config 'mine.lua'), "-- mine`n")
            $script:neovim = [version] '0.11.5'
            $script:backupPath = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups\run'
            # The recheck in step 5 passes; $script:closed is the answer to the check before rollback.
            $script:closed = $true
            $script:waits = 0

            Mock -ModuleName NeovimBootstrap Install-Dependency {
                [pscustomobject] @{ Name = $Dependency.Name; Version = $null; Action = 'Unchanged' }
            }
            Mock -ModuleName NeovimBootstrap Install-Neovim {
                $script:neovim = [version] $Version
                [pscustomobject] @{ Name = 'Neovim'; Version = [version] $Version; Uninstalled = $false; Action = 'Installed' }
            }
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli {
                [pscustomobject] @{ Name = 'tree-sitter-cli'; Version = [version] $Version; Action = 'Unchanged' }
            }
            Mock -ModuleName NeovimBootstrap Wait-NeovimClosed {
                $script:calls.Add('closed?')
                $script:waits++
                if ($script:waits -gt 1 -and -not $script:closed) { throw 'Neovim is running.' }
            }
            Mock -ModuleName NeovimBootstrap New-ConfigurationBackup {
                [pscustomobject] @{ Path = $script:backupPath; Status = 'verified'; Items = @('config') }
            }
            Mock -ModuleName NeovimBootstrap Install-NeovimConfiguration {
                [pscustomobject] @{ Path = $ConfigPath; Status = 'Deployed'; Files = 3 }
            }
            Mock -ModuleName NeovimBootstrap Restore-ConfigurationBackup {
                $script:calls.Add('restore configuration')
                [pscustomobject] @{ Path = $Path; Status = 'Restored'; Items = @('config'); FailedPath = "$Path\failed\now" }
            }
            Mock -ModuleName NeovimBootstrap Restore-NeovimVersion {
                $script:calls.Add('restore Neovim')
                [pscustomobject] @{ Version = [version] $PreviousVersion; Uninstalled = $false; Action = 'Restored' }
            }
            Mock -ModuleName NeovimBootstrap Write-BackupRunCompleted { $script:calls.Add('completed') }

            function Invoke-Run {
                InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force }
            }
        }

        It 'records in the backup that a successful run finished, and rolls nothing back (FR-63)' {
            $result = Invoke-Run

            $result.ExitCode | Should -Be 0
            $script:calls | Should -Be 'closed?', 'plugins', 'mason', 'parsers', 'verify', 'completed'
            Should -Invoke -ModuleName NeovimBootstrap Write-BackupRunCompleted -Times 1 -Exactly -ParameterFilter {
                $Path -eq $script:backupPath
            }
        }

        It 'restores the configuration, then Neovim, and exits 1 when <Function> fails' -ForEach @(
            @{ Function = 'Install-NeovimConfiguration' }
            @{ Function = 'Invoke-PluginRestore' }
            @{ Function = 'Install-MasonTools' }
            @{ Function = 'Install-TreeSitterParsers' }
            @{ Function = 'Test-NeovimSetup' }
        ) {
            Mock -ModuleName NeovimBootstrap $Function { throw 'sample failure' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 1
            @($script:calls | Select-Object -Last 4) | Should -Be 'closed?', 'restore configuration', 'restore Neovim', 'completed'
            Should -Invoke -ModuleName NeovimBootstrap Restore-ConfigurationBackup -Times 1 -Exactly -ParameterFilter {
                $Path -eq $script:backupPath
            }
            Should -Invoke -ModuleName NeovimBootstrap Restore-NeovimVersion -Times 1 -Exactly -ParameterFilter {
                $WinGetId -eq 'Neovim.Neovim' -and $PreviousVersion -eq '0.11.5'
            }
            $result.Message | Should -BeLike "*sample failure*Rolled back*$($script:backupPath)*"
            $result.Message | Should -Not -BeLike '*Manual recovery*'
        }

        It 'writes each rollback action to the log (FR-80)' {
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }

            $log = [System.IO.File]::ReadAllText((Invoke-Run).LogPath)

            $log | Should -BeLike "*Failed in step 7*Rolled back: configuration*failed\now*Rolled back: Neovim 0.11.5*"
        }

        It 'does not restore Neovim when the run did not change it' {
            Mock -ModuleName NeovimBootstrap Install-Neovim {
                [pscustomobject] @{ Name = 'Neovim'; Version = [version] $Version; Uninstalled = $false; Action = 'Unchanged' }
            }
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }

            (Invoke-Run).ExitCode | Should -Be 1

            $script:calls | Should -Contain 'restore configuration'
            $script:calls | Should -Not -Contain 'restore Neovim'
        }

        It 'leaves Neovim in place, and says so, when none was installed before the run (ADR-028)' {
            $script:neovim = $null
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 1
            $script:calls | Should -Not -Contain 'restore Neovim'
            $result.Message | Should -BeLike '*Neovim*left in place*'
        }

        It 'restores only Neovim when step 3 fails, and names tree-sitter-cli only if it was installed' {
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli { throw 'sample failure' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 1
            $script:calls | Should -Be 'closed?', 'restore Neovim'
            $result.Message | Should -Not -BeLike '*tree-sitter-cli*kept*'
        }

        It 'says that a tree-sitter-cli installed in this run was kept' {
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli {
                [pscustomobject] @{ Name = 'tree-sitter-cli'; Version = [version] $Version; Action = 'Installed' }
            }
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }

            (Invoke-Run).Message | Should -BeLike '*tree-sitter-cli 0.27.2*kept*'
        }

        It 'when step 2 fails and Neovim <State>, exits 1 and <Outcome>' -ForEach @(
            @{ State = 'did not change'; After = '0.11.5'; Outcome = 'restores nothing'; Expected = @() }
            @{ State = 'changed'; After = '0.12.6'; Outcome = 'restores Neovim'; Expected = @('closed?', 'restore Neovim') }
            @{ State = 'is gone'; After = $null; Outcome = 'restores Neovim'; Expected = @('closed?', 'restore Neovim') }
        ) {
            $script:after = if ($After) { [version] $After }
            Mock -ModuleName NeovimBootstrap Install-Neovim { $script:neovim = $script:after; throw 'sample failure' }

            (Invoke-Run).ExitCode | Should -Be 1

            @($script:calls) | Should -Be $Expected
        }

        It 'exits 2 and touches nothing when Neovim is open before rollback (ADR-025)' {
            $script:closed = $false
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 2
            $script:calls | Should -Not -Contain 'restore configuration'
            $script:calls | Should -Not -Contain 'restore Neovim'
            $script:calls | Should -Not -Contain 'completed'
            $result.Message | Should -BeLike "*Rollback failed*Neovim is running*$($script:backupPath)*Manual recovery*"
            $result.Message | Should -BeLike "*Log: $($result.LogPath)*"
            Should -Invoke -ModuleName NeovimBootstrap Wait-NeovimClosed -Times 2 -Exactly -ParameterFilter { $Force }
        }

        It 'when Neovim is still open at the step 5 recheck, exits <Code> if Neovim <State> (ADR-025)' -ForEach @(
            @{ State = 'was not changed'; Action = 'Unchanged'; Code = 1; Waits = 1 }
            @{ State = 'was changed'; Action = 'Installed'; Code = 2; Waits = 2 }
        ) {
            $script:action = $Action
            Mock -ModuleName NeovimBootstrap Install-Neovim {
                [pscustomobject] @{ Name = 'Neovim'; Version = [version] $Version; Uninstalled = $false; Action = $script:action }
            }
            Mock -ModuleName NeovimBootstrap Wait-NeovimClosed { $script:waits++; throw 'Neovim is running.' }

            (Invoke-Run).ExitCode | Should -Be $Code

            $script:waits | Should -Be $Waits
            $script:calls | Should -BeNullOrEmpty
        }

        It 'exits 2, keeps Neovim, and prints the paths when restoring the configuration fails' {
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }
            Mock -ModuleName NeovimBootstrap Restore-ConfigurationBackup { throw 'Restore failed: the file is locked.' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 2
            $script:calls | Should -Not -Contain 'restore Neovim'
            $script:calls | Should -Not -Contain 'completed'
            $result.Message | Should -BeLike "*sample failure*Rollback failed*file is locked*$($script:backupPath)*Manual recovery*"
        }

        It 'exits 2 and does not record the run as finished when restoring Neovim fails (FR-63)' {
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }
            Mock -ModuleName NeovimBootstrap Restore-NeovimVersion { throw 'WinGet no longer offers it.' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 2
            $script:calls | Should -Contain 'restore configuration'
            $script:calls | Should -Not -Contain 'completed'
            $result.Message | Should -BeLike '*Rolled back: configuration*Rollback failed*no longer offers*'
        }

        It 'after a failed backup whose items were moved back <Outcome>, exits <Code>' -ForEach @(
            @{ Outcome = 'completely, restores Neovim'; MoveBackFailed = $false; Code = 1; Expected = @('closed?', 'closed?', 'restore Neovim') }
            @{ Outcome = 'only partly, restores nothing more'; MoveBackFailed = $true; Code = 2; Expected = @('closed?') }
        ) {
            $script:moveBackFailed = $MoveBackFailed
            Mock -ModuleName NeovimBootstrap New-ConfigurationBackup {
                $exception = New-Object System.InvalidOperationException 'Backup failed.'
                $exception.Data['MoveBackFailed'] = $script:moveBackFailed
                $exception.Data['BackupPath'] = $script:backupPath
                throw $exception
            }

            $result = Invoke-Run

            $result.ExitCode | Should -Be $Code
            @($script:calls) | Should -Be $Expected
            if ($MoveBackFailed) { $result.Message | Should -BeLike '*Neovim*0.11.5*not restored*' }
        }

        It 'records a run as finished when its failed backup left a folder behind (FR-63)' {
            New-Item -ItemType Directory -Path $script:backupPath | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $script:backupPath 'manifest.json'), '{}')
            Mock -ModuleName NeovimBootstrap New-ConfigurationBackup {
                $exception = New-Object System.InvalidOperationException 'Backup failed.'
                $exception.Data['MoveBackFailed'] = $false
                $exception.Data['BackupPath'] = $script:backupPath
                throw $exception
            }

            (Invoke-Run).ExitCode | Should -Be 1

            $script:calls | Should -Contain 'completed'
            $script:calls | Should -Not -Contain 'restore configuration'
        }

        It 'still rolls back when the log cannot be written' {
            Mock -ModuleName NeovimBootstrap Install-MasonTools {
                Mock -ModuleName NeovimBootstrap Write-BootstrapLog { throw 'The disk is full.' }
                throw 'sample failure'
            }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force -WarningAction SilentlyContinue }

            $result.ExitCode | Should -Be 1
            $script:calls | Should -Contain 'restore configuration'
        }

        It 'says that files were left in place when a run without a backup fails' {
            [System.IO.Directory]::Move($script:neovimPaths.Config, "$($script:neovimPaths.Config)-aside")
            Mock -ModuleName NeovimBootstrap Install-MasonTools { throw 'sample failure' }

            $result = Invoke-Run

            $result.ExitCode | Should -Be 1
            $script:calls | Should -Not -Contain 'restore configuration'
            $result.Message | Should -BeLike '*no backup*left in place*'
        }
    }

    Context 'with mocked installing functions' {
        BeforeEach {
            Mock -ModuleName NeovimBootstrap Install-Dependency { }
            Mock -ModuleName NeovimBootstrap Install-Neovim { }
            Mock -ModuleName NeovimBootstrap Install-TreeSitterCli { }

            function Assert-NothingInstalled {
                foreach ($name in 'Install-Dependency', 'Install-Neovim', 'Install-TreeSitterCli') {
                    Should -Invoke -ModuleName NeovimBootstrap $name -Times 0 -Exactly
                }
            }
        }

        It 'exits 3 before any install when the session is not elevated (NFR-02)' {
            $script:elevated = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*elevated*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when the architecture is not x64 (NFR-08)' {
            $script:supported = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*x64*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when WinGet is missing' {
            $script:wingetAvailable = $false

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*WinGet*'
            Assert-NothingInstalled
        }

        It 'exits 3 for a dependency below minimum, even when another one is missing (FR-22)' {
            $script:statuses = @{ Git = 'Missing'; Python = 'BelowMinimum' }
            $script:foundVersions.Python = '3.8.1'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*Python*'
            $result.Message | Should -BeLike '*3.8.1*'
            $result.Message | Should -BeLike '*3.10*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when Neovim was not installed by WinGet (FR-13)' {
            $script:statuses.Git = 'Missing'
            Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { throw 'Neovim was not installed by WinGet.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*not installed by WinGet*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when WinGet no longer offers a needed version' {
            $script:statuses.Git = 'Missing'
            $script:showFixture = 'winget-show-version-not-offered'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 3
            $result.Message | Should -BeLike '*Git*'
            Assert-NothingInstalled
        }

        It 'exits 3 before any install when the downgrade is declined, <Case> (FR-12)' -ForEach @(
            @{ Case = 'without switches'; Arguments = @{} }
            @{ Case = 'and -Force does not approve it'; Arguments = @{ Force = $true } }
        ) {
            $script:statuses.Git = 'Missing'
            $script:neovim = [version] '0.13.0'

            $result = InModuleScope NeovimBootstrap -Parameters @{ Switches = $Arguments } {
                param($Switches) Invoke-NeovimBootstrap @Switches
            }

            $result.ExitCode | Should -Be 3
            Assert-NothingInstalled
        }

        It 'approves the downgrade in the prompt and passes the approval on (FR-12)' {
            $script:neovim = [version] '0.13.0'
            $script:downgradeAnswer = $true

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Install-Neovim -Times 1 -Exactly -ParameterFilter {
                $AllowDowngrade
            }
        }

        It 'approves the downgrade with -AllowNeovimDowngrade, without a prompt (FR-12)' {
            $script:neovim = [version] '0.13.0'

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -AllowNeovimDowngrade }

            $result.ExitCode | Should -Be 0
            Should -Invoke -ModuleName NeovimBootstrap Confirm-NeovimDowngrade -Times 0 -Exactly
            Should -Invoke -ModuleName NeovimBootstrap Install-Neovim -Times 1 -Exactly -ParameterFilter {
                $AllowDowngrade
            }
        }

        It 'exits 1 when installing a dependency fails, and stops there' {
            $script:statuses.Git = 'Missing'
            Mock -ModuleName NeovimBootstrap Install-Dependency { throw 'winget install failed.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*winget install failed*'
            Should -Invoke -ModuleName NeovimBootstrap Install-Neovim -Times 0 -Exactly
        }

        It 'exits 1 and names the dependencies it kept when a later step fails (ADR-028)' {
            $script:statuses.Git = 'Missing'
            $script:neovim = $null
            Mock -ModuleName NeovimBootstrap Install-Neovim { throw 'winget install failed.' }

            $result = InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap }

            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*Git*'
            $result.Message | Should -Not -BeLike '*Python*'
        }
    }
}

Describe 'Test-PluginDataCurrent' {
    BeforeEach {
        # Everything is current. A test makes one part outdated.
        $script:outdated = ''
        Mock -ModuleName NeovimBootstrap Get-OutdatedPlugin { if ($script:outdated -eq 'plugin') { 'nui.nvim' } }
        Mock -ModuleName NeovimBootstrap Test-CompletionMatcher { $script:outdated -ne 'matcher' }
        Mock -ModuleName NeovimBootstrap Get-OutdatedMasonTool { if ($script:outdated -eq 'tool') { 'tflint' } }
        Mock -ModuleName NeovimBootstrap Test-MasonRegistry { $script:outdated -ne 'registry' }
        Mock -ModuleName NeovimBootstrap Get-OutdatedParser { if ($script:outdated -eq 'parser') { 'yaml' } }
    }

    It 'returns $true when every part is current' {
        InModuleScope NeovimBootstrap { Test-PluginDataCurrent -DataPath $env:TEMP } | Should -BeTrue
    }

    It 'returns $false when the <Part> is not current' -ForEach @(
        @{ Part = 'plugin' }
        @{ Part = 'matcher' }
        @{ Part = 'tool' }
        @{ Part = 'registry' }
        @{ Part = 'parser' }
    ) {
        $script:outdated = $Part

        InModuleScope NeovimBootstrap { Test-PluginDataCurrent -DataPath $env:TEMP } | Should -BeFalse
    }
}

Describe 'Confirm-NeovimDowngrade' {
    It 'declines without asking in a non-interactive session (FR-12)' {
        Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $false }

        $answer = InModuleScope NeovimBootstrap {
            Confirm-NeovimDowngrade -InstalledVersion '0.13.0' -PinnedVersion '0.12.6'
        }

        $answer | Should -BeFalse
    }
}

Describe 'Confirm-ConfigurationReplace' {
    It 'declines without asking in a non-interactive session (FR-33)' {
        Mock -ModuleName NeovimBootstrap Test-InteractiveSession { $false }

        InModuleScope NeovimBootstrap { Confirm-ConfigurationReplace -Path 'X:\nvim' } | Should -BeFalse
    }
}

Describe 'Test-SameVolume' {
    It 'returns <Expected> for <Path> and <OtherPath>' -ForEach @(
        @{ Path = 'C:\Data\nvim'; OtherPath = 'c:\Local\nvim-bootstrap\backups'; Expected = $true }
        @{ Path = 'D:\config\nvim'; OtherPath = 'C:\Local\nvim-bootstrap\backups'; Expected = $false }
        @{ Path = '\\server\share\nvim'; OtherPath = 'C:\backups'; Expected = $false }
    ) {
        InModuleScope NeovimBootstrap -Parameters @{ P = $Path; O = $OtherPath } {
            param($P, $O) Test-SameVolume -Path $P -OtherPath $O
        } | Should -Be $Expected
    }
}
