#Requires -Version 5.1
# Unit tests for Install-NeovimConfiguration (PHASE-04-configuration.md, "Step 6 - Deployment"; FR-30). Real files in a
# sandbox: a small release configuration copied into the sandbox's configuration folder.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    function Write-TestBinary {
        param([string] $Root, [string] $RelativePath, [byte[]] $Bytes)

        $path = Join-Path $Root $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllBytes($path, $Bytes)
    }

    function Get-TreeContent {
        param([string] $Path)

        $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\')
        @(Get-ChildItem -LiteralPath $root -Recurse -Force -File | Sort-Object -Property FullName | ForEach-Object {
                '{0}|{1}' -f $_.FullName.Substring($root.Length + 1),
                    [System.BitConverter]::ToString([System.IO.File]::ReadAllBytes($_.FullName))
            })
    }

    function Invoke-Deploy {
        param([hashtable] $Extra = @{})

        InModuleScope NeovimBootstrap -Parameters @{ Target = $target; Source = $source; Extra = $Extra } {
            param($Target, $Source, $Extra) Install-NeovimConfiguration -ConfigPath $Target -SourcePath $Source @Extra
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-NeovimConfiguration' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $source = Join-Path $sandbox.Root 'release'
        $target = Join-Path $env:LOCALAPPDATA 'nvim'
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $target

        # LF and CRLF line endings, and UTF-8 text without a BOM: a copy must keep every byte.
        $text = [System.Text.Encoding]::UTF8.GetBytes("-- caf$([char] 0x00E9)`nlocal a = 1`r`n")
        Write-TestBinary -Root $source -RelativePath 'init.lua' -Bytes $text
        Write-TestBinary -Root $source -RelativePath 'lua\config\options.lua' -Bytes ([byte[]] @(0x2D, 0x2D, 0x0A))
        Write-TestBinary -Root $source -RelativePath 'lazy-lock.json' -Bytes ([byte[]] @())
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'copies every file byte for byte into a new configuration folder (FR-30)' {
        $result = Invoke-Deploy

        $result.Status | Should -Be 'Deployed'
        $result.Path | Should -Be $target
        Get-TreeContent -Path $target | Should -Be (Get-TreeContent -Path $source)
    }

    It 'deploys into an existing empty folder' {
        New-Item -ItemType Directory -Path $target | Out-Null

        (Invoke-Deploy).Status | Should -Be 'Deployed'
        Get-TreeContent -Path $target | Should -Be (Get-TreeContent -Path $source)
    }

    It 'refuses a folder that is not empty, and writes nothing' {
        Write-TestBinary -Root $target -RelativePath 'init.lua' -Bytes ([byte[]] @(0x6D, 0x69, 0x6E, 0x65))
        $before = Get-TreeContent -Path $target

        { Invoke-Deploy } | Should -Throw '*not empty*'

        Get-TreeContent -Path $target | Should -Be $before
    }

    It 'refuses a folder that holds only an empty subfolder' {
        New-Item -ItemType Directory -Path (Join-Path $target 'lua') -Force | Out-Null

        { Invoke-Deploy } | Should -Throw '*not empty*'
    }

    It 'fails when the deployed files do not match the release' {
        Mock -ModuleName NeovimBootstrap Test-ConfigurationCurrent { $false }

        { Invoke-Deploy } | Should -Throw '*does not match*'
    }

    It 'copies nothing with -WhatIf (FR-71)' {
        $result = Invoke-Deploy -Extra @{ WhatIf = $true }

        $result.Status | Should -Be 'WouldDeploy'
        $target | Should -Not -Exist
    }

    It 'reports with -WhatIf even when the folder is not empty yet, because the backup would empty it' {
        Write-TestBinary -Root $target -RelativePath 'init.lua' -Bytes ([byte[]] @(0x6D, 0x69, 0x6E, 0x65))
        $before = Get-TreeContent -Path $target

        $result = Invoke-Deploy -Extra @{ WhatIf = $true }

        $result.Status | Should -Be 'WouldDeploy'
        Get-TreeContent -Path $target | Should -Be $before
    }

    It 'deploys src\config by default' {
        $result = InModuleScope NeovimBootstrap -Parameters @{ Target = $target } {
            param($Target) Install-NeovimConfiguration -ConfigPath $Target
        }

        $result.Status | Should -Be 'Deployed'
        InModuleScope NeovimBootstrap -Parameters @{ Target = $target } {
            param($Target) Test-ConfigurationCurrent -ConfigPath $Target
        } | Should -BeTrue
    }
}
