#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the project's static checks.

.DESCRIPTION
    Runs a list of independent checks over the repository files. Every check runs, even when an earlier one fails.
    Each check reports PASS or FAIL; each failure is listed as <file>:<line>: <message>.

    Checks:
      PowerShell 5.1 syntax    Every .ps1, .psm1, and .psd1 file parses with the Windows PowerShell 5.1 parser,
                               which rejects PowerShell 7-only syntax (NFR-01).
      PSScriptAnalyzer         PSScriptAnalyzer 1.25.0 reports nothing for any PowerShell file (ADR-027). Files
                               under tests\ use tests\PSScriptAnalyzerSettings.psd1; others the default rules.
      No hardcoded user paths  No PowerShell, Lua, or JSON file contains a literal user-profile path such as
                               C:\Users\<name> (NFR-03).
      UTF-8 without BOM        Markdown, PowerShell, and Lua files are valid UTF-8 without a byte order mark.
      Markdown links           Relative links in Markdown files point to files or folders that exist, and anchors
                               on Markdown targets match a heading there.
      Requirement and          Every FR-, NFR-, and ADR- ID mentioned in a Markdown, PowerShell, Lua, or YAML file
      decision IDs             is defined in docs/REQUIREMENTS.md (table rows) or docs/DECISIONS.md (headings).
      Release manifest         src/ReleaseManifest.psd1 has the release version and the Tier A and Tier B WinGet IDs
                               and versions in docs/COMPATIBILITY.md, and nothing else (ADR-018).
      Plugin lockfile          src/config/lazy-lock.json has the plugins and commits in the plugin tables of
                               docs/PLUGINS.md, and nothing else (FR-41, ADR-018).
      Plugin spec files        Every plugin in the plugin tables of docs/PLUGINS.md is in exactly one file under
                               src/config/lua/plugins/, and no other plugin is. lazy.nvim is in none: it is started by
                               src/config/lua/config/lazy.lua (FR-41, ADR-019).
      Tool and parser pins     src/config/lua/config/pins.lua has the Mason registry, Mason tool versions, and
                               tree-sitter parsers in docs/PLUGINS.md, and nothing else (ADR-018).
      No file deletion in src  No PowerShell file under src\ calls Remove-Item or its aliases, [IO.File]::Delete, or
                               [IO.Directory]::Delete (NFR-04, FR-62), except inside Remove-EmptyBackupFolder (ADR-028).

    The folders .git and TestResults are skipped.

    In GitHub Actions (GITHUB_ACTIONS is 'true'), each failure is also written as an error annotation, which GitHub
    shows on the file and line in the pull request (issue #38).

    Exit codes:
      0  Every check passed.
      1  At least one check failed.
      2  The run could not start: the host is not Windows PowerShell 5.1, or the root folder does not exist.

.PARAMETER Root
    Folder to check. Default: the repository root. Used by the runner's own tests.

.EXAMPLE
    scripts\Invoke-Validation.ps1
#>
[CmdletBinding()]
param(
    [string] $Root
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Computed here, not as a parameter default: Windows PowerShell 5.1 leaves $PSScriptRoot empty in param defaults.
if (-not $Root) {
    $Root = Split-Path -Parent $PSScriptRoot
}

$script:SkippedFolders = @('.git', 'TestResults')
$script:PowerShellExtensions = @('.ps1', '.psm1', '.psd1')
$script:ScriptAnalyzerVersion = [version] '1.25.0'

# File-deleting commands (with their aliases), and .NET types whose static Delete method removes files or folders.
# -contains compares without case, as PowerShell resolves command and type names.
$script:DeletingCommands = @('Remove-Item', 'rm', 'ri', 'rd', 'rmdir', 'del', 'erase')
$script:DeletingTypes = @('IO.File', 'System.IO.File', 'IO.Directory', 'System.IO.Directory')
# The only functions in src\ allowed to delete: the empty folder of a failed backup (ADR-028).
$script:DeletionAllowedFunctions = @('Remove-EmptyBackupFolder')

# The tables in docs/PLUGINS.md that list the approved plugins.
$script:PluginTableHeadings = @('Core plugins', 'Quality of life plugins', 'Plugin dependencies')

# A drive letter, \Users\ or /Users/, then a name. A name starting with a character that marks a placeholder or a
# variable (<name>, $env:USERNAME, %USERNAME%) is not a literal path.
$script:UserPathPattern = '(?i)\b[a-z]:[\\/]Users[\\/][^\\/\s<>$%''"`]+'

function Write-RunnerError {
    <#
    .SYNOPSIS
        Writes a message for the user to the error stream without a PowerShell error record.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Message
    )

    $Host.UI.WriteErrorLine($Message)
}

function Write-ValidationLine {
    <#
    .SYNOPSIS
        Writes one line of the validation report.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Message
    )

    $Host.UI.WriteLine($Message)
}

function Test-WindowsPowerShellHost {
    <#
    .SYNOPSIS
        Returns $true when running in Windows PowerShell 5.1, whose parser the syntax check depends on.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $edition = if ($PSVersionTable.ContainsKey('PSEdition')) { $PSVersionTable.PSEdition } else { 'Desktop' }
    return ($edition -eq 'Desktop' -and $PSVersionTable.PSVersion.Major -eq 5 -and
        $PSVersionTable.PSVersion.Minor -eq 1)
}

function New-ValidationFinding {
    <#
    .SYNOPSIS
        Returns one validation finding: a file, a line, and a message.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only builds and returns an object; changes nothing.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [int] $Line,
        [Parameter(Mandatory)] [string] $Message
    )

    [pscustomobject] @{
        Path    = $Path
        Line    = $Line
        Message = $Message
    }
}

function Get-ValidationFile {
    <#
    .SYNOPSIS
        Returns the files under Root with the given extensions, skipping the .git and TestResults folders.
        Each result has FullName and Path (relative to Root).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root,
        [Parameter(Mandatory)] [string[]] $Extension
    )

    $rootPath = (Resolve-Path -LiteralPath $Root).ProviderPath.TrimEnd('\')
    $pending = New-Object System.Collections.Generic.Stack[string]
    $pending.Push($rootPath)

    while ($pending.Count -gt 0) {
        $folder = $pending.Pop()
        foreach ($item in Get-ChildItem -LiteralPath $folder -Force) {
            if ($item.PSIsContainer) {
                if ($script:SkippedFolders -notcontains $item.Name) {
                    $pending.Push($item.FullName)
                }
            }
            elseif ($Extension -contains $item.Extension) {
                [pscustomobject] @{
                    FullName = $item.FullName
                    Path     = $item.FullName.Substring($rootPath.Length + 1)
                }
            }
        }
    }
}

function Test-PowerShellSyntax {
    <#
    .SYNOPSIS
        Returns a finding for every parse error in the PowerShell files under Root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    foreach ($file in Get-ValidationFile -Root $Root -Extension $script:PowerShellExtensions) {
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref] $tokens, [ref] $errors) |
            Out-Null
        foreach ($parseError in $errors) {
            New-ValidationFinding -Path $file.Path -Line $parseError.Extent.StartLineNumber `
                -Message $parseError.Message
        }
    }
}

function Test-ScriptAnalyzer {
    <#
    .SYNOPSIS
        Returns a finding for every PSScriptAnalyzer 1.25.0 result in the PowerShell files under Root (ADR-027).
        Files under tests\ use the settings in tests\PSScriptAnalyzerSettings.psd1; all other files use the
        default rules. Throws with the install command when that version is not installed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $available = @(Get-Module -ListAvailable -Name PSScriptAnalyzer |
        Where-Object { $_.Version -eq $script:ScriptAnalyzerVersion })
    if ($available.Count -eq 0) {
        throw ("PSScriptAnalyzer {0} is not installed. Install it with: Install-Module -Name PSScriptAnalyzer " +
            "-RequiredVersion {0} -Repository PSGallery -Scope CurrentUser") -f $script:ScriptAnalyzerVersion
    }
    Import-Module -Name PSScriptAnalyzer -RequiredVersion $script:ScriptAnalyzerVersion

    $testSettings = Join-Path $Root 'tests\PSScriptAnalyzerSettings.psd1'
    foreach ($file in Get-ValidationFile -Root $Root -Extension $script:PowerShellExtensions) {
        $arguments = @{ Path = $file.FullName }
        if ($file.Path.StartsWith('tests\') -and (Test-Path -LiteralPath $testSettings -PathType Leaf)) {
            $arguments.Settings = $testSettings
        }
        # PSScriptAnalyzer 1.25.0 sometimes throws a NullReferenceException on the first module file of a run: its
        # rules run on parallel threads and share command metadata that is not thread-safe on first use. Such a
        # failure is retried; any other error, or a third failure, stops the check.
        $records = @()
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                $records = @(Invoke-ScriptAnalyzer @arguments)
                break
            }
            catch {
                if ($attempt -eq 3 -or $_.Exception -isnot [System.NullReferenceException]) {
                    throw
                }
            }
        }
        foreach ($record in $records) {
            New-ValidationFinding -Path $file.Path -Line $record.Line `
                -Message ('{0}: {1}' -f $record.RuleName, $record.Message)
        }
    }
}

function Test-HardcodedUserPath {
    <#
    .SYNOPSIS
        Returns a finding for every literal user-profile path in the PowerShell, Lua, and JSON files under Root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $extensions = $script:PowerShellExtensions + @('.lua', '.json')
    foreach ($file in Get-ValidationFile -Root $Root -Extension $extensions) {
        $lineNumber = 0
        foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
            $lineNumber++
            foreach ($match in [regex]::Matches($line, $script:UserPathPattern)) {
                New-ValidationFinding -Path $file.Path -Line $lineNumber `
                    -Message ("Hardcoded user-profile path '{0}'; resolve it from the environment." -f $match.Value)
            }
        }
    }
}

function Test-DeletionAllowed {
    <#
    .SYNOPSIS
        Returns $true when a syntax node is inside a function allowed to delete (ADR-028), compared by exact name.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [System.Management.Automation.Language.Ast] $Node
    )

    for ($parent = $Node.Parent; $parent; $parent = $parent.Parent) {
        if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
            return ($script:DeletionAllowedFunctions -contains $parent.Name)
        }
    }
    return $false
}

function Test-NoFileDeletion {
    <#
    .SYNOPSIS
        Returns a finding for every file-deleting command in the PowerShell files under src\ (NFR-04, FR-62):
        Remove-Item and its aliases, and [IO.File]::Delete or [IO.Directory]::Delete. Uses the parser, so the words
        in comments and strings do not count.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $source = Join-Path $Root 'src'
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        return
    }
    foreach ($file in Get-ValidationFile -Root $source -Extension $script:PowerShellExtensions) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref] $tokens, [ref] $errors)
        $path = Join-Path 'src' $file.Path

        $commands = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
        foreach ($command in $commands) {
            $name = $command.GetCommandName()
            if (-not $name) {
                continue
            }
            $shortName = $name.Substring($name.LastIndexOf('\') + 1)
            if ($script:DeletingCommands -contains $shortName -and -not (Test-DeletionAllowed -Node $command)) {
                New-ValidationFinding -Path $path -Line $command.Extent.StartLineNumber `
                    -Message "File-deleting command '$name'; the bootstrapper never deletes files (NFR-04, FR-62)."
            }
        }

        $calls = $ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Static -and
                $node.Expression -is [System.Management.Automation.Language.TypeExpressionAst] -and
                $node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                $node.Member.Value -eq 'Delete'
            }, $true)
        foreach ($call in $calls) {
            if ($script:DeletingTypes -contains $call.Expression.TypeName.FullName -and -not (Test-DeletionAllowed -Node $call)) {
                New-ValidationFinding -Path $path -Line $call.Extent.StartLineNumber `
                    -Message ("File-deleting call '{0}'; the bootstrapper never deletes files (NFR-04, FR-62)." -f
                        $call.Extent.Text)
            }
        }
    }
}

function Get-LineNumberAtByte {
    <#
    .SYNOPSIS
        Returns the 1-based line number of the byte at Index.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] [byte[]] $Bytes,
        [Parameter(Mandatory)] [int] $Index
    )

    $line = 1
    $end = [Math]::Min($Index, $Bytes.Length)
    for ($i = 0; $i -lt $end; $i++) {
        if ($Bytes[$i] -eq 0x0A) {
            $line++
        }
    }
    return $line
}

function Test-FileEncoding {
    <#
    .SYNOPSIS
        Returns a finding for every Markdown, PowerShell, or Lua file under Root that is not UTF-8 without a BOM.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $strictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
    $extensions = @('.md') + $script:PowerShellExtensions + @('.lua')
    foreach ($file in Get-ValidationFile -Root $Root -Extension $extensions) {
        [byte[]] $bytes = [System.IO.File]::ReadAllBytes($file.FullName)

        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            New-ValidationFinding -Path $file.Path -Line 1 -Message 'UTF-8 with a byte order mark; save without it.'
            continue
        }
        if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or
                ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) {
            New-ValidationFinding -Path $file.Path -Line 1 -Message 'UTF-16; save as UTF-8 without a byte order mark.'
            continue
        }

        try {
            $strictUtf8.GetString($bytes) | Out-Null
        }
        catch [System.Text.DecoderFallbackException] {
            $index = $_.Exception.Index
            $line = if ($index -ge 0) { Get-LineNumberAtByte -Bytes $bytes -Index $index } else { 1 }
            New-ValidationFinding -Path $file.Path -Line $line `
                -Message 'Contains bytes that are not valid UTF-8; save as UTF-8 without a byte order mark.'
        }
    }
}

function Test-ConfigurationLineEnding {
    <#
    .SYNOPSIS
        Returns a finding for every file under src\config that has a CRLF line ending, at its first such line.
        The configuration is compared and deployed byte for byte, so its line endings must be the same (LF) in
        every checkout; .gitattributes fixes them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $rootPath = (Resolve-Path -LiteralPath $Root).ProviderPath.TrimEnd('\')
    $configPath = Join-Path $rootPath 'src\config'
    if (-not (Test-Path -LiteralPath $configPath -PathType Container)) {
        return
    }

    foreach ($item in Get-ChildItem -LiteralPath $configPath -Recurse -Force -File) {
        [byte[]] $bytes = [System.IO.File]::ReadAllBytes($item.FullName)
        for ($i = 0; $i -lt $bytes.Length - 1; $i++) {
            if ($bytes[$i] -eq 0x0D -and $bytes[$i + 1] -eq 0x0A) {
                New-ValidationFinding -Path $item.FullName.Substring($rootPath.Length + 1) `
                    -Line (Get-LineNumberAtByte -Bytes $bytes -Index $i) `
                    -Message 'CRLF line ending; files under src\config must use LF (see .gitattributes).'
                break
            }
        }
    }
}

function Get-MarkdownLine {
    <#
    .SYNOPSIS
        Returns the lines of a Markdown file that are outside fenced code blocks. Each result has Number (1-based)
        and Text.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $fence = $null
    $number = 0
    foreach ($text in [System.IO.File]::ReadAllLines($Path)) {
        $number++
        $match = [regex]::Match($text, '^ {0,3}(`{3,}|~{3,})')
        if ($null -eq $fence) {
            if ($match.Success) {
                $fence = $match.Groups[1].Value
                continue
            }
            [pscustomobject] @{ Number = $number; Text = $text }
        }
        elseif ($match.Success -and $match.Groups[1].Value[0] -eq $fence[0] -and
            $match.Groups[1].Value.Length -ge $fence.Length -and
            $text.Trim().Length -eq $match.Groups[1].Value.Length) {
            $fence = $null
        }
    }
}

function ConvertTo-HeadingAnchor {
    <#
    .SYNOPSIS
        Returns the anchor GitHub generates for a heading: lower case, punctuation removed, spaces turned into
        hyphens. Duplicate suffixes (-1, -2) are added by Get-MarkdownAnchor.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Text
    )

    $slug = $Text.ToLowerInvariant() -replace '[^\p{L}\p{M}\p{N}\p{Pc} -]', ''
    return $slug.Replace(' ', '-')
}

function Get-MarkdownAnchor {
    <#
    .SYNOPSIS
        Returns the anchors a Markdown file defines: one per heading, as GitHub generates them, and any explicit
        id or name attribute in HTML.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $counts = @{}
    foreach ($line in Get-MarkdownLine -Path $Path) {
        $heading = [regex]::Match($line.Text, '^ {0,3}#{1,6}[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$')
        if ($heading.Success) {
            $anchor = ConvertTo-HeadingAnchor -Text $heading.Groups[1].Value
            if ($counts.ContainsKey($anchor)) {
                $counts[$anchor]++
                '{0}-{1}' -f $anchor, $counts[$anchor]
            }
            else {
                $counts[$anchor] = 0
                $anchor
            }
        }
        foreach ($html in [regex]::Matches($line.Text, '<[a-zA-Z][^>]*\s(?:id|name)\s*=\s*"([^"]+)"')) {
            $html.Groups[1].Value
        }
    }
}

function Get-MarkdownLinkTarget {
    <#
    .SYNOPSIS
        Returns the link targets on one line of Markdown: inline links, images, and reference definitions.
        Inline code is skipped.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Text
    )

    $withoutCode = [regex]::Replace($Text, '(`+).*?\1', '')

    $definition = [regex]::Match($withoutCode, '^ {0,3}\[[^\]]+\]:[ \t]*(<[^>]*>|\S+)')
    if ($definition.Success) {
        $definition.Groups[1].Value.Trim('<', '>')
    }
    $inlinePattern = '!?\[[^\]]*\]\([ \t]*(<[^>]*>|[^)\s]+)(?:[ \t]+"[^"]*")?[ \t]*\)'
    foreach ($link in [regex]::Matches($withoutCode, $inlinePattern)) {
        $link.Groups[1].Value.Trim('<', '>')
    }
}

function Test-MarkdownLink {
    <#
    .SYNOPSIS
        Returns a finding for every relative link in the Markdown files under Root whose target does not exist, or
        whose anchor matches no heading in the target Markdown file. External links (with a scheme such as https:)
        and links in code are skipped.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $rootPath = (Resolve-Path -LiteralPath $Root).ProviderPath.TrimEnd('\')
    $anchorCache = @{}

    foreach ($file in Get-ValidationFile -Root $Root -Extension '.md') {
        $folder = Split-Path -Parent $file.FullName
        foreach ($line in Get-MarkdownLine -Path $file.FullName) {
            foreach ($target in Get-MarkdownLinkTarget -Text $line.Text) {
                if ($target -match '^[a-zA-Z][a-zA-Z0-9+.-]*:') {
                    continue
                }

                $hashIndex = $target.IndexOf('#')
                $pathPart = if ($hashIndex -ge 0) { $target.Substring(0, $hashIndex) } else { $target }
                $anchor = ''
                if ($hashIndex -ge 0) {
                    $anchor = [uri]::UnescapeDataString($target.Substring($hashIndex + 1))
                }

                if ($pathPart -eq '') {
                    $resolved = $file.FullName
                }
                else {
                    $relative = [uri]::UnescapeDataString($pathPart).Replace('/', '\')
                    $base = if ($relative.StartsWith('\')) { $rootPath } else { $folder }
                    try {
                        $resolved = [System.IO.Path]::GetFullPath((Join-Path $base $relative.TrimStart('\')))
                    }
                    catch {
                        $resolved = $null
                    }
                    if ($null -eq $resolved -or -not ([System.IO.File]::Exists($resolved) -or
                            [System.IO.Directory]::Exists($resolved))) {
                        New-ValidationFinding -Path $file.Path -Line $line.Number `
                            -Message ("Link target '{0}' does not exist." -f $target)
                        continue
                    }
                }

                if ($anchor -eq '' -or [System.IO.Path]::GetExtension($resolved) -ne '.md' -or
                    -not [System.IO.File]::Exists($resolved)) {
                    continue
                }
                if (-not $anchorCache.ContainsKey($resolved)) {
                    $anchorCache[$resolved] = @(Get-MarkdownAnchor -Path $resolved)
                }
                if ($anchorCache[$resolved] -cnotcontains $anchor) {
                    New-ValidationFinding -Path $file.Path -Line $line.Number `
                        -Message ("Link '{0}': no heading or anchor '#{1}' in the target file." -f $target, $anchor)
                }
            }
        }
    }
}

function Test-DocumentId {
    <#
    .SYNOPSIS
        Returns a finding for every FR-, NFR-, or ADR- reference in the Markdown, PowerShell, Lua, and YAML files
        under Root that names an ID no document defines. FR- and NFR- IDs are defined by the first cell of a table
        row in docs/REQUIREMENTS.md; ADR- IDs by a heading in docs/DECISIONS.md. References in fenced code blocks
        in Markdown files are skipped.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $defined = New-Object 'System.Collections.Generic.HashSet[string]'

    $requirementsPath = Join-Path $Root 'docs\REQUIREMENTS.md'
    if (Test-Path -LiteralPath $requirementsPath -PathType Leaf) {
        foreach ($line in Get-MarkdownLine -Path $requirementsPath) {
            $row = [regex]::Match($line.Text, '^\s*\|\s*(N?FR-\d+)\s*\|')
            if ($row.Success) {
                $defined.Add($row.Groups[1].Value) | Out-Null
            }
        }
    }

    $decisionsPath = Join-Path $Root 'docs\DECISIONS.md'
    if (Test-Path -LiteralPath $decisionsPath -PathType Leaf) {
        foreach ($line in Get-MarkdownLine -Path $decisionsPath) {
            $heading = [regex]::Match($line.Text, '^ {0,3}#{1,6}[ \t]+(ADR-\d+)\b')
            if ($heading.Success) {
                $defined.Add($heading.Groups[1].Value) | Out-Null
            }
        }
    }

    $extensions = @('.md') + $script:PowerShellExtensions + @('.lua', '.yml')
    foreach ($file in Get-ValidationFile -Root $Root -Extension $extensions) {
        if ($file.Path.EndsWith('.md')) {
            $lines = Get-MarkdownLine -Path $file.FullName
        }
        else {
            $number = 0
            $lines = foreach ($text in [System.IO.File]::ReadAllLines($file.FullName)) {
                $number++
                [pscustomobject] @{ Number = $number; Text = $text }
            }
        }

        foreach ($line in $lines) {
            foreach ($reference in [regex]::Matches($line.Text, '\b(?:N?FR|ADR)-\d+\b')) {
                if ($defined.Contains($reference.Value)) {
                    continue
                }
                $document = 'docs/REQUIREMENTS.md'
                if ($reference.Value.StartsWith('ADR-')) {
                    $document = 'docs/DECISIONS.md'
                }
                New-ValidationFinding -Path $file.Path -Line $line.Number `
                    -Message ("'{0}' is not defined in {1}." -f $reference.Value, $document)
            }
        }
    }
}

function Get-MarkdownTableRow {
    <#
    .SYNOPSIS
        Returns the rows of the first table under the level-2 heading that starts with Heading in a Markdown file.
        Each result has Line and Cells (a hashtable keyed by column header, values with backticks and ** removed).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Heading
    )

    $inSection = $false
    $headers = $null
    foreach ($line in Get-MarkdownLine -Path $Path) {
        if ($line.Text -match '^ {0,3}##[ \t]') {
            if ($inSection) {
                break
            }
            $inSection = $line.Text -match ('^ {0,3}##[ \t]+' + [regex]::Escape($Heading))
            continue
        }
        if (-not $inSection) {
            continue
        }
        if ($line.Text -notmatch '^\s*\|') {
            if ($null -ne $headers) {
                break
            }
            continue
        }

        $cells = @($line.Text.Trim().Trim('|').Split('|') | ForEach-Object { $_.Trim().Replace('**', '') })
        if ($null -eq $headers) {
            $headers = $cells
            continue
        }
        if ($line.Text -match '^\s*\|[\s:|-]+\|\s*$') {
            continue
        }
        $row = @{}
        for ($i = 0; $i -lt [Math]::Min($headers.Count, $cells.Count); $i++) {
            $row[$headers[$i]] = $cells[$i]
        }
        [pscustomobject] @{ Line = $line.Number; Cells = $row }
    }
}

function Test-ReleaseManifest {
    <#
    .SYNOPSIS
        Returns a finding for every difference between src/ReleaseManifest.psd1 and the release version, Tier A table,
        and Tier B table in docs/COMPATIBILITY.md (ADR-018). Packages are matched by WinGet ID, exactly. Rows without
        a WinGet ID in backticks (such as Mason) are not in the manifest. Passes when neither file exists.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $documentPath = 'docs\COMPATIBILITY.md'
    $manifestPath = 'src\ReleaseManifest.psd1'
    $documentFile = Join-Path $Root $documentPath
    $manifestFile = Join-Path $Root $manifestPath
    $hasDocument = Test-Path -LiteralPath $documentFile -PathType Leaf
    $hasManifest = Test-Path -LiteralPath $manifestFile -PathType Leaf

    if (-not $hasDocument -and -not $hasManifest) {
        return
    }
    if (-not $hasManifest) {
        New-ValidationFinding -Path $documentPath -Line 1 -Message 'src/ReleaseManifest.psd1 not found; it mirrors this document.'
        return
    }
    if (-not $hasDocument) {
        New-ValidationFinding -Path $manifestPath -Line 1 -Message 'docs/COMPATIBILITY.md not found; this manifest mirrors it.'
        return
    }

    try {
        $manifest = Import-PowerShellDataFile -LiteralPath $manifestFile
    }
    catch {
        New-ValidationFinding -Path $manifestPath -Line 1 -Message "The manifest could not be read: $($_.Exception.Message)"
        return
    }
    $manifestText = [System.IO.File]::ReadAllLines($manifestFile)
    $findManifestLine = {
        param([string] $WinGetId)
        for ($i = 0; $i -lt $manifestText.Count; $i++) {
            if ($manifestText[$i].Contains("'$WinGetId'")) {
                return $i + 1
            }
        }
        return 1
    }
    $describe = { param($Value) if ($null -eq $Value -or [string] $Value -eq '') { 'none' } else { "'$Value'" } }

    # Release version.
    $releaseLine = Get-MarkdownLine -Path $documentFile | Where-Object { $_.Text -match '\*\*Release:\*\*' } |
        Select-Object -First 1
    if ($null -ne $releaseLine) {
        $documentRelease = ([regex]::Match($releaseLine.Text, '\*\*Release:\*\*\s*([^\s]+)')).Groups[1].Value
        if ([string] $manifest['ReleaseVersion'] -cne $documentRelease) {
            New-ValidationFinding -Path $documentPath -Line $releaseLine.Number -Message (("Release version: " +
                "COMPATIBILITY.md has '{0}', src/ReleaseManifest.psd1 has {1}.") -f $documentRelease,
                (& $describe $manifest['ReleaseVersion']))
        }
    }

    # Each tier: the document's column for each manifest field.
    $tiers = @(
        @{
            Heading = 'Tier A'
            Entries = @(@($manifest['Neovim'], $manifest['TreeSitterCli']) | Where-Object { $_ -is [hashtable] })
            Fields  = [ordered] @{ Version = 'Version' }
        }
        @{
            Heading = 'Tier B'
            Entries = @(@($manifest['Dependencies']) | Where-Object { $_ -is [hashtable] })
            Fields  = [ordered] @{ Minimum = 'MinimumVersion'; Tested = 'TestedVersion' }
        }
    )

    foreach ($tier in $tiers) {
        $matched = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($row in Get-MarkdownTableRow -Path $documentFile -Heading $tier.Heading) {
            $idMatch = [regex]::Match([string] $row.Cells['WinGet ID'], '`([^`]+)`')
            if (-not $idMatch.Success) {
                continue
            }
            $winGetId = $idMatch.Groups[1].Value
            $entry = @($tier.Entries | Where-Object { [string] $_['WinGetId'] -ceq $winGetId }) | Select-Object -First 1
            if ($null -eq $entry) {
                New-ValidationFinding -Path $documentPath -Line $row.Line -Message (("{0} is in the {1} table but " +
                    "not in the {1} part of src/ReleaseManifest.psd1.") -f $winGetId, $tier.Heading)
                continue
            }
            $matched.Add($winGetId) | Out-Null

            foreach ($column in $tier.Fields.Keys) {
                $field = $tier.Fields[$column]
                $documentValue = ([string] $row.Cells[$column]).Trim()
                if ($documentValue -like 'None*') {
                    $documentValue = ''
                }
                $manifestValue = [string] $entry[$field]
                if ($manifestValue -cne $documentValue) {
                    New-ValidationFinding -Path $documentPath -Line $row.Line -Message (("{0} {1}: COMPATIBILITY.md " +
                        "has {2}, src/ReleaseManifest.psd1 has {3}.") -f $winGetId, $column.ToLowerInvariant(),
                        (& $describe $documentValue), (& $describe $manifestValue))
                }
            }
        }

        foreach ($entry in $tier.Entries) {
            $winGetId = [string] $entry['WinGetId']
            if (-not $matched.Contains($winGetId)) {
                New-ValidationFinding -Path $manifestPath -Line (& $findManifestLine $winGetId) -Message (("{0} is " +
                    "in the {1} part of the manifest but not in the {1} table of docs/COMPATIBILITY.md.") -f $winGetId,
                    $tier.Heading)
            }
        }
    }
}

function Test-PluginLockfile {
    <#
    .SYNOPSIS
        Returns a finding for every difference between src/config/lazy-lock.json and the three plugin tables in
        docs/PLUGINS.md (FR-41, ADR-018): a missing plugin, an extra plugin, or a different commit. Plugins are
        matched by repository name, exactly. Each lockfile entry must be on one line with a branch and a full commit,
        as lazy.nvim writes it. Passes when neither file exists.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $documentPath = 'docs\PLUGINS.md'
    $lockPath = 'src\config\lazy-lock.json'
    $documentFile = Join-Path $Root $documentPath
    $lockFile = Join-Path $Root $lockPath
    $hasDocument = Test-Path -LiteralPath $documentFile -PathType Leaf
    $hasLock = Test-Path -LiteralPath $lockFile -PathType Leaf

    if (-not $hasDocument -and -not $hasLock) {
        return
    }
    if (-not $hasLock) {
        New-ValidationFinding -Path $documentPath -Line 1 -Message 'src/config/lazy-lock.json not found; it mirrors this document.'
        return
    }
    if (-not $hasDocument) {
        New-ValidationFinding -Path $lockPath -Line 1 -Message 'docs/PLUGINS.md not found; this lockfile mirrors it.'
        return
    }

    $lockJson = $null
    try {
        $lockText = [System.IO.File]::ReadAllText($lockFile)
        if ($lockText.Trim() -ne '') {
            $lockJson = ConvertFrom-Json -InputObject $lockText
        }
    }
    catch {
        $lockJson = $null
    }
    if ($null -eq $lockJson) {
        New-ValidationFinding -Path $lockPath -Line 1 -Message 'The lockfile is empty or not valid JSON.'
        return
    }

    # Read line by line, because ConvertFrom-Json gives no line numbers.
    $locked = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $number = 0
    foreach ($text in [System.IO.File]::ReadAllLines($lockFile)) {
        $number++
        if ($text -match '^\s*[{}]?\s*$') {
            continue
        }
        $entry = [regex]::Match($text,
            '^  "(?<name>[^"]+)": \{ "branch": "[^"]+", "commit": "(?<commit>[0-9a-f]{40})" \},?$')
        if (-not $entry.Success) {
            New-ValidationFinding -Path $lockPath -Line $number -Message ('The line is not in the format lazy.nvim ' +
                'writes: "<plugin>": { "branch": "<branch>", "commit": "<40-character commit>" }.')
            continue
        }
        $locked[$entry.Groups['name'].Value] = [pscustomobject] @{
            Line   = $number
            Commit = $entry.Groups['commit'].Value
        }
    }

    $documented = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($heading in $script:PluginTableHeadings) {
        foreach ($row in Get-MarkdownTableRow -Path $documentFile -Heading $heading) {
            $plugin = [regex]::Match([string] $row.Cells['Plugin'], '^\[[^/\]]+/([^\]]+)\]')
            $commit = [regex]::Match([string] $row.Cells['Commit'], '^`([0-9a-f]{40})`$')
            if ($plugin.Success) {
                $documented.Add($plugin.Groups[1].Value) | Out-Null
            }
            if (-not $plugin.Success -or -not $commit.Success) {
                New-ValidationFinding -Path $documentPath -Line $row.Line -Message ("The '$heading' row needs a " +
                    'linked owner/name plugin and a full 40-character commit in backticks.')
                continue
            }

            $name = $plugin.Groups[1].Value
            $documentCommit = $commit.Groups[1].Value
            if (-not $locked.ContainsKey($name)) {
                New-ValidationFinding -Path $documentPath -Line $row.Line `
                    -Message "$name is in PLUGINS.md but not in src/config/lazy-lock.json."
            }
            elseif ($locked[$name].Commit -cne $documentCommit) {
                New-ValidationFinding -Path $documentPath -Line $row.Line -Message (("{0} commit: PLUGINS.md has " +
                    "'{1}', src/config/lazy-lock.json has '{2}'.") -f $name, $documentCommit, $locked[$name].Commit)
            }
        }
    }

    foreach ($name in $locked.Keys) {
        if (-not $documented.Contains($name)) {
            New-ValidationFinding -Path $lockPath -Line $locked[$name].Line `
                -Message "$name is in the lockfile but not in the plugin tables of docs/PLUGINS.md."
        }
    }
}

function Get-LuaPluginReference {
    <#
    .SYNOPSIS
        Returns the Name (owner/name) and Line of every plugin named in a Lua file, without running Lua. A plugin is a
        string that is only owner/name, or the GitHub address of one. Comments are skipped.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    # Comments are matched too, so that a quote in a comment or dashes in a string cannot be mistaken for the other.
    $tokenPattern = @(
        '--\[(?<level>=*)\[.*?\]\k<level>\]'                             # a long comment
        '--[^\r\n]*'                                                     # a comment
        '(?<quote>[''"])(?<text>(?:\\.|(?!\k<quote>)[^\\\r\n])*)\k<quote>' # a quoted string
        '\[(?<level>=*)\[(?<text>.*?)\]\k<level>\]'                      # a long string
    ) -join '|'
    $pluginPattern = '^(?:https://github\.com/|git@github\.com:)?(?<name>[\w-]+/[\w.-]+?)(?:\.git)?/?$'

    $content = [System.IO.File]::ReadAllText($Path)
    foreach ($token in [regex]::Matches($content, $tokenPattern, 'Singleline')) {
        if (-not $token.Groups['text'].Success) {
            continue
        }
        $plugin = [regex]::Match($token.Groups['text'].Value, $pluginPattern)
        if ($plugin.Success) {
            [pscustomobject] @{
                Name = $plugin.Groups['name'].Value
                Line = $content.Substring(0, $token.Index).Split("`n").Count
            }
        }
    }
}

function Test-PluginSpec {
    <#
    .SYNOPSIS
        Returns a finding for every plugin in the plugin tables of docs/PLUGINS.md that is not in exactly one file
        under src/config/lua/plugins/, and for every other plugin named there (FR-41, ADR-019). lazy.nvim must be in
        no file, because src/config/lua/config/lazy.lua starts it. Plugins are matched by owner and name, exactly.
        Passes when neither the document nor a plugin file exists.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $documentPath = 'docs\PLUGINS.md'
    $specFolder = 'src\config\lua\plugins'
    $manager = 'folke/lazy.nvim'
    $documentFile = Join-Path $Root $documentPath
    $specRoot = Join-Path $Root $specFolder
    $specFiles = @()
    if (Test-Path -LiteralPath $specRoot -PathType Container) {
        $specFiles = @(Get-ChildItem -LiteralPath $specRoot -Recurse -File -Filter '*.lua' | Sort-Object -Property FullName)
    }

    if (-not (Test-Path -LiteralPath $documentFile -PathType Leaf)) {
        if ($specFiles.Count -gt 0) {
            New-ValidationFinding -Path $specFolder -Line 1 -Message 'docs/PLUGINS.md not found; it lists the approved plugins.'
        }
        return
    }

    # The line of each plugin. Test-PluginLockfile reports a row that is not in the expected format.
    $documented = New-Object 'System.Collections.Generic.Dictionary[string,int]'
    foreach ($heading in $script:PluginTableHeadings) {
        foreach ($row in Get-MarkdownTableRow -Path $documentFile -Heading $heading) {
            $plugin = [regex]::Match([string] $row.Cells['Plugin'], '^\[([^/\]]+/[^\]]+)\]')
            if ($plugin.Success) {
                $documented[$plugin.Groups[1].Value] = $row.Line
            }
        }
    }

    # The first file of each plugin. A plugin can be named more than once in that file, for example as a dependency.
    $firstFile = New-Object 'System.Collections.Generic.Dictionary[string,string]'
    foreach ($file in $specFiles) {
        $relativePath = $specFolder + $file.FullName.Substring((Get-Item -LiteralPath $specRoot).FullName.Length)
        $reported = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($reference in Get-LuaPluginReference -Path $file.FullName) {
            $name = $reference.Name
            $message = $null
            if ($name -ceq $manager) {
                $message = "$name must not be in a plugin file; src/config/lua/config/lazy.lua starts it."
            }
            elseif (-not $documented.ContainsKey($name)) {
                $message = "$name is not in the plugin tables of docs/PLUGINS.md."
            }
            elseif (-not $firstFile.ContainsKey($name)) {
                $firstFile[$name] = $relativePath
            }
            elseif ($firstFile[$name] -ne $relativePath) {
                $message = "$name is also in $($firstFile[$name]); a plugin belongs in exactly one plugin file."
            }

            if ($message -and $reported.Add($name)) {
                New-ValidationFinding -Path $relativePath -Line $reference.Line -Message $message
            }
        }
    }

    foreach ($name in $documented.Keys) {
        if ($name -cne $manager -and -not $firstFile.ContainsKey($name)) {
            New-ValidationFinding -Path $documentPath -Line $documented[$name] `
                -Message "$name is in PLUGINS.md but in no file under src/config/lua/plugins/."
        }
    }
}

function Read-PinsFile {
    <#
    .SYNOPSIS
        Reads src/config/lua/config/pins.lua line by line, without running Lua. Returns Registry ($null or an object
        with Value and Line), Tools and Parsers (dictionaries of such objects, keyed by name), and UnreadableLines
        (the numbers of lines that are not in the format the file uses).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    $registry = $null
    $tools = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $parsers = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $unreadable = New-Object 'System.Collections.Generic.List[int]'
    $section = ''
    $number = 0

    foreach ($text in [System.IO.File]::ReadAllLines($Path)) {
        $number++
        if ($text -match '^\s*(--.*)?$') {
            continue
        }

        if ($section -eq '') {
            if ($text -cmatch "^  mason_registry = '([^']+)',$") {
                $registry = [pscustomobject] @{ Value = $Matches[1]; Line = $number }
            }
            elseif ($text -cmatch '^  (mason_tools|treesitter_parsers) = \{$') {
                $section = $Matches[1]
            }
            elseif ($text -cnotmatch '^(return \{|\})$') {
                $unreadable.Add($number)
            }
        }
        elseif ($text -eq '  },') {
            $section = ''
        }
        elseif ($section -eq 'mason_tools' -and $text -match "^    \['([^']+)'\] = '([^']+)',$") {
            $tools[$Matches[1]] = [pscustomobject] @{ Value = $Matches[2]; Line = $number }
        }
        elseif ($section -eq 'treesitter_parsers' -and $text -match "^    '([^']+)',$") {
            $parsers[$Matches[1]] = [pscustomobject] @{ Value = $Matches[1]; Line = $number }
        }
        else {
            $unreadable.Add($number)
        }
    }

    [pscustomobject] @{ Registry = $registry; Tools = $tools; Parsers = $parsers; UnreadableLines = $unreadable }
}

function Test-PinsFile {
    <#
    .SYNOPSIS
        Returns a finding for every difference between src/config/lua/config/pins.lua and docs/PLUGINS.md (ADR-018):
        the Mason registry, the Mason tools and their versions, and the tree-sitter parsers. Names are compared
        exactly. Passes when neither file exists.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $documentPath = 'docs\PLUGINS.md'
    $pinsPath = 'src\config\lua\config\pins.lua'
    $documentFile = Join-Path $Root $documentPath
    $pinsFile = Join-Path $Root $pinsPath
    $hasDocument = Test-Path -LiteralPath $documentFile -PathType Leaf
    $hasPins = Test-Path -LiteralPath $pinsFile -PathType Leaf

    if (-not $hasDocument -and -not $hasPins) {
        return
    }
    if (-not $hasPins) {
        New-ValidationFinding -Path $documentPath -Line 1 -Message 'src/config/lua/config/pins.lua not found; it mirrors this document.'
        return
    }
    if (-not $hasDocument) {
        New-ValidationFinding -Path $pinsPath -Line 1 -Message 'docs/PLUGINS.md not found; this file mirrors it.'
        return
    }

    $pins = Read-PinsFile -Path $pinsFile
    foreach ($number in $pins.UnreadableLines) {
        New-ValidationFinding -Path $pinsPath -Line $number `
            -Message 'The line is not in the format of pins.lua, so its pins cannot be checked.'
    }

    # Mason registry.
    $registryLine = $null
    $parsersLine = $null
    foreach ($line in Get-MarkdownLine -Path $documentFile) {
        if ($null -eq $registryLine -and $line.Text -match '^- \*\*Registry:\*\* `([^`]+)`') {
            $registryLine = [pscustomobject] @{ Value = $Matches[1]; Line = $line.Number }
        }
        elseif ($null -eq $parsersLine -and $line.Text -match '^Parsers installed:(.+)$') {
            # Names in parentheses explain why a parser is needed; they are not entries of the list.
            $names = [regex]::Matches(($Matches[1] -replace '\([^)]*\)', ''), '`([^`]+)`')
            $parsersLine = [pscustomobject] @{
                Value = @($names | ForEach-Object { $_.Groups[1].Value })
                Line  = $line.Number
            }
        }
    }
    if ($null -eq $registryLine) {
        New-ValidationFinding -Path $documentPath -Line 1 -Message "No '- **Registry:**' line with the Mason registry was found."
    }
    elseif ($null -eq $pins.Registry -or $pins.Registry.Value -cne $registryLine.Value) {
        $pinned = if ($null -eq $pins.Registry) { 'none' } else { "'$($pins.Registry.Value)'" }
        New-ValidationFinding -Path $documentPath -Line $registryLine.Line `
            -Message "Mason registry: PLUGINS.md has '$($registryLine.Value)', pins.lua has $pinned."
    }

    # Mason tools.
    $documentedTools = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($row in Get-MarkdownTableRow -Path $documentFile -Heading 'Mason registry and tools') {
        $tool = [regex]::Match([string] $row.Cells['Mason package'], '^`([^`]+)`')
        $version = [regex]::Match([string] $row.Cells['Version'], '^`([^`]+)`$')
        if ($tool.Success) {
            $documentedTools.Add($tool.Groups[1].Value) | Out-Null
        }
        if (-not $tool.Success -or -not $version.Success) {
            New-ValidationFinding -Path $documentPath -Line $row.Line `
                -Message 'The Mason tool row needs a package name and a version in backticks.'
            continue
        }

        $name = $tool.Groups[1].Value
        $documentVersion = $version.Groups[1].Value
        if (-not $pins.Tools.ContainsKey($name)) {
            New-ValidationFinding -Path $documentPath -Line $row.Line `
                -Message "Mason tool $name is in PLUGINS.md but not in pins.lua."
        }
        elseif ($pins.Tools[$name].Value -cne $documentVersion) {
            New-ValidationFinding -Path $documentPath -Line $row.Line -Message (("Mason tool {0} version: PLUGINS.md " +
                "has '{1}', pins.lua has '{2}'.") -f $name, $documentVersion, $pins.Tools[$name].Value)
        }
    }
    foreach ($name in $pins.Tools.Keys) {
        if (-not $documentedTools.Contains($name)) {
            New-ValidationFinding -Path $pinsPath -Line $pins.Tools[$name].Line `
                -Message "Mason tool $name is in pins.lua but not in the Mason table of docs/PLUGINS.md."
        }
    }

    # Tree-sitter parsers.
    if ($null -eq $parsersLine) {
        New-ValidationFinding -Path $documentPath -Line 1 -Message "No 'Parsers installed:' line was found."
        return
    }
    foreach ($name in $parsersLine.Value) {
        if (-not $pins.Parsers.ContainsKey($name)) {
            New-ValidationFinding -Path $documentPath -Line $parsersLine.Line `
                -Message "Tree-sitter parser $name is in PLUGINS.md but not in pins.lua."
        }
    }
    foreach ($name in $pins.Parsers.Keys) {
        if ($parsersLine.Value -cnotcontains $name) {
            New-ValidationFinding -Path $pinsPath -Line $pins.Parsers[$name].Line `
                -Message "Tree-sitter parser $name is in pins.lua but not in the parser list of docs/PLUGINS.md."
        }
    }
}

function Get-ValidationCheck {
    <#
    .SYNOPSIS
        Returns the checks to run, in order. Each check has a Name and the Command that returns its findings.
        Later checks (documents-vs-data checks) are added to this list.
    #>
    [CmdletBinding()]
    param()

    [pscustomobject] @{ Name = 'PowerShell 5.1 syntax'; Command = 'Test-PowerShellSyntax' }
    [pscustomobject] @{ Name = 'PSScriptAnalyzer'; Command = 'Test-ScriptAnalyzer' }
    [pscustomobject] @{ Name = 'No hardcoded user paths'; Command = 'Test-HardcodedUserPath' }
    [pscustomobject] @{ Name = 'UTF-8 without BOM'; Command = 'Test-FileEncoding' }
    [pscustomobject] @{ Name = 'Configuration line endings'; Command = 'Test-ConfigurationLineEnding' }
    [pscustomobject] @{ Name = 'Markdown links'; Command = 'Test-MarkdownLink' }
    [pscustomobject] @{ Name = 'Requirement and decision IDs'; Command = 'Test-DocumentId' }
    [pscustomobject] @{ Name = 'Release manifest'; Command = 'Test-ReleaseManifest' }
    [pscustomobject] @{ Name = 'Plugin lockfile'; Command = 'Test-PluginLockfile' }
    [pscustomobject] @{ Name = 'Plugin spec files'; Command = 'Test-PluginSpec' }
    [pscustomobject] @{ Name = 'Tool and parser pins'; Command = 'Test-PinsFile' }
    [pscustomobject] @{ Name = 'No file deletion in src'; Command = 'Test-NoFileDeletion' }
}

function Test-GitHubActionsRun {
    <#
    .SYNOPSIS
        Returns $true when running in GitHub Actions, which sets GITHUB_ACTIONS to 'true'.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return ($env:GITHUB_ACTIONS -eq 'true')
}

function ConvertTo-GitHubAnnotation {
    <#
    .SYNOPSIS
        Returns a GitHub Actions error annotation line, which GitHub shows on the file and line in a pull request
        (issue #38). Pass a Finding, or a Message for a check that could not run.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $CheckName,
        [Parameter(Mandatory, ParameterSetName = 'Finding')] [psobject] $Finding,
        [Parameter(Mandatory, ParameterSetName = 'Message')] [string] $Message
    )

    # GitHub's escaping: % and line breaks everywhere; also : and , inside property values.
    $escapeData = { param($Text) $Text.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A') }
    $escapeProperty = { param($Text) (& $escapeData $Text).Replace(':', '%3A').Replace(',', '%2C') }

    $title = & $escapeProperty $CheckName
    if ($PSCmdlet.ParameterSetName -eq 'Finding') {
        $file = & $escapeProperty $Finding.Path.Replace('\', '/')
        return '::error file={0},line={1},title={2}::{3}' -f $file, $Finding.Line, $title,
            (& $escapeData $Finding.Message)
    }
    return '::error title={0}::{1}' -f $title, (& $escapeData $Message)
}

function Invoke-Validation {
    <#
    .SYNOPSIS
        Runs every check over Root, writes the report, and returns the exit code.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    if (-not (Test-WindowsPowerShellHost)) {
        Write-RunnerError -Message ('Validation must run in Windows PowerShell 5.1 (powershell.exe), because the ' +
            'syntax check uses its parser. Current version: ' + $PSVersionTable.PSVersion)
        return 2
    }
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
        Write-RunnerError -Message "Validation root folder not found: $Root"
        return 2
    }

    $annotate = Test-GitHubActionsRun
    $failedCount = 0
    foreach ($check in Get-ValidationCheck) {
        try {
            $findings = @(& $check.Command -Root $Root)
            $errorMessage = $null
        }
        catch {
            $findings = @()
            $errorMessage = $_.Exception.Message
        }

        if ($null -ne $errorMessage) {
            $failedCount++
            Write-ValidationLine -Message "FAIL  $($check.Name)"
            Write-ValidationLine -Message "      The check could not run: $errorMessage"
            if ($annotate) {
                Write-ValidationLine -Message (ConvertTo-GitHubAnnotation -CheckName $check.Name `
                        -Message "The check could not run: $errorMessage")
            }
        }
        elseif ($findings.Count -gt 0) {
            $failedCount++
            Write-ValidationLine -Message "FAIL  $($check.Name)"
            foreach ($finding in $findings) {
                Write-ValidationLine -Message ('      {0}:{1}: {2}' -f $finding.Path, $finding.Line, $finding.Message)
                if ($annotate) {
                    Write-ValidationLine -Message (ConvertTo-GitHubAnnotation -CheckName $check.Name -Finding $finding)
                }
            }
        }
        else {
            Write-ValidationLine -Message "PASS  $($check.Name)"
        }
    }

    if ($failedCount -gt 0) {
        return 1
    }
    return 0
}

# When dot-sourced (by the runner's own unit tests), only define the functions above.
if ($MyInvocation.InvocationName -eq '.') {
    return
}

exit (Invoke-Validation -Root $Root)
