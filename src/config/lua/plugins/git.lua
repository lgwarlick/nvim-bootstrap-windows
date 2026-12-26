-- Git change signs with gitsigns.nvim (ARCHITECTURE.md, "Editor defaults").

return {
  'lewis6991/gitsigns.nvim',
  config = function()
    local gitsigns = require('gitsigns')

    -- gitsigns.nvim maps no keys itself. In a diff window, the keys keep their built-in meaning: the next or
    -- previous difference.
    local function map_hunk_key(buf, key, direction)
      vim.keymap.set('n', key, function()
        if vim.wo.diff then
          vim.cmd.normal({ key, bang = true })
        else
          gitsigns.nav_hunk(direction)
        end
      end, { buffer = buf, desc = 'Go to the ' .. direction .. ' Git change' })
    end

    gitsigns.setup({
      on_attach = function(buf)
        map_hunk_key(buf, ']c', 'next')
        map_hunk_key(buf, '[c', 'prev')
      end,
    })

    -- On a folder change, gitsigns.nvim restarts its watcher of .git/HEAD. On Windows, this can make Neovim slow to run
    -- programs, so that format on save fails, and make it hang when it quits. Without the restart, only
    -- vim.g.gitsigns_head can be out of date after a folder change. Without Git, setup() does not create the group.
    if vim.fn.executable('git') == 1 then
      vim.api.nvim_clear_autocmds({ group = 'gitsigns', event = 'DirChanged' })
    end
  end,
}
