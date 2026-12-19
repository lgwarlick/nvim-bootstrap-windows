@{
    RootModule        = 'NeovimBootstrap.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '532389b0-f1de-40fa-a6e0-8eaeb9f3629c'
    Author            = 'lgwarlick'
    Description       = 'Installs Neovim and a pinned, tested plugin configuration on Windows 11.'
    PowerShellVersion = '5.1'

    # Only functions that bootstrap.ps1 calls are exported. Tests reach the others with InModuleScope.
    FunctionsToExport = @('Invoke-NeovimBootstrap')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
