#Requires -Version 5.1
# Unit tests for the preflight functions (PHASE-03-installation.md, "Step 0").

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Test-IsElevated' {
    It 'reports whether this session is elevated (NFR-02)' {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $expected = ([Security.Principal.WindowsPrincipal] $identity).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)

        InModuleScope NeovimBootstrap { Test-IsElevated } | Should -Be $expected
    }
}

Describe 'Test-SupportedArchitecture' {
    BeforeEach {
        $originalArchitecture = $env:PROCESSOR_ARCHITECTURE
        $originalWow = $env:PROCESSOR_ARCHITEW6432
        $env:PROCESSOR_ARCHITEW6432 = $null
    }

    AfterEach {
        $env:PROCESSOR_ARCHITECTURE = $originalArchitecture
        $env:PROCESSOR_ARCHITEW6432 = $originalWow
    }

    It 'returns <Expected> for <Architecture> (NFR-08)' -ForEach @(
        @{ Architecture = 'AMD64'; Expected = $true }
        @{ Architecture = 'ARM64'; Expected = $false }
        @{ Architecture = 'x86'; Expected = $false }
    ) {
        $env:PROCESSOR_ARCHITECTURE = $Architecture

        InModuleScope NeovimBootstrap { Test-SupportedArchitecture } | Should -Be $Expected
    }

    It 'returns <Expected> for 32-bit PowerShell on a <Machine> machine (NFR-08)' -ForEach @(
        @{ Machine = 'AMD64'; Expected = $true }
        @{ Machine = 'ARM64'; Expected = $false }
    ) {
        # A 32-bit process sees x86 here; Windows puts the machine's architecture in PROCESSOR_ARCHITEW6432.
        $env:PROCESSOR_ARCHITECTURE = 'x86'
        $env:PROCESSOR_ARCHITEW6432 = $Machine

        InModuleScope NeovimBootstrap { Test-SupportedArchitecture } | Should -Be $Expected
    }

    It 'returns false when the architecture is not set' {
        $env:PROCESSOR_ARCHITECTURE = $null

        InModuleScope NeovimBootstrap { Test-SupportedArchitecture } | Should -BeFalse
    }
}

Describe 'Test-WinGetAvailable' {
    BeforeEach {
        $originalPath = $env:PATH
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $windowsApps = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
        New-Item -ItemType Directory -Path $windowsApps | Out-Null
        $env:PATH = $windowsApps
    }

    AfterEach {
        $env:PATH = $originalPath
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'returns true when winget.exe is an alias in WindowsApps, its normal location' {
        New-Item -ItemType File -Path (Join-Path $windowsApps 'winget.exe') | Out-Null

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeTrue
    }

    It 'returns false when winget.exe is not on PATH' {
        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeFalse
    }

    It 'finds winget.exe in a later PATH entry, skipping empty and quoted entries' {
        $tools = Join-Path $sandbox.Root 'Tools Folder'
        New-Item -ItemType Directory -Path $tools | Out-Null
        New-Item -ItemType File -Path (Join-Path $tools 'winget.exe') | Out-Null
        $env:PATH = $windowsApps + ';;"' + $tools + '"'

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeTrue
    }

    It 'does not count a folder named winget.exe' {
        New-Item -ItemType Directory -Path (Join-Path $windowsApps 'winget.exe') | Out-Null

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeFalse
    }

    It 'returns false when PATH is empty' {
        $env:PATH = ''

        InModuleScope NeovimBootstrap { Test-WinGetAvailable } | Should -BeFalse
    }
}
