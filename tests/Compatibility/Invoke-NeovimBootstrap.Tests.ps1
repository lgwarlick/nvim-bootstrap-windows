#Requires -Version 5.1
# Compatibility test: steps 4-8 of Invoke-NeovimBootstrap with the real Neovim and the network (PHASE-05-plugins.md,
# "Test Requirements"; FR-70). Starts from an empty profile in a sandbox. Only the machine checks and the WinGet installs
# of steps 0-3 are faked, so nothing is installed on this machine. The runs are in order in BeforeAll, because each one
# depends on the state the previous one left.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    foreach ($program in 'nvim.exe', 'git.exe', 'node.exe', 'python.exe', 'tree-sitter.exe', 'zig.exe') {
        if (-not (Get-Command -Name $program -CommandType Application -ErrorAction SilentlyContinue)) {
            throw "The Compatibility suite needs $program on PATH."
        }
    }

    function Invoke-Bootstrap {
        # Each run's log is named by the second it started, and is never overwritten.
        Start-Sleep -Seconds 1
        InModuleScope NeovimBootstrap { Invoke-NeovimBootstrap -Force -Confirm:$false }
    }

    # The path, size, and time of every file in the configuration and data folders. The prefix \\?\ allows paths of more
    # than 260 characters.
    function Get-FolderState {
        foreach ($folder in $paths.Config, $paths.Data) {
            $root = New-Object System.IO.DirectoryInfo "\\?\$folder"
            foreach ($file in $root.EnumerateFiles('*', [System.IO.SearchOption]::AllDirectories)) {
                '{0} {1} {2}' -f $file.FullName, $file.Length, $file.LastWriteTimeUtc.Ticks
            }
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-NeovimBootstrap with the real Neovim' {
    BeforeAll {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Assert-TestSandbox -TestDrivePath $TestDrive
        # Some of Mason's file names are too long for Neovim's compiled Lua cache in the sandbox, so it is turned off. The
        # bootstrapper deploys only the exact release configuration, so it runs from a copy of src with that one change.
        $source = Join-Path $sandbox.Root 'src'
        Copy-Item -Path (Join-Path $repoRoot 'src') -Destination $source -Recurse
        $lazyConfig = Join-Path $source 'config\lua\config\lazy.lua'
        $lazyText = [System.IO.File]::ReadAllText($lazyConfig)
        $rocks = 'rocks = { enabled = false },'
        $lazyText.Contains($rocks) | Should -BeTrue
        [System.IO.File]::WriteAllText($lazyConfig,
            $lazyText.Replace($rocks, "$rocks performance = { cache = { enabled = false } },"))
        Remove-Module -Name NeovimBootstrap -Force
        Import-Module -Name (Join-Path $source 'NeovimBootstrap.psd1') -Force -Global

        $paths = InModuleScope NeovimBootstrap { Get-NeovimPath -UseInstalledNeovim }
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $paths.Config, $paths.Data

        $script:pinnedNeovim = [version] (InModuleScope NeovimBootstrap { Get-ReleaseManifest }).Neovim.Version
        Mock -ModuleName NeovimBootstrap Test-IsElevated { $true }
        Mock -ModuleName NeovimBootstrap Test-WinGetAvailable { $true }
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw "Unexpected winget $Command." }
        Mock -ModuleName NeovimBootstrap Get-UnofferedPackage { }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = $Dependency.Name; Status = 'Ok'; FoundVersion = $null }
        }
        Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:pinnedNeovim }
        Mock -ModuleName NeovimBootstrap Install-Dependency { }
        Mock -ModuleName NeovimBootstrap Install-Neovim { }
        Mock -ModuleName NeovimBootstrap Install-TreeSitterCli { }
        # The developer may have Neovim open; it does not use the sandbox.
        Mock -ModuleName NeovimBootstrap Test-NeovimRunning { $false }

        # 1. An empty profile.
        $first = Invoke-Bootstrap
        $firstState = Get-FolderState
        # 2. Nothing left to do.
        $second = Invoke-Bootstrap
        $secondState = Get-FolderState
        # 3. Repair: a plugin and a parser are missing.
        Move-Item -LiteralPath (Join-Path $paths.Data 'lazy\nui.nvim') -Destination (Join-Path $sandbox.Root 'moved')
        Move-Item -LiteralPath (Join-Path $paths.Data 'site\parser\yaml.so') -Destination (Join-Path $sandbox.Root 'moved.so')
        $repair = Invoke-Bootstrap
    }

    AfterAll {
        # Pester cannot delete the npm packages with TestDrive: their paths pass 260 characters. The prefix \\?\ turns
        # that limit off.
        $masonRoot = Join-Path $paths.Data 'mason'
        if (Test-Path -LiteralPath $masonRoot) {
            Assert-TestSandbox -TestDrivePath $TestDrive -Path $masonRoot
            [System.IO.Directory]::Delete("\\?\$masonRoot", $true)
        }
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'produces a working setup from an empty profile' {
        # The summary and the log's failure text are the evidence when this fails.
        $first.ExitCode | Should -Be 0 -Because $first.Message
        $first.Message | Should -Match 'deployed +configuration'
        $first.Message | Should -Match 'installed +plugins: .*nvim-treesitter'
        $first.Message | Should -Match 'installed +Mason tools: .*tflint'
        $first.Message | Should -Match 'verified +Neovim starts with no errors'
    }

    It 'changes nothing on a second run (FR-70)' {
        $second.ExitCode | Should -Be 0 -Because $second.Message
        $second.Message | Should -BeLike '*Nothing to change*'
        $secondState -join "`n" | Should -BeExactly ($firstState -join "`n")
    }

    It 'repairs only what is missing, without a backup' {
        $repair.ExitCode | Should -Be 0 -Because $repair.Message
        $repair.Message | Should -Match 'unchanged +configuration'
        $repair.Message | Should -Match 'installed +plugins: nui\.nvim(\r?\n)'
        $repair.Message | Should -Match 'unchanged +Mason tools'
        $repair.Message | Should -Match 'installed +tree-sitter parsers: yaml(\r?\n)'
        Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\backups' | Should -Not -Exist
    }

    It 'leaves the deployed lockfile the same as the release' {
        $release = [System.IO.File]::ReadAllText((Join-Path $repoRoot 'src\config\lazy-lock.json'))
        [System.IO.File]::ReadAllText((Join-Path $paths.Config 'lazy-lock.json')) | Should -BeExactly $release
    }
}
