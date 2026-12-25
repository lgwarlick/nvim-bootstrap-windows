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

-- Starts the PowerShell language server on Windows PowerShell 5.1, which is part of Windows (ADR-029). nvim-lspconfig's
-- own command cannot set the execution policy, and Windows allows no script by default. The policy given here is for
-- this one process only.
local function start_powershell_server(dispatchers)
  local function quote(path)
    return "'" .. path:gsub("'", "''") .. "'"
  end
  -- mason-lspconfig.nvim sets bundle_path to the installed bundle.
  local script = vim.lsp.config.powershell_es.bundle_path .. '/PowerShellEditorServices/Start-EditorServices.ps1'
  local cache = vim.fn.stdpath('cache')
  local command = table.concat({
    '&', quote(script),
    '-LogPath', quote(cache .. '/powershell_es.log'),
    '-SessionDetailsPath', quote(cache .. '/powershell_es.session.json'),
    '-FeatureFlags @() -AdditionalModules @()',
    '-HostName nvim -HostProfileId 0 -HostVersion 1.0.0 -Stdio -LogLevel Warning',
  }, ' ')
  return vim.lsp.rpc.start(
    { 'powershell.exe', '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', command },
    dispatchers
  )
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
      vim.lsp.config('powershell_es', { cmd = start_powershell_server })
      -- Calls vim.lsp.enable for each of these servers that Mason has installed, and for no other.
      require('mason-lspconfig').setup({
        automatic_enable = { 'powershell_es', 'terraformls', 'yamlls' },
      })
    end,
  },
}
