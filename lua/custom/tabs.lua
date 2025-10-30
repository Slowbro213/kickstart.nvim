-- Default tab and indentation settings
vim.opt.tabstop = 2 -- Display width of a tab character
vim.opt.shiftwidth = 2 -- Indent width when using >> or <<
vim.opt.softtabstop = 2 -- Makes <Tab> and <BS> act like 2 spaces
vim.opt.expandtab = true -- Convert tabs to spaces

-- Per-filetype overrides
local set_indent = function(ft, size)
  vim.api.nvim_create_autocmd('FileType', {
    pattern = ft,
    callback = function()
      vim.opt_local.tabstop = size
      vim.opt_local.shiftwidth = size
      vim.opt_local.softtabstop = size
    end,
  })
end

-- Example: use 4 spaces for PHP
set_indent('php', 4)
