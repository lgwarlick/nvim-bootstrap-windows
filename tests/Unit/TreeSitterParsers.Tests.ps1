#Requires -Version 5.1
# Unit tests for Install-TreeSitterParsers (PHASE-05-plugins.md, "Step 7"; FR-50, FR-71, ADR-014). Neovim is mocked and
# writes what nvim-treesitter would leave in a sandbox: a library, a revision file, and the queries of each parser.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    function Write-TestFile {
        param([string] $Path, [string] $Text)

        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        [System.IO.File]::WriteAllText($Path, $Text)
    }

    function Write-TestParser {
        param([string] $Name, [string] $Revision = $revisions[$Name])

        Write-TestFile (Join-Path $site "parser\$Name.so") 'library'
        Write-TestFile (Join-Path $site "parser-info\$Name.revision") $Revision
        Write-TestFile (Join-Path $site "queries\$Name\highlights.scm") '; queries'
    }

    function Write-AllCurrent {
        foreach ($name in $revisions.Keys) { Write-TestParser $name }
    }

    function Invoke-Install {
        param([hashtable] $Extra = @{})

        InModuleScope NeovimBootstrap -Parameters @{ Data = $data; Pins = $pinPath; Extra = $Extra } {
            param($Data, $Pins, $Extra) Install-TreeSitterParsers -DataPath $Data -PinPath $Pins @Extra
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-TreeSitterParsers' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $data = Join-Path $env:XDG_DATA_HOME 'nvim-data'
        $site = Join-Path $data 'site'
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $data

        $revisions = [ordered] @{ terraform = 'a' * 40; yaml = 'b' * 40 }
        $pinPath = Join-Path $sandbox.Root 'pins.lua'
        $pinText = @"
return {
  mason_tools = {
    ['prettier'] = '3.0.0',
  },

  -- A comment.
  treesitter_parsers = {
    'terraform',
    'yaml',
  },
}
"@
        [System.IO.File]::WriteAllText($pinPath, $pinText)

        # The format of nvim-treesitter's parser list, with a parser that is not pinned.
        $listPath = Join-Path $data 'lazy\nvim-treesitter\lua\nvim-treesitter\parsers.lua'
        $listText = @"
return {
  other = {
    install_info = {
      revision = '$('c' * 40)',
    },
  },
  terraform = {
    install_info = {
      location = 'dialects/terraform',
      revision = '$('a' * 40)',
    },
    requires = { 'hcl' },
  },
  yaml = {
    install_info = {
      revision = '$('b' * 40)',
    },
  },
}
"@
        Write-TestFile $listPath $listText

        $originalInstall = $env:NVIM_BOOTSTRAP_INSTALL
        $originalCompiler = $env:CC
        $env:NVIM_BOOTSTRAP_INSTALL = $null
        $env:CC = 'the user''s compiler'

        $starts = New-Object System.Collections.Generic.List[object]
        # nvim-treesitter also writes its progress to the error output.
        $errorOutput = @(1..6 | ForEach-Object { '[nvim-treesitter/install/yaml]: Compiling parser' }) +
            '[nvim-treesitter/install/yaml] error: the reason'
        # What a start does. A test replaces this to make it fail or do less.
        $onStart = { Write-AllCurrent }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
            $starts.Add([pscustomobject] @{ Arguments = $ArgumentList; Install = $env:NVIM_BOOTSTRAP_INSTALL
                    Compiler = $env:CC; Timeout = $TimeoutSeconds; Cache = $env:XDG_CACHE_HOME
                    CacheItems = @(Get-ChildItem -LiteralPath $env:XDG_CACHE_HOME -Force) })
            . $onStart
            [pscustomobject] @{ Output = @(); ErrorOutput = $errorOutput; ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Write-BootstrapMessage { }
        Mock -ModuleName NeovimBootstrap Test-SmartAppControl { $false }
    }

    AfterEach {
        $env:NVIM_BOOTSTRAP_INSTALL = $originalInstall
        $env:CC = $originalCompiler
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'installs every pinned parser in one start' {
        $result = Invoke-Install -Extra @{ TimeoutSeconds = 100 }

        $result.Status | Should -Be 'Installed'
        $result.Parsers | Should -Be 'terraform', 'yaml'
        $starts.Count | Should -Be 1
        $starts[0].Arguments | Should -Be `
            "+lua require('nvim-treesitter').install({ 'terraform', 'yaml' }, { force = true }):wait(95000)", '+qa!'
        $starts[0].Install | Should -Be '1'
        $starts[0].Timeout | Should -Be 100
    }

    It 'selects Zig for that start only (ADR-014)' {
        Invoke-Install | Out-Null

        Split-Path -Leaf $starts[0].Compiler | Should -Be 'zig-cc.cmd'
        $starts[0].Compiler | Should -Exist
        $env:CC | Should -Be 'the user''s compiler'
        $env:NVIM_BOOTSTRAP_INSTALL | Should -BeNullOrEmpty
    }

    It 'gives each build a new, empty cache folder with a short name, and keeps the earlier ones (#151)' {
        $userCache = $env:XDG_CACHE_HOME
        Write-TestFile (Join-Path $userCache 'nvim\tree-sitter-yaml\left.over') 'leftover'

        Invoke-Install | Out-Null
        Write-TestFile (Join-Path $starts[0].Cache 'nvim\tree-sitter-yaml\left.over') 'leftover'
        Remove-Item (Join-Path $site 'parser\yaml.so')
        Invoke-Install | Out-Null

        $starts.Count | Should -Be 2
        $starts[1].Cache | Should -Not -Be $starts[0].Cache
        foreach ($start in $starts) {
            Split-Path -Parent $start.Cache | Should -Be $userCache
            # Longer names make more of the parsers' files pass 260 characters.
            Split-Path -Leaf $start.Cache | Should -Match '^nvb-[0-9a-f]{4}$'
            $start.CacheItems.Count | Should -Be 0
        }
        Join-Path $starts[0].Cache 'nvim\tree-sitter-yaml\left.over' | Should -Exist
        Join-Path $userCache 'nvim\tree-sitter-yaml\left.over' | Should -Exist
        $env:XDG_CACHE_HOME | Should -Be $userCache
    }

    It 'uses the temporary folder when the user has no XDG_CACHE_HOME, and leaves it unset (#151)' {
        # New-Item is mocked, so that nothing is created outside the sandbox.
        Mock -ModuleName NeovimBootstrap New-Item { }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
            $starts.Add([pscustomobject] @{ Cache = $env:XDG_CACHE_HOME })
            Write-AllCurrent
            [pscustomobject] @{ Output = @(); ErrorOutput = @(); ExitCode = 0 }
        }
        $env:XDG_CACHE_HOME = $null

        Invoke-Install | Out-Null

        Split-Path -Parent $starts[0].Cache | Should -Be ([System.IO.Path]::GetTempPath().TrimEnd('\'))
        $env:XDG_CACHE_HOME | Should -BeNullOrEmpty
    }

    It 'starts no Neovim when everything is current (FR-70)' {
        Write-AllCurrent

        $result = Invoke-Install

        $result.Status | Should -Be 'Unchanged'
        $result.Parsers | Should -BeNullOrEmpty
        $starts.Count | Should -Be 0
        Get-ChildItem -LiteralPath $env:XDG_CACHE_HOME | Should -BeNullOrEmpty
    }

    It 'repairs only a parser that has <Case>' -ForEach @(
        @{ Case = 'no library'; Break = { Remove-Item (Join-Path $site 'parser\yaml.so') } }
        @{ Case = 'an empty library'; Break = { Write-TestFile (Join-Path $site 'parser\yaml.so') '' } }
        @{ Case = 'no revision (interrupted install)'; Break = {
                Remove-Item (Join-Path $site 'parser-info\yaml.revision') } }
        @{ Case = 'another revision'; Break = { Write-TestParser 'yaml' ('d' * 40) } }
        @{ Case = 'no queries (interrupted install)'; Break = {
                Remove-Item (Join-Path $site 'queries\yaml\highlights.scm') } }
    ) {
        Write-AllCurrent
        . $Break

        $result = Invoke-Install

        $result.Status | Should -Be 'Installed'
        $result.Parsers | Should -Be 'yaml'
        $starts[0].Arguments[0] | Should -BeLike "*install({ 'yaml' }, *"
    }

    Context 'failures' {
        It 'reports a Neovim that <Case>' -ForEach @(
            @{ Case = 'fails'; Message = 'nvim failed with exit code 1.' }
            @{ Case = 'runs too long'; Message = 'nvim.exe did not finish within 5 seconds and was stopped.' }
        ) {
            $onStart = { throw $Message }
            $userCache = $env:XDG_CACHE_HOME

            { Invoke-Install } | Should -Throw "*$Message*"
            $env:XDG_CACHE_HOME | Should -Be $userCache
            $env:NVIM_BOOTSTRAP_INSTALL | Should -BeNullOrEmpty
            $env:CC | Should -Be 'the user''s compiler'
        }

        It 'fails, naming the parser and only the errors Neovim reported, when a parser is missing' {
            $onStart = { Write-TestParser 'terraform' }

            { Invoke-Install } | Should -Throw '*not installed: yaml. Neovim reported: ?nvim-treesitter/install/yaml? error: the reason'
        }

        It 'fails before starting Neovim when nvim-treesitter is not installed' {
            Remove-Item $listPath

            { Invoke-Install } | Should -Throw '*nvim-treesitter is not installed*'
            $starts.Count | Should -Be 0
        }

        It 'fails before starting Neovim when nvim-treesitter has no revision for a parser' {
            Write-TestFile $listPath $listText.Replace('  yaml = {', '  yml = {')

            { Invoke-Install } | Should -Throw '*parsers.lua*yaml*'
            $starts.Count | Should -Be 0
        }

        It 'fails before starting Neovim when pins.lua has <Case>' -ForEach @(
            @{ Case = 'a parser in another format'; Old = "'yaml'"; New = '"yaml"' }
            @{ Case = 'no parsers'; Old = 'treesitter_parsers'; New = 'other_parsers' }
        ) {
            [System.IO.File]::WriteAllText($pinPath, $pinText.Replace($Old, $New))

            { Invoke-Install } | Should -Throw '*pins.lua*'
            $starts.Count | Should -Be 0
        }
    }

    Context 'a parser that Smart App Control blocks (FR-50)' {
        BeforeEach {
            Mock -ModuleName NeovimBootstrap Test-SmartAppControl { $true }
            Mock -ModuleName NeovimBootstrap Write-Warning { }
            # What tree-sitter-cli reports when Windows does not let it load the library it built.
            $blockedOutput = @('[nvim-treesitter/install/yaml]: Compiling parser'
                '[nvim-treesitter/install/yaml] error: Error during "tree-sitter build": Failed to compile parser', ''
                'Caused by:', '    Error opening dynamic library C:\x\parser.so -- LoadLibraryExW failed')
            $errorOutput = $blockedOutput
            $onStart = { Write-TestParser 'terraform' }
        }

        It 'does not fail, and names the parser in the result and in a warning' {
            $result = Invoke-Install

            $result.Status | Should -Be 'Incomplete'
            $result.Blocked | Should -Be 'yaml'
            Should -Invoke -ModuleName NeovimBootstrap Write-Warning -Times 1 -Exactly -ParameterFilter {
                $Message -like '*Smart App Control*yaml*'
            }
        }

        It 'tries only that parser again on the next run' {
            Invoke-Install | Out-Null
            $onStart = { Write-AllCurrent }

            $result = Invoke-Install

            $result.Status | Should -Be 'Installed'
            $result.Parsers | Should -Be 'yaml'
            $result.Blocked | Should -BeNullOrEmpty
        }

        It 'fails for the same error when Smart App Control is off' {
            Mock -ModuleName NeovimBootstrap Test-SmartAppControl { $false }

            { Invoke-Install } | Should -Throw '*not installed: yaml.*LoadLibraryExW failed*'
        }

        It 'fails when another parser is missing for another reason' {
            $onStart = { }
            $errorOutput = $blockedOutput + '[nvim-treesitter/install/terraform] error: Error during download: no network'

            { Invoke-Install } | Should -Throw '*not installed: terraform.*no network*'
        }

        It 'fails when a parser is missing without an error of its own' {
            $onStart = { }

            { Invoke-Install } | Should -Throw '*not installed: terraform.*'
        }
    }

    Context '-WhatIf (FR-71)' {
        It 'reports what it would install without starting Neovim' {
            $result = Invoke-Install -Extra @{ WhatIf = $true }

            $result.Status | Should -Be 'WouldInstall'
            $result.Parsers | Should -Be 'terraform', 'yaml'
            $starts.Count | Should -Be 0
            $site | Should -Not -Exist
        }

        It 'reports every parser when nvim-treesitter is not installed yet' {
            Remove-Item $listPath

            (Invoke-Install -Extra @{ WhatIf = $true }).Parsers | Should -Be 'terraform', 'yaml'
        }

        It 'reports no change when everything is current' {
            Write-AllCurrent

            (Invoke-Install -Extra @{ WhatIf = $true }).Status | Should -Be 'Unchanged'
        }
    }

    It 'reads the release pins by default' {
        Remove-Item $listPath
        $result = InModuleScope NeovimBootstrap -Parameters @{ Data = $data } {
            param($Data) Install-TreeSitterParsers -DataPath $Data -WhatIf
        }

        $result.Parsers | Should -Be 'powershell', 'terraform', 'hcl', 'yaml'
    }
}

Describe 'Test-SmartAppControl' {
    It 'returns <Expected> when the state is <State>' -ForEach @(
        @{ State = 1; Expected = $true }
        @{ State = 0; Expected = $false }
        @{ State = 2; Expected = $false }
    ) {
        Mock -ModuleName NeovimBootstrap Get-ItemProperty { [pscustomobject] @{ VerifiedAndReputablePolicyState = $State } }

        InModuleScope NeovimBootstrap { Test-SmartAppControl } | Should -Be $Expected
    }

    It 'returns False when Windows has no state for it' {
        Mock -ModuleName NeovimBootstrap Get-ItemProperty { [pscustomobject] @{ Other = 1 } }

        InModuleScope NeovimBootstrap { Test-SmartAppControl } | Should -BeFalse
    }

    It 'returns False when the key does not exist' {
        Mock -ModuleName NeovimBootstrap Test-Path { $false }

        InModuleScope NeovimBootstrap { Test-SmartAppControl } | Should -BeFalse
    }
}

Describe 'zig-cc.cmd' {
    BeforeAll {
        # A stand-in for Zig that prints its arguments, in a folder whose name cmd.exe could misread.
        $folder = Join-Path $TestDrive 'a & b! (1)'
        New-Item -ItemType Directory -Path $folder | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $folder 'zig.cmd'), "@echo off`r`necho %*`r`nexit /b 7`r`n")
        $wrapper = Join-Path $folder 'zig-cc.cmd'
        Copy-Item -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'src\zig-cc.cmd') $wrapper
        $originalPath = $env:PATH
        $env:PATH = "$folder;$env:PATH"
        try {
            $run = InModuleScope NeovimBootstrap -Parameters @{ Wrapper = $wrapper; Folder = $folder } {
                param($Wrapper, $Folder)
                Invoke-ExternalProgram -FilePath $Wrapper -TimeoutSeconds 60 -ArgumentList '-O2',
                    '--target=x86_64-pc-windows-msvc', '-Wl,--no-undefined', "$Folder\parser.c"
            }
        }
        finally {
            $env:PATH = $originalPath
        }
    }

    It 'calls zig cc with a target name that Zig knows, and every other argument unchanged' {
        $run.Output | Should -Be "cc -O2 --target=x86_64-windows-gnu -Wl,--no-undefined `"$folder\parser.c`""
    }

    It 'returns the exit code of Zig' {
        $run.ExitCode | Should -Be 7
    }
}
