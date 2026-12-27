#Requires -Version 5.1
# Unit tests for the validation runner's checks. The runner is dot-sourced, which defines its functions without
# running it. Known-good and known-bad fixture files are written into TestDrive by each test, so no file in the
# repository has to break a rule. Values that a check would flag in this file itself (a user-profile path, a byte
# order mark) are built at run time.

BeforeAll {
    $runnerPath = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'scripts\Invoke-Validation.ps1'
    . $runnerPath

    $script:Utf8NoBom = New-Object System.Text.UTF8Encoding $false
    # Built from parts so this file does not contain the literal path it tests for.
    $script:UserPath = 'C:' + '\Users\' + 'alice\AppData\Local\nvim'

    function New-FixtureRoot {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
            Justification = 'Creates a folder inside TestDrive only.')]
        param()

        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $root | Out-Null
        return $root
    }

    function Write-FixtureText {
        param([string] $Root, [string] $RelativePath, [string] $Content)

        $path = Join-Path $Root $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, $Content, $script:Utf8NoBom)
    }

    function Write-FixtureBinary {
        param([string] $Root, [string] $RelativePath, [byte[]] $Bytes)

        $path = Join-Path $Root $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllBytes($path, $Bytes)
    }
}

Describe 'Test-PowerShellSyntax' {
    It 'passes PowerShell 5.1 code' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Good.ps1' -Content "if (`$a) { 'yes' } else { 'no' }`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\Good.psm1' -Content "function Get-Thing { param([string] `$Name) `$Name }`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\Good.psd1' -Content "@{ ModuleVersion = '0.1.0' }`r`n"

        @(Test-PowerShellSyntax -Root $root).Count | Should -Be 0
    }

    It 'fails on the PowerShell 7 operator <Operator> with file and line' -ForEach @(
        @{ Operator = '??'; Code = '$b = $a ?? 1' }
        @{ Operator = '&&'; Code = 'git status && git log' }
        @{ Operator = 'ternary'; Code = '$b = $a ? 1 : 2' }
        @{ Operator = '?.'; Code = '$b = ${a}?.Name' }
    ) {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'scripts\Bad.ps1' -Content "# line 1`r`n`$a = 1`r`n$Code`r`n"

        $findings = @(Test-PowerShellSyntax -Root $root)

        $findings.Count | Should -BeGreaterThan 0
        $findings[0].Path | Should -Be 'scripts\Bad.ps1'
        $findings[0].Line | Should -Be 3
        $findings[0].Message | Should -Not -BeNullOrEmpty
    }

    It 'checks .psm1 and .psd1 files' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Bad.psm1' -Content '$b = $a ?? 1'
        Write-FixtureText -Root $root -RelativePath 'Bad.psd1' -Content '@{ A = $a ?? 1 }'

        $paths = @(Test-PowerShellSyntax -Root $root | ForEach-Object { $_.Path } | Sort-Object -Unique)

        $paths | Should -Be @('Bad.psd1', 'Bad.psm1')
    }

    It 'ignores files that are not PowerShell' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'notes.txt' -Content '$b = $a ?? 1'

        @(Test-PowerShellSyntax -Root $root).Count | Should -Be 0
    }
}

Describe 'Test-HardcodedUserPath' {
    It 'passes paths resolved from the environment' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Good.ps1' -Content "`$path = Join-Path `$env:LOCALAPPDATA 'nvim'`r`n"
        Write-FixtureText -Root $root -RelativePath 'config\init.lua' -Content "local data = vim.fn.stdpath('data')`n"

        @(Test-HardcodedUserPath -Root $root).Count | Should -Be 0
    }

    # Not named after the placeholder: Pester would treat <name> in a test name as a template.
    It 'passes a placeholder user name in angle brackets' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Good.ps1' -Content ("# Never write a path such as C:" + "\Users\<name>`r`n")

        @(Test-HardcodedUserPath -Root $root).Count | Should -Be 0
    }

    It 'passes a profile path built from an environment variable' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Good.ps1' -Content ("`$p = `"C:" + "\Users\`$env:USERNAME`"`r`n")

        @(Test-HardcodedUserPath -Root $root).Count | Should -Be 0
    }

    It 'fails on a hardcoded user-profile path in a <Extension> file with file and line' -ForEach @(
        @{ Extension = '.ps1' }
        @{ Extension = '.psm1' }
        @{ Extension = '.psd1' }
        @{ Extension = '.lua' }
        @{ Extension = '.json' }
    ) {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath "src\Bad$Extension" -Content "first`nsecond '$script:UserPath'`n"

        $findings = @(Test-HardcodedUserPath -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be "src\Bad$Extension"
        $findings[0].Line | Should -Be 2
        $findings[0].Message | Should -BeLike '*alice*'
    }

    It 'fails on a path with forward slashes or a different drive letter and case' {
        $root = New-FixtureRoot
        $forward = 'C:' + '/Users/' + 'bob/.config'
        $lower = 'd:' + '\users\' + 'carol'
        Write-FixtureText -Root $root -RelativePath 'Bad.ps1' -Content "'$forward'`r`n'$lower'`r`n"

        $findings = @(Test-HardcodedUserPath -Root $root)

        @($findings | ForEach-Object { $_.Line }) | Should -Be @(1, 2)
    }
}

Describe 'Test-NoFileDeletion' {
    It 'fails on <Code> in src with file and line (NFR-04, FR-62)' -ForEach @(
        @{ Code = 'Remove-Item -LiteralPath $p' }
        @{ Code = 'remove-item $p' }
        @{ Code = 'rm $p' }
        @{ Code = 'ri $p' }
        @{ Code = 'rd $p' }
        @{ Code = 'rmdir $p' }
        @{ Code = 'del $p' }
        @{ Code = 'erase $p' }
        @{ Code = 'Microsoft.PowerShell.Management\Remove-Item $p' }
        @{ Code = '[IO.File]::Delete($p)' }
        @{ Code = '[System.IO.File]::Delete($p)' }
        @{ Code = '[IO.Directory]::Delete($p, $true)' }
        @{ Code = '[System.IO.Directory]::Delete($p)' }
    ) {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\Bad.psm1' -Content "`$p = 'x'`r`n$Code`r`n"

        $findings = @(Test-NoFileDeletion -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\Bad.psm1'
        $findings[0].Line | Should -Be 2
    }

    It 'passes the word in a comment or a string, and other commands' {
        $root = New-FixtureRoot
        $content = "# Never use Remove-Item here.`r`n'del is not run'`r`nMove-Item -LiteralPath 'a' -Destination 'b'`r`n" +
            "Remove-Module -Name X`r`n[IO.File]::Exists('a')`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\Good.ps1' -Content $content

        @(Test-NoFileDeletion -Root $root).Count | Should -Be 0
    }

    It 'allows deletion only inside Remove-EmptyBackupFolder (ADR-028)' {
        $root = New-FixtureRoot
        $content = "function Remove-EmptyBackupFolder {`r`n    [IO.File]::Delete('a')`r`n    [IO.Directory]::Delete('b')`r`n}`r`n" +
            "function Get-Other {`r`n    [IO.File]::Delete('c')`r`n}`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\Mixed.psm1' -Content $content

        $findings = @(Test-NoFileDeletion -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Line | Should -Be 6
    }

    It 'does not allow deletion in a function with a similar name' {
        $root = New-FixtureRoot
        $content = "function Remove-EmptyBackupFolderX {`r`n    Remove-Item 'a'`r`n}`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\Similar.psm1' -Content $content

        @(Test-NoFileDeletion -Root $root).Count | Should -Be 1
    }

    It 'checks only files under src' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'tests\Helper.ps1' -Content "Remove-Item 'x'`r`n"
        Write-FixtureText -Root $root -RelativePath 'scripts\Tool.ps1' -Content "Remove-Item 'x'`r`n"

        @(Test-NoFileDeletion -Root $root).Count | Should -Be 0
    }

    It 'passes when there is no src folder' {
        @(Test-NoFileDeletion -Root (New-FixtureRoot)).Count | Should -Be 0
    }
}

Describe 'Test-FileEncoding' {
    It 'passes UTF-8 without a byte order mark, including non-ASCII text' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'README.md' -Content ("Caf" + [char] 0x00E9 + " " + [char] 0x2014 + " notes`n")
        Write-FixtureText -Root $root -RelativePath 'Good.ps1' -Content "'plain'`r`n"
        Write-FixtureText -Root $root -RelativePath 'init.lua' -Content "-- lua`n"

        @(Test-FileEncoding -Root $root).Count | Should -Be 0
    }

    It 'passes an empty file' {
        $root = New-FixtureRoot
        Write-FixtureBinary -Root $root -RelativePath 'Empty.ps1' -Bytes ([byte[]] @())

        @(Test-FileEncoding -Root $root).Count | Should -Be 0
    }

    It 'fails on a byte order mark in a <Extension> file' -ForEach @(
        @{ Extension = '.md' }
        @{ Extension = '.ps1' }
        @{ Extension = '.psm1' }
        @{ Extension = '.psd1' }
        @{ Extension = '.lua' }
    ) {
        $root = New-FixtureRoot
        Write-FixtureBinary -Root $root -RelativePath "docs\Bad$Extension" -Bytes ([byte[]] (0xEF, 0xBB, 0xBF, 0x61, 0x0A))

        $findings = @(Test-FileEncoding -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be "docs\Bad$Extension"
        $findings[0].Line | Should -Be 1
        $findings[0].Message | Should -BeLike '*byte order mark*'
    }

    It 'fails on a UTF-16 file' {
        $root = New-FixtureRoot
        Write-FixtureBinary -Root $root -RelativePath 'Bad.md' -Bytes ([byte[]] (0xFF, 0xFE, 0x61, 0x00, 0x0A, 0x00))

        $findings = @(Test-FileEncoding -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Message | Should -BeLike '*UTF-16*'
    }

    It 'fails on bytes that are not valid UTF-8 and reports their line' {
        $root = New-FixtureRoot
        # Line 3 contains 0xE9 on its own: an ANSI (Windows-1252) e-acute, invalid as UTF-8.
        Write-FixtureBinary -Root $root -RelativePath 'Bad.md' -Bytes ([byte[]] (0x61, 0x0A, 0x62, 0x0A, 0x63, 0xE9, 0x0A))

        $findings = @(Test-FileEncoding -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Line | Should -Be 3
        $findings[0].Message | Should -BeLike '*not valid UTF-8*'
    }

    It 'ignores file types it does not cover' {
        $root = New-FixtureRoot
        Write-FixtureBinary -Root $root -RelativePath 'Bad.txt' -Bytes ([byte[]] (0xEF, 0xBB, 0xBF, 0x61))

        @(Test-FileEncoding -Root $root).Count | Should -Be 0
    }
}

Describe 'Test-ConfigurationLineEnding' {
    It 'passes configuration files with LF line endings' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\config\init.lua' -Content "-- one`n-- two`n"
        Write-FixtureText -Root $root -RelativePath 'src\config\lua\config\options.lua' -Content "-- options`n"
        Write-FixtureText -Root $root -RelativePath 'src\config\lazy-lock.json' -Content "{`n}`n"

        @(Test-ConfigurationLineEnding -Root $root).Count | Should -Be 0
    }

    It 'passes an empty configuration file' {
        $root = New-FixtureRoot
        Write-FixtureBinary -Root $root -RelativePath 'src\config\lazy-lock.json' -Bytes ([byte[]] @())

        @(Test-ConfigurationLineEnding -Root $root).Count | Should -Be 0
    }

    It 'passes when there is no src\config folder' {
        @(Test-ConfigurationLineEnding -Root (New-FixtureRoot)).Count | Should -Be 0
    }

    It 'fails on a CRLF line ending in a <RelativePath> file and reports its first line' -ForEach @(
        @{ RelativePath = 'src\config\init.lua' }
        @{ RelativePath = 'src\config\lua\config\keymaps.lua' }
        @{ RelativePath = 'src\config\lazy-lock.json' }
        @{ RelativePath = 'src\config\notes.txt' }
    ) {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath $RelativePath -Content "one`ntwo`r`nthree`r`n"

        $findings = @(Test-ConfigurationLineEnding -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be $RelativePath
        $findings[0].Line | Should -Be 2
        $findings[0].Message | Should -BeLike '*CRLF*'
    }

    It 'reports each file with CRLF line endings once' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\config\init.lua' -Content "a`r`nb`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\config\lua\config\options.lua' -Content "a`r`n"

        $findings = @(Test-ConfigurationLineEnding -Root $root)

        $findings.Count | Should -Be 2
        @($findings.Path | Sort-Object) | Should -Be @('src\config\init.lua', 'src\config\lua\config\options.lua')
    }

    It 'ignores CRLF line endings outside src\config' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\Module.psm1' -Content "'a'`r`n"
        Write-FixtureText -Root $root -RelativePath 'docs\README.md' -Content "a`r`n"

        @(Test-ConfigurationLineEnding -Root $root).Count | Should -Be 0
    }
}

Describe 'Test-ScriptAnalyzer' {
    BeforeAll {
        $script:SettingsSource = Join-Path (Split-Path -Parent $PSScriptRoot) 'PSScriptAnalyzerSettings.psd1'
    }

    It 'passes code that follows the default rules' {
        $root = New-FixtureRoot
        $code = "function Get-Thing {`r`n    [CmdletBinding()]`r`n    [OutputType([string])]`r`n" +
            "    param([string] `$Name)`r`n    `$Name`r`n}`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\Good.psm1' -Content $code

        @(Test-ScriptAnalyzer -Root $root).Count | Should -Be 0
    }

    It 'fails on a finding with file, line, and rule name' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'scripts\Bad.ps1' -Content "# line 1`r`nInvoke-Expression 'Get-Date'`r`n"

        $findings = @(Test-ScriptAnalyzer -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'scripts\Bad.ps1'
        $findings[0].Line | Should -Be 2
        $findings[0].Message | Should -BeLike 'PSAvoidUsingInvokeExpression: *'
    }

    It 'excludes the Pester variable-scope rule for tests only, as the settings file says' {
        $root = New-FixtureRoot
        Copy-Item -LiteralPath $script:SettingsSource -Destination (New-Item -ItemType Directory -Path "$root\tests")
        $code = "function Get-Thing {`r`n    [CmdletBinding()]`r`n    param()`r`n    `$unused = 1`r`n}`r`n"
        Write-FixtureText -Root $root -RelativePath 'tests\Unit\Thing.Tests.ps1' -Content $code
        Write-FixtureText -Root $root -RelativePath 'src\Thing.ps1' -Content $code

        $findings = @(Test-ScriptAnalyzer -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\Thing.ps1'
        $findings[0].Message | Should -BeLike 'PSUseDeclaredVarsMoreThanAssignments: *'
    }

    It 'honors a suppression attribute with a justification' {
        $root = New-FixtureRoot
        $code = @(
            'function Get-Thing {'
            "    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingInvokeExpression', '',"
            "        Justification = 'Test of suppression.')]"
            '    [CmdletBinding()]'
            '    param()'
            "    Invoke-Expression 'Get-Date'"
            '}'
        ) -join "`r`n"
        Write-FixtureText -Root $root -RelativePath 'src\Suppressed.ps1' -Content $code

        @(Test-ScriptAnalyzer -Root $root).Count | Should -Be 0
    }

    # PSScriptAnalyzer 1.25.0 sometimes throws a NullReferenceException on the first module file of a run: its rules
    # run on parallel threads and share command metadata that is not thread-safe on first use.
    It 'retries a file when PSScriptAnalyzer itself fails intermittently' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\Thing.psm1' -Content "'a'`r`n"
        $script:analyzerCalls = 0
        Mock Invoke-ScriptAnalyzer {
            $script:analyzerCalls++
            if ($script:analyzerCalls -eq 1) {
                throw (New-Object System.NullReferenceException)
            }
        }

        @(Test-ScriptAnalyzer -Root $root).Count | Should -Be 0

        Should -Invoke Invoke-ScriptAnalyzer -Times 2 -Exactly
    }

    It 'fails after three attempts when PSScriptAnalyzer keeps failing' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\Thing.psm1' -Content "'a'`r`n"
        Mock Invoke-ScriptAnalyzer { throw (New-Object System.NullReferenceException) }

        { Test-ScriptAnalyzer -Root $root } | Should -Throw

        Should -Invoke Invoke-ScriptAnalyzer -Times 3 -Exactly
    }

    It 'does not retry other errors' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\Thing.psm1' -Content "'a'`r`n"
        Mock Invoke-ScriptAnalyzer { throw 'settings file is invalid' }

        { Test-ScriptAnalyzer -Root $root } | Should -Throw -ExpectedMessage '*settings file is invalid*'

        Should -Invoke Invoke-ScriptAnalyzer -Times 1 -Exactly
    }

    It 'stops with the install command when PSScriptAnalyzer 1.25.0 is not installed' {
        Mock Get-Module { } -ParameterFilter { $ListAvailable }

        { Test-ScriptAnalyzer -Root (New-FixtureRoot) } |
            Should -Throw -ExpectedMessage '*1.25.0*Install-Module -Name PSScriptAnalyzer -RequiredVersion 1.25.0*'
    }
}

Describe 'Test-MarkdownLink' {
    It 'passes links to existing files and folders, resolved from the linking file' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'README.md' -Content "See [docs](docs/GUIDE.md), [plans](plans/) and ![logo](img/logo.png).`n"
        Write-FixtureText -Root $root -RelativePath 'docs\GUIDE.md' -Content "Back to [readme](../README.md) or [roadmap](../plans/ROADMAP.md).`n"
        Write-FixtureText -Root $root -RelativePath 'plans\ROADMAP.md' -Content "# Roadmap`n"
        Write-FixtureText -Root $root -RelativePath 'img\logo.png' -Content 'x'

        @(Test-MarkdownLink -Root $root).Count | Should -Be 0
    }

    It 'passes a target with an encoded space and a link title' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'README.md' -Content "[a](my%20notes.md) and [b](GUIDE.md `"The guide`")`n"
        Write-FixtureText -Root $root -RelativePath 'my notes.md' -Content "a`n"
        Write-FixtureText -Root $root -RelativePath 'GUIDE.md' -Content "a`n"

        @(Test-MarkdownLink -Root $root).Count | Should -Be 0
    }

    It 'ignores external links, fenced code blocks, and inline code' {
        $root = New-FixtureRoot
        $content = @(
            '[site](https://example.com/missing.md) [mail](mailto:someone@example.com)'
            '```text'
            '[in a fence](missing-in-fence.md)'
            '```'
            'Write `[like this](missing-in-code.md)` in a link.'
        ) -join "`n"
        Write-FixtureText -Root $root -RelativePath 'README.md' -Content $content

        @(Test-MarkdownLink -Root $root).Count | Should -Be 0
    }

    It 'fails on a link to a missing file with file and line' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'docs\GUIDE.md' -Content "# Guide`n`nRead [the plan](../plans/MISSING.md) first.`n"

        $findings = @(Test-MarkdownLink -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\GUIDE.md'
        $findings[0].Line | Should -Be 3
        $findings[0].Message | Should -BeLike '*../plans/MISSING.md*'
    }

    It 'fails on a reference-style link definition whose target is missing' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'README.md' -Content "See [the guide][guide].`n`n[guide]: docs/MISSING.md`n"

        $findings = @(Test-MarkdownLink -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Line | Should -Be 3
    }

    It 'passes anchors that match a heading in the same file or another file' {
        $root = New-FixtureRoot
        $decisions = @(
            '# Decisions'
            '- [ADR-004](#adr-004-neovim-012x-with-nvim-treesitter-main)'
            '## ADR-004: Neovim 0.12.x with nvim-treesitter `main`'
            '## Notes'
            '## Notes'
        ) -join "`n"
        Write-FixtureText -Root $root -RelativePath 'docs\DECISIONS.md' -Content $decisions
        $architecture = "## Step 0 " + [char] 0x2014 + " Preflight`n## Execution flow`n"
        Write-FixtureText -Root $root -RelativePath 'docs\ARCHITECTURE.md' -Content $architecture
        $links = '[a](ARCHITECTURE.md#execution-flow) [b](ARCHITECTURE.md#step-0--preflight) ' +
            '[c](DECISIONS.md#notes-1)'
        Write-FixtureText -Root $root -RelativePath 'docs\ROLLBACK.md' -Content "$links`n"

        @(Test-MarkdownLink -Root $root).Count | Should -Be 0
    }

    It 'fails on an anchor that no heading produces' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'docs\ARCHITECTURE.md' -Content "## Execution flow`n"
        Write-FixtureText -Root $root -RelativePath 'docs\ROLLBACK.md' -Content "line 1`n[a](ARCHITECTURE.md#execution-flows) [b](#missing)`n"

        $findings = @(Test-MarkdownLink -Root $root)

        $findings.Count | Should -Be 2
        $findings[0].Line | Should -Be 2
        $findings[0].Message | Should -BeLike '*#execution-flows*'
        $findings[1].Message | Should -BeLike '*#missing*'
    }

    It 'ignores anchors on targets that are not Markdown' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\Script.ps1' -Content "'a'`n"
        Write-FixtureText -Root $root -RelativePath 'README.md' -Content "[a](src/Script.ps1#L1)`n"

        @(Test-MarkdownLink -Root $root).Count | Should -Be 0
    }
}

# IDs that the repository does not define are built from parts, because this file is itself checked.
Describe 'Test-DocumentId' {
    BeforeAll {
        $script:FutureId = 'FR-' + '99'
    }

    BeforeEach {
        $root = New-FixtureRoot
        $requirements = @(
            '# Requirements'
            '| ID | Requirement |'
            '|---|---|'
            '| FR-01 | Install things. See ADR-001. |'
            "| NFR-02 | Run elevated. A future $script:FutureId is not defined by this mention. |"
        ) -join "`n"
        Write-FixtureText -Root $root -RelativePath 'docs\REQUIREMENTS.md' -Content $requirements
        Write-FixtureText -Root $root -RelativePath 'docs\DECISIONS.md' -Content "# Decisions`n`n## ADR-001: First decision`n`nSee NFR-02.`n"
    }

    It 'passes references to IDs defined in REQUIREMENTS.md and DECISIONS.md' {
        Write-FixtureText -Root $root -RelativePath 'plans\ROADMAP.md' -Content "Covers FR-01, NFR-02 (ADR-001).`n"

        $findings = @(Test-DocumentId -Root $root)

        @($findings | Where-Object { $_.Path -ne 'docs\REQUIREMENTS.md' }).Count | Should -Be 0
    }

    It 'fails on an undefined <Id> with file, line, and the ID' -ForEach @(
        @{ Id = 'FR-02' }
        @{ Id = 'NFR-01' }
        @{ Id = 'ADR-002' }
        @{ Id = 'FR-' + '1' }
    ) {
        Write-FixtureText -Root $root -RelativePath 'plans\ROADMAP.md' -Content "# Roadmap`n`nCovers $Id.`n"

        $findings = @(Test-DocumentId -Root $root | Where-Object { $_.Path -eq 'plans\ROADMAP.md' })

        $findings.Count | Should -Be 1
        $findings[0].Line | Should -Be 3
        $findings[0].Message | Should -BeLike "*$Id*"
    }

    It 'does not count a mention in a requirement description as a definition' {
        $findings = @(Test-DocumentId -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\REQUIREMENTS.md'
        $findings[0].Line | Should -Be 5
        $findings[0].Message | Should -BeLike "*$script:FutureId*"
    }

    It 'ignores IDs in fenced code blocks in Markdown files' {
        $ids = ('FR-' + '77') + ' and ' + ('ADR-' + '777')
        Write-FixtureText -Root $root -RelativePath 'README.md' -Content "``````text`n$ids`n```````n"

        @(Test-DocumentId -Root $root | Where-Object { $_.Path -eq 'README.md' }).Count | Should -Be 0
    }

    It 'fails on an undefined ID in a <Extension> file with file and line' -ForEach @(
        @{ Extension = '.ps1' }
        @{ Extension = '.psm1' }
        @{ Extension = '.psd1' }
        @{ Extension = '.lua' }
        @{ Extension = '.yml' }
    ) {
        Write-FixtureText -Root $root -RelativePath "src\Code$Extension" -Content "first line FR-01`nsecond line $script:FutureId`n"

        $findings = @(Test-DocumentId -Root $root | Where-Object { $_.Path -eq "src\Code$Extension" })

        $findings.Count | Should -Be 1
        $findings[0].Line | Should -Be 2
        $findings[0].Message | Should -BeLike "*$script:FutureId*"
    }

    It 'ignores file types it does not cover' {
        Write-FixtureText -Root $root -RelativePath 'notes.txt' -Content "$script:FutureId`n"

        @(Test-DocumentId -Root $root | Where-Object { $_.Path -eq 'notes.txt' }).Count | Should -Be 0
    }

    It 'fails on every reference when REQUIREMENTS.md and DECISIONS.md are missing' {
        $bare = New-FixtureRoot
        Write-FixtureText -Root $bare -RelativePath 'README.md' -Content "FR-01 and ADR-001`n"

        @(Test-DocumentId -Root $bare).Count | Should -Be 2
    }
}

Describe 'Test-ReleaseManifest' {
    BeforeAll {
        # Line numbers in this document are asserted below.
        $script:CompatibilityLines = @(
            '# Compatibility'                                                                    # 1
            ''                                                                                   # 2
            '**Release:** 1.0.0 (unreleased) - **Versions selected:** 2026-11-25'                # 3
            ''                                                                                   # 4
            '## Tier A - release-owned, exact versions'                                          # 5
            ''                                                                                   # 6
            '| Component | WinGet ID | Version | Notes |'                                         # 7
            '|---|---|---|---|'                                                                  # 8
            '| Neovim | `Neovim.Neovim` | **0.12.6** | Machine-scope MSI. |'                      # 9
            '| tree-sitter-cli | `tree-sitter.tree-sitter-cli` | **0.27.2** | From WinGet. |'     # 10
            '| Mason registry and tools | - (installed by Mason) | See PLUGINS.md | Pinned. |'    # 11
            ''                                                                                   # 12
            '## Tier B - shared, tested minimum'                                                 # 13
            ''                                                                                   # 14
            '| Component | WinGet ID | Minimum | Tested | Minimum comes from |'                   # 15
            '|---|---|---|---|---|'                                                              # 16
            '| Git | `Git.Git` | 2.19.0 | 2.56.1 | lazy.nvim |'                                   # 17
            '| Extra | `Any.Extra` | None (any version) | 26.06 | lazy.nvim |'                   # 18
            ''                                                                                   # 19
            '## Built into Windows 11'                                                           # 20
            ''                                                                                   # 21
            '| Component | Used by | Notes |'                                                    # 22
            '|---|---|---|'                                                                      # 23
            '| `curl.exe` | nvim-treesitter | Not installed. |'                                  # 24
        )

        $script:ManifestLines = @(
            '@{'                                                                                                   # 1
            "    ReleaseVersion = '1.0.0'"                                                                         # 2
            "    Neovim         = @{ WinGetId = 'Neovim.Neovim'; Version = '0.12.6' }"                             # 3
            "    TreeSitterCli  = @{ WinGetId = 'tree-sitter.tree-sitter-cli'; Version = '0.27.2' }"               # 4
            '    Dependencies   = @('                                                                              # 5
            "        @{ Name = 'Git'; WinGetId = 'Git.Git'; Command = 'git'; MinimumVersion = '2.19.0'; TestedVersion = '2.56.1' }"  # 6
            "        @{ Name = 'Extra'; WinGetId = 'Any.Extra'; Command = 'extra'; MinimumVersion = `$null; TestedVersion = '26.06' }"  # 7
            '    )'                                                                                                # 8
            '}'                                                                                                    # 9
        )

        function Write-ReleaseFixture {
            param([string] $Root, [string[]] $Compatibility, [string[]] $Manifest)

            if ($Compatibility) {
                Write-FixtureText -Root $Root -RelativePath 'docs\COMPATIBILITY.md' -Content (($Compatibility -join "`n") + "`n")
            }
            if ($Manifest) {
                Write-FixtureText -Root $Root -RelativePath 'src\ReleaseManifest.psd1' -Content (($Manifest -join "`r`n") + "`r`n")
            }
        }
    }

    BeforeEach {
        $root = New-FixtureRoot
    }

    It 'passes when the manifest matches COMPATIBILITY.md' {
        Write-ReleaseFixture -Root $root -Compatibility $script:CompatibilityLines -Manifest $script:ManifestLines

        @(Test-ReleaseManifest -Root $root).Count | Should -Be 0
    }

    It 'passes when neither file exists' {
        @(Test-ReleaseManifest -Root $root).Count | Should -Be 0
    }

    It 'fails on a different <Field> with the COMPATIBILITY.md line' -ForEach @(
        @{ Field = 'release version'; Line = 3; Find = "ReleaseVersion = '1.0.0'"; Replace = "ReleaseVersion = '1.0.1'" }
        @{ Field = 'Neovim version'; Line = 9; Find = "Version = '0.12.6'"; Replace = "Version = '0.12.5'" }
        @{ Field = 'Git minimum'; Line = 17; Find = "MinimumVersion = '2.19.0'"; Replace = "MinimumVersion = '2.20.0'" }
        @{ Field = 'Git tested version'; Line = 17; Find = "TestedVersion = '2.56.1'"; Replace = "TestedVersion = '2.56.0'" }
        @{ Field = 'missing minimum'; Line = 18; Find = 'MinimumVersion = $null'; Replace = "MinimumVersion = '1.0'" }
    ) {
        $manifest = $script:ManifestLines | ForEach-Object { $_.Replace($Find, $Replace) }
        Write-ReleaseFixture -Root $root -Compatibility $script:CompatibilityLines -Manifest $manifest

        $findings = @(Test-ReleaseManifest -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\COMPATIBILITY.md'
        $findings[0].Line | Should -Be $Line
    }

    It 'fails when COMPATIBILITY.md lists a package the manifest lacks' {
        $manifest = $script:ManifestLines | Where-Object { $_ -notlike "*'Git.Git'*" }
        Write-ReleaseFixture -Root $root -Compatibility $script:CompatibilityLines -Manifest $manifest

        $findings = @(Test-ReleaseManifest -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\COMPATIBILITY.md'
        $findings[0].Line | Should -Be 17
        $findings[0].Message | Should -BeLike '*Git.Git*'
    }

    It 'fails when the manifest has a package COMPATIBILITY.md lacks' {
        $compatibility = $script:CompatibilityLines | Where-Object { $_ -notmatch 'Any.Extra' }
        Write-ReleaseFixture -Root $root -Compatibility $compatibility -Manifest $script:ManifestLines

        $findings = @(Test-ReleaseManifest -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\ReleaseManifest.psd1'
        $findings[0].Line | Should -Be 7
        $findings[0].Message | Should -BeLike '*Any.Extra*'
    }

    It 'fails when a package is in a different tier' {
        $manifest = $script:ManifestLines | ForEach-Object { $_.Replace('Neovim.Neovim', 'Git.Git') }
        Write-ReleaseFixture -Root $root -Compatibility $script:CompatibilityLines -Manifest $manifest

        $findings = @(Test-ReleaseManifest -Root $root)

        @($findings | Where-Object { $_.Line -eq 9 -and $_.Message -like '*Neovim.Neovim*' }).Count | Should -Be 1
    }

    It 'compares WinGet IDs exactly, including case' {
        $manifest = $script:ManifestLines | ForEach-Object { $_.Replace("'Git.Git'", "'git.git'") }
        Write-ReleaseFixture -Root $root -Compatibility $script:CompatibilityLines -Manifest $manifest

        @(Test-ReleaseManifest -Root $root).Count | Should -Be 2
    }

    It 'fails when only <Present> exists' -ForEach @(
        @{ Present = 'COMPATIBILITY.md'; Missing = 'src\ReleaseManifest.psd1' }
        @{ Present = 'the manifest'; Missing = 'docs\COMPATIBILITY.md' }
    ) {
        if ($Present -eq 'COMPATIBILITY.md') {
            Write-ReleaseFixture -Root $root -Compatibility $script:CompatibilityLines
        }
        else {
            Write-ReleaseFixture -Root $root -Manifest $script:ManifestLines
        }

        $findings = @(Test-ReleaseManifest -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Message | Should -BeLike "*$($Missing.Replace('\', '/'))*not found*"
    }

    It 'fails when the manifest cannot be read' {
        Write-ReleaseFixture -Root $root -Compatibility $script:CompatibilityLines -Manifest @('@{ ReleaseVersion = Get-Date }')

        $findings = @(Test-ReleaseManifest -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\ReleaseManifest.psd1'
        $findings[0].Message | Should -BeLike '*could not be read*'
    }
}

Describe 'Test-PluginLockfile' {
    BeforeAll {
        $script:CommitA = 'a' * 40
        $script:CommitB = 'b' * 40
        $script:CommitC = 'c' * 40
        # Line numbers in this document are asserted below.
        $script:PluginLines = @(
            '# Plugins'                                                                          # 1
            ''                                                                                   # 2
            '## Core plugins'                                                                    # 3
            ''                                                                                   # 4
            '| Plugin | Purpose | Pin | Commit |'                                                # 5
            '|---|---|---|---|'                                                                  # 6
            ('| [owner/core.nvim](https://github.com/owner/core.nvim) | Core | `v1` | `{0}` |' -f $script:CommitA)
            ''                                                                                   # 8
            '## Quality of life plugins'                                                         # 9
            ''                                                                                   # 10
            '| Plugin | Purpose | Pin | Commit |'                                                # 11
            '|---|---|---|---|'                                                                  # 12
            ('| [owner/extra.nvim](https://github.com/owner/extra.nvim) | Extra | `v2` | `{0}` |' -f $script:CommitB)
            ''                                                                                   # 14
            '## Plugin dependencies'                                                             # 15
            ''                                                                                   # 16
            '| Plugin | Required by | Pin | Commit |'                                            # 17
            '|---|---|---|---|'                                                                  # 18
            ('| [owner/library](https://github.com/owner/library) | extra.nvim | `v3` | `{0}` |' -f $script:CommitC)
            ''                                                                                   # 20
            'Excluded: `owner/unwanted.nvim`.'                                                   # 21
            ''                                                                                   # 22
            '## Upstream requirements'                                                           # 23
            ''                                                                                   # 24
            '| Plugin | Documented requirement |'                                                # 25
            '|---|---|'                                                                          # 26
            '| other.nvim | None |'                                                              # 27
        )
        $script:LockLines = @(
            '{'
            ('  "core.nvim": {{ "branch": "main", "commit": "{0}" }},' -f $script:CommitA)
            ('  "extra.nvim": {{ "branch": "main", "commit": "{0}" }},' -f $script:CommitB)
            ('  "library": {{ "branch": "master", "commit": "{0}" }}' -f $script:CommitC)
            '}'
        )

        function Write-LockfileFixture {
            param([string] $Root, [string[]] $Plugins, [string[]] $Lock)

            if ($Plugins) {
                Write-FixtureText -Root $Root -RelativePath 'docs\PLUGINS.md' -Content (($Plugins -join "`n") + "`n")
            }
            if ($Lock) {
                Write-FixtureText -Root $Root -RelativePath 'src\config\lazy-lock.json' -Content (($Lock -join "`n") + "`n")
            }
        }
    }

    BeforeEach {
        $root = New-FixtureRoot
    }

    It 'passes when the lockfile matches the three plugin tables' {
        Write-LockfileFixture -Root $root -Plugins $script:PluginLines -Lock $script:LockLines

        @(Test-PluginLockfile -Root $root).Count | Should -Be 0
    }

    It 'passes when neither file exists' {
        @(Test-PluginLockfile -Root $root).Count | Should -Be 0
    }

    It 'fails when <Plugin> is missing from the lockfile, with the PLUGINS.md line' -ForEach @(
        @{ Plugin = 'core.nvim'; Line = 7 }
        @{ Plugin = 'extra.nvim'; Line = 13 }
    ) {
        $lock = $script:LockLines | Where-Object { $_ -notlike "*`"$Plugin`"*" }
        Write-LockfileFixture -Root $root -Plugins $script:PluginLines -Lock $lock

        $findings = @(Test-PluginLockfile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\PLUGINS.md'
        $findings[0].Line | Should -Be $Line
        $findings[0].Message | Should -BeLike "*$Plugin*"
    }

    It 'fails when the lockfile has a plugin PLUGINS.md lacks, with the lockfile line' {
        $plugins = $script:PluginLines | Where-Object { $_ -notlike '*owner/extra.nvim*' }
        Write-LockfileFixture -Root $root -Plugins $plugins -Lock $script:LockLines

        $findings = @(Test-PluginLockfile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\config\lazy-lock.json'
        $findings[0].Line | Should -Be 3
        $findings[0].Message | Should -BeLike '*extra.nvim*'
    }

    It 'fails on a different commit with the PLUGINS.md line and both commits' {
        $other = 'd' * 40
        $lock = $script:LockLines | ForEach-Object { $_.Replace($script:CommitC, $other) }
        Write-LockfileFixture -Root $root -Plugins $script:PluginLines -Lock $lock

        $findings = @(Test-PluginLockfile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\PLUGINS.md'
        $findings[0].Line | Should -Be 19
        $findings[0].Message | Should -BeLike "*library*$($script:CommitC)*$other*"
    }

    It 'fails when a PLUGINS.md row has no full commit' {
        $plugins = $script:PluginLines | ForEach-Object { $_.Replace($script:CommitA, 'aaaaaaa') }
        Write-LockfileFixture -Root $root -Plugins $plugins -Lock $script:LockLines

        $findings = @(Test-PluginLockfile -Root $root)

        @($findings | Where-Object { $_.Path -eq 'docs\PLUGINS.md' -and $_.Line -eq 7 }).Count | Should -Be 1
    }

    It 'fails on a lockfile entry without a branch, with its line' {
        $lock = $script:LockLines | ForEach-Object { $_.Replace('"branch": "master", ', '') }
        Write-LockfileFixture -Root $root -Plugins $script:PluginLines -Lock $lock

        $findings = @(Test-PluginLockfile -Root $root)

        @($findings | Where-Object { $_.Path -eq 'src\config\lazy-lock.json' -and $_.Line -eq 4 -and
                $_.Message -like '*format*' }).Count | Should -Be 1
    }

    It 'fails when the lockfile is <Label>' -ForEach @(
        @{ Label = 'empty'; Content = '' }
        @{ Label = 'not valid JSON'; Content = "{`n  `"core.nvim`": {`n" }
    ) {
        Write-LockfileFixture -Root $root -Plugins $script:PluginLines
        Write-FixtureText -Root $root -RelativePath 'src\config\lazy-lock.json' -Content $Content

        $findings = @(Test-PluginLockfile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\config\lazy-lock.json'
        $findings[0].Line | Should -Be 1
        $findings[0].Message | Should -BeLike '*not valid JSON*'
    }

    It 'fails when only <Present> exists' -ForEach @(
        @{ Present = 'PLUGINS.md'; Missing = 'src/config/lazy-lock.json' }
        @{ Present = 'the lockfile'; Missing = 'docs/PLUGINS.md' }
    ) {
        if ($Present -eq 'PLUGINS.md') {
            Write-LockfileFixture -Root $root -Plugins $script:PluginLines
        }
        else {
            Write-LockfileFixture -Root $root -Lock $script:LockLines
        }

        $findings = @(Test-PluginLockfile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Message | Should -BeLike "*$Missing*not found*"
    }

    It 'is one of the checks the runner runs' {
        @(Get-ValidationCheck | Where-Object { $_.Command -eq 'Test-PluginLockfile' }).Count | Should -Be 1
    }
}

Describe 'Test-PluginSpec' {
    BeforeAll {
        # Line numbers in these files are asserted below.
        $script:SpecDocument = @(
            '# Plugins'                                                                          # 1
            ''                                                                                   # 2
            '## Core plugins'                                                                    # 3
            ''                                                                                   # 4
            '| Plugin | Purpose | Pin | Commit |'                                                # 5
            '|---|---|---|---|'                                                                  # 6
            '| [folke/lazy.nvim](https://github.com/folke/lazy.nvim) | Manager | `v1` | `a` |'   # 7
            '| [owner/core.nvim](https://github.com/owner/core.nvim) | Core | `v1` | `b` |'      # 8
            ''                                                                                   # 9
            '## Quality of life plugins'                                                         # 10
            ''                                                                                   # 11
            '| Plugin | Purpose | Pin | Commit |'                                                # 12
            '|---|---|---|---|'                                                                  # 13
            '| [owner/extra.nvim](https://github.com/owner/extra.nvim) | Extra | `v2` | `c` |'   # 14
            ''                                                                                   # 15
            '## Plugin dependencies'                                                             # 16
            ''                                                                                   # 17
            '| Plugin | Required by | Pin | Commit |'                                            # 18
            '|---|---|---|---|'                                                                  # 19
            '| [owner/library](https://github.com/owner/library) | extra.nvim | `v3` | `d` |'    # 20
        )
        $script:CoreSpec = "return {`n  'owner/core.nvim',`n}`n"
        # The library is named twice in one file, which is allowed.
        $script:ExtraSpec = "return {`n  { 'owner/library' },`n  { 'owner/extra.nvim', dependencies = { 'owner/library' } },`n}`n"

        function Write-SpecFixture {
            param([string] $Root, [hashtable] $Specs, [string[]] $Document = $script:SpecDocument)

            Write-FixtureText -Root $Root -RelativePath 'docs\PLUGINS.md' -Content (($Document -join "`n") + "`n")
            foreach ($name in $Specs.Keys) {
                Write-FixtureText -Root $Root -RelativePath "src\config\lua\plugins\$name" -Content $Specs[$name]
            }
        }
    }

    BeforeEach {
        $root = New-FixtureRoot
    }

    It 'passes when every plugin except lazy.nvim is in one file' {
        Write-SpecFixture -Root $root -Specs @{ 'core.lua' = $script:CoreSpec; 'extra.lua' = $script:ExtraSpec }

        @(Test-PluginSpec -Root $root).Count | Should -Be 0
    }

    It 'passes when neither PLUGINS.md nor the plugin files exist' {
        @(Test-PluginSpec -Root $root).Count | Should -Be 0
    }

    It 'fails when a plugin is in no file, with the PLUGINS.md line' {
        Write-SpecFixture -Root $root -Specs @{ 'extra.lua' = $script:ExtraSpec }

        $findings = @(Test-PluginSpec -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\PLUGINS.md'
        $findings[0].Line | Should -Be 8
        $findings[0].Message | Should -BeLike '*owner/core.nvim*'
    }

    It 'fails when a plugin is in two files, with the line in the second file and the name of the first' {
        Write-SpecFixture -Root $root -Specs @{
            'core.lua'  = $script:CoreSpec
            'extra.lua' = $script:ExtraSpec
            'more.lua'  = "return {`n`n  { 'owner/core.nvim' },`n}`n"
        }

        $findings = @(Test-PluginSpec -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\config\lua\plugins\more.lua'
        $findings[0].Line | Should -Be 3
        $findings[0].Message | Should -BeLike '*owner/core.nvim*core.lua*'
    }

    It 'fails on an unlisted plugin written as <Label>, with its line' -ForEach @(
        @{ Label = 'a name in single quotes'; Text = "'other/plugin'"; Plugin = 'other/plugin' }
        @{ Label = 'a name in double quotes'; Text = '"other/plugin"'; Plugin = 'other/plugin' }
        @{ Label = 'a name in long brackets'; Text = '[[other/plugin]]'; Plugin = 'other/plugin' }
        @{ Label = 'a GitHub address'; Text = "url = 'https://github.com/other/plugin.git'"; Plugin = 'other/plugin' }
        @{ Label = 'a fork of a listed plugin'; Text = "'other/core.nvim'"; Plugin = 'other/core.nvim' }
        @{ Label = 'a listed name in other capitals'; Text = "'Owner/core.nvim'"; Plugin = 'Owner/core.nvim' }
    ) {
        Write-SpecFixture -Root $root -Specs @{
            'core.lua'  = $script:CoreSpec
            'extra.lua' = $script:ExtraSpec
            'other.lua' = "-- A comment.`nreturn {`n  { $Text },`n}`n"
        }

        $findings = @(Test-PluginSpec -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\config\lua\plugins\other.lua'
        $findings[0].Line | Should -Be 3
        $findings[0].Message | Should -BeLike "*$Plugin*not*PLUGINS.md*"
    }

    It 'fails when a plugin file has lazy.nvim, which lua/config/lazy.lua starts' {
        Write-SpecFixture -Root $root -Specs @{
            'core.lua'  = $script:CoreSpec
            'extra.lua' = $script:ExtraSpec
            'lazy.lua'  = "return { 'folke/lazy.nvim' }`n"
        }

        $findings = @(Test-PluginSpec -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\config\lua\plugins\lazy.lua'
        $findings[0].Line | Should -Be 1
        $findings[0].Message | Should -BeLike '*lazy.nvim*lua/config/lazy.lua*'
    }

    It 'reads files in subfolders' {
        Write-SpecFixture -Root $root -Specs @{ 'core\init.lua' = $script:CoreSpec; 'extra.lua' = $script:ExtraSpec }

        @(Test-PluginSpec -Root $root).Count | Should -Be 0
    }

    It 'ignores names in comments, and quotes and dashes inside strings' {
        $spec = @(
            "-- It's like 'other/one'."
            "--[[ 'other/two'"
            "'other/three' ]]"
            'return {'
            "  desc = 'it\'s -- not a comment', 'owner/core.nvim', -- 'other/four'"
            "  file = 'some/path/other.lua', command = 'a/b c',"
            '}'
        ) -join "`n"
        Write-SpecFixture -Root $root -Specs @{ 'core.lua' = $spec; 'extra.lua' = $script:ExtraSpec }

        @(Test-PluginSpec -Root $root) | ForEach-Object { $_.Message } | Should -BeNullOrEmpty
    }

    It 'does not count a plugin that is only in a comment' {
        Write-SpecFixture -Root $root -Specs @{ 'core.lua' = "-- 'owner/core.nvim'`nreturn {}`n"; 'extra.lua' = $script:ExtraSpec }

        @(Test-PluginSpec -Root $root).Line | Should -Be 8
    }

    It 'fails when the plugin files exist without PLUGINS.md' {
        Write-FixtureText -Root $root -RelativePath 'src\config\lua\plugins\core.lua' -Content $script:CoreSpec

        $findings = @(Test-PluginSpec -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Message | Should -BeLike '*docs/PLUGINS.md*not found*'
    }

    It 'is one of the checks the runner runs' {
        @(Get-ValidationCheck | Where-Object { $_.Command -eq 'Test-PluginSpec' }).Count | Should -Be 1
    }
}

Describe 'Test-PinsFile' {
    BeforeAll {
        # Line numbers in both files are asserted below.
        $script:PinsDocumentLines = @(
            '# Plugins'                                                            # 1
            ''                                                                     # 2
            '## Mason registry and tools'                                          # 3
            ''                                                                     # 4
            '- **Registry:** `github:owner/registry@2026-01-01-name`'              # 5
            ''                                                                     # 6
            '| Mason package | Role | Language | Version | Runtime needed |'       # 7
            '|---|---|---|---|---|'                                                # 8
            '| `server-one` (`one_ls`) | LSP | One | `v1.0.0` | PowerShell 7 |'    # 9
            '| `linter` | Linter | Two | `2.0.0` | None |'                         # 10
            ''                                                                     # 11
            '## Tree-sitter parsers'                                               # 12
            ''                                                                     # 13
            'Parsers installed: `one`, `two` (required by `other`), `three`.'      # 14
            ''                                                                     # 15
            'Pinned by a commit (`lua/parsers.lua`).'                              # 16
        )
        $script:PinsLines = @(
            '-- Pins.'                                                             # 1
            'return {'                                                             # 2
            "  mason_registry = 'github:owner/registry@2026-01-01-name',"          # 3
            ''                                                                     # 4
            '  mason_tools = {'                                                    # 5
            "    ['server-one'] = 'v1.0.0',"                                       # 6
            "    ['linter'] = '2.0.0',"                                            # 7
            '  },'                                                                 # 8
            ''                                                                     # 9
            '  treesitter_parsers = {'                                             # 10
            "    'one',"                                                           # 11
            "    'two',"                                                           # 12
            "    'three',"                                                         # 13
            '  },'                                                                 # 14
            '}'                                                                    # 15
        )

        function Write-PinsFixture {
            param([string] $Root, [string[]] $Document, [string[]] $Pins)

            if ($Document) {
                Write-FixtureText -Root $Root -RelativePath 'docs\PLUGINS.md' -Content (($Document -join "`n") + "`n")
            }
            if ($Pins) {
                Write-FixtureText -Root $Root -RelativePath 'src\config\lua\config\pins.lua' -Content (($Pins -join "`n") + "`n")
            }
        }
    }

    BeforeEach {
        $root = New-FixtureRoot
    }

    It 'passes when pins.lua matches PLUGINS.md' {
        Write-PinsFixture -Root $root -Document $script:PinsDocumentLines -Pins $script:PinsLines

        @(Test-PinsFile -Root $root).Count | Should -Be 0
    }

    It 'passes when neither file exists' {
        @(Test-PinsFile -Root $root).Count | Should -Be 0
    }

    It 'fails on a different <Field> with the PLUGINS.md line and both values' -ForEach @(
        @{ Field = 'registry'; Line = 5; Find = '2026-01-01-name'; Replace = '2026-02-02-other' }
        @{ Field = 'tool version'; Line = 9; Find = 'v1.0.0'; Replace = 'v1.0.1' }
    ) {
        $pins = $script:PinsLines | ForEach-Object { $_.Replace($Find, $Replace) }
        Write-PinsFixture -Root $root -Document $script:PinsDocumentLines -Pins $pins

        $findings = @(Test-PinsFile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\PLUGINS.md'
        $findings[0].Line | Should -Be $Line
        $findings[0].Message | Should -BeLike "*$Find*$Replace*"
    }

    It 'fails when pins.lua lacks the <Kind> <Name>, with the PLUGINS.md line' -ForEach @(
        @{ Kind = 'registry'; Name = 'github:owner/registry@2026-01-01-name'; Line = 5 }
        @{ Kind = 'tool'; Name = 'linter'; Line = 10 }
        @{ Kind = 'parser'; Name = 'two'; Line = 14 }
    ) {
        $pins = $script:PinsLines | Where-Object { -not $_.Contains("'$Name'") }
        Write-PinsFixture -Root $root -Document $script:PinsDocumentLines -Pins $pins

        $findings = @(Test-PinsFile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'docs\PLUGINS.md'
        $findings[0].Line | Should -Be $Line
        $findings[0].Message | Should -BeLike "*$Name*"
    }

    It 'fails when pins.lua has the extra <Kind> <Name>, with its line' -ForEach @(
        @{ Kind = 'tool'; Name = 'linter'; Line = 7; Find = '| `linter` | Linter | Two | `2.0.0` | None |' }
        @{ Kind = 'parser'; Name = 'three'; Line = 13; Find = ', `three`' }
    ) {
        $document = $script:PinsDocumentLines | ForEach-Object { $_.Replace($Find, '') }
        Write-PinsFixture -Root $root -Document $document -Pins $script:PinsLines

        $findings = @(Test-PinsFile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Path | Should -Be 'src\config\lua\config\pins.lua'
        $findings[0].Line | Should -Be $Line
        $findings[0].Message | Should -BeLike "*$Name*"
    }

    It 'does not count a parser named only in parentheses as installed' {
        $pins = $script:PinsLines | ForEach-Object { $_.Replace("'three'", "'other'") }
        Write-PinsFixture -Root $root -Document $script:PinsDocumentLines -Pins $pins

        @(Test-PinsFile -Root $root | Where-Object { $_.Message -like '*other*' }).Count | Should -Be 1
    }

    It 'fails on a line it cannot read: <Text>' -ForEach @(
        @{ Text = "    linter = '2.0.0'," }
        @{ Text = "    ['linter'] = latest," }
    ) {
        $pins = @($script:PinsLines)
        $pins[6] = $Text
        Write-PinsFixture -Root $root -Document $script:PinsDocumentLines -Pins $pins

        $findings = @(Test-PinsFile -Root $root)

        @($findings | Where-Object { $_.Path -eq 'src\config\lua\config\pins.lua' -and $_.Line -eq 7 -and
                $_.Message -like '*format*' }).Count | Should -Be 1
    }

    It 'fails when PLUGINS.md has no <Missing> line' -ForEach @(
        @{ Missing = 'Registry'; Pattern = '- **Registry:**' }
        @{ Missing = 'Parsers installed'; Pattern = 'Parsers installed:' }
    ) {
        $document = $script:PinsDocumentLines | Where-Object { -not $_.StartsWith($Pattern) }
        Write-PinsFixture -Root $root -Document $document -Pins $script:PinsLines

        @(Test-PinsFile -Root $root | Where-Object { $_.Path -eq 'docs\PLUGINS.md' -and
                $_.Message -like "*$Missing*" }).Count | Should -Be 1
    }

    It 'fails when only <Present> exists' -ForEach @(
        @{ Present = 'PLUGINS.md'; Missing = 'src/config/lua/config/pins.lua' }
        @{ Present = 'pins.lua'; Missing = 'docs/PLUGINS.md' }
    ) {
        if ($Present -eq 'PLUGINS.md') {
            Write-PinsFixture -Root $root -Document $script:PinsDocumentLines
        }
        else {
            Write-PinsFixture -Root $root -Pins $script:PinsLines
        }

        $findings = @(Test-PinsFile -Root $root)

        $findings.Count | Should -Be 1
        $findings[0].Message | Should -BeLike "*$Missing*not found*"
    }

    It 'is one of the checks the runner runs' {
        @(Get-ValidationCheck | Where-Object { $_.Command -eq 'Test-PinsFile' }).Count | Should -Be 1
    }
}

Describe 'Test-GitHubActionsRun' {
    BeforeEach {
        $script:savedGitHubActions = $env:GITHUB_ACTIONS
    }

    AfterEach {
        $env:GITHUB_ACTIONS = $script:savedGitHubActions
    }

    It 'returns <Expected> when GITHUB_ACTIONS is <Label>' -ForEach @(
        @{ Label = 'true'; Value = 'true'; Expected = $true }
        @{ Label = 'unset'; Value = $null; Expected = $false }
        @{ Label = 'false'; Value = 'false'; Expected = $false }
    ) {
        $env:GITHUB_ACTIONS = $Value

        Test-GitHubActionsRun | Should -Be $Expected
    }
}

Describe 'Get-ValidationFile' {
    It 'skips the .git and TestResults folders' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Keep.md' -Content 'a'
        Write-FixtureText -Root $root -RelativePath '.git\Skip.md' -Content 'a'
        Write-FixtureText -Root $root -RelativePath 'TestResults\Skip.md' -Content 'a'
        Write-FixtureText -Root $root -RelativePath 'docs\Keep.md' -Content 'a'

        $paths = @(Get-ValidationFile -Root $root -Extension '.md' | ForEach-Object { $_.Path } | Sort-Object)

        $paths | Should -Be @('docs\Keep.md', 'Keep.md')
    }
}

Describe 'ConvertTo-GitHubAnnotation' {
    It 'builds an error annotation with a forward-slash path, the line, and the check as title' {
        $finding = New-ValidationFinding -Path 'scripts\Bad.ps1' -Line 2 -Message 'Unexpected token.'

        ConvertTo-GitHubAnnotation -CheckName 'PowerShell 5.1 syntax' -Finding $finding |
            Should -Be '::error file=scripts/Bad.ps1,line=2,title=PowerShell 5.1 syntax::Unexpected token.'
    }

    It 'escapes characters that GitHub treats as separators' {
        $finding = New-ValidationFinding -Path 'docs\a,b.md' -Line 1 -Message "100% done`r`nnext line"

        ConvertTo-GitHubAnnotation -CheckName 'Links: a, b' -Finding $finding |
            Should -Be '::error file=docs/a%2Cb.md,line=1,title=Links%3A a%2C b::100%25 done%0D%0Anext line'
    }

    It 'builds an annotation without a file for a check that could not run' {
        ConvertTo-GitHubAnnotation -CheckName 'UTF-8 without BOM' -Message 'The check could not run: disk read failed' |
            Should -Be '::error title=UTF-8 without BOM::The check could not run: disk read failed'
    }
}

Describe 'Invoke-Validation' {
    BeforeEach {
        Mock Write-ValidationLine { }
        Mock Test-WindowsPowerShellHost { $true }
        # Pinned, so the tests behave the same locally and in GitHub Actions.
        Mock Test-GitHubActionsRun { $false }
    }

    It 'also writes a GitHub annotation for each finding when running in GitHub Actions' {
        Mock Test-GitHubActionsRun { $true }
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'scripts\Bad.ps1' -Content "`$a = 1`r`n`$b = `$a ?? 1`r`n"

        Invoke-Validation -Root $root | Should -Be 1

        Should -Invoke Write-ValidationLine -ParameterFilter { $Message -like '*scripts\Bad.ps1:2: *' }
        Should -Invoke Write-ValidationLine -ParameterFilter {
            $Message -like '::error file=scripts/Bad.ps1,line=2,title=PowerShell 5.1 syntax::*'
        }
    }

    It 'writes a GitHub annotation for a check that could not run, in GitHub Actions' {
        Mock Test-GitHubActionsRun { $true }
        Mock Test-FileEncoding { throw 'disk read failed' }

        Invoke-Validation -Root (New-FixtureRoot) | Should -Be 1

        Should -Invoke Write-ValidationLine -Times 1 -Exactly -ParameterFilter {
            $Message -eq '::error title=UTF-8 without BOM::The check could not run: disk read failed'
        }
    }

    It 'writes no GitHub annotations outside GitHub Actions' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'scripts\Bad.ps1' -Content "`$b = `$a ?? 1`r`n"

        Invoke-Validation -Root $root | Should -Be 1

        Should -Invoke Write-ValidationLine -Times 0 -ParameterFilter { $Message -like '::*' }
    }

    It 'returns 0 and reports every check as passed when all checks pass' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Good.ps1' -Content "'plain'`r`n"

        Invoke-Validation -Root $root | Should -Be 0

        foreach ($check in Get-ValidationCheck) {
            Should -Invoke Write-ValidationLine -Times 1 -Exactly -ParameterFilter {
                $Message -eq "PASS  $($check.Name)"
            }
        }
    }

    It 'returns 1 and reports file and line when a check fails' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'scripts\Bad.ps1' -Content "`$a = 1`r`n`$b = `$a ?? 1`r`n"

        Invoke-Validation -Root $root | Should -Be 1

        Should -Invoke Write-ValidationLine -ParameterFilter { $Message -like 'FAIL  PowerShell 5.1 syntax*' }
        Should -Invoke Write-ValidationLine -ParameterFilter { $Message -like '*scripts\Bad.ps1:2: *' }
    }

    It 'returns 1 and reports the file when a configuration file has CRLF line endings' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'src\config\init.lua' -Content "-- a`r`n"

        Invoke-Validation -Root $root | Should -Be 1

        Should -Invoke Write-ValidationLine -ParameterFilter { $Message -eq 'FAIL  Configuration line endings' }
        Should -Invoke Write-ValidationLine -ParameterFilter { $Message -like '*src\config\init.lua:1: *' }
    }

    It 'runs every check even when an earlier check fails' {
        $root = New-FixtureRoot
        Write-FixtureText -Root $root -RelativePath 'Bad.ps1' -Content '$b = $a ?? 1'

        Invoke-Validation -Root $root | Out-Null

        Should -Invoke Write-ValidationLine -ParameterFilter { $Message -like 'PASS  No hardcoded user paths*' }
        Should -Invoke Write-ValidationLine -ParameterFilter { $Message -like 'PASS  UTF-8 without BOM*' }
    }

    It 'returns 1 and reports the error when a check throws' {
        $root = New-FixtureRoot
        Mock Test-FileEncoding { throw 'disk read failed' }

        Invoke-Validation -Root $root | Should -Be 1

        Should -Invoke Write-ValidationLine -ParameterFilter {
            $Message -like 'FAIL  UTF-8 without BOM*' -or $Message -like '*disk read failed*'
        } -Times 2 -Exactly
    }

    It 'returns 2 and runs no checks outside Windows PowerShell 5.1' {
        Mock Test-WindowsPowerShellHost { $false }
        Mock Test-PowerShellSyntax { }
        Mock Write-RunnerError { }

        Invoke-Validation -Root $TestDrive | Should -Be 2

        Should -Invoke Test-PowerShellSyntax -Times 0
        Should -Invoke Write-RunnerError -Times 1 -ParameterFilter { $Message -like '*Windows PowerShell 5.1*' }
    }

    It 'returns 2 when the root folder does not exist' {
        Mock Write-RunnerError { }

        Invoke-Validation -Root (Join-Path $TestDrive 'missing') | Should -Be 2

        Should -Invoke Write-RunnerError -Times 1 -ParameterFilter { $Message -like '*not found*' }
    }
}
