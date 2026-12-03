#Requires -Version 5.1
# Self-tests for the shared test helpers: the sandbox and the isolation guard. The guard only inspects paths, so the
# tests that point a variable at the real user profile never read or write there.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force

    $names = 'LOCALAPPDATA', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME', 'NVIM_APPNAME'
    function Get-EnvironmentSnapshot {
        ($names | ForEach-Object { "$_=" + [Environment]::GetEnvironmentVariable($_) }) -join '|'
    }
    $realLocalAppData = $env:LOCALAPPDATA
}

AfterAll {
    Remove-Module -Name TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Import-ModuleUnderTest' {
    It 'loads NeovimBootstrap from the repository' {
        Import-ModuleUnderTest

        (Get-Module NeovimBootstrap).ModuleBase | Should -Be (Join-Path $repoRoot 'src')
        Remove-Module NeovimBootstrap
    }
}

Describe 'Enter-TestSandbox and Exit-TestSandbox' {
    BeforeEach {
        $before = Get-EnvironmentSnapshot
        $sandbox = $null
    }

    AfterEach {
        if ($sandbox) { Exit-TestSandbox -Sandbox $sandbox }
    }

    It 'points <Name> at an existing folder inside the sandbox' -ForEach @(
        @{ Name = 'LOCALAPPDATA' }
        @{ Name = 'XDG_CONFIG_HOME' }
        @{ Name = 'XDG_DATA_HOME' }
    ) {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $value = [Environment]::GetEnvironmentVariable($Name)

        $sandbox.Root | Should -BeLike "$TestDrive\*"
        $value | Should -BeLike "$($sandbox.Root)\*"
        Test-Path -LiteralPath $value -PathType Container | Should -BeTrue
    }

    It 'clears <Name>, which could lead Neovim out of the sandbox' -ForEach @(
        @{ Name = 'XDG_STATE_HOME' }
        @{ Name = 'XDG_CACHE_HOME' }
        @{ Name = 'NVIM_APPNAME' }
    ) {
        $original = [Environment]::GetEnvironmentVariable($Name)
        try {
            [Environment]::SetEnvironmentVariable($Name, 'outside')
            $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive

            [Environment]::GetEnvironmentVariable($Name) | Should -BeNullOrEmpty
            Exit-TestSandbox -Sandbox $sandbox
            $sandbox = $null
            [Environment]::GetEnvironmentVariable($Name) | Should -Be 'outside'
        }
        finally {
            if ($sandbox) { Exit-TestSandbox -Sandbox $sandbox; $sandbox = $null }
            [Environment]::SetEnvironmentVariable($Name, $original)
        }
    }

    It 'restores the environment on exit' {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        Get-EnvironmentSnapshot | Should -Not -Be $before

        Exit-TestSandbox -Sandbox $sandbox
        $sandbox = $null

        Get-EnvironmentSnapshot | Should -Be $before
    }

    It 'refuses a folder outside the temporary folder and leaves the environment unchanged' {
        { Enter-TestSandbox -TestDrivePath $env:USERPROFILE } | Should -Throw '*isolation guard*'

        Get-EnvironmentSnapshot | Should -Be $before
    }
}

Describe 'Assert-TestSandbox' {
    It 'fails outside a sandbox' {
        { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw '*isolation guard*'
    }

    Context 'inside a sandbox' {
        BeforeEach { $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive }
        AfterEach { Exit-TestSandbox -Sandbox $sandbox }

        It 'passes' {
            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Not -Throw
        }

        It 'passes for an extra path inside the sandbox that does not exist yet' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path (Join-Path $sandbox.Root 'new\nvim') } |
                Should -Not -Throw
        }

        It 'fails when <Name> points at the real user profile' -ForEach @(
            @{ Name = 'LOCALAPPDATA' }
            @{ Name = 'XDG_CONFIG_HOME' }
            @{ Name = 'XDG_DATA_HOME' }
        ) {
            [Environment]::SetEnvironmentVariable($Name, $realLocalAppData)

            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw "*isolation guard*$Name*"
        }

        It 'fails when <Name> is not set' -ForEach @(
            @{ Name = 'LOCALAPPDATA' }
            @{ Name = 'XDG_CONFIG_HOME' }
            @{ Name = 'XDG_DATA_HOME' }
        ) {
            [Environment]::SetEnvironmentVariable($Name, $null)

            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw "*isolation guard*$Name*"
        }

        It 'fails when <Name> is set again' -ForEach @(
            @{ Name = 'XDG_STATE_HOME' }
            @{ Name = 'XDG_CACHE_HOME' }
            @{ Name = 'NVIM_APPNAME' }
        ) {
            [Environment]::SetEnvironmentVariable($Name, 'outside')

            { Assert-TestSandbox -TestDrivePath $TestDrive } | Should -Throw "*isolation guard*$Name*"
        }

        It 'fails for an extra path in the real user profile' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path (Join-Path $realLocalAppData 'nvim') } |
                Should -Throw '*isolation guard*'
        }

        It 'fails for a path that leaves the sandbox through ..' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path "$TestDrive\..\nvim" } |
                Should -Throw '*isolation guard*'
        }

        It 'fails for a sibling folder that only shares the name prefix' {
            { Assert-TestSandbox -TestDrivePath $TestDrive -Path "$TestDrive-other\nvim" } |
                Should -Throw '*isolation guard*'
        }

        It 'fails for a path below a junction, which could lead anywhere' {
            # The junction points to another folder in TestDrive, so cleanup can never reach real files.
            $target = Join-Path $TestDrive 'junction-target'
            $link = Join-Path $sandbox.Root 'link'
            New-Item -ItemType Directory -Path $target -Force | Out-Null
            New-Item -ItemType Junction -Path $link -Value $target | Out-Null
            try {
                { Assert-TestSandbox -TestDrivePath $TestDrive -Path (Join-Path $link 'nvim') } |
                    Should -Throw '*isolation guard*'
            }
            finally {
                [System.IO.Directory]::Delete($link)
            }
        }
    }
}
