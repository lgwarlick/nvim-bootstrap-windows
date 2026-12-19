#Requires -Version 5.1
# Unit tests for the run log (FR-80; ARCHITECTURE.md, "Run log"). Every test runs in a sandbox, so
# %LOCALAPPDATA% points into TestDrive and the real user profile is never touched (NFR-03).

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'New-BootstrapLog' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $logFolder = Join-Path $env:LOCALAPPDATA 'nvim-bootstrap\logs'
        $startedAt = Get-Date -Year 2026 -Month 11 -Day 25 -Hour 14 -Minute 3 -Second 7
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'creates <timestamp>.log in the logs folder under %LOCALAPPDATA% and returns its path' {
        $path = InModuleScope NeovimBootstrap -Parameters @{ At = $startedAt } {
            param($At) New-BootstrapLog -StartedAt $At
        }

        $path | Should -Be (Join-Path $logFolder '2026-11-25T14-03-07.log')
        $path | Should -Exist
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $path
    }

    It 'creates the file without a byte order mark' {
        $path = InModuleScope NeovimBootstrap -Parameters @{ At = $startedAt } {
            param($At) New-BootstrapLog -StartedAt $At
        }

        $bytes = [System.IO.File]::ReadAllBytes($path)
        if ($bytes.Length -ge 3) {
            ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
        }
    }

    It 'creates no folder or file with -WhatIf and returns nothing (FR-71)' {
        $path = InModuleScope NeovimBootstrap -Parameters @{ At = $startedAt } {
            param($At) New-BootstrapLog -StartedAt $At -WhatIf
        }

        $path | Should -BeNullOrEmpty
        Join-Path $env:LOCALAPPDATA 'nvim-bootstrap' | Should -Not -Exist
    }

    It 'leaves existing logs untouched (logs are never deleted)' {
        New-Item -ItemType Directory -Path $logFolder | Out-Null
        $older = Join-Path $logFolder '2026-11-24T09-00-00.log'
        [System.IO.File]::WriteAllText($older, "earlier run`r`n")

        InModuleScope NeovimBootstrap -Parameters @{ At = $startedAt } {
            param($At) New-BootstrapLog -StartedAt $At
        } | Out-Null

        @(Get-ChildItem -Path $logFolder).Count | Should -Be 2
        [System.IO.File]::ReadAllText($older) | Should -Be "earlier run`r`n"
    }

    It 'fails instead of overwriting a log with the same name' {
        New-Item -ItemType Directory -Path $logFolder | Out-Null
        $existing = Join-Path $logFolder '2026-11-25T14-03-07.log'
        [System.IO.File]::WriteAllText($existing, "other run`r`n")

        {
            InModuleScope NeovimBootstrap -Parameters @{ At = $startedAt } {
                param($At) New-BootstrapLog -StartedAt $At
            }
        } | Should -Throw '*2026-11-25T14-03-07.log*'
        [System.IO.File]::ReadAllText($existing) | Should -Be "other run`r`n"
    }

    It 'fails with a clear message when LOCALAPPDATA is not set (NFR-03)' {
        $env:LOCALAPPDATA = $null

        {
            InModuleScope NeovimBootstrap -Parameters @{ At = $startedAt } {
                param($At) New-BootstrapLog -StartedAt $At
            }
        } | Should -Throw '*LOCALAPPDATA*'
    }
}

Describe 'Write-BootstrapLog' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $path = InModuleScope NeovimBootstrap { New-BootstrapLog }
    }

    AfterEach {
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'appends one line per message with time, level, and text' {
        InModuleScope NeovimBootstrap -Parameters @{ LogPath = $path } {
            param($LogPath)
            Write-BootstrapLog -Path $LogPath -Message 'Release 1.0.0'
            Write-BootstrapLog -Path $LogPath -Message 'winget install failed.' -Level Error
        }

        $lines = @(Get-Content -Path $path -Encoding UTF8)
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} INFO +Release 1\.0\.0$'
        $lines[1] | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} ERROR +winget install failed\.$'
    }

    It 'prefixes every line of a multi-line message' {
        InModuleScope NeovimBootstrap -Parameters @{ LogPath = $path } {
            param($LogPath) Write-BootstrapLog -Path $LogPath -Message "first`nsecond" -Level Warning
        }

        $lines = @(Get-Content -Path $path -Encoding UTF8)
        $lines.Count | Should -Be 2
        $lines | ForEach-Object { $_ | Should -Match '^\S+ \S+ WARNING +' }
    }

    It 'writes non-ASCII text as UTF-8 without a byte order mark' {
        InModuleScope NeovimBootstrap -Parameters @{ LogPath = $path } {
            param($LogPath) Write-BootstrapLog -Path $LogPath -Message ('Backup ' + [char] 0x00E9 + [char] 0x2192)
        }

        $bytes = [System.IO.File]::ReadAllBytes($path)
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
        $text = (New-Object System.Text.UTF8Encoding $false, $true).GetString($bytes)
        $text | Should -BeLike ('*Backup ' + [char] 0x00E9 + [char] 0x2192 + '*')
    }

    It 'writes nothing when the run has no log (a -WhatIf run)' {
        {
            InModuleScope NeovimBootstrap { Write-BootstrapLog -Path $null -Message 'detected Git 2.56.1' }
        } | Should -Not -Throw
        @(Get-ChildItem -Path (Split-Path -Parent $path)).Count | Should -Be 1
        (Get-Item -Path $path).Length | Should -Be 0
    }

    It 'fails when the log file does not exist, instead of creating one' {
        $missing = Join-Path (Split-Path -Parent $path) 'missing.log'

        {
            InModuleScope NeovimBootstrap -Parameters @{ LogPath = $missing } {
                param($LogPath) Write-BootstrapLog -Path $LogPath -Message 'text'
            }
        } | Should -Throw '*missing.log*'
        $missing | Should -Not -Exist
    }
}
