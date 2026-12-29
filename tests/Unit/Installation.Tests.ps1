#Requires -Version 5.1
# Unit tests for the installing functions (PHASE-03-installation.md, "Steps 1-3").
# Invoke-WinGet is always mocked. Its mock records an install, and the detection mocks then report the new program.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-Dependency' {
    BeforeEach {
        $script:status = 'Missing'
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'install') { $script:status = 'Ok' }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = 'Git'; Status = $script:status; FoundVersion = [version] '2.56.1' }
        }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
        $git = (Get-SampleReleaseManifest).Dependencies[0]
    }

    It 'installs the tested version when missing, then refreshes PATH (FR-21)' {
        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'install' -and $Id -eq 'Git.Git' -and $Version -eq '2.56.1'
        }
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly
    }

    It 'changes nothing when present at or above the minimum (FR-21)' {
        $script:status = 'Ok'

        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'changes nothing with -WhatIf (FR-71)' {
        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } {
            param($Item) Install-Dependency -Dependency $Item -WhatIf
        }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'reports <Action> (ADR-028)' -ForEach @(
        @{ Before = 'Missing'; WhatIf = $false; Action = 'Installed' }
        @{ Before = 'Ok'; WhatIf = $false; Action = 'Unchanged' }
        @{ Before = 'Missing'; WhatIf = $true; Action = 'WouldInstall' }
    ) {
        $script:status = $Before

        $result = InModuleScope NeovimBootstrap -Parameters @{ Item = $git; WhatIf = $WhatIf } {
            param($Item, $WhatIf) Install-Dependency -Dependency $Item -WhatIf:$WhatIf
        }

        $result.Name | Should -Be 'Git'
        $result.WinGetId | Should -Be 'Git.Git'
        $result.Action | Should -Be $Action
    }

    It 'does not refresh PATH when nothing was installed' {
        $script:status = 'Ok'

        InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } |
            Out-Null

        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }

    It 'fails when the WinGet install fails, without refreshing PATH' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw 'winget install Git.Git failed with exit code 0x8A150006.' }

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*0x8A150006*'
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }

    It 'fails when the program is still not found after the install' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*Git*not found*'
    }

    It 'fails when the installed program reports another version than the tested one' {
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = 'Git'; Status = $script:status; FoundVersion = [version] '2.50.0' }
        }

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*2.50.0*2.56.1*'
    }

    It 'accepts a version that differs only in how it is written' {
        $extra = @{ Name = 'Extra'; WinGetId = 'Any.Extra'; Command = 'extra'; MinimumVersion = $null; TestedVersion = '26.06' }
        Mock -ModuleName NeovimBootstrap Get-DependencyStatus {
            [pscustomobject] @{ Name = 'Extra'; Status = $script:status; FoundVersion = [version] '26.6.0' }
        }

        $result = InModuleScope NeovimBootstrap -Parameters @{ Item = $extra } {
            param($Item) Install-Dependency -Dependency $Item
        }

        $result.Action | Should -Be 'Installed'
    }

    It 'never installs over a version below the minimum (ADR-007)' {
        $script:status = 'BelowMinimum'

        { InModuleScope NeovimBootstrap -Parameters @{ Item = $git } { param($Item) Install-Dependency -Dependency $Item } } |
            Should -Throw '*below*minimum*'
        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly
    }
}

Describe 'Update-SessionPath' {
    BeforeEach {
        $originalPath = $env:PATH
        $script:machine = 'X:\Windows;X:\Program Files\Git\cmd'
        $script:user = 'X:\Tools;X:\WinGet\Links'
        Mock -ModuleName NeovimBootstrap Get-PersistentPath {
            if ($Scope -eq 'Machine') { $script:machine } else { $script:user }
        }
    }

    AfterEach {
        $env:PATH = $originalPath
    }

    It 'rebuilds PATH from the machine value, then the user value (known issue 3)' {
        $env:PATH = 'X:\Windows'

        InModuleScope NeovimBootstrap { Update-SessionPath }

        $env:PATH | Should -Be 'X:\Windows;X:\Program Files\Git\cmd;X:\Tools;X:\WinGet\Links'
    }

    It 'keeps folders added only to this session, after the others' {
        $env:PATH = 'X:\Session Only;X:\Windows'

        InModuleScope NeovimBootstrap { Update-SessionPath }

        $env:PATH | Should -Be 'X:\Windows;X:\Program Files\Git\cmd;X:\Tools;X:\WinGet\Links;X:\Session Only'
    }

    It 'drops empty entries and duplicates that differ only in case or a trailing backslash' {
        $script:user = ';x:\windows\;X:\WinGet\Links;;'
        $env:PATH = ''

        InModuleScope NeovimBootstrap { Update-SessionPath }

        $env:PATH | Should -Be 'X:\Windows;X:\Program Files\Git\cmd;X:\WinGet\Links'
    }

    It 'leaves PATH unchanged with -WhatIf' {
        $env:PATH = 'X:\Windows'

        InModuleScope NeovimBootstrap { Update-SessionPath -WhatIf }

        $env:PATH | Should -Be 'X:\Windows'
    }

    It 'reads the persistent values only through Get-PersistentPath' {
        InModuleScope NeovimBootstrap { Update-SessionPath }

        Should -Invoke -ModuleName NeovimBootstrap Get-PersistentPath -Times 1 -Exactly -ParameterFilter { $Scope -eq 'Machine' }
        Should -Invoke -ModuleName NeovimBootstrap Get-PersistentPath -Times 1 -Exactly -ParameterFilter { $Scope -eq 'User' }
    }
}

Describe 'Get-PersistentPath' {
    It 'returns the <Scope> PATH as Windows stores it' -ForEach @(
        @{ Scope = 'Machine' }
        @{ Scope = 'User' }
    ) {
        $expected = [string] [Environment]::GetEnvironmentVariable('Path', $Scope)

        InModuleScope NeovimBootstrap -Parameters @{ Scope = $Scope } { param($Scope) Get-PersistentPath -Scope $Scope } |
            Should -Be $expected
    }
}

Describe 'Install-Neovim' {
    BeforeEach {
        $script:installed = $null
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'install') { $script:installed = [version] $Version }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { throw 'Unexpected Invoke-NeovimHeadless call.' }
        Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:installed }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
    }

    It 'installs the pinned version when Neovim is <State> (FR-10, FR-12)' -ForEach @(
        @{ State = 'absent'; Installed = $null }
        @{ State = 'older'; Installed = '0.11.5' }
    ) {
        $script:installed = if ($Installed) { [version] $Installed }

        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'install' -and $Id -eq 'Neovim.Neovim' -and $Version -eq '0.12.6'
        }
    }

    It 'changes nothing when the pinned version is installed (FR-11)' {
        $script:installed = [version] '0.12.6'

        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'fails and changes nothing when Neovim is newer and the downgrade is not approved (FR-12)' {
        $script:installed = [version] '0.13.0'

        { InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' } } |
            Should -Throw '*newer*'

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'installs the pinned version over a newer one when the downgrade is approved (FR-12)' {
        $script:installed = [version] '0.13.0'

        InModuleScope NeovimBootstrap {
            Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' -AllowDowngrade
        }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'install' -and $Version -eq '0.12.6'
        }
    }

    It 'changes nothing with -WhatIf (FR-71)' {
        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' -WhatIf }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }

    It 'reports <Action> with the previous version, for rollback (FR-61)' -ForEach @(
        @{ Before = $null; WhatIf = $false; Action = 'Installed' }
        @{ Before = '0.11.5'; WhatIf = $false; Action = 'Installed' }
        @{ Before = '0.12.6'; WhatIf = $false; Action = 'Unchanged' }
        @{ Before = '0.11.5'; WhatIf = $true; Action = 'WouldInstall' }
    ) {
        $script:installed = if ($Before) { [version] $Before }

        $result = InModuleScope NeovimBootstrap -Parameters @{ WhatIf = $WhatIf } {
            param($WhatIf) Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' -WhatIf:$WhatIf
        }

        $result.Name | Should -Be 'Neovim'
        $result.Action | Should -Be $Action
        $result.Version | Should -Be ([version] '0.12.6')
        if ($Before) { $result.PreviousVersion | Should -Be ([version] $Before) } else { $result.PreviousVersion | Should -BeNullOrEmpty }
    }

    It 'refreshes PATH after installing, and not otherwise' {
        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' } | Out-Null
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly

        InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' } | Out-Null
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly
    }

    It 'fails when the WinGet install fails, without refreshing PATH' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw 'winget install Neovim.Neovim failed with exit code 0x8A150006.' }

        { InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' } } |
            Should -Throw '*0x8A150006*'
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }

    It 'fails when Neovim does not report the pinned version after the install' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }
        $script:installed = [version] '0.11.5'

        { InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' } } |
            Should -Throw '*0.11.5*0.12.6*'
    }

    It 'fails when Neovim is not found after the install' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }

        { InModuleScope NeovimBootstrap { Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' } } |
            Should -Throw '*not found*'
    }

    It 'previews the approved downgrade with -WhatIf without installing' {
        $script:installed = [version] '0.13.0'

        $result = InModuleScope NeovimBootstrap {
            Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' -AllowDowngrade -WhatIf
        }

        $result.Action | Should -Be 'WouldInstall'
        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter { $Command -eq 'install' }
    }

    Context 'when WinGet refuses to install over the newer version (ROLLBACK.md, "Observed behavior")' {
        BeforeAll {
            function Invoke-Downgrade {
                InModuleScope NeovimBootstrap {
                    Install-Neovim -WinGetId 'Neovim.Neovim' -Version '0.12.6' -AllowDowngrade
                }
            }
        }

        BeforeEach {
            $script:installed = [version] '0.13.0'
            $script:offered = $true
            $script:overCode = -1978335189
            $script:cleanInstallWorks = $true
            $script:changes = New-Object System.Collections.Generic.List[string]
            Mock -ModuleName NeovimBootstrap Invoke-WinGet {
                $code = 0
                if ($Command -eq 'show') {
                    if (-not $script:offered) { $code = -1978335209 }
                    return [pscustomobject] @{ Output = [string[]] @(); ExitCode = $code }
                }
                $script:changes.Add("$Command $Version".Trim())
                if ($Command -eq 'uninstall') { $script:installed = $null }
                elseif ($script:installed) { $code = $script:overCode }
                elseif (-not $script:cleanInstallWorks) { $code = -1978335224 }
                else { $script:installed = [version] $Version }
                if ($code -ne 0) {
                    $exception = New-Object System.InvalidOperationException ('winget install failed with exit code 0x{0:X8}.' -f $code)
                    $exception.Data['ExitCode'] = $code
                    throw $exception
                }
                [pscustomobject] @{ Output = [string[]] @(); ExitCode = $code }
            }
        }

        It 'uninstalls the newer Neovim, installs the pinned one, and says so (FR-12, ADR-036)' {
            $result = Invoke-Downgrade

            $script:changes | Should -Be 'install 0.12.6', 'uninstall', 'install 0.12.6'
            $result.Action | Should -Be 'Installed'
            $result.PreviousVersion | Should -Be ([version] '0.13.0')
            $result.Uninstalled | Should -BeTrue
        }

        It 'uninstalls nothing when the install fails for another reason' {
            $script:overCode = -1978335224

            { Invoke-Downgrade } | Should -Throw '*0x8A150008*Nothing was uninstalled*'

            $script:changes | Should -Be 'install 0.12.6'
        }

        It 'changes nothing when WinGet no longer offers the pinned version' {
            $script:offered = $false

            { Invoke-Downgrade } | Should -Throw '*no longer offers*0.12.6*'

            $script:changes | Should -BeNullOrEmpty
        }

        It 'never uninstalls an older Neovim that cannot be upgraded' {
            $script:installed = [version] '0.11.5'

            { Invoke-Downgrade } | Should -Throw '*0x8A15002B*'

            $script:changes | Should -Be 'install 0.12.6'
        }

        It 'fails, and says that Neovim is missing, when the install after the uninstall fails' {
            $script:cleanInstallWorks = $false

            { Invoke-Downgrade } | Should -Throw '*0x8A150008*Neovim is now not installed*'
        }
    }
}

Describe 'Install-TreeSitterCli' {
    It 'changes nothing with -WhatIf (FR-71)' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }
        Mock -ModuleName NeovimBootstrap Find-Executable { }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }

        InModuleScope NeovimBootstrap {
            Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' -WhatIf
        }

        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'install'
        }
    }
}

Describe 'Install-TreeSitterCli installs' {
    BeforeEach {
        # The mocked install puts tree-sitter on PATH at the version WinGet was asked for.
        $script:treeSitterVersion = $null
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            if ($Command -eq 'install') { $script:treeSitterVersion = [version] $Version }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Find-Executable { if ($script:treeSitterVersion) { 'X:\Links\tree-sitter.exe' } }
        Mock -ModuleName NeovimBootstrap Get-ExecutableVersion { $script:treeSitterVersion }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
    }

    It 'installs the pinned version when tree-sitter is <State> (FR-20)' -ForEach @(
        @{ State = 'absent'; Before = $null }
        @{ State = 'at another version'; Before = '0.25.0' }
    ) {
        $script:treeSitterVersion = if ($Before) { [version] $Before }

        $result = InModuleScope NeovimBootstrap { Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' }

        $result.Name | Should -Be 'tree-sitter-cli'
        $result.Action | Should -Be 'Installed'
        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'install' -and $Id -eq 'tree-sitter.tree-sitter-cli' -and $Version -eq '0.27.2'
        }
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly
        Should -Invoke -ModuleName NeovimBootstrap Find-Executable -ParameterFilter { $Name -eq 'tree-sitter' }
    }

    It 'changes nothing when the pinned version is installed' {
        $script:treeSitterVersion = [version] '0.27.2'

        $result = InModuleScope NeovimBootstrap { Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' }

        $result.Action | Should -Be 'Unchanged'
        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 0 -Exactly -ParameterFilter { $Command -eq 'install' }
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }

    It 'reports WouldInstall with -WhatIf' {
        $result = InModuleScope NeovimBootstrap {
            Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' -WhatIf
        }

        $result.Action | Should -Be 'WouldInstall'
    }

    It 'fails when the WinGet install fails' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { throw 'winget install tree-sitter.tree-sitter-cli failed with exit code 0x8A150006.' }

        { InModuleScope NeovimBootstrap { Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' } } |
            Should -Throw '*0x8A150006*'
    }

    It 'fails when tree-sitter is not found after the install' {
        Mock -ModuleName NeovimBootstrap Find-Executable { }

        { InModuleScope NeovimBootstrap { Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' } } |
            Should -Throw '*tree-sitter*not found*'
    }

    It 'fails when another tree-sitter earlier on PATH still answers after the install' {
        $script:treeSitterVersion = [version] '0.25.0'
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }

        { InModuleScope NeovimBootstrap { Install-TreeSitterCli -WinGetId 'tree-sitter.tree-sitter-cli' -Version '0.27.2' } } |
            Should -Throw '*0.25.0*0.27.2*'
    }
}

Describe 'Restore-NeovimVersion' {
    # ROLLBACK.md, "How restore works" step 4 (FR-61, FR-71; ADR-028). The WinGet mock keeps the installed version.
    BeforeAll {
        function Invoke-Restore {
            param([AllowNull()] [string] $Previous = '0.11.5', [switch] $Preview)

            InModuleScope NeovimBootstrap -Parameters @{ Previous = $Previous; Preview = $Preview } {
                param($Previous, $Preview)
                Restore-NeovimVersion -WinGetId 'Neovim.Neovim' -PreviousVersion $Previous -WhatIf:$Preview
            }
        }

        function Get-ChangeCall {
            # The WinGet calls that change the system, in order.
            @($script:calls | Where-Object { $_ -match '^(install|uninstall)' })
        }
    }

    BeforeEach {
        $script:installed = [version] '0.12.6'
        $script:offered = $true
        # What installing over an existing Neovim does: 0 works; another code fails with it.
        $script:overCode = 0
        # Whether installing works when no Neovim is installed.
        $script:cleanInstallWorks = $true
        $script:calls = New-Object System.Collections.Generic.List[string]
        Mock -ModuleName NeovimBootstrap Invoke-WinGet {
            $script:calls.Add("$Command $Version".Trim())
            $code = 0
            switch ($Command) {
                'show' { if (-not $script:offered) { $code = -1978335209 } }
                'uninstall' { $script:installed = $null }
                'install' {
                    if ($script:installed) { $code = $script:overCode }
                    elseif (-not $script:cleanInstallWorks) { $code = -1978335224 }
                    if ($code -eq 0) { $script:installed = [version] $Version }
                    elseif ($code -ne -1978335135) {
                        $exception = New-Object System.InvalidOperationException ('winget install failed with exit code 0x{0:X8}.' -f $code)
                        $exception.Data['ExitCode'] = $code
                        throw $exception
                    }
                }
            }
            [pscustomobject] @{ Output = [string[]] @(); ExitCode = $code }
        }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless { throw 'Unexpected Invoke-NeovimHeadless call.' }
        Mock -ModuleName NeovimBootstrap Get-InstalledNeovimVersion { $script:installed }
        Mock -ModuleName NeovimBootstrap Update-SessionPath { }
    }

    It 'installs the previous version over the newer one, without uninstalling' {
        $result = Invoke-Restore

        $result.Action | Should -Be 'Restored'
        $result.Version | Should -Be ([version] '0.11.5')
        $result.ReplacedVersion | Should -Be ([version] '0.12.6')
        $result.Uninstalled | Should -BeFalse
        Get-ChangeCall | Should -Be @('install 0.11.5')
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 1 -Exactly
    }

    It 'uninstalls the newer Neovim and installs the previous one when WinGet refuses: <Name>' -ForEach @(
        @{ Name = 'the installer failed'; Code = -1978335226 }
        @{ Name = 'package already installed'; Code = -1978335135 }
        @{ Name = 'no applicable update'; Code = -1978335189 }
        @{ Name = 'another version is installed'; Code = -1978334963 }
        @{ Name = 'a higher version is installed'; Code = -1978334962 }
        @{ Name = 'upgrade not supported'; Code = -1978334956 }
    ) {
        $script:overCode = $Code

        $result = Invoke-Restore

        $result.Action | Should -Be 'Restored'
        $result.Uninstalled | Should -BeTrue
        $script:installed | Should -Be ([version] '0.11.5')
        Get-ChangeCall | Should -Be @('install 0.11.5', 'uninstall', 'install 0.11.5')
    }

    It 'uninstalls nothing when the install fails for another reason: <Name>' -ForEach @(
        @{ Name = 'download failed'; Code = -1978335224 }
        @{ Name = 'hash mismatch'; Code = -1978335215 }
        @{ Name = 'another installation in progress'; Code = -1978334974 }
    ) {
        $script:overCode = $Code

        { Invoke-Restore } | Should -Throw '*0x8A15*'

        $script:installed | Should -Be ([version] '0.12.6')
        Get-ChangeCall | Should -Be @('install 0.11.5')
    }

    It 'changes nothing and explains when WinGet no longer offers the previous version (known issue 4)' {
        $script:offered = $false

        { Invoke-Restore } | Should -Throw '*no longer offers*0.11.5*'

        Get-ChangeCall | Should -BeNullOrEmpty
    }

    It 'never uninstalls an older Neovim, which can be upgraded in place (ADR-028)' {
        # The run installed the pinned 0.12.6 over 0.13.0, with approval (FR-12).
        $script:overCode = -1978335226

        { Invoke-Restore -Previous '0.13.0' } | Should -Throw '*0x8A150006*'

        Get-ChangeCall | Should -Be @('install 0.13.0')
    }

    It 'installs the previous version when no Neovim is installed any more' {
        $script:installed = $null

        $result = Invoke-Restore

        $result.Action | Should -Be 'Restored'
        Get-ChangeCall | Should -Be @('install 0.11.5')
    }

    It 'says that Neovim is missing, and how to install it, when the install after the uninstall fails' {
        $script:overCode = -1978335226
        $script:cleanInstallWorks = $false

        { Invoke-Restore } |
            Should -Throw '*0x8A150008*not installed*winget install --id Neovim.Neovim --exact --version 0.11.5 --source winget*'
    }

    It 'leaves the new Neovim in place when none was installed before the run' {
        foreach ($previous in $null, '') {
            $result = Invoke-Restore -Previous $previous

            $result.Action | Should -Be 'LeftInPlace'
        }
        $script:calls | Should -BeNullOrEmpty
    }

    It 'changes nothing when the previous version is already installed' {
        $script:installed = [version] '0.11.5'

        (Invoke-Restore).Action | Should -Be 'Unchanged'

        $script:calls | Should -BeNullOrEmpty
    }

    It 'fails when Neovim still reports another version afterwards' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { [pscustomobject] @{ Output = [string[]] @(); ExitCode = 0 } }

        { Invoke-Restore } | Should -Throw '*0.12.6*0.11.5*'
    }

    It 'changes nothing with -WhatIf (FR-71)' {
        $result = Invoke-Restore -Preview

        $result.Action | Should -Be 'WouldRestore'
        Get-ChangeCall | Should -BeNullOrEmpty
        Should -Invoke -ModuleName NeovimBootstrap Update-SessionPath -Times 0 -Exactly
    }
}
