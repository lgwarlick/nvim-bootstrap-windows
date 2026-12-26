-- Syntax highlighting with tree-sitter. nvim-treesitter provides the parsers' queries and file types; Neovim does the
-- highlighting. The bootstrapper is the only installer of parsers: nothing here installs one.

local pins = require('config.pins')

-- Returns true when the language's parser is loaded. Neovim raises an error when a parser is installed but Windows does
-- not load it, for example because Smart App Control blocks it (FR-50). That is reported once for each language.
local reported = {}
local function load_parser(language)
  local ok, result = pcall(vim.treesitter.language.add, language)
  if ok then
    return result
  end
  if not reported[language] then
    reported[language] = true
    vim.notify(('Highlighting is limited: the %s parser could not be loaded.'):format(language), vim.log.levels.WARN)
  end
  return false
end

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
          if load_parser(language) then
            vim.treesitter.start(event.buf, language)
          end
        end,
      })
    end
  end,
}
