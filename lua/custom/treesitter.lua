-- Setup for the `main` branch of nvim-treesitter, which only installs parsers and queries.
-- Highlighting and indentation are started per buffer here. See `:help nvim-treesitter`
local ts = require 'nvim-treesitter'

-- Some languages depend on vim's regex highlighting system (such as Ruby) for indent rules.
local regex_languages = { ruby = true }

local function attach(buf, lang)
  if not vim.api.nvim_buf_is_valid(buf) or not vim.treesitter.language.add(lang) then
    return
  end
  vim.treesitter.start(buf, lang)

  if regex_languages[lang] then
    vim.bo[buf].syntax = 'on'
  elseif vim.treesitter.query.get(lang, 'indents') then
    vim.bo[buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
  end
end

local available = {}
for _, lang in ipairs(ts.get_available()) do
  available[lang] = true
end

vim.api.nvim_create_autocmd('FileType', {
  desc = 'Start treesitter, installing the parser first if needed',
  group = vim.api.nvim_create_augroup('custom-treesitter', { clear = true }),
  callback = function(args)
    local lang = vim.treesitter.language.get_lang(args.match)
    if not lang then
      return
    end

    if vim.list_contains(ts.get_installed 'parsers', lang) or not available[lang] then
      attach(args.buf, lang)
    else
      ts.install(lang):await(function()
        vim.schedule(function()
          attach(args.buf, lang)
        end)
      end)
    end
  end,
})
