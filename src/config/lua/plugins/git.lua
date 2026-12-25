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
  end,
}
