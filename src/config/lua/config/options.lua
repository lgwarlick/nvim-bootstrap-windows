-- Editor options. Settings not set here keep Neovim's defaults (ARCHITECTURE.md, "Editor defaults").

-- The absolute number on the cursor line, relative numbers elsewhere.
vim.o.number = true
vim.o.relativenumber = true

-- Yank to and paste from the system clipboard.
vim.o.clipboard = 'unnamedplus'

-- Keep undo history after a file is closed.
vim.o.undofile = true

-- Ignore case in searches unless the pattern has a capital letter.
vim.o.ignorecase = true
vim.o.smartcase = true

-- Indent with spaces. The sizes match each language's formatter; an .editorconfig file overrides them.
vim.o.expandtab = true

local indent_sizes = {
  ps1 = 4,
  terraform = 2,
  ['terraform-vars'] = 2,
  hcl = 2,
  yaml = 2,
}

vim.api.nvim_create_autocmd('FileType', {
  group = vim.api.nvim_create_augroup('config_indentation', { clear = true }),
  pattern = vim.tbl_keys(indent_sizes),
  desc = 'Set the indent size for the file type',
  callback = function(event)
    local size = indent_sizes[event.match]
    vim.bo[event.buf].expandtab = true
    vim.bo[event.buf].shiftwidth = size
    vim.bo[event.buf].softtabstop = size
  end,
})
