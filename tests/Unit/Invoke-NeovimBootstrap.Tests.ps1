#Requires -Version 5.1
# Unit tests for the orchestrator, steps 0-3 (ARCHITECTURE.md, "Execution flow" and "Exit codes"; ADR-025). Written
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

        # Phase 04 step 0: the configuration folders are in the sandbox, empty unless a test adds files.
        $script:neovimPaths = InModuleScope NeovimBootstrap { Get-NeovimPath }
        Mock -ModuleName NeovimBootstrap Get-NeovimPath { $script:neovimPaths }
        $script:neovimRunning = $false
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $script:neovimRunning }
        $script:replaceAnswer = $false
        Mock -ModuleName NeovimBootstrap Confirm-ConfigurationReplace { $script:replaceAnswer }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'with the real installing functions' {
        It 'exits 0 and installs nothing when nothing needs to change' {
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

            Should -Invoke -ModuleName NeovimBootstrap Get-NeovimPath -Times 1 -Exactly -ParameterFilter {
                [bool] $UseInstalledNeovim -eq $Installed
            }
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
