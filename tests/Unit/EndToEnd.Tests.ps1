#Requires -Version 5.1
# Unit tests for the Windows Sandbox harness (tests\EndToEnd, ADR-021). Nothing here starts Windows Sandbox, downloads,
# or installs: those commands are mocked.

BeforeAll {
    $endToEndRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'EndToEnd'
    Import-Module (Join-Path $endToEndRoot 'EndToEnd.psm1') -Force
}

AfterAll {
    Remove-Module -Name EndToEnd -Force -ErrorAction SilentlyContinue
}

Describe 'New-SandboxConfiguration' {
    BeforeAll {
        $folders = @{ RepositoryPath = 'X:\repo & more'; CachePath = 'X:\cache'; ResultPath = 'X:\results' }
        $configuration = ([xml] (New-SandboxConfiguration @folders -Scenario 'WhatIf')).Configuration
        $mapped = @{}
        foreach ($folder in $configuration.MappedFolders.MappedFolder) { $mapped[$folder.HostFolder] = $folder }
    }

    It 'maps the repository and the downloads read-only, and only the results writable' {
        $mapped.Count | Should -Be 3
        $mapped['X:\repo & more'].ReadOnly | Should -Be 'true'
        $mapped['X:\cache'].ReadOnly | Should -Be 'true'
        $mapped['X:\results'].ReadOnly | Should -Be 'false'
    }

    It 'runs the setup script of the mapped repository at logon, with the scenario' {
        $command = $configuration.LogonCommand.Command
        $script = Join-Path $mapped['X:\repo & more'].SandboxFolder 'tests\EndToEnd\Initialize-Sandbox.ps1'
        $command | Should -BeLike "powershell.exe *-File $script -Scenario WhatIf"
    }

    It 'has a network, which WinGet needs, and shares no clipboard with the host' {
        $configuration.Networking | Should -Be 'Enable'
        $configuration.ClipboardRedirection | Should -Be 'Disable'
    }

    It 'passes -KeepOpen on' {
        $open = [xml] (New-SandboxConfiguration @folders -Scenario 'WhatIf' -KeepOpen)
        $open.Configuration.LogonCommand.Command | Should -BeLike '* -KeepOpen'
    }

    It 'rejects a scenario that has no script' {
        { New-SandboxConfiguration @folders -Scenario 'Missing' } | Should -Throw '*Missing*WhatIf*'
    }
}

Describe 'The guard against running on the host' {
    # This test itself runs outside Windows Sandbox.
    It 'stops <Command> outside Windows Sandbox, before it does anything' -ForEach @(
        @{ Command = 'Install-WinGetPackage'; Arguments = @{ CachePath = 'X:\cache' }; Uses = 'Add-AppxPackage' }
        @{ Command = 'Invoke-Bootstrapper'; Arguments = @{ RepositoryPath = 'X:\repo'; ResultPath = 'X:\results' }; Uses = 'Start-Process' }
        @{ Command = 'Stop-Sandbox'; Arguments = @{}; Uses = 'Stop-Computer' }
    ) {
        Mock -ModuleName EndToEnd $Uses { }

        { & $Command @Arguments } | Should -Throw '*only in Windows Sandbox*'

        Should -Invoke -ModuleName EndToEnd $Uses -Times 0 -Exactly
    }

    It 'comes first in the setup script' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $endToEndRoot 'Initialize-Sandbox.ps1'), [ref] $null, [ref] $null)
        $commands = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) |
                ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -notin 'Set-StrictMode', 'Join-Path' })
        $commands[0..1] | Should -Be 'Import-Module', 'Assert-Sandbox'
    }
}

Describe 'Test-SandboxOpen and Wait-SandboxClosed' {
    BeforeEach {
        # Get-Process as on Windows 11: the server keeps running in the background after the sandbox is closed.
        $script:processes = @('WindowsSandboxServer')
        Mock -ModuleName EndToEnd Get-Process {
            $script:processes | Where-Object { $process = $_; @($Name | Where-Object { $process -like $_ }).Count } |
                ForEach-Object { [pscustomobject] @{ Name = $_ } }
        }
        Mock -ModuleName EndToEnd Start-Sleep { $script:processes = @('WindowsSandboxServer') }
    }

    It 'is open while <_> runs' -ForEach 'WindowsSandboxRemoteSession', 'WindowsSandboxClient' {
        $script:processes += $_
        Test-SandboxOpen | Should -BeTrue
    }

    It 'is not open when only the background server runs' {
        Test-SandboxOpen | Should -BeFalse
    }

    It 'waits until the sandbox is closed' {
        $script:processes += 'WindowsSandboxRemoteSession'
        Wait-SandboxClosed -TimeoutSeconds 60 | Should -BeTrue
        Should -Invoke -ModuleName EndToEnd Start-Sleep -Times 1 -Exactly
    }

    It 'gives up after the timeout' {
        $script:processes += 'WindowsSandboxRemoteSession'
        Wait-SandboxClosed -TimeoutSeconds 0 | Should -BeFalse
    }
}

Describe 'Save-WinGetPackage' {
    BeforeEach {
        $cache = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $good = [System.Text.Encoding]::ASCII.GetBytes('good')
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $hash = -join ($sha.ComputeHash($good) | ForEach-Object { $_.ToString('x2') })
        $sha.Dispose()
        $script:content = 'good'
        Mock -ModuleName EndToEnd Import-PowerShellDataFile {
            @{ Version = 'v1'; Bundle = 'a.bin'; Dependencies = 'a.bin'; Files = @(@{ Name = 'a.bin'; Url = 'https://example.invalid/a.bin'; Sha256 = $hash }) }
        }
        Mock -ModuleName EndToEnd Invoke-Download { [System.IO.File]::WriteAllText($Path, $script:content) }
    }

    It 'downloads a file once' {
        Save-WinGetPackage -CachePath $cache
        Save-WinGetPackage -CachePath $cache

        [System.IO.File]::ReadAllText("$cache\a.bin") | Should -Be 'good'
        Should -Invoke -ModuleName EndToEnd Invoke-Download -Times 1 -Exactly
    }

    It 'replaces a cached file that has another hash' {
        New-Item -ItemType Directory -Path $cache | Out-Null
        [System.IO.File]::WriteAllText("$cache\a.bin", 'broken')

        Save-WinGetPackage -CachePath $cache

        [System.IO.File]::ReadAllText("$cache\a.bin") | Should -Be 'good'
    }

    It 'rejects a download that has another hash' {
        $script:content = 'tampered'

        { Save-WinGetPackage -CachePath $cache } | Should -Throw '*a.bin*SHA-256*'

        "$cache\a.bin" | Should -Not -Exist
    }

    It 'downloads nothing with -WhatIf' {
        Save-WinGetPackage -CachePath $cache -WhatIf

        $cache | Should -Not -Exist
        Should -Invoke -ModuleName EndToEnd Invoke-Download -Times 0 -Exactly
    }
}

Describe 'Write-SandboxResult and Wait-SandboxResult' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $folder | Out-Null
    }

    It 'brings the result back, passed when there are no problems' {
        Write-SandboxResult -ResultPath $folder -Result @{ Scenario = 'WhatIf'; Problems = @(); ExitCode = 0 }

        $result = Wait-SandboxResult -ResultPath $folder -TimeoutSeconds 1

        $result.Passed | Should -BeTrue
        $result.Scenario | Should -Be 'WhatIf'
        $result.ExitCode | Should -Be 0
    }

    It 'is not passed when there is a problem' {
        Write-SandboxResult -ResultPath $folder -Result @{ Scenario = 'WhatIf'; Problems = @('sample') }

        $result = Wait-SandboxResult -ResultPath $folder -TimeoutSeconds 1

        $result.Passed | Should -BeFalse
        $result.Problems | Should -Be 'sample'
    }

    It 'stops waiting after the timeout, and says where to look' {
        { Wait-SandboxResult -ResultPath $folder -TimeoutSeconds 0 } | Should -Throw "*no result*$folder*"
    }
}
