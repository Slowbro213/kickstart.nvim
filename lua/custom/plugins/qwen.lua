-- Inline suggestions from a local Qwen model. The server is ~/qwen4/scripts/editor.sh:
-- it starts when you first type and makes way whenever `qwen4` needs the GPU.
local script = vim.fn.expand '~/qwen4/scripts/editor.sh'
local wanted, running, starting, next_try = true, false, false, 0

-- llama.vim reports an error on every keystroke without a server, and also completes in
-- prompts such as Telescope's. So its autocommands exist only while they are useful.
local function refresh()
  if wanted and running and vim.bo.buftype == '' then
    vim.fn['llama#setup_autocmds']()
  else
    vim.api.nvim_create_augroup('llama', { clear = true })
    vim.fn['llama#fim_hide']()
  end
end

local function start()
  if not wanted or running or starting or vim.uv.now() < next_try then
    return
  end
  starting, next_try = true, vim.uv.now() + 10000
  vim.system({ script, 'start', 'complete' }, {}, function(result)
    starting, running = false, result.code == 0
    vim.schedule(refresh)
  end)
end

-- Notice when qwen4 has taken over the GPU.
local function check()
  if not running then
    return
  end
  local tcp = assert(vim.uv.new_tcp())
  tcp:connect('127.0.0.1', 8012, function(err)
    tcp:close()
    if err then
      running = false
      vim.schedule(refresh)
    end
  end)
end

return {
  {
    'ggml-org/llama.vim',
    cond = vim.fn.executable(script) == 1,
    event = 'InsertEnter',
    keys = {
      {
        '<leader>ta',
        function()
          wanted, next_try = not wanted, 0
          refresh()
          vim.notify('Qwen autocomplete ' .. (wanted and 'on' or 'off'))
        end,
        desc = '[T]oggle [A]utocomplete (Qwen)',
      },
    },
    init = function()
      vim.keymap.set('n', '<leader>ae', function()
        require('custom.qwen-ask').explain()
      end, { desc = '[A]sk Qwen: [E]xplain error' })
      vim.keymap.set({ 'n', 'x' }, '<leader>ai', function()
        require('custom.qwen-ask').improve()
      end, { desc = '[A]sk Qwen: [I]mprove code' })

      vim.g.llama_config = {
        show_info = 0,
        -- The default <Tab> would remove blink.cmp's own mapping, and the defaults that begin
        -- with <leader> would delay every space typed in insert mode.
        keymap_fim_accept_full = '<C-l>',
        keymap_fim_accept_line = '<M-l>',
        keymap_fim_accept_word = '<M-w>',
        keymap_fim_next = '<M-n>',
        keymap_fim_prev = '<M-p>',
        keymap_fim_trigger = '',
        keymap_debug_toggle = '',
        -- Instruction editing needs a chat model. This one only completes.
        keymap_inst_trigger = '',
        keymap_inst_rerun = '',
        keymap_inst_continue = '',
        keymap_inst_accept = '',
        keymap_inst_cancel = '',
      }
    end,
    config = function()
      vim.api.nvim_set_hl(0, 'llama_hl_fim_hint', { link = 'Comment' })
      vim.api.nvim_create_autocmd({ 'InsertEnter', 'BufEnter' }, {
        group = vim.api.nvim_create_augroup('qwen-complete', { clear = true }),
        callback = function(args)
          refresh()
          if args.event == 'InsertEnter' and vim.bo.buftype == '' then
            start()
          end
        end,
      })
      assert(vim.uv.new_timer()):start(2000, 2000, check)
      refresh()
      start()
    end,
  },
}
