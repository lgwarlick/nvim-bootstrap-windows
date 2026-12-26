# Index of the fixtures. Get-FixtureOutput in tests\TestHelpers.psm1 reads it.
#
# Origin:
#   Captured     Real output of Command, unedited. Captured 2026-12-03 (unless Details gives another date) on the
#                reference test device (COMPATIBILITY.md) by redirecting the command's output to a file, in an elevated session. Git may convert line endings.
#   Derived      A copy of the DerivedFrom fixture with the edits given in Details.
#   Constructed  Made by a test helper; nothing was captured.
#
# "same", "older", and "newer" compare the fixture's Neovim version with 0.12.6.
@{
    'winget-list-neovim-same'           = @{
        File     = 'WinGet\list-neovim-same.txt'
        ExitCode = 0
        Origin   = 'Captured'
        Command  = 'winget list --id Neovim.Neovim --exact --disable-interactivity'
        Details  = 'Neovim 0.12.6 installed while WinGet offers 0.12.7, so the Available column is present.'
    }
    'winget-list-neovim-same-no-update' = @{
        File        = 'WinGet\list-neovim-same-no-update.txt'
        ExitCode    = 0
        Origin      = 'Derived'
        DerivedFrom = 'winget-list-neovim-same'
        Details     = 'Available column removed, as expected when WinGet offers nothing newer. This layout was not captured.'
    }
    'winget-list-neovim-older'          = @{
        File        = 'WinGet\list-neovim-older.txt'
        ExitCode    = 0
        Origin      = 'Derived'
        DerivedFrom = 'winget-list-neovim-same'
        Details     = 'Installed version changed from 0.12.6 to 0.11.5.'
    }
    'winget-list-neovim-newer'          = @{
        File        = 'WinGet\list-neovim-newer.txt'
        ExitCode    = 0
        Origin      = 'Derived'
        DerivedFrom = 'winget-list-neovim-same'
        Details     = 'Installed version changed from 0.12.6 to 0.13.0 and Available column removed.'
    }
    'winget-list-not-installed'         = @{
        File     = 'WinGet\list-not-installed.txt'
        ExitCode = -1978335212
        Origin   = 'Captured'
        Command  = 'winget list --id zig.zig --exact --disable-interactivity'
        Details  = 'Zig was not installed. The message names no package, so it also serves for Neovim. Exit code 0x8A150014.'
    }
    'winget-show-neovim-offered'        = @{
        File     = 'WinGet\show-neovim-offered.txt'
        ExitCode = 0
        Origin   = 'Captured'
        Command  = 'winget show --id Neovim.Neovim --exact --version 0.12.6 --disable-interactivity'
        Details  = 'WinGet offers the requested version.'
    }
    'winget-show-version-not-offered'   = @{
        File     = 'WinGet\show-version-not-offered.txt'
        ExitCode = -1978335209
        Origin   = 'Captured'
        Command  = 'winget show --id Neovim.Neovim --exact --version 0.0.1 --disable-interactivity'
        Details  = 'WinGet does not offer the requested version. Exit code 0x8A150017.'
    }
    'nvim-version-same'                 = @{
        File     = 'Neovim\version-same.txt'
        ExitCode = 0
        Origin   = 'Captured'
        Command  = 'nvim --version'
        Details  = 'Neovim 0.12.6.'
    }
    'nvim-version-older'                = @{
        File        = 'Neovim\version-older.txt'
        ExitCode    = 0
        Origin      = 'Derived'
        DerivedFrom = 'nvim-version-same'
        Details     = 'Version changed from v0.12.6 to v0.11.5; the other lines are unchanged.'
    }
    'nvim-version-newer'                = @{
        File        = 'Neovim\version-newer.txt'
        ExitCode    = 0
        Origin      = 'Derived'
        DerivedFrom = 'nvim-version-same'
        Details     = 'Version changed from v0.12.6 to v0.13.0; the other lines are unchanged.'
    }
    'git-version'                       = @{
        File     = 'Tools\git-version.txt'
        ExitCode = 0
        Origin   = 'Captured'
        Command  = 'git --version'
        Details  = 'Captured 2026-12-17. Git for Windows 2.56.0; the version has a .windows.3 suffix.'
    }
    'node-version'                      = @{
        File     = 'Tools\node-version.txt'
        ExitCode = 0
        Origin   = 'Captured'
        Command  = 'node --version'
        Details  = 'Captured 2026-12-17. Node.js 24.18.0, with a v prefix.'
    }
    'python-version'                    = @{
        File     = 'Tools\python-version.txt'
        ExitCode = 0
        Origin   = 'Captured'
        Command  = 'python --version'
        Details  = 'Captured 2026-12-17. Python 3.14.6.'
    }
    'terraform-version'                 = @{
        File     = 'Tools\terraform-version.txt'
        ExitCode = 0
        Origin   = 'Captured'
        Command  = 'terraform --version'
        Details  = 'Captured 2026-12-17. Terraform 1.16.6; later lines mention a newer version, which must not be read.'
    }
    'python-store-alias'                = @{
        Origin  = 'Constructed'
        Details = 'Add-StoreAliasStub creates an empty python.exe in the sandbox. A real alias is a zero-length link that can open the Microsoft Store, so it is neither copied nor run.'
    }
    # Sample files for the release compatibility check. The Terraform and YAML samples are in the same folder. The
    # PowerShell samples end in .txt, so that validation does not check them as code.
    'language-powershell-misformatted'  = @{
        File    = 'Languages\misformatted.ps1.txt'
        Origin  = 'Constructed'
        Details = 'Valid PowerShell without indentation, which the language server must format.'
    }
    'language-powershell-lint'          = @{
        File    = 'Languages\lint.ps1.txt'
        Origin  = 'Constructed'
        Details = 'Uses the alias gci, which PSScriptAnalyzer must report.'
    }
}
