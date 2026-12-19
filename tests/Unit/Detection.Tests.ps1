#Requires -Version 5.1
# Unit tests for the detection functions (PHASE-03-installation.md, "Detection").

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Find-Executable' {
    BeforeEach {
        $originalPath = $env:PATH
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $stub = Add-StoreAliasStub -TestDrivePath $TestDrive
        $stubFolder = Split-Path -Parent $stub
        $realFolder = Join-Path $sandbox.Root 'Python'
        New-Item -ItemType Directory -Path $realFolder | Out-Null
        $real = Join-Path $realFolder 'python.exe'
        New-Item -ItemType File -Path $real | Out-Null
    }

    AfterEach {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns the full path of a program on PATH' {
        $env:PATH = $realFolder

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -Be $real
    }

    It 'ignores the Store alias stub' {
        $env:PATH = $stubFolder

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -BeNullOrEmpty
    }

    It 'finds the real program behind the Store alias stub' {
        $env:PATH = "$stubFolder;$realFolder"

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -Be $real
    }

    It 'skips empty entries and accepts quoted ones' {
        $env:PATH = ';;"' + $realFolder + '"'

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -Be $real
    }

    It 'does not return a folder with the program name' {
        $folder = Join-Path $sandbox.Root 'Folder'
        New-Item -ItemType Directory -Path (Join-Path $folder 'python.exe') -Force | Out-Null
        $env:PATH = $folder

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -BeNullOrEmpty
    }

    It 'returns nothing when PATH is empty' {
        $env:PATH = ''

        InModuleScope NeovimBootstrap { Find-Executable -Name 'python' } | Should -BeNullOrEmpty
    }
}

Describe 'Get-ExecutableVersion' {
    BeforeEach {
        $script:fixture = $null
        $script:output = [pscustomobject] @{ Output = [string[]] @(); ErrorOutput = [string[]] @(); ExitCode = 0 }
        Mock -ModuleName NeovimBootstrap Invoke-ExternalProgram {
            if ($script:fixture) {
                $captured = Get-FixtureOutput -Name $script:fixture
                return [pscustomobject] @{ Output = $captured.Output; ErrorOutput = [string[]] @(); ExitCode = $captured.ExitCode }
            }
            $script:output
        }
    }

    It 'reads <Expected> from the captured output of <Fixture>' -ForEach @(
        @{ Fixture = 'git-version'; Command = 'git'; Expected = '2.56.0' }
        @{ Fixture = 'node-version'; Command = 'node'; Expected = '24.18.0' }
        @{ Fixture = 'python-version'; Command = 'python'; Expected = '3.14.6' }
        @{ Fixture = 'terraform-version'; Command = 'terraform'; Expected = '1.16.6' }
    ) {
        $script:fixture = $Fixture

        $version = InModuleScope NeovimBootstrap -Parameters @{ Command = $Command } {
            param($Command)
            Get-ExecutableVersion -Path "X:\Tools\$Command.exe" -Command $Command
        }

        $version | Should -Be ([version] $Expected)
        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq "X:\Tools\$Command.exe" -and ($ArgumentList -join ' ') -eq '--version' -and $TimeoutSeconds -gt 0
        }
    }

    It 'runs <Command> with "<Arguments>" and reads <Expected> from "<Line>"' -ForEach @(
        @{ Command = 'pwsh'; Arguments = '--version'; Line = 'PowerShell 7.7.0'; Expected = '7.7.0' }
        @{ Command = 'zig'; Arguments = 'version'; Line = '0.17.1'; Expected = '0.17.1' }
        @{ Command = '7z'; Arguments = ''; Line = '7-Zip 26.06 (x64) : Copyright (c) 1999-2026 Igor Pavlov : 2026-06-01'; Expected = '26.6' }
    ) {
        # Not installed on the reference test device, so these lines follow each program's documented format.
        $script:output = [pscustomobject] @{ Output = [string[]] @('', $Line); ErrorOutput = [string[]] @(); ExitCode = 0 }

        $version = InModuleScope NeovimBootstrap -Parameters @{ Command = $Command } {
            param($Command)
            Get-ExecutableVersion -Path "X:\Tools\$Command.exe" -Command $Command
        }

        $version | Should -Be ([version] $Expected)
        Should -Invoke -ModuleName NeovimBootstrap Invoke-ExternalProgram -Times 1 -Exactly -ParameterFilter {
            ($ArgumentList -join ' ') -eq $Arguments
        }
    }

    It 'reads the version from the error output when the standard output has none' {
        $script:output = [pscustomobject] @{ Output = [string[]] @(); ErrorOutput = [string[]] @('Python 3.10.2'); ExitCode = 0 }

        InModuleScope NeovimBootstrap { Get-ExecutableVersion -Path 'X:\python.exe' -Command 'python' } |
            Should -Be ([version] '3.10.2')
    }

    It 'fails when the output contains no version, rather than guessing' {
        $script:output = [pscustomobject] @{ Output = [string[]] @('something else'); ErrorOutput = [string[]] @(); ExitCode = 0 }

        { InModuleScope NeovimBootstrap { Get-ExecutableVersion -Path 'X:\git.exe' -Command 'git' } } |
            Should -Throw '*X:\git.exe*version*'
    }

    It 'fails on a non-zero exit code' {
        $script:output = [pscustomobject] @{ Output = [string[]] @('git version 2.56.0'); ErrorOutput = [string[]] @(); ExitCode = 1 }

        { InModuleScope NeovimBootstrap { Get-ExecutableVersion -Path 'X:\git.exe' -Command 'git' } } |
            Should -Throw '*X:\git.exe*exit code 1*'
    }
}

Describe 'Get-InstalledNeovimVersion' {
    BeforeEach {
        $script:listFixture = 'winget-list-neovim-same'
        $script:versionFixture = 'nvim-version-same'
        $script:neovimPath = 'X:\Neovim\bin\nvim.exe'
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { Get-FixtureOutput -Name $script:listFixture }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { Get-FixtureOutput -Name $script:versionFixture }
        Mock -ModuleName NeovimBootstrap Find-Executable { $script:neovimPath }
    }

    It 'returns <Expected> from <ListFixture> (FR-11)' -ForEach @(
        @{ ListFixture = 'winget-list-neovim-same'; VersionFixture = 'nvim-version-same'; Expected = '0.12.6' }
        @{ ListFixture = 'winget-list-neovim-same-no-update'; VersionFixture = 'nvim-version-same'; Expected = '0.12.6' }
        @{ ListFixture = 'winget-list-neovim-older'; VersionFixture = 'nvim-version-older'; Expected = '0.11.5' }
        @{ ListFixture = 'winget-list-neovim-newer'; VersionFixture = 'nvim-version-newer'; Expected = '0.13.0' }
    ) {
        $script:listFixture = $ListFixture
        $script:versionFixture = $VersionFixture

        $version = InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' }

        $version | Should -Be ([version] $Expected)
    }

    It 'returns nothing when Neovim is absent (FR-11)' {
        $script:listFixture = 'winget-list-not-installed'
        $script:neovimPath = $null

        InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } |
            Should -BeNullOrEmpty
    }

    It 'fails when Neovim is on PATH but was not installed by WinGet (FR-13)' {
        $script:listFixture = 'winget-list-not-installed'

        { InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } } |
            Should -Throw '*not installed by WinGet*'
    }

    It 'leaves the session PATH alone when nvim.exe is on PATH, or Neovim is absent' -ForEach @(
        @{ ListFixture = 'winget-list-neovim-same'; NeovimPath = 'X:\Neovim\bin\nvim.exe' }
        @{ ListFixture = 'winget-list-not-installed'; NeovimPath = $null }
    ) {
        $script:listFixture = $ListFixture
        $script:neovimPath = $NeovimPath
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }

        InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } | Out-Null

        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }

    It 'fails when the Neovim on PATH reports a different version than WinGet lists' {
        $script:versionFixture = 'nvim-version-newer'

        { InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } } |
            Should -Throw '*0.13.0*0.12.6*'
    }

    It 'fails when the WinGet list output has no row for the package, rather than guessing' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            [pscustomobject] @{ Output = [string[]] @('Name Id Version', '----', 'Other Other.Package 1.0.0'); ExitCode = 0 }
        }

        { InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } } |
            Should -Throw '*Neovim.Neovim*'
    }

    It 'fails when nvim --version has no version line' {
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
            [pscustomobject] @{ Output = [string[]] @('Build type: Release'); ExitCode = 0 }
        }

        { InModuleScope NeovimBootstrap { Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' } } |
            Should -Throw '*nvim --version*'
    }
}

Describe 'Get-DependencyStatus' {
    BeforeEach {
        $script:foundPath = 'X:\Git\git.exe'
        $script:foundVersion = [version] '2.56.1'
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw 'Unexpected Invoke-WinGet call.' }
        Mock -ModuleName NeovimBootstrap Find-Executable { $script:foundPath }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { $script:foundVersion }
        $git = (Get-SampleReleaseManifest).Dependencies[0]
    }

    It 'returns Missing when the program is not found (FR-21)' {
        $script:foundPath = $null

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Name | Should -Be 'Git'
        $status.Status | Should -Be 'Missing'
    }

    It 'returns <Expected> for version <Found> with minimum 2.19.0 (FR-21, FR-22)' -ForEach @(
        @{ Found = '2.56.1'; Expected = 'Ok' }
        @{ Found = '2.19.0'; Expected = 'Ok' }
        @{ Found = '2.9.0'; Expected = 'BelowMinimum' }
    ) {
        $script:foundVersion = [version] $Found

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Status | Should -Be $Expected
        $status.FoundVersion | Should -Be ([version] $Found)
    }

    It 'returns the package, path, and minimum, for messages and installs' {
        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.WinGetId | Should -Be 'Git.Git'
        $status.Path | Should -Be 'X:\Git\git.exe'
        $status.MinimumVersion | Should -Be ([version] '2.19.0')
    }

    It 'returns Ok for any version when there is no minimum' {
        $script:foundVersion = [version] '1.0'
        $sevenZip = @{ Name = '7-Zip'; WinGetId = '7zip.7zip'; Command = '7z'; MinimumVersion = $null; TestedVersion = '26.06' }

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $sevenZip } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Status | Should -Be 'Ok'
    }

    It 'passes on a failure to read the version' {
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { throw 'No version in the output of X:\Git\git.exe.' }

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
                param($Item) Get-DependencyStatus -Dependency $Item
            } } | Should -Throw '*No version*'
    }
}

Describe 'Get-InstalledNeovimVersion when WinGet lists Neovim but nvim.exe is not on PATH' {
    # Real files and the real Find-Executable in a sandbox: PATH starts with one empty folder, and Program Files
    # points into the sandbox. Update-SessionPath is mocked; $script:rebuiltPath is what it sets PATH to.
    BeforeEach {
        $originalPath = $env:PATH
        $originalProgramFiles = $env:ProgramFiles
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $env:ProgramFiles = Join-Path $sandbox.Root 'Program Files'
        $emptyFolder = Join-Path $sandbox.Root 'Empty'
        New-Item -ItemType Directory -Path $emptyFolder | Out-Null
        $env:PATH = $emptyFolder
        $script:rebuiltPath = $emptyFolder
        $msiFolder = Join-Path $env:ProgramFiles 'Neovim\bin'
        $persistentBefore = @(
            [Environment]::GetEnvironmentVariable('Path', 'Machine'),
            [Environment]::GetEnvironmentVariable('Path', 'User')
        )

        $log = InModuleScope NeovimBootstrap { New-BootstrapLog }
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { Get-FixtureOutput -Name 'winget-list-neovim-same' }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { Get-FixtureOutput -Name 'nvim-version-same' }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { $env:PATH = $script:rebuiltPath }

        function Add-FakeNeovim {
            param([Parameter(Mandatory)] [string] $Folder)
            New-Item -ItemType Directory -Path $Folder -Force | Out-Null
            $exe = Join-Path $Folder 'nvim.exe'
            [System.IO.File]::WriteAllText($exe, '')
            return $exe
        }

        # Returns the version, warnings, and messages (merged into the output, so none reach the console).
        function Get-NeovimVersionWithLog {
            InModuleScope NeovimBootstrap -Parameters @{ LogPath = $log } {
                param($LogPath) Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' -LogPath $LogPath 3>&1 6>&1
            }
        }

        function Get-MessageText {
            param([object[]] $Output)
            @($Output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }) -join ' '
        }
    }

    AfterEach {
        $env:PATH = $originalPath
        $env:ProgramFiles = $originalProgramFiles
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'rebuilds the session PATH first and uses nvim.exe found there (FR-11)' {
        $rebuiltFolder = Join-Path $sandbox.Root 'Rebuilt'
        Add-FakeNeovim -Folder $rebuiltFolder | Out-Null
        Add-FakeNeovim -Folder $msiFolder | Out-Null
        $script:rebuiltPath = "$emptyFolder;$rebuiltFolder"

        $output = @(Get-NeovimVersionWithLog)

        $output | Where-Object { $_ -is [version] } | Should -Be ([version] '0.12.6')
        Get-MessageText $output | Should -BeLike '*Rebuilt*PATH*'
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly
        $env:PATH | Should -Be "$emptyFolder;$rebuiltFolder"
        Get-Content -Path $log -Raw | Should -BeLike '*rebuilt*session PATH*'
    }

    It 'adds the Neovim install folder to the session PATH when the rebuilt PATH still lacks nvim.exe (FR-11)' {
        Add-FakeNeovim -Folder $msiFolder | Out-Null

        $output = @(Get-NeovimVersionWithLog)
        $version = $output | Where-Object { $_ -is [version] }
        $warnings = $output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }

        $version | Should -Be ([version] '0.12.6')
        @($env:PATH.Split(';')) | Should -Contain $msiFolder
        Get-Content -Path $log -Raw | Should -BeLike "*$msiFolder*"
        @($warnings) -join ' ' | Should -BeLike '*this session*repair*'
    }

    It 'never writes the persistent machine or user PATH' {
        Add-FakeNeovim -Folder $msiFolder | Out-Null

        Get-NeovimVersionWithLog | Out-Null

        $after = @(
            [Environment]::GetEnvironmentVariable('Path', 'Machine'),
            [Environment]::GetEnvironmentVariable('Path', 'User')
        )
        $after | Should -Be $persistentBefore
    }

    It 'still makes nvim.exe reachable in a -WhatIf run, which has no log (FR-71)' {
        Add-FakeNeovim -Folder $msiFolder | Out-Null

        $version = InModuleScope NeovimBootstrap {
            $WhatIfPreference = $true
            Get-InstalledNeovimVersion -WinGetId 'Neovim.Neovim' 3>$null
        }

        $version | Should -Be ([version] '0.12.6')
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly -ParameterFilter {
            $WhatIf -eq $false
        }
        @($env:PATH.Split(';')) | Should -Contain $msiFolder
    }

    It 'stops with instructions when nvim.exe is in neither place (FR-11)' {
        { Get-NeovimVersionWithLog } | Should -Throw '*0.12.6*not on PATH*'
        $env:PATH | Should -Be $emptyFolder
    }

    It 'prints no rebuild message when rebuilding did not change PATH' {
        Add-FakeNeovim -Folder $msiFolder | Out-Null

        $output = @(Get-NeovimVersionWithLog)

        Get-MessageText $output | Should -Not -BeLike '*Rebuilt*'
    }
}

Describe 'Get-DependencyStatus for 7-Zip, which is not on PATH' {
    BeforeEach {
        $originalPath = $env:PATH
        $originalProgramFiles = $env:ProgramFiles
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $env:ProgramFiles = Join-Path $sandbox.Root 'Program Files'
        $env:PATH = ''
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { [version] '26.6' }
        $sevenZip = @{ Name = '7-Zip'; WinGetId = '7zip.7zip'; Command = '7z'; MinimumVersion = $null; TestedVersion = '26.06' }
    }

    AfterEach {
        $env:PATH = $originalPath
        $env:ProgramFiles = $originalProgramFiles
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'finds 7z.exe in its install folder under Program Files' {
        $folder = Join-Path $env:ProgramFiles '7-Zip'
        New-Item -ItemType Directory -Path $folder | Out-Null
        New-Item -ItemType File -Path (Join-Path $folder '7z.exe') | Out-Null

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $sevenZip } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Status | Should -Be 'Ok'
        $status.Path | Should -Be (Join-Path $folder '7z.exe')
    }

    It 'returns Missing when 7-Zip is in neither place' {
        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $sevenZip } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Status | Should -Be 'Missing'
        Should -Invoke -ModuleName NeovimBootstrap Get-ExecutableVersion -Times 0 -Exactly
    }
}

Describe 'Get-DependencyStatus with the Python Store alias' {
    BeforeEach {
        $originalPath = $env:PATH
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $env:PATH = Split-Path -Parent (Add-StoreAliasStub -TestDrivePath $TestDrive)
    }

    AfterEach {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns Missing and never runs the stub' {
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { throw 'The stub must not be run.' }
        $python = (Get-SampleReleaseManifest).Dependencies[1]

        $status = InModuleScope NeovimBootstrap -Parameters @{ Item = $python } {
            param($Item) Get-DependencyStatus -Dependency $Item
        }

        $status.Status | Should -Be 'Missing'
        Should -Invoke -ModuleName NeovimBootstrap Get-ExecutableVersion -Times 0 -Exactly
    }
}
