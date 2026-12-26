#Requires -Version 5.1
# Unit tests for Invoke-PluginRestore (PHASE-05-plugins.md, "Step 7"; FR-40, FR-41, FR-71, ADR-008). Neovim and Git are
# mocked. The mocked Neovim writes what the real one would leave in a sandbox: a commit file for each plugin, which the
# mocked Git reads, and blink.cmp's matcher.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    function Write-TestPlugin {
        param([string] $Name, [string] $Commit)

        $folder = Join-Path $lazyRoot "$Name\.git"
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $folder 'commit'), $Commit)
    }

    function Write-TestMatcher {
        param([string] $Version = 'v1.0.0', [string] $Hash)

        New-Item -ItemType Directory -Path $matcherFolder -Force | Out-Null
        $library = Join-Path $matcherFolder 'libblink_cmp_fuzzy.dll'
        [System.IO.File]::WriteAllText($library, 'matcher')
        if (-not $Hash) { $Hash = (Get-FileHash -LiteralPath $library -Algorithm SHA256).Hash.ToLowerInvariant() }
        [System.IO.File]::WriteAllText("$library.sha256", "$Hash  ./matcher.dll`n")
        [System.IO.File]::WriteAllText((Join-Path $matcherFolder 'version'), $Version)
    }

    function Write-AllCurrent {
        foreach ($name in $locked.Keys) { Write-TestPlugin -Name $name -Commit $locked[$name] }
        Write-TestMatcher
    }

    function Invoke-Restore {
        param([hashtable] $Extra = @{})

        InModuleScope NeovimBootstrap -Parameters @{ Config = $config; Data = $data; Lock = $releaseLock; Extra = $Extra } {
            param($Config, $Data, $Lock, $Extra)
            Invoke-PluginRestore -ConfigPath $Config -DataPath $Data -LockPath $Lock @Extra
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-PluginRestore' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $config = Join-Path $env:XDG_CONFIG_HOME 'nvim'
        $data = Join-Path $env:XDG_DATA_HOME 'nvim-data'
        $lazyRoot = Join-Path $data 'lazy'
        $matcherFolder = Join-Path $lazyRoot 'blink.cmp\target\release'
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $config, $data

        $locked = [ordered] @{ 'blink.cmp' = 'a' * 40; 'lazy.nvim' = 'b' * 40; 'nui.nvim' = 'c' * 40 }
        $lockText = "{`n" + (@($locked.Keys | ForEach-Object {
                        '  "{0}": {{ "branch": "main", "commit": "{1}" }}' -f $_, $locked[$_] }) -join ",`n") + "`n}`n"
        $releaseLock = Join-Path $sandbox.Root 'release-lock.json'
        $liveLock = Join-Path $config 'lazy-lock.json'
        New-Item -ItemType Directory -Path $config | Out-Null
        [System.IO.File]::WriteAllText($releaseLock, $lockText)
        [System.IO.File]::WriteAllText($liveLock, $lockText)

        $originalInstall = $env:NVIM_BOOTSTRAP_INSTALL
        $env:NVIM_BOOTSTRAP_INSTALL = $null

        # Every Neovim start: its arguments and the install variable it saw.
        $starts = New-Object System.Collections.Generic.List[object]
        # What a start does. A test replaces these to make a start fail or do less.
        $onRestore = { Write-AllCurrent }
        $onMatcher = { Write-TestMatcher }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
            $starts.Add([pscustomobject] @{
                    Arguments = $ArgumentList; Install = $env:NVIM_BOOTSTRAP_INSTALL; Timeout = $TimeoutSeconds })
            if ("$ArgumentList" -like '*Lazy! restore*') { . $onRestore } else { . $onMatcher }
            [pscustomobject] @{ Output = @(); ErrorOutput = @('neovim said this'); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Invoke-ExternalProgram {
            if ($FilePath -ne 'git.exe') { throw "Unexpected program: $FilePath" }
            $gitFolder = $ArgumentList[[array]::IndexOf($ArgumentList, '--git-dir') + 1]
            $commit = [System.IO.File]::ReadAllText((Join-Path $gitFolder 'commit'))
            if ($commit -eq 'damaged') {
                return [pscustomobject] @{ Output = @(); ErrorOutput = @('fatal'); ExitCode = 128 }
            }
            [pscustomobject] @{ Output = @($commit); ErrorOutput = @(); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Write-BootstrapMessage { }
    }

    AfterEach {
        $env:NVIM_BOOTSTRAP_INSTALL = $originalInstall
        Exit-TestSandbox -Sandbox $sandbox
    }

    Context 'from an empty data folder' {
        It 'restores every plugin and reports them (FR-41)' {
            $result = Invoke-Restore

            $result.Status | Should -Be 'Restored'
            $result.Plugins | Should -Be @($locked.Keys)
            $starts.Count | Should -Be 1
        }

        It 'runs only restore, with the install variable set for Neovim alone and a time limit (ADR-008)' {
            $onRestore = { foreach ($name in $locked.Keys) { Write-TestPlugin -Name $name -Commit $locked[$name] } }

            Invoke-Restore | Out-Null

            $starts.Count | Should -Be 2
            $starts[0].Arguments | Should -Contain '+Lazy! restore blink.cmp lazy.nvim nui.nvim'
            $starts.Install | Should -Be '1', '1'
            @($starts.Timeout | Where-Object { $_ -le 0 }) | Should -BeNullOrEmpty
            "$($starts.Arguments)" | Should -Not -Match 'Lazy!? (update|sync|clean|install)'
            $env:NVIM_BOOTSTRAP_INSTALL | Should -BeNullOrEmpty
        }
    }

    Context 'when everything is current (FR-70)' {
        It 'starts no Neovim and changes nothing' {
            Write-AllCurrent

            $result = Invoke-Restore

            $result.Status | Should -Be 'Unchanged'
            $result.Plugins | Should -BeNullOrEmpty
            $starts.Count | Should -Be 0
        }
    }

    Context 'repair' {
        BeforeEach { Write-AllCurrent }

        It 'restores only <Case>' -ForEach @(
            @{ Case = 'a missing plugin'; Break = { Rename-Item (Join-Path $lazyRoot 'nui.nvim') 'other' } }
            @{ Case = 'a plugin at the wrong commit'; Break = { Write-TestPlugin 'nui.nvim' ('d' * 40) } }
            @{ Case = 'a plugin that Git cannot read'; Break = { Write-TestPlugin 'nui.nvim' 'damaged' } }
            @{ Case = 'a plugin whose clone was interrupted'; Break = {
                    New-Item -ItemType File (Join-Path $lazyRoot 'nui.nvim.cloning') | Out-Null } }
        ) {
            . $Break
            $onRestore = {
                Write-AllCurrent
                Get-ChildItem -LiteralPath $lazyRoot -Filter '*.cloning' | Remove-Item
            }

            $result = Invoke-Restore

            $result.Status | Should -Be 'Restored'
            $result.Plugins | Should -Be 'nui.nvim'
            $starts.Count | Should -Be 1
            $starts[0].Arguments | Should -Contain '+Lazy! restore nui.nvim'
        }

        It 'downloads only the matcher when it is <Case>' -ForEach @(
            @{ Case = 'missing'; Break = { Remove-Item (Join-Path $matcherFolder 'libblink_cmp_fuzzy.dll') } }
            @{ Case = 'without its checksum'; Break = { Remove-Item (Join-Path $matcherFolder '*.sha256') } }
            @{ Case = 'damaged'; Break = { Write-TestMatcher -Hash ('0' * 64) } }
            @{ Case = 'left by an interrupted download'; Break = { Write-TestMatcher -Version 'v0.0.0' } }
        ) {
            . $Break

            $result = Invoke-Restore

            $result.Status | Should -Be 'Restored'
            $result.Plugins | Should -BeNullOrEmpty
            $starts.Count | Should -Be 1
            "$($starts[0].Arguments)" | Should -Not -Match 'Lazy'
        }

        It 'refuses a plugin folder that is not a Git clone, and leaves it alone' {
            Rename-Item (Join-Path $lazyRoot 'nui.nvim\.git') 'mine'

            { Invoke-Restore } | Should -Throw '*nui.nvim*not a Git clone*'

            $starts.Count | Should -Be 0
            Join-Path $lazyRoot 'nui.nvim\mine' | Should -Exist
        }
    }

    Context 'the lockfile' {
        It 'is put back, and a second pass uses it, when lazy.nvim records a wrong commit' {
            Write-AllCurrent
            Write-TestPlugin 'nui.nvim' ('d' * 40)
            $onRestore = {
                if ($starts.Count -eq 1) { [System.IO.File]::WriteAllText($liveLock, 'wrong') }
                elseif ([System.IO.File]::ReadAllText($liveLock) -ceq $lockText) { Write-AllCurrent }
            }

            (Invoke-Restore).Status | Should -Be 'Restored'

            $starts.Count | Should -Be 2
            [System.IO.File]::ReadAllText($liveLock) | Should -BeExactly $lockText
        }

        It 'is put back when Neovim fails' {
            $onRestore = { [System.IO.File]::WriteAllText($liveLock, '{'); throw 'nvim failed with exit code 1.' }

            { Invoke-Restore } | Should -Throw '*exit code 1*'

            [System.IO.File]::ReadAllText($liveLock) | Should -BeExactly $lockText
            $env:NVIM_BOOTSTRAP_INSTALL | Should -BeNullOrEmpty
        }

        It 'fails when it lists no commit for a plugin' {
            [System.IO.File]::WriteAllText($releaseLock, '{ "nui.nvim": { "branch": "main" } }')

            { Invoke-Restore } | Should -Throw '*no commit*nui.nvim*'
        }
    }

    Context 'failures' {
        It 'reports a Neovim that ran too long' {
            $onRestore = { throw 'nvim.exe did not finish within 5 seconds and was stopped.' }

            { Invoke-Restore } | Should -Throw '*did not finish within*'
        }

        It 'fails, naming the plugin and what Neovim said, when a plugin is still at the wrong commit' {
            $onRestore = { Write-AllCurrent; Write-TestPlugin 'nui.nvim' ('d' * 40) }

            { Invoke-Restore } | Should -Throw "*nui.nvim (found $('d' * 40), locked $('c' * 40))*neovim said this*"

            $starts.Count | Should -Be 2
        }

        It 'fails when a plugin is still missing' {
            $onRestore = { }

            { Invoke-Restore } | Should -Throw '*nui.nvim (missing, locked*'
        }

        It 'fails when the matcher is still missing' {
            $onRestore = { foreach ($name in $locked.Keys) { Write-TestPlugin -Name $name -Commit $locked[$name] } }
            $onMatcher = { }

            { Invoke-Restore } | Should -Throw '*matcher*neovim said this*'
        }

        It 'waits for the download, up to the time limit, only when blink.cmp has started its setup' {
            $onRestore = { foreach ($name in $locked.Keys) { Write-TestPlugin -Name $name -Commit $locked[$name] } }

            Invoke-Restore -Extra @{ TimeoutSeconds = 100 } | Out-Null

            $starts[1].Timeout | Should -Be 100
            "$($starts[1].Arguments)" | Should -Match "if .*blink\.cmp\.fuzzy\.download.* then .*vim\.wait\(90000, "
        }
    }

    Context '-WhatIf (FR-71)' {
        It 'reports what it would restore, without starting Neovim or needing a deployed configuration' {
            Remove-Item -LiteralPath $config -Recurse

            $result = Invoke-Restore -Extra @{ WhatIf = $true }

            $result.Status | Should -Be 'WouldRestore'
            $result.Plugins | Should -Be @($locked.Keys)
            $starts.Count | Should -Be 0
            $lazyRoot | Should -Not -Exist
        }

        It 'reports a missing matcher' {
            Write-AllCurrent
            Remove-Item (Join-Path $matcherFolder 'libblink_cmp_fuzzy.dll')

            (Invoke-Restore -Extra @{ WhatIf = $true }).Status | Should -Be 'WouldRestore'
            $starts.Count | Should -Be 0
        }

        It 'reports no change when everything is current' {
            Write-AllCurrent

            (Invoke-Restore -Extra @{ WhatIf = $true }).Status | Should -Be 'Unchanged'
        }
    }
}
