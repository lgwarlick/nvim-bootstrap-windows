#Requires -Version 5.1
# Unit tests for the module skeleton: manifest, module settings, and the wrapper stubs.

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $manifestPath = Join-Path $repoRoot 'src\NeovimBootstrap.psd1'
    Import-Module (Join-Path $repoRoot 'tests\TestHelpers.psm1') -Force
    Import-ModuleUnderTest
}

AfterAll {
    Remove-Module -Name NeovimBootstrap, TestHelpers -Force -ErrorAction SilentlyContinue
}

Describe 'NeovimBootstrap manifest' {
    BeforeAll {
        $manifest = Test-ModuleManifest -Path $manifestPath -ErrorAction Stop
        $data = Import-PowerShellDataFile -LiteralPath $manifestPath
    }

    It 'requires Windows PowerShell 5.1' {
        $manifest.PowerShellVersion | Should -Be ([version] '5.1')
    }

    It 'uses NeovimBootstrap.psm1 as its root module' {
        $manifest.RootModule | Should -Be 'NeovimBootstrap.psm1'
    }

    It 'lists <Key> explicitly, without wildcards' -ForEach @(
        @{ Key = 'FunctionsToExport' }
        @{ Key = 'CmdletsToExport' }
        @{ Key = 'VariablesToExport' }
        @{ Key = 'AliasesToExport' }
    ) {
        $data.ContainsKey($Key) | Should -BeTrue
        @($data[$Key]) -match '\*' | Should -BeNullOrEmpty
    }

    It 'exports exactly the functions it lists' {
        $exported = @((Get-Module NeovimBootstrap).ExportedFunctions.Keys | Sort-Object)

        $exported -join ',' | Should -Be (@($data.FunctionsToExport | Sort-Object) -join ',')
    }
}

Describe 'NeovimBootstrap module settings' {
    It 'runs in strict mode' {
        { InModuleScope NeovimBootstrap { $variableThatWasNeverSet } } | Should -Throw '*variableThatWasNeverSet*'
    }

    It 'rejects missing properties, as strict mode 2.0 and later do' {
        { InModuleScope NeovimBootstrap { ([pscustomobject] @{ A = 1 }).Missing } } | Should -Throw '*Missing*'
    }

    It 'stops on errors' {
        InModuleScope NeovimBootstrap { $ErrorActionPreference } | Should -Be 'Stop'
    }
}

Describe 'Wrapper stubs' {
    It 'Invoke-WinGet takes a command, package ID, and version, and supports -WhatIf' {
        $parameters = InModuleScope NeovimBootstrap { (Get-Command Invoke-WinGet).Parameters }

        foreach ($name in 'Command', 'Id', 'Version', 'WhatIf') {
            $parameters.Keys | Should -Contain $name
        }
    }

    It 'Invoke-WinGet throws "not implemented"' {
        { InModuleScope NeovimBootstrap { Invoke-WinGet -Command list -Id 'Neovim.Neovim' } } |
            Should -Throw '*not implemented*'
    }

    It 'Invoke-NeovimHeadless takes arguments and a timeout' {
        $parameters = InModuleScope NeovimBootstrap { (Get-Command Invoke-NeovimHeadless).Parameters }

        foreach ($name in 'ArgumentList', 'TimeoutSeconds') {
            $parameters.Keys | Should -Contain $name
        }
    }

    It 'Invoke-NeovimHeadless throws "not implemented"' {
        { InModuleScope NeovimBootstrap { Invoke-NeovimHeadless -ArgumentList '--version' -TimeoutSeconds 10 } } |
            Should -Throw '*not implemented*'
    }

    It 'can be mocked inside the module' {
        Mock -ModuleName NeovimBootstrap Invoke-WinGet { 'mocked' }

        InModuleScope NeovimBootstrap { Invoke-WinGet -Command show -Id 'Neovim.Neovim' } | Should -Be 'mocked'
        Should -Invoke -ModuleName NeovimBootstrap Invoke-WinGet -Times 1 -Exactly
    }
}
