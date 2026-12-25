-- Closes brackets and quotes as they are typed, with the default settings of nvim-autopairs.

return {
  'windwp/nvim-autopairs',
  config = function()
    require('nvim-autopairs').setup({})
  end,
}
