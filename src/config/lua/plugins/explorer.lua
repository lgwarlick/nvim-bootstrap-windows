-- The file explorer, neo-tree.nvim (ARCHITECTURE.md, "Editor defaults"). plenary.nvim and nui.nvim are libraries that
-- it needs.

return {
  'nvim-neo-tree/neo-tree.nvim',
  dependencies = { 'nvim-lua/plenary.nvim', 'MunifTanjim/nui.nvim' },
  config = function()
    require('neo-tree').setup({
      -- Plain characters: the default icons need a Nerd Font.
      default_component_configs = {
        indent = {
          expander_collapsed = '+',
          expander_expanded = '-',
        },
        icon = {
          folder_closed = '+',
          folder_open = '-',
          folder_empty = '+',
          folder_empty_open = '-',
          selected = '[x] ',
        },
        -- A file in Git can show two of these: its change, and S when that change is staged.
        git_status = {
          symbols = {
            added = 'A',
            deleted = 'D',
            modified = 'M',
            renamed = 'R',
            untracked = '?',
            ignored = '!',
            unstaged = '',
            staged = 'S',
            conflict = 'C',
          },
        },
      },
    })

    vim.keymap.set('n', '<leader>e', '<Cmd>Neotree toggle<CR>', { desc = 'Toggle the file explorer' })
  end,
}
