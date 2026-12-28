# An invented earlier release for the upgrade tests (FR-02): the pins that differ from the current release.
# New-PreviousRelease (TestHelpers.psm1) applies them to a copy of src\. Every version and commit is real, so that the
# end-to-end tests can install it. A pin that no longer differs from the current release is an error there: choose an
# older one.
@{
    ReleaseVersion = '0.9.0'
    Neovim         = '0.12.5'
    TreeSitterCli  = '0.27.1'

    # The parser revisions follow the nvim-treesitter commit.
    Plugins        = @{
        'gitsigns.nvim'   = 'b98d37ac914055256e08728d5cc642c31f787f0b'
        'nvim-treesitter' = '37e52c733ada9d8d544d53a763140ef1ba404353'
    }
    MasonTools     = @{
        'prettier' = '3.10.0'
    }
}
