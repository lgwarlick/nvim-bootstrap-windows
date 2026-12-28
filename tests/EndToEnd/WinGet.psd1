# The WinGet that the end-to-end tests install in Windows Sandbox, which has none (ADR-021). It is the version recorded
# in docs/COMPATIBILITY.md ("Development tools"). The hashes are those published with the release:
# https://github.com/microsoft/winget-cli/releases
@{
    Version      = 'v1.30.320'
    Bundle       = 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle'
    Dependencies = 'DesktopAppInstaller_Dependencies.zip'
    Files        = @(
        @{
            Name   = 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle'
            Url    = 'https://github.com/microsoft/winget-cli/releases/download/v1.30.320/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle'
            Sha256 = 'b2e5161a4e767b18965712a709ddb1b9c01e277a315deb0e125637fa2e627a3c'
        }
        @{
            Name   = 'DesktopAppInstaller_Dependencies.zip'
            Url    = 'https://github.com/microsoft/winget-cli/releases/download/v1.30.320/DesktopAppInstaller_Dependencies.zip'
            Sha256 = '30201a7a84d2204ec2f22729794f86f726cde5c6f33437d1e54a2bc113b500a0'
        }
    )
}
