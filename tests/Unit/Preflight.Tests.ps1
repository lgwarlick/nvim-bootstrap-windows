#Requires -Version 5.1
# Unit tests for the preflight functions (PHASE-03-installation.md, "Step 0"). Written before the functions exist.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Test-IsElevated' -Tag 'NotImplemented' {
    It 'reports whether this session is elevated (NFR-02)' {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $expected = ([Security.Principal.WindowsPrincipal] $identity).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)

        InModuleScope NeovimBootstrap { Test-IsElevated } | Should -Be $expected
    }
}

Describe 'Test-SupportedArchitecture' -Tag 'NotImplemented' {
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
}

Describe 'Test-WinGetAvailable' -Tag 'NotImplemented' {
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
}
