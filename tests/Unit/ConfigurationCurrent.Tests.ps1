#Requires -Version 5.1
# Unit tests for Test-ConfigurationCurrent and Get-FileHashList (PHASE-04-configuration.md, "Step 5"; FR-31, FR-70).
# Real files in a sandbox: a small release configuration and a live copy that each test changes.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    function Write-TestFile {
        param([string] $Root, [string] $RelativePath, [string] $Content)

        $path = Join-Path $Root $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, $Content)
    }

    function Test-Current {
        param([string] $Live, [string] $Source)

        InModuleScope NeovimBootstrap -Parameters @{ Live = $Live; Source = $Source } {
            param($Live, $Source) Test-ConfigurationCurrent -ConfigPath $Live -SourcePath $Source
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Test-ConfigurationCurrent' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $source = Join-Path $sandbox.Root 'release'
        $live = Join-Path $env:LOCALAPPDATA 'nvim'
        foreach ($root in $source, $live) {
            Write-TestFile -Root $root -RelativePath 'init.lua' -Content "require('config.options')`n"
            Write-TestFile -Root $root -RelativePath 'lua\config\options.lua' -Content "-- options`n"
        }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'is current when the files and their contents are identical (FR-70)' {
        Test-Current -Live $live -Source $source | Should -BeTrue
    }

    It 'ignores empty folders' {
        New-Item -ItemType Directory -Path (Join-Path $live 'lua\plugins') | Out-Null

        Test-Current -Live $live -Source $source | Should -BeTrue
    }

    It 'is not current when <Case> (FR-31)' -ForEach @(
        @{ Case = 'a file changed'; Change = { param($Live) Write-TestFile -Root $Live -RelativePath 'init.lua' -Content "-- mine`n" } }
        @{ Case = 'only line endings differ'; Change = { param($Live) Write-TestFile -Root $Live -RelativePath 'init.lua' -Content "require('config.options')`r`n" } }
        @{ Case = 'there is an extra file'; Change = { param($Live) Write-TestFile -Root $Live -RelativePath 'lua\mine.lua' -Content "-- mine`n" } }
        @{ Case = 'a file is missing'; Change = { param($Live) [System.IO.File]::Move((Join-Path $Live 'init.lua'), (Join-Path $Live '..\moved-init.lua')) } }
        @{ Case = 'the configuration folder does not exist'; Change = { param($Live) [System.IO.Directory]::Move($Live, "$Live-elsewhere") } }
    ) {
        & $Change $live

        Test-Current -Live $live -Source $source | Should -BeFalse
    }

    It 'compares with src\config by default' {
        Copy-Item -Path (Join-Path $repoRoot 'src\config\*') -Destination (New-Item -ItemType Directory -Path "$live-release").FullName -Recurse

        $current = InModuleScope NeovimBootstrap -Parameters @{ Live = "$live-release" } {
            param($Live) Test-ConfigurationCurrent -ConfigPath $Live
        }

        $current | Should -BeTrue
    }

    It 'changes nothing in the live configuration' {
        # Files only: Windows may update a folder's last write time a moment after a file in it was created, so
        # folder times are not a reliable sign of a change.
        $snapshot = {
            @(Get-ChildItem -Path $live -Recurse -Force -File | Sort-Object -Property FullName | ForEach-Object {
                    '{0}|{1}|{2}|{3}' -f $_.FullName, $_.Length, $_.LastWriteTimeUtc.Ticks,
                        (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                })
        }
        $before = & $snapshot

        Test-Current -Live $live -Source $source | Out-Null

        & $snapshot | Should -Be $before
    }
}

Describe 'Get-FileHashList' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $root = Join-Path $sandbox.Root 'files'
        Write-TestFile -Root $root -RelativePath 'a.lua' -Content 'a'
        Write-TestFile -Root $root -RelativePath 'sub\b.lua' -Content 'bb'
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns every file with its relative path, size, and SHA-256 hash, sorted by path' {
        $list = @(InModuleScope NeovimBootstrap -Parameters @{ Root = $root } {
                param($Root) Get-FileHashList -Path $Root
            })

        @($list | ForEach-Object { $_.RelativePath }) | Should -Be @('a.lua', 'sub\b.lua')
        @($list | ForEach-Object { $_.Size }) | Should -Be @(1, 2)
        $list[0].Sha256 | Should -Be 'CA978112CA1BBDCAFAC231B39A23DC4DA786EFF8147C4E72B9807785AFEE48BB'
    }
}
