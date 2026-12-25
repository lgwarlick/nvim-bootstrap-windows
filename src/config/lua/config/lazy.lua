-- Starts lazy.nvim, which loads every file in lua/plugins/ (ARCHITECTURE.md, "Neovim configuration").
-- The bootstrapper is the only installer. It sets NVIM_BOOTSTRAP_INSTALL to 1 when it runs Neovim to install plugins;
-- without it, nothing here downloads anything.

local config_path = vim.fn.stdpath('config')
local lockfile = config_path .. '/lazy-lock.json'
local lazy_path = vim.fn.stdpath('data') .. '/lazy/lazy.nvim'

-- Looks for a file, not the folder: a clone that failed before its checkout leaves a folder without files.
local function is_installed()
  return vim.uv.fs_stat(lazy_path .. '/lua/lazy/init.lua') ~= nil
end

local function run_git(command, ...)
  local result = vim.system({ 'git', command, ... }, {
    cwd = command ~= 'clone' and lazy_path or nil,
    env = { GIT_TERMINAL_PROMPT = '0' },
    text = true,
  }):wait()
  if result.code ~= 0 then
    error(('git %s failed with exit code %d. %s'):format(command, result.code, vim.trim(result.stderr)), 0)
  end
end

-- Clones lazy.nvim at its locked commit, or finishes a clone that an earlier install left behind.
local function install()
  local lock = vim.json.decode(table.concat(vim.fn.readfile(lockfile), '\n'))
  local commit = vim.tbl_get(lock, 'lazy.nvim', 'commit')
  if not commit then
    error('lazy-lock.json has no commit for lazy.nvim.', 0)
  end
  if not vim.uv.fs_stat(lazy_path .. '/.git') then
    run_git('clone', '--filter=blob:none', '--no-checkout', 'https://github.com/folke/lazy.nvim.git', lazy_path)
  end
  run_git('checkout', '--force', '--detach', commit)
end

if not is_installed() then
  if vim.env.NVIM_BOOTSTRAP_INSTALL ~= '1' then
    vim.notify('Plugins are off: lazy.nvim is missing. Run the bootstrapper again.', vim.log.levels.WARN)
    return
  end
  local ok, message = pcall(install)
  if not ok then
    -- Neovim exits with 0 after an error in init.lua, so the bootstrapper would not see the failure.
    io.stderr:write('lazy.nvim could not be installed: ' .. tostring(message) .. '\n')
    vim.cmd.cquit()
  end
end

vim.opt.rtp:prepend(lazy_path)

-- lazy.nvim reports an error when it imports a folder without plugin files.
local has_plugin_files = #vim.fn.globpath(config_path, 'lua/plugins/*.lua', true, true) > 0

-- On a normal start, a plugin that is not installed is skipped instead of reported as an error, and one message says
-- what to do. Bootstrapper runs see every plugin, so that they can install it.
-- lazy.nvim can ask more than once for each plugin, so the missing plugins are counted by name.
local missing_plugins = {}
local function is_plugin_installed(plugin)
  if vim.uv.fs_stat(plugin.dir) then
    return true
  end
  missing_plugins[plugin.name] = true
  return false
end

require('lazy').setup({
  spec = has_plugin_files and { { import = 'plugins' } } or {},
  -- Only the approved plugins: do not add plugins from a .lazy.lua file in the current folder.
  local_spec = false,
  defaults = { cond = vim.env.NVIM_BOOTSTRAP_INSTALL ~= '1' and is_plugin_installed or nil },
  lockfile = lockfile,
  -- Bootstrapper runs install missing plugins at their locked commits: `Lazy! restore` skips a plugin that is not
  -- installed. A normal start never installs anything.
  install = { missing = vim.env.NVIM_BOOTSTRAP_INSTALL == '1' },
  checker = { enabled = false },
  change_detection = { enabled = false },
  -- No approved plugin needs luarocks.
  rocks = { enabled = false },
  -- The default icons need a Nerd Font. The icons not listed here do not.
  ui = {
    icons = {
      cmd = 'cmd ',
      config = 'config ',
      event = 'event ',
      favorite = 'favorite ',
      ft = 'ft ',
      init = 'init ',
      import = 'import ',
      keys = 'keys ',
      lazy = 'lazy ',
      plugin = 'plugin ',
      runtime = 'runtime ',
      require = 'require ',
      source = 'source ',
      start = 'start ',
    },
  },
})

local missing_count = vim.tbl_count(missing_plugins)
if missing_count > 0 then
  local noun = missing_count == 1 and 'plugin is' or 'plugins are'
  vim.notify(('%d %s missing. Run the bootstrapper again.'):format(missing_count, noun), vim.log.levels.WARN)
end
