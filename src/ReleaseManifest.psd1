# Release manifest: the versions and WinGet IDs this release installs (ADR-018). Get-ReleaseManifest reads it.
#
# Mirrors docs/COMPATIBILITY.md ("Tier A" and "Tier B"). Change both together; scripts\Invoke-Validation.ps1 fails if
# they disagree. Command is the program each Tier B dependency is detected by. MinimumVersion is $null where
# COMPATIBILITY.md documents no minimum.
@{
    ReleaseVersion = '1.0.0'

    # Tier A: release-owned, exact versions.
    Neovim         = @{ WinGetId = 'Neovim.Neovim'; Version = '0.12.6' }
    TreeSitterCli  = @{ WinGetId = 'tree-sitter.tree-sitter-cli'; Version = '0.27.2' }

    # Tier B: shared, tested minimum.
    Dependencies   = @(
        @{ Name = 'Git'; WinGetId = 'Git.Git'; Command = 'git'; MinimumVersion = '2.19.0'; TestedVersion = '2.56.1' }
        @{ Name = 'Node.js'; WinGetId = 'OpenJS.NodeJS.LTS'; Command = 'node'; MinimumVersion = '22.13.0'; TestedVersion = '26.13.1' }
        @{ Name = 'Python'; WinGetId = 'Python.Python.3.14'; Command = 'python'; MinimumVersion = '3.10'; TestedVersion = '3.14.10' }
        @{ Name = 'PowerShell 7'; WinGetId = 'Microsoft.PowerShell'; Command = 'pwsh'; MinimumVersion = '7.6.0'; TestedVersion = '7.7.0' }
        @{ Name = 'Terraform CLI'; WinGetId = 'Hashicorp.Terraform'; Command = 'terraform'; MinimumVersion = '1.0.0'; TestedVersion = '1.17.2' }
        @{ Name = '7-Zip'; WinGetId = '7zip.7zip'; Command = '7z'; MinimumVersion = $null; TestedVersion = '26.06' }
        @{ Name = 'Zig'; WinGetId = 'zig.zig'; Command = 'zig'; MinimumVersion = '0.17.1'; TestedVersion = '0.17.1' }
    )
}
