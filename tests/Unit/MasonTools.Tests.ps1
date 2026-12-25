#Requires -Version 5.1
# Unit tests for Install-MasonTools (PHASE-05-plugins.md, "Step 7"; FR-20, FR-71, ADR-009). Neovim is mocked and writes
# what Mason would leave in a sandbox: a receipt for each tool, and the registry's info.json.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.psm1') -Force
    Import-ModuleUnderTest

    function Write-TestTool {
        param([string] $Name, [string] $Version)

        $folder = Join-Path $masonRoot "packages\$Name"
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        # A scoped npm package has a second @, written as %40, in its ID.
        [System.IO.File]::WriteAllText((Join-Path $folder 'mason-receipt.json'),
            "{`"name`":`"$Name`",`"source`":{`"id`":`"pkg:npm/%40scope/$Name@$Version`"},`"schema_version`":`"2.0`"}")
    }

    function Write-TestRegistry {
        param([string] $Version = '2026-01-01-test')

        New-Item -ItemType Directory -Path $registryRoot -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $registryRoot 'registry.json'), '[]')
        [System.IO.File]::WriteAllText((Join-Path $registryRoot 'info.json'), "{`"version`":`"$Version`"}")
    }

    function Write-AllCurrent {
        Write-TestRegistry
        foreach ($name in $pinned.Keys) { Write-TestTool -Name $name -Version $pinned[$name] }
    }

    function Invoke-Install {
        param([hashtable] $Extra = @{})

        InModuleScope NeovimBootstrap -Parameters @{ Data = $data; Pins = $pinPath; Extra = $Extra } {
            param($Data, $Pins, $Extra) Install-MasonTools -DataPath $Data -PinPath $Pins @Extra
        }
    }
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'Install-MasonTools' {
    BeforeEach {
        $sandbox = Enter-TestSandbox -TestDrivePath $TestDrive
        $data = Join-Path $env:XDG_DATA_HOME 'nvim-data'
        $masonRoot = Join-Path $data 'mason'
        $registryRoot = Join-Path $masonRoot 'registries\github\example\tools'
        Assert-TestSandbox -TestDrivePath $TestDrive -Path $data

        $pinned = [ordered] @{ 'prettier' = '3.0.0'; 'tflint' = 'v0.1.0' }
        $pinPath = Join-Path $sandbox.Root 'pins.lua'
        $pinText = @"
return {
  mason_registry = 'github:example/tools@2026-01-01-test',

  -- A comment.
  mason_tools = {
    ['prettier'] = '3.0.0',
    ['tflint'] = 'v0.1.0',
  },

  treesitter_parsers = {
    'yaml',
  },
}
"@
        [System.IO.File]::WriteAllText($pinPath, $pinText)

        $originalInstall = $env:NVIM_BOOTSTRAP_INSTALL
        $env:NVIM_BOOTSTRAP_INSTALL = $null

        $starts = New-Object System.Collections.Generic.List[object]
        # What a start does. A test replaces this to make it fail or do less.
        $onStart = { Write-AllCurrent }
        Mock -ModuleName NeovimBootstrap Invoke-NeovimHeadless {
            $starts.Add([pscustomobject] @{
                    Arguments = $ArgumentList; Install = $env:NVIM_BOOTSTRAP_INSTALL; Timeout = $TimeoutSeconds })
            . $onStart
            [pscustomobject] @{ Output = @(); ErrorOutput = @('mason said this'); ExitCode = 0 }
        }
        Mock -ModuleName NeovimBootstrap Write-BootstrapMessage { }
    }

    AfterEach {
        $env:NVIM_BOOTSTRAP_INSTALL = $originalInstall
        Exit-TestSandbox -Sandbox $sandbox
    }

    It 'installs every tool at its pinned version after the registry (FR-20, ADR-009)' {
        $result = Invoke-Install

        $result.Status | Should -Be 'Installed'
        $result.Tools | Should -Be 'prettier', 'tflint'
        $starts.Count | Should -Be 1
        $starts[0].Arguments | Should -Be '+MasonUpdate',
            '+MasonInstall --force --quiet prettier@3.0.0 tflint@v0.1.0', '+qa!'
        $starts[0].Install | Should -Be '1'
        $starts[0].Timeout | Should -BeGreaterThan 0
        $env:NVIM_BOOTSTRAP_INSTALL | Should -BeNullOrEmpty
    }

    It 'starts no Neovim when everything is current (FR-70)' {
        Write-AllCurrent

        $result = Invoke-Install

        $result.Status | Should -Be 'Unchanged'
        $result.Tools | Should -BeNullOrEmpty
        $starts.Count | Should -Be 0
    }

    Context 'repair' {
        BeforeEach { Write-AllCurrent }

        It 'installs only a tool that <Case>' -ForEach @(
            @{ Case = 'is missing'; Break = { Rename-Item (Join-Path $masonRoot 'packages\tflint') 'other' } }
            @{ Case = 'has another version'; Break = { Write-TestTool 'tflint' 'v0.2.0' } }
            @{ Case = 'has a version that only ends the same'; Break = { Write-TestTool 'tflint' 'xv0.1.0' } }
            @{ Case = 'has no receipt (interrupted install)'; Break = {
                    Remove-Item (Join-Path $masonRoot 'packages\tflint\mason-receipt.json') } }
            @{ Case = 'has a damaged receipt'; Break = {
                    [System.IO.File]::WriteAllText((Join-Path $masonRoot 'packages\tflint\mason-receipt.json'), '{') } }
        ) {
            . $Break

            $result = Invoke-Install

            $result.Status | Should -Be 'Installed'
            $result.Tools | Should -Be 'tflint'
            $starts[0].Arguments | Should -Contain '+MasonInstall --force --quiet tflint@v0.1.0'
        }

        It 'downloads only the registry when it is <Case>' -ForEach @(
            @{ Case = 'missing'; Break = { Remove-Item $registryRoot -Recurse } }
            @{ Case = 'incomplete'; Break = { Remove-Item (Join-Path $registryRoot 'registry.json') } }
            @{ Case = 'at another version'; Break = { Write-TestRegistry -Version 'older' } }
        ) {
            . $Break

            $result = Invoke-Install

            $result.Status | Should -Be 'Installed'
            $result.Tools | Should -BeNullOrEmpty
            $starts[0].Arguments | Should -Be '+MasonUpdate', '+qa!'
        }
    }

    Context 'failures' {
        It 'reports a Neovim that <Case>' -ForEach @(
            @{ Case = 'fails'; Message = 'nvim failed with exit code 1.' }
            @{ Case = 'runs too long'; Message = 'nvim.exe did not finish within 5 seconds and was stopped.' }
        ) {
            $onStart = { throw $Message }

            { Invoke-Install } | Should -Throw "*$Message*"
            $env:NVIM_BOOTSTRAP_INSTALL | Should -BeNullOrEmpty
        }

        It 'fails, naming the tool and what Neovim said, when a tool still has the wrong version' {
            $onStart = { Write-AllCurrent; Write-TestTool 'tflint' 'v0.2.0' }

            { Invoke-Install } | Should -Throw '*tflint (found v0.2.0, pinned v0.1.0)*mason said this*'
        }

        It 'fails when a tool is still missing' {
            $onStart = { Write-TestRegistry; Write-TestTool 'prettier' '3.0.0' }

            { Invoke-Install } | Should -Throw '*tflint (missing, pinned v0.1.0)*'
        }

        It 'fails when the registry is not at its pinned version' {
            $onStart = { Write-AllCurrent; Write-TestRegistry -Version 'newer' }

            { Invoke-Install } | Should -Throw '*registry*2026-01-01-test*mason said this*'
        }

        It 'fails before starting Neovim when pins.lua has <Case>' -ForEach @(
            @{ Case = 'no registry'; Old = 'mason_registry'; New = 'other' }
            @{ Case = 'a tool in another format'; Old = "['tflint'] = 'v0.1.0'"; New = 'tflint = "v0.1.0"' }
            @{ Case = 'no tools'; Old = 'mason_tools'; New = 'other_tools' }
        ) {
            [System.IO.File]::WriteAllText($pinPath, $pinText.Replace($Old, $New))

            { Invoke-Install } | Should -Throw '*pins.lua*'
            $starts.Count | Should -Be 0
        }
    }

    Context '-WhatIf (FR-71)' {
        It 'reports what it would install without starting Neovim' {
            $result = Invoke-Install -Extra @{ WhatIf = $true }

            $result.Status | Should -Be 'WouldInstall'
            $result.Tools | Should -Be 'prettier', 'tflint'
            $starts.Count | Should -Be 0
            $masonRoot | Should -Not -Exist
        }

        It 'reports no change when everything is current' {
            Write-AllCurrent

            (Invoke-Install -Extra @{ WhatIf = $true }).Status | Should -Be 'Unchanged'
        }
    }

    It 'reads the release pins by default' {
        $result = InModuleScope NeovimBootstrap -Parameters @{ Data = $data } {
            param($Data) Install-MasonTools -DataPath $Data -WhatIf
        }

        $result.Tools | Should -Contain 'powershell-editor-services'
        $result.Tools.Count | Should -Be 6
    }
}
