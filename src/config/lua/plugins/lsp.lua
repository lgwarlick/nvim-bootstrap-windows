-- Language servers, and Mason, which provides them. Versions are in lazy-lock.json and config/pins.lua.
-- The bootstrapper is the only installer: nothing here installs a server or downloads a registry.

local pins = require('config.pins')

-- Mason looks for 7z on PATH, but the 7-Zip installer does not add its folder (COMPATIBILITY.md, known issue 1).
-- This changes PATH only inside Neovim. The bootstrapper looks for 7-Zip in the same folder.
local function add_7zip_to_path()
  local folder = (vim.env.ProgramFiles or '') .. '\\7-Zip'
  if vim.fn.executable('7z') == 0 and vim.uv.fs_stat(folder .. '\\7z.exe') then
    vim.env.PATH = vim.env.PATH .. ';' .. folder
  end
end

return {
  {
    'mason-org/mason.nvim',
    config = function()
      add_7zip_to_path()
      require('mason').setup({
        registries = { pins.mason_registry },
        registry_cache = { refresh = false },
        ui = { check_outdated_packages_on_open = false },
      })
    end,
  },
  {
    'mason-org/mason-lspconfig.nvim',
    -- Both must be set up first: it reads Mason's packages and nvim-lspconfig's server configurations.
    dependencies = { 'mason-org/mason.nvim', 'neovim/nvim-lspconfig' },
    config = function()
      -- PowerShell 7 runs the server (ADR-017). mason-lspconfig.nvim adds the path of the installed bundle.
      vim.lsp.config('powershell_es', { shell = 'pwsh' })
      -- Calls vim.lsp.enable for each of these servers that Mason has installed, and for no other.
      require('mason-lspconfig').setup({
        automatic_enable = { 'powershell_es', 'terraformls', 'yamlls' },
      })
    end,
  },
}
