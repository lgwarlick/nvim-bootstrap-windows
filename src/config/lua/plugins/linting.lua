-- Linting with nvim-lint (ARCHITECTURE.md, "Editor defaults"). The linters are installed by Mason. PowerShell is
-- linted by its language server (PSScriptAnalyzer).

return {
  'mfussenegger/nvim-lint',
  config = function()
    local lint = require('lint')
    -- Replaces the defaults of nvim-lint, which list linters for other file types.
    lint.linters_by_ft = {
      yaml = { 'yamllint' },
      terraform = { 'tflint' },
    }

    vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufWritePost' }, {
      group = vim.api.nvim_create_augroup('config_linting', { clear = true }),
      desc = 'Lint the file when it is opened and after it is saved',
      callback = function(event)
        -- A linter that is not installed is skipped, so that each save does not report it. The bootstrapper
        -- installs every linter, and reports a missing one.
        local installed = vim.tbl_filter(function(name)
          return vim.fn.executable(lint.linters[name].cmd) == 1
        end, lint.linters_by_ft[vim.bo[event.buf].filetype] or {})
        if #installed > 0 then
          lint.try_lint(installed)
        end
      end,
    })
  end,
}
