-- Syntax highlighting with tree-sitter. nvim-treesitter provides the parsers' queries and file types; Neovim does the
-- highlighting. The bootstrapper is the only installer of parsers: nothing here installs one.

local pins = require('config.pins')

return {
  'nvim-treesitter/nvim-treesitter',
  config = function()
    local group = vim.api.nvim_create_augroup('config_treesitter', { clear = true })
    for _, language in ipairs(pins.treesitter_parsers) do
      vim.api.nvim_create_autocmd('FileType', {
        group = group,
        pattern = vim.treesitter.language.get_filetypes(language),
        desc = 'Highlight ' .. language .. ' with tree-sitter',
        callback = function(event)
          -- Without its parser, a file keeps Neovim's standard syntax highlighting.
          if vim.treesitter.language.add(language) then
            vim.treesitter.start(event.buf, language)
          end
        end,
      })
    end
  end,
}
