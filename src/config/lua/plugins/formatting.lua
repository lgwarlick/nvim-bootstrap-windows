-- Formatting with conform.nvim (ARCHITECTURE.md, "Editor defaults"). The formatters are installed by the bootstrapper:
-- prettier by Mason, terraform with the Terraform CLI.

-- The file types formatted on save. <leader>f formats any file that has a formatter or a language server.
local format_on_save = {
  ps1 = true,
  terraform = true,
  ['terraform-vars'] = true,
  hcl = true,
  yaml = true,
}

return {
  'stevearc/conform.nvim',
  config = function()
    local conform = require('conform')
    conform.setup({
      -- PowerShell is not listed: the language server formats it (PowerShell Editor Services).
      formatters_by_ft = {
        terraform = { 'terraform_fmt' },
        ['terraform-vars'] = { 'terraform_fmt' },
        -- .hcl files, such as those of Terragrunt, Packer, or Nomad. terraform fmt formats any HCL file.
        hcl = { 'terraform_fmt' },
        yaml = { 'prettier' },
      },
      -- A file type with no formatter listed is formatted by its language server.
      default_format_opts = { lsp_format = 'fallback' },
      format_on_save = function(buf)
        if format_on_save[vim.bo[buf].filetype] then
          return {}
        end
      end,
    })

    vim.keymap.set('n', '<leader>f', function()
      conform.format()
    end, { desc = 'Format the current buffer' })
  end,
}
