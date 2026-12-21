-- Key mappings that no plugin owns (ARCHITECTURE.md, "Neovim configuration"). Mappings for a plugin are in its file
-- under lua/plugins/. Neovim's default mappings are not repeated here.

-- The leader key must be set before lazy.nvim loads, because plugin mappings that use it are created then.
vim.g.mapleader = ' '
