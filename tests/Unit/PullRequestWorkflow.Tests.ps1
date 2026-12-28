#Requires -Version 5.1
# Checks the text of the GitHub Actions workflow that gates pull requests (ADR-026), and of the one that fills its module
# cache (#166). Nothing is run or downloaded.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $workflowPath = Join-Path $repoRoot '.github\workflows\pull-request.yml'
    $lines = @(Get-Content -LiteralPath $workflowPath -ErrorAction Stop)
    $cachePath = Join-Path $repoRoot '.github\workflows\module-cache.yml'

    function Get-CacheStep {
        # The lines of the cache step: from its name to the next step.
        param([string[]] $Line)

        $start = [array]::IndexOf($Line, '      - name: Cache the PowerShell modules')
        if ($start -lt 0) { throw 'The workflow has no cache step.' }
        $Line[$start]
        foreach ($text in $Line[($start + 1)..($Line.Count - 1)]) {
            if ($text -match '^      - ') { break }
            if ($text.Trim()) { $text }
        }
    }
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

Describe 'Module cache (#166)' {
    BeforeAll {
        $cacheLines = @(Get-Content -LiteralPath $cachePath -ErrorAction Stop)
    }

    It 'has a key that names both versions, so a changed pin never uses an old cache' {
        $key = @((Get-CacheStep $lines) -match '^\s+key:')

        $key.Count | Should -Be 1
        $key[0] | Should -Match 'Pester-5\.9\.1-PSScriptAnalyzer-1\.25\.0$'
        (Get-CacheStep $lines) -match 'restore-keys' | Should -BeNullOrEmpty
    }

    It 'installs both modules only when the cache does not have them' {
        foreach ($workflow in $lines, $cacheLines) {
            foreach ($module in 'Pester', 'PSScriptAnalyzer') {
                $step = [array]::IndexOf($workflow, "      - name: Install $module")
                $step | Should -BeGreaterThan 0
                $workflow[$step + 1] | Should -Be "        if: steps.modules.outputs.cache-hit != 'true'"
            }
        }
    }

    It 'is filled on main, because one pull request cannot read the cache of another' {
        $cacheLines | Should -Contain '  push:'
        $cacheLines | Should -Contain '    branches: [main]'
    }

    It 'uses the same cache step and install commands in both workflows' {
        (Get-CacheStep $cacheLines) -join "`n" | Should -Be ((Get-CacheStep $lines) -join "`n")
        @($cacheLines -match 'Install-Module') -join "`n" | Should -Be (@($lines -match 'Install-Module') -join "`n")
    }

    It 'is filled by a workflow with read-only access, pinned actions, and Windows PowerShell 5.1' {
        $cacheLines | Should -Contain '  contents: read'
        $cacheLines -match ':\s*write\b' | Should -BeNullOrEmpty
        @($cacheLines -match '^\s*(-\s+)?uses:') -notmatch 'uses:\s+[\w./-]+@[0-9a-f]{40}(\s|$)' | Should -BeNullOrEmpty
        $cacheLines | Should -Contain '        shell: powershell'
    }
}
