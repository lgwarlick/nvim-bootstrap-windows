-- Entry point of the configuration that nvim-bootstrap-windows deploys (ARCHITECTURE.md, "Neovim configuration").
-- Each module is one file under lua/config/ (ADR-019).

require('config.options')
require('config.keymaps')
require('config.lazy')
