-- Completion with blink.cmp (ARCHITECTURE.md, "Editor defaults"). Its prebuilt Rust matcher is downloaded only when
-- the bootstrapper runs Neovim (NVIM_BOOTSTRAP_INSTALL, see config/lazy.lua).

return {
  'saghen/blink.cmp',
  config = function(plugin)
    local fuzzy = {}
    if vim.env.NVIM_BOOTSTRAP_INSTALL ~= '1' then
      if vim.uv.fs_stat(plugin.dir .. '/target/release/libblink_cmp_fuzzy.dll') then
        -- blink.cmp downloads a damaged or outdated matcher again. Its download setting cannot prevent that: when
        -- off, blink.cmp does not use a downloaded matcher at all. Instead, curl is told to refuse every web address,
        -- so the download fails and blink.cmp falls back to its Lua matcher with a warning.
        fuzzy.prebuilt_binaries = { extra_curl_args = { '--proto', '=file' } }
      else
        fuzzy.implementation = 'lua'
        vim.notify('The fast completion matcher is missing. Run the bootstrapper again.', vim.log.levels.WARN)
      end
    end

    require('blink.cmp').setup({
      keymap = { preset = 'default' },
      fuzzy = fuzzy,
      -- The kind of each item as a word: the default icons need a Nerd Font.
      completion = {
        menu = { draw = { columns = { { 'label', 'label_description', gap = 1 }, { 'kind' } } } },
      },
    })
  end,
}
