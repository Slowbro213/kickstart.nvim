return {
  {
    'lukas-reineke/indent-blankline.nvim',
    main = 'ibl',
    opts = {
      indent = {
        char = '│', -- Character used for indentation lines
        tab_char = '│', -- Character for tab indentation
      },
      whitespace = {
        remove_blankline_trail = false, -- Keep indent guides on empty lines
      },
      scope = {
        enabled = true, -- Highlight the current indent scope
        show_start = false,
        show_end = false,
        highlight = { 'Function', 'Label' },
      },
      exclude = {
        filetypes = { 'help', 'dashboard', 'neo-tree', 'lazy' },
        buftypes = { 'terminal', 'nofile' },
      },
    },
  },
}
