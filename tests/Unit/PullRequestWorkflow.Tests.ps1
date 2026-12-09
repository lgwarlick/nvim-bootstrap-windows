#Requires -Version 5.1
# Checks the text of the GitHub Actions workflow that gates pull requests (ADR-026). Nothing is run or downloaded.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $workflowPath = Join-Path $repoRoot '.github\workflows\pull-request.yml'
    $lines = @(Get-Content -LiteralPath $workflowPath -ErrorAction Stop)
}

Describe 'Pull request workflow' {
    It 'runs on every pull request, without path or branch filters' {
        $lines | Should -Contain '  pull_request:'
        $lines -match '^\s+(paths|paths-ignore|branches|branches-ignore):' | Should -BeNullOrEmpty
    }

    It 'has read-only access to the repository' {
        $lines | Should -Contain '  contents: read'
        $lines -match ':\s*write\b' | Should -BeNullOrEmpty
    }

    It 'pins every action to a full commit SHA' {
        $uses = @($lines -match '^\s*(-\s+)?uses:')

        $uses.Count | Should -BeGreaterThan 0
        $uses -notmatch 'uses:\s+[\w./-]+@[0-9a-f]{40}(\s|$)' | Should -BeNullOrEmpty
    }

    It 'uses Windows PowerShell 5.1, not PowerShell 7' {
        $lines | Should -Contain '        shell: powershell'
        $lines -match '\bpwsh\b' | Should -BeNullOrEmpty
    }

    It 'installs exactly Pester 5.9.1 and PSScriptAnalyzer 1.25.0 for the current user (ADR-013, ADR-027)' {
        $install = @($lines -match 'Install-Module')

        $install.Count | Should -Be 2
        $install[0] | Should -Match '-Name Pester -RequiredVersion 5\.9\.1 '
        $install[1] | Should -Match '-Name PSScriptAnalyzer -RequiredVersion 1\.25\.0 '
        $install | ForEach-Object { $_ | Should -Match '-Scope CurrentUser' }
    }

    It 'runs validation and the Unit and Integration suites' {
        $lines | Should -Contain '        run: scripts\Invoke-Validation.ps1'
        $lines | Should -Contain '        run: scripts\Invoke-Tests.ps1 -Suite Unit, Integration'
    }
}
