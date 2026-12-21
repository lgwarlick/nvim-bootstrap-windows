-- Pinned Mason registry, Mason tools, and tree-sitter parsers: the only place in the configuration they are written.
-- Mirrors PLUGINS.md (ADR-018). Validation reads this file line by line, so keep one pin per line in this format.

return {
  mason_registry = 'github:mason-org/mason-registry@2026-11-23-caring-song',

  -- Mason package name = version.
  mason_tools = {
    ['powershell-editor-services'] = 'v4.7.0',
    ['terraform-ls'] = 'v0.39.1',
    ['yaml-language-server'] = '2.0.0',
    ['prettier'] = '3.10.1',
    ['tflint'] = 'v0.66.0',
    ['yamllint'] = '1.38.0',
  },

  -- Parser revisions are pinned by the nvim-treesitter commit in lazy-lock.json.
  treesitter_parsers = {
    'powershell',
    'terraform',
    'hcl',
    'yaml',
  },
}
