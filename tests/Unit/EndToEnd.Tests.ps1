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
        @{ Command = 'Invoke-Bootstrapper'; Arguments = @{ SourcePath = 'X:\src'; ResultPath = 'X:\results' }; Uses = 'Start-Process' }
        @{ Command = 'Disable-SmartAppControl'; Arguments = @{}; Uses = 'Set-ItemProperty' }
        @{ Command = 'Set-MediumIntegrity'; Arguments = @{}; Uses = 'Add-Type' }
        @{ Command = 'Invoke-Unelevated'; Arguments = @{ ScriptPath = 'X:\a.ps1'; ResultPath = 'X:\results'; Name = 'a' }; Uses = 'Start-Process' }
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

Describe 'Disable-SmartAppControl' {
    BeforeEach {
        $script:state = 1
        Mock -ModuleName EndToEnd Assert-Sandbox { }
        Mock -ModuleName EndToEnd Get-ItemProperty { [pscustomobject] @{ VerifiedAndReputablePolicyState = $script:state } }
        Mock -ModuleName EndToEnd Set-ItemProperty { $script:state = $Value }
        Mock -ModuleName EndToEnd Update-CodeIntegrityPolicy { }
    }

    It 'turns it off, applies that, and returns the state it had: <Name>' -ForEach @(
        @{ State = 1; Name = 'On' }
        @{ State = 2; Name = 'Evaluation' }
    ) {
        $script:state = $State

        Disable-SmartAppControl | Should -Be $Name

        $script:state | Should -Be 0
        Should -Invoke -ModuleName EndToEnd Update-CodeIntegrityPolicy -Times 1 -Exactly
    }

    It 'changes nothing when it is off' {
        $script:state = 0

        Disable-SmartAppControl | Should -Be 'Off'

        Should -Invoke -ModuleName EndToEnd Set-ItemProperty -Times 0 -Exactly
    }
}

Describe 'Set-KeepAwake' {
    AfterEach { Set-KeepAwake -Enabled $false }

    It 'asks Windows to stay awake, and takes that back' {
        # Windows returns the previous request: ES_CONTINUOUS, with the system and display flags while enabled.
        Set-KeepAwake -Enabled $true
        InModuleScope EndToEnd { $script:PreviousPowerRequest } | Should -Be 0x80000000L

        Set-KeepAwake -Enabled $false
        InModuleScope EndToEnd { $script:PreviousPowerRequest } | Should -Be 0x80000003L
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

Describe 'Invoke-Bootstrapper' {
    It 'runs without prompts, with the PATH of a new session, and returns the exit code and the output' {
        $results = Join-Path $TestDrive 'bootstrapper'
        New-Item -ItemType Directory -Path $results | Out-Null
        Mock -ModuleName EndToEnd Assert-Sandbox { }
        Mock -ModuleName EndToEnd Get-StoredPath { 'X:\stored' }
        Mock -ModuleName EndToEnd Start-Process {
            $script:started = @{ Arguments = $ArgumentList -join ' '; Path = $env:PATH }
            [System.IO.File]::WriteAllText($RedirectStandardOutput, 'the output')
            [System.IO.File]::WriteAllText($RedirectStandardError, '')
            [pscustomobject] @{ Handle = 1; ExitCode = 3 } |
                Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { $true } -PassThru
        }
        $path = $env:PATH

        $run = Invoke-Bootstrapper -SourcePath 'X:\src' -ResultPath $results -Name 'first' -ArgumentList '-Force'

        $run.ExitCode | Should -Be 3
        $run.Output | Should -Be 'the output'
        "$results\first.txt" | Should -Exist
        $started.Arguments | Should -BeLike '*-NonInteractive*-File X:\src\bootstrap.ps1 -Force'
        $started.Path | Should -Be 'X:\stored'
        $env:PATH | Should -Be $path
    }

    Context 'with -StopWhen' {
        BeforeEach {
            $results = Join-Path $TestDrive 'stopped'
            [void] [System.IO.Directory]::CreateDirectory($results)
            $state = @{ Killed = $false; Waits = 0; Polls = 0 }
            Mock -ModuleName EndToEnd Assert-Sandbox { }
            Mock -ModuleName EndToEnd Get-StoredPath { 'X:\stored' }
            Mock -ModuleName EndToEnd Start-Process {
                [System.IO.File]::WriteAllText($RedirectStandardOutput, 'the output')
                [System.IO.File]::WriteAllText($RedirectStandardError, '')
                # Ends by itself at the fifth wait.
                [pscustomobject] @{ Handle = 1; ExitCode = 0; State = $state } |
                    Add-Member -MemberType ScriptMethod -Name WaitForExit -PassThru -Value {
                        $this.State.Waits++
                        $this.State.Killed -or $this.State.Waits -ge 5
                    } |
                    Add-Member -MemberType ScriptMethod -Name Kill -PassThru -Value {
                        $this.State.Killed = $true
                        $this.ExitCode = -1
                    }
            }
        }

        It 'kills the run when the condition is met' {
            $run = Invoke-Bootstrapper -SourcePath 'X:\src' -ResultPath $results -StopWhen { (++$state.Polls) -eq 2 }

            $state.Killed | Should -BeTrue
            $state.Polls | Should -Be 2
            $run.ExitCode | Should -Be -1
        }

        It 'lets the run finish when it is never met' {
            $run = Invoke-Bootstrapper -SourcePath 'X:\src' -ResultPath $results -StopWhen { $state.Polls++; $false }

            $state.Killed | Should -BeFalse
            $state.Polls | Should -Be 4
            $run.ExitCode | Should -Be 0
        }
    }
}

Describe 'Get-MachineCommand' {
    BeforeAll {
        $folder = Join-Path $TestDrive 'machine'
        New-Item -ItemType Directory -Path $folder | Out-Null
        [System.IO.File]::WriteAllText("$folder\tool.exe", '')
    }

    It 'finds a program on the PATH of the machine' {
        Mock -ModuleName EndToEnd Get-StoredPath { "X:\none;$folder\" } -ParameterFilter { $Scope -eq 'Machine' }
        Get-MachineCommand -Name 'tool' | Should -Be "$folder\tool.exe"
    }

    It 'returns nothing for a program that only the user has' {
        Mock -ModuleName EndToEnd Get-StoredPath { '' } -ParameterFilter { $Scope -eq 'Machine' }
        Mock -ModuleName EndToEnd Get-StoredPath { $folder } -ParameterFilter { $Scope -ne 'Machine' }
        Get-MachineCommand -Name 'tool' | Should -BeNullOrEmpty
    }
}

Describe 'Get-InstallProblem' {
    It 'names every part of the release that is missing' {
        $source = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'src'
        Mock -ModuleName EndToEnd Get-MachineCommand { }

        $problems = @(Get-InstallProblem -SourcePath $source -LocalAppData (Join-Path $TestDrive 'empty'))

        foreach ($name in 'nvim', 'tree-sitter', 'git', 'node', 'python', 'terraform', 'zig') {
            $problems | Should -Contain "$name is not on the PATH of the machine."
        }
        foreach ($part in 'init.lua', 'gitsigns.nvim', 'prettier', 'yaml') {
            @($problems | Where-Object { $_ -like "*$part*" }).Count | Should -BeGreaterThan 0 -Because $part
        }
    }
}

Describe 'Invoke-Unelevated' {
    BeforeEach {
        $results = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $results | Out-Null
        Mock -ModuleName EndToEnd Assert-Sandbox { }
    }

    It 'starts the script without administrator rights, and returns what it wrote' {
        Mock -ModuleName EndToEnd Start-Process {
            $script:started = @{ File = $FilePath; Arguments = $ArgumentList -join ' ' }
            [System.IO.File]::WriteAllText("$results\check.json", '{ "Problems": ["sample"] }')
            [pscustomobject] @{ ExitCode = 0 }
        }

        $result = Invoke-Unelevated -ScriptPath 'X:\check.ps1' -ResultPath $results -Name 'check'

        $result.Problems | Should -Be 'sample'
        $started.File | Should -BeLike '*\runas.exe'
        $started.Arguments | Should -BeLike '/trustlevel:0x20000 "*-File X:\check.ps1 -OutputPath *\check.json"'
    }

    It 'fails when Windows does not start the script' {
        Mock -ModuleName EndToEnd Start-Process { [pscustomobject] @{ ExitCode = 1 } }
        { Invoke-Unelevated -ScriptPath 'X:\check.ps1' -ResultPath $results -Name 'check' } | Should -Throw '*runas.exe*1*'
    }

    It 'fails when the script writes nothing in time' {
        Mock -ModuleName EndToEnd Start-Process { [pscustomobject] @{ ExitCode = 0 } }
        { Invoke-Unelevated -ScriptPath 'X:\check.ps1' -ResultPath $results -Name 'check' -TimeoutSeconds 0 } |
            Should -Throw '*X:\check.ps1*0 seconds*'
    }
}

Describe 'Get-ElevationProblem' {
    # Lines of whoami /groups /fo csv /nh, as seen in Windows Sandbox.
    BeforeAll {
        $adminOn = '"BUILTIN\Administrators","Alias","S-1-5-32-544","Mandatory group, Enabled by default, Enabled group, Group owner"'
        $adminDenied = '"BUILTIN\Administrators","Alias","S-1-5-32-544","Group used for deny only"'
        $high = '"Mandatory Label\High Mandatory Level","Label","S-1-16-12288",""'
        $medium = '"Mandatory Label\Medium Mandatory Level","Label","S-1-16-8192",""'
    }

    It 'accepts a process that is not elevated' {
        Get-ElevationProblem -GroupLine $adminDenied, $medium | Should -BeNullOrEmpty
    }

    It 'reports administrator rights' {
        Get-ElevationProblem -GroupLine $adminOn, $medium | Should -BeLike '*administrator*'
    }

    It 'reports a high integrity level' {
        Get-ElevationProblem -GroupLine $adminDenied, $high | Should -BeLike '*integrity*S-1-16-12288*'
    }

    It 'reports a list without an integrity level, which proves nothing' {
        Get-ElevationProblem -GroupLine $adminDenied | Should -BeLike '*integrity*'
    }
}

Describe 'Test-FolderWritable' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path "$folder\sub" | Out-Null
        [System.IO.File]::WriteAllText("$folder\one.txt", 'one')
        [System.IO.File]::WriteAllText("$folder\sub\two.txt", 'two')
    }

    It 'checks every folder and file, and changes nothing' {
        $result = Test-FolderWritable -Path $folder

        $result.Checked | Should -Be 4
        $result.Problems | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $folder -Recurse).Count | Should -Be 3
        [System.IO.File]::ReadAllText("$folder\sub\two.txt") | Should -Be 'two'
    }

    It 'accepts a read-only file that the user may change, such as those of Git, and leaves it read-only' {
        Set-ItemProperty -LiteralPath "$folder\one.txt" -Name IsReadOnly -Value $true

        (Test-FolderWritable -Path $folder).Problems | Should -BeNullOrEmpty

        (Get-Item -LiteralPath "$folder\one.txt").IsReadOnly | Should -BeTrue
    }

    It 'reports a <Kind> that the user may not write' -ForEach @(
        @{ Kind = 'file'; Item = 'sub\two.txt' }
        @{ Kind = 'folder'; Item = 'sub' }
    ) {
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $path = Join-Path $folder $Item
        & icacls.exe $path /deny "*${user}:(WD)" | Out-Null
        try { $result = Test-FolderWritable -Path $folder }
        finally { & icacls.exe $path /remove:d "*$user" | Out-Null }

        @($result.Problems).Count | Should -Be 1
        $result.Problems | Should -BeLike "1 of 4 *$folder*$Item*"
    }

    It 'reports a folder that does not exist' {
        (Test-FolderWritable -Path "$folder\none").Problems | Should -BeLike '*none*does not exist*'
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
