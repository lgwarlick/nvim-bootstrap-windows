#Requires -Version 5.1
# Unit tests for Get-ReleaseManifest (ADR-018). Broken manifests are written into TestDrive by each test; the
# repository's own manifest is only read.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    $script:Utf8NoBom = New-Object System.Text.UTF8Encoding $false

    function ConvertTo-DataFileText {
        # Renders strings, $null, hashtables, and arrays as PowerShell data file text.
        param([AllowNull()] [object] $Value)

        if ($null -eq $Value) {
            return '$null'
        }
        if ($Value -is [hashtable]) {
            $entries = foreach ($key in $Value.Keys) {
                '{0} = {1}' -f $key, (ConvertTo-DataFileText -Value $Value[$key])
            }
            return "@{`r`n" + ($entries -join "`r`n") + "`r`n}"
        }
        if ($Value -is [array]) {
            $items = foreach ($item in $Value) { ConvertTo-DataFileText -Value $item }
            return "@(`r`n" + ($items -join "`r`n") + "`r`n)"
        }
        return "'" + ([string] $Value).Replace("'", "''") + "'"
    }

    function Write-ManifestFile {
        param([hashtable] $Manifest, [string] $Text)

        if ($PSBoundParameters.ContainsKey('Manifest')) {
            $Text = ConvertTo-DataFileText -Value $Manifest
        }
        $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.psd1')
        [System.IO.File]::WriteAllText($path, $Text, $script:Utf8NoBom)
        return $path
    }

    function Get-ValidManifest {
        $manifest = Get-SampleReleaseManifest
        $manifest.Dependencies += @{
            Name = 'Extra'; WinGetId = 'Any.Extra'; Command = 'extra'; MinimumVersion = $null; TestedVersion = '26.06'
        }
        return $manifest
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Get-ReleaseManifest' {
    Context 'the manifest in the repository' {
        BeforeAll {
            $manifest = InModuleScope NeovimBootstrap { Get-ReleaseManifest }
        }

        It 'has a release version and the Tier A packages' {
            $manifest.ReleaseVersion | Should -Not -BeNullOrEmpty
            $manifest.Neovim.WinGetId | Should -Be 'Neovim.Neovim'
            $manifest.TreeSitterCli.WinGetId | Should -Be 'tree-sitter.tree-sitter-cli'
        }

        It 'lists every Tier B dependency in COMPATIBILITY.md, each with a command name' {
            $ids = @($manifest.Dependencies | ForEach-Object { $_.WinGetId } | Sort-Object)

            $ids -join ',' | Should -Be (@('Git.Git', 'Hashicorp.Terraform',
                    'OpenJS.NodeJS.LTS', 'Python.Python.3.14', 'zig.zig') -join ',')
            foreach ($dependency in $manifest.Dependencies) {
                $dependency.Command | Should -Not -BeNullOrEmpty
            }
        }

        It 'does not include 7-Zip, which nothing in the release uses (ADR-015)' {
            "$($manifest.Dependencies | ForEach-Object { $_.Name; $_.WinGetId; $_.Command })" | Should -Not -Match '7-?z'
        }
    }

    It 'returns the manifest at Path' {
        $path = Write-ManifestFile -Manifest (Get-ValidManifest)

        $manifest = InModuleScope NeovimBootstrap -Parameters @{ Path = $path } {
            param($Path)
            Get-ReleaseManifest -Path $Path
        }

        $manifest.Neovim.Version | Should -Be '0.12.6'
        @($manifest.Dependencies).Count | Should -Be 3
    }

    It 'accepts a dependency without a minimum version' {
        $path = Write-ManifestFile -Manifest (Get-ValidManifest)

        $manifest = InModuleScope NeovimBootstrap -Parameters @{ Path = $path } {
            param($Path)
            Get-ReleaseManifest -Path $Path
        }

        $extra = @($manifest.Dependencies | Where-Object { $_.WinGetId -eq 'Any.Extra' })[0]
        $extra.MinimumVersion | Should -BeNullOrEmpty
    }

    It 'fails when the file does not exist' {
        $path = Join-Path $TestDrive 'missing.psd1'

        { InModuleScope NeovimBootstrap -Parameters @{ Path = $path } { param($Path) Get-ReleaseManifest -Path $Path } } |
            Should -Throw '*not found*'
    }

    It 'fails when the file is not a valid data file' {
        $path = Write-ManifestFile -Text "@{ ReleaseVersion = Get-Date }`r`n"

        { InModuleScope NeovimBootstrap -Parameters @{ Path = $path } { param($Path) Get-ReleaseManifest -Path $Path } } |
            Should -Throw '*could not be read*'
    }

    It 'fails naming <Field> when it is missing' -ForEach @(
        @{ Field = 'ReleaseVersion'; Remove = { param($m) $m.Remove('ReleaseVersion') } }
        @{ Field = 'Neovim.Version'; Remove = { param($m) $m.Neovim.Remove('Version') } }
        @{ Field = 'TreeSitterCli.WinGetId'; Remove = { param($m) $m.TreeSitterCli.Remove('WinGetId') } }
        @{ Field = 'Dependencies'; Remove = { param($m) $m.Remove('Dependencies') } }
        @{ Field = 'Git: Command'; Remove = { param($m) $m.Dependencies[0].Remove('Command') } }
        @{ Field = 'Git: MinimumVersion'; Remove = { param($m) $m.Dependencies[0].Remove('MinimumVersion') } }
        @{ Field = 'Python: TestedVersion'; Remove = { param($m) $m.Dependencies[1].Remove('TestedVersion') } }
    ) {
        $manifest = Get-ValidManifest
        & $Remove $manifest
        $path = Write-ManifestFile -Manifest $manifest

        { InModuleScope NeovimBootstrap -Parameters @{ Path = $path } { param($Path) Get-ReleaseManifest -Path $Path } } |
            Should -Throw "*$Field*missing*"
    }

    It 'fails naming <Field> when its version does not parse' -ForEach @(
        @{ Field = 'ReleaseVersion'; Change = { param($m) $m.ReleaseVersion = 'one' } }
        @{ Field = 'Neovim.Version'; Change = { param($m) $m.Neovim.Version = '0.12.x' } }
        @{ Field = 'Git: MinimumVersion'; Change = { param($m) $m.Dependencies[0].MinimumVersion = 'latest' } }
        @{ Field = 'Python: TestedVersion'; Change = { param($m) $m.Dependencies[1].TestedVersion = '3' } }
    ) {
        $manifest = Get-ValidManifest
        & $Change $manifest
        $path = Write-ManifestFile -Manifest $manifest

        { InModuleScope NeovimBootstrap -Parameters @{ Path = $path } { param($Path) Get-ReleaseManifest -Path $Path } } |
            Should -Throw "*$Field*version*"
    }

    It 'fails when there are no dependencies' {
        $manifest = Get-ValidManifest
        $manifest.Dependencies = @()
        $path = Write-ManifestFile -Manifest $manifest

        { InModuleScope NeovimBootstrap -Parameters @{ Path = $path } { param($Path) Get-ReleaseManifest -Path $Path } } |
            Should -Throw '*Dependencies*'
    }

    It 'reports every problem at once' {
        $manifest = Get-ValidManifest
        $manifest.Remove('ReleaseVersion')
        $manifest.Neovim.Version = 'x'
        $path = Write-ManifestFile -Manifest $manifest

        $message = $null
        try {
            InModuleScope NeovimBootstrap -Parameters @{ Path = $path } { param($Path) Get-ReleaseManifest -Path $Path }
        }
        catch {
            $message = $_.Exception.Message
        }

        $message | Should -BeLike '*ReleaseVersion*'
        $message | Should -BeLike '*Neovim.Version*'
    }
}
