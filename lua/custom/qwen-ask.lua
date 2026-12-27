-- Ask the local Qwen4 model to explain an error or improve some code.
-- Nothing in a file changes until you accept a proposal.
local M = {}

local script = vim.fn.expand '~/qwen4/scripts/editor.sh'
local url = 'http://127.0.0.1:8013/v1/chat/completions'
local max_lines = 200 -- keeps the question and the answer inside the server's context
local job -- the running request, replaced by the next one

local function warn(message)
  vim.notify(message, vim.log.levels.WARN, { title = 'Qwen' })
end

local function cancel()
  local old = job
  if old then
    job, old.cancelled = nil, true
    if old.process then
      old.process:kill 'sigterm'
    end
    old.on_done('', 'cancelled')
  end
end

--- Start the server if needed and stream an answer.
--- `on_text(all_text)` runs after each piece, `on_done(all_text, error)` once.
local function ask(prompt, on_text, on_done)
  cancel()
  local this = { cancelled = false, on_done = on_done }
  job = this

  local function finish(text, err)
    if not this.cancelled then
      job = nil
      on_done(text, err)
    end
  end

  vim.system({ script, 'start', 'ask' }, {}, function(started)
    vim.schedule(function()
      if this.cancelled then
        return
      end
      if started.code == 3 then
        return finish('', 'Qwen4 is busy: a qwen4 session is using the GPU.')
      elseif started.code ~= 0 then
        return finish('', 'Qwen4 could not start. See: journalctl --user -u qwen-editor@ask')
      end

      local text, pending, reason = '', '', nil
      local body = vim.json.encode {
        stream = true,
        temperature = 0.2,
        max_tokens = 3000,
        reasoning_effort = 'off',
        chat_template_kwargs = { enable_thinking = false },
        messages = {
          { role = 'system', content = 'You are a precise senior engineer working inside a code editor. Be brief.' },
          { role = 'user', content = prompt },
        },
      }
      this.process = vim.system({ 'curl', '-sSN', '--fail', '--json', '@-', url }, {
        stdin = body,
        stdout = function(_, data)
          pending = pending .. (data or '')
          local before = #text
          while true do
            local line, rest = pending:match '^([^\n]*)\n(.*)$'
            if not line then
              break
            end
            pending = rest
            local ok, event = pcall(vim.json.decode, line:match '^data: ({.*)$' or '', { luanil = { object = true } })
            local choice = ok and event.choices and event.choices[1]
            if choice then
              text = text .. (choice.delta and choice.delta.content or '')
              reason = choice.finish_reason or reason
            end
          end
          if #text > before then
            vim.schedule(function()
              if not this.cancelled then
                on_text(text)
              end
            end)
          end
        end,
      }, function(result)
        vim.schedule(function()
          if reason == 'stop' then
            finish(text)
          elseif reason == 'length' then
            finish(text, 'The answer was too long and was cut off.')
          else
            finish(text, 'Qwen4 stopped before finishing. ' .. vim.trim(result.stderr or ''))
          end
        end)
      end)
    end)
  end)
end

--- Line range (1-based, inclusive) of the function around the cursor.
local function current_function()
  local ok, node = pcall(vim.treesitter.get_node)
  local first, last
  while ok and node do
    local kind = node:type()
    if (kind:match 'function' or kind:match 'method') and not kind:match 'call' and not kind:match 'declarator' and not kind:match 'type' then
      local from, _, to, to_col = node:range()
      to = to_col == 0 and to - 1 or to
      if to > from then
        first, last = from + 1, to + 1
        if last - first >= 2 then
          break
        end
      end
    end
    node = node:parent()
  end
  return first, last
end

local function get_lines(first, last)
  return vim.api.nvim_buf_get_lines(0, first - 1, last, false)
end

--- The start of the file, for its imports, unless the code already includes it.
local function file_start(first)
  if first <= 1 then
    return ''
  end
  return ('Start of the file:\n```\n%s\n```\n\n'):format(table.concat(get_lines(1, math.min(first - 1, 30)), '\n'))
end

local function describe(diagnostic)
  local code = diagnostic.code and (' ' .. diagnostic.code) or ''
  local text = ('Line %d (%s%s): %s'):format(diagnostic.lnum + 1, diagnostic.source or 'editor', code, diagnostic.message)
  for _, related in ipairs(vim.tbl_get(diagnostic, 'user_data', 'lsp', 'relatedInformation') or {}) do
    text = text .. ('\n  related, line %d: %s'):format(related.location.range.start.line + 1, related.message)
  end
  return text
end

local function set_text(buf, text)
  if vim.api.nvim_buf_is_valid(buf) then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, '\n'))
    vim.bo[buf].modifiable = false
  end
end

local function scratch(lines, filetype)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = filetype
  return buf
end

function M.explain()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local here = vim.diagnostic.get(0, { lnum = line - 1 })
  if #here == 0 then
    return warn 'There is no error on this line. Use ]d to jump to the next one.'
  end
  table.sort(here, function(a, b)
    return a.severity < b.severity
  end)

  local first, last = current_function()
  if not first or last - first > max_lines then
    first, last = math.max(1, line - 40), math.min(vim.api.nvim_buf_line_count(0), line + 40)
  end
  local code = {}
  for i, text in ipairs(get_lines(first, last)) do
    code[i] = ('%d: %s'):format(first + i - 1, text)
  end
  local others = {}
  for _, diagnostic in ipairs(vim.diagnostic.get(0)) do
    local at = diagnostic.lnum + 1
    if at >= first and at <= last and not vim.deep_equal(diagnostic, here[1]) and #others < 10 then
      others[#others + 1] = describe(diagnostic)
    end
  end

  local prompt = table.concat({
    'Explain this error to the author of the code, then show the smallest fix.',
    'First say which values and lines cause it, in at most 100 words. Then give the complete corrected function in one code block, without line numbers. If it is longer than 40 lines, give only the changed part.',
    '',
    describe(here[1]),
    #others > 0 and '\nOther messages nearby, possibly about the same problem:\n' .. table.concat(others, '\n') or '',
    '',
    file_start(first) .. ('Code (%s), with line numbers:\n```\n%s\n```'):format(vim.bo.filetype, table.concat(code, '\n')),
  }, '\n')

  local buf = scratch({ 'Asking Qwen4…' }, 'markdown')
  vim.bo[buf].modifiable = false
  local width = math.min(84, vim.o.columns - 4)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = width,
    height = 1,
    style = 'minimal',
    border = 'rounded',
    title = ' Qwen: explain ',
    footer = ' q to close ',
  })
  vim.wo[win].wrap, vim.wo[win].linebreak, vim.wo[win].conceallevel = true, true, 2

  local function show(text)
    set_text(buf, text)
    if vim.api.nvim_win_is_valid(win) then
      local height = vim.api.nvim_win_text_height(win, {}).all
      vim.api.nvim_win_set_config(win, { height = math.max(1, math.min(height, math.floor(vim.o.lines * 0.6))) })
    end
  end
  for _, key in ipairs { 'q', '<Esc>' } do
    vim.keymap.set('n', key, '<cmd>close<CR>', { buffer = buf, nowait = true })
  end

  ask(prompt, show, function(text, err)
    if err then
      show(vim.trim(text .. '\n\n' .. err))
    end
  end)
  local mine = job
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    callback = function()
      if job == mine then
        cancel()
      end
    end,
  })
end

--- Split an answer into the first code block and the text after it.
local function parse(answer)
  local code, notes, state = {}, {}, 'before'
  for _, line in ipairs(vim.split(answer, '\n')) do
    if state == 'before' and line:match '^```' then
      state = 'code'
    elseif state == 'code' and line:match '^```%s*$' then
      state = 'after'
    elseif state == 'code' then
      code[#code + 1] = line
    elseif state == 'after' and (line ~= '' or #notes > 0) then
      notes[#notes + 1] = line
    end
  end
  return state == 'after' and code or nil, notes
end

--- Whitespace shared by the start of every line that has text.
local function common_indent(lines)
  local shared
  for _, line in ipairs(lines) do
    if line:match '%S' then
      local indent = line:match '^%s*'
      while shared and indent:sub(1, #shared) ~= shared do
        shared = shared:sub(1, -2)
      end
      shared = shared or indent
    end
  end
  return shared or ''
end

local function reindent(lines, from, to)
  return vim.tbl_map(function(line)
    return line:match '%S' and to .. line:sub(#from + 1) or ''
  end, lines)
end

--- Show both versions side by side. <CR> applies the right one, q discards it.
local function review(source, original, proposal, notes, filetype, get_range)
  vim.cmd.tabnew()
  vim.bo.bufhidden = 'wipe'
  local tab = vim.api.nvim_get_current_tabpage()
  local left, right = scratch(original, filetype), scratch(proposal, filetype)
  vim.bo[left].modifiable = false
  vim.api.nvim_win_set_buf(0, left)
  vim.wo.winbar = ' Yours'
  vim.cmd.diffthis()
  vim.api.nvim_open_win(right, true, { split = 'right' })
  vim.wo.winbar = ' Qwen (editable)   Enter: apply   q: discard'
  vim.cmd.diffthis()
  local right_win = vim.api.nvim_get_current_win()

  local buffers = { left, right }
  if #notes > 0 then
    if table.concat(notes, ' '):lower():match 'import' then
      table.insert(notes, 1, '**Only the code above changes. Add any missing import yourself.**')
      table.insert(notes, 2, '')
    end
    local info = scratch(notes, 'markdown')
    vim.bo[info].modifiable = false
    vim.api.nvim_open_win(info, false, { split = 'below', win = -1, height = math.min(#notes + 1, 8) })
    buffers[3] = info
  end

  local function close()
    if vim.api.nvim_tabpage_is_valid(tab) then
      vim.cmd.tabclose { args = { tostring(vim.api.nvim_tabpage_get_number(tab)) }, bang = true }
    end
  end
  local function apply()
    local lines = vim.api.nvim_buf_get_lines(right, 0, -1, false)
    close()
    local first, last = get_range()
    if not first or not vim.deep_equal(vim.api.nvim_buf_get_lines(source, first, last, false), original) then
      return warn 'That code has changed since you asked, so nothing was applied.'
    end
    vim.api.nvim_buf_set_lines(source, first, last, false, lines)
  end
  for _, buf in ipairs(buffers) do
    vim.keymap.set('n', '<CR>', apply, { buffer = buf, nowait = true, desc = 'Apply' })
    vim.keymap.set('n', 'q', close, { buffer = buf, nowait = true, desc = 'Discard' })
  end
  vim.api.nvim_set_current_win(right_win)
end

function M.improve()
  local first, last
  if vim.fn.mode():match '^[vV\22]' then
    first, last = vim.fn.line 'v', vim.fn.line '.'
    if first > last then
      first, last = last, first
    end
    vim.api.nvim_feedkeys(vim.keycode '<Esc>', 'nx', false)
  else
    first, last = current_function()
  end
  if not first then
    return warn 'The cursor is not inside a function. Select the code to improve first.'
  elseif last - first >= max_lines then
    return warn(('That is %d lines. Select at most %d.'):format(last - first + 1, max_lines))
  elseif not vim.bo.modifiable then
    return warn 'This buffer cannot be changed.'
  end

  local source, filetype = vim.api.nvim_get_current_buf(), vim.bo.filetype
  local original = get_lines(first, last)
  local indent = common_indent(original)
  local problems = {}
  for _, diagnostic in ipairs(vim.diagnostic.get(0)) do
    if diagnostic.lnum + 1 >= first and diagnostic.lnum + 1 <= last and #problems < 10 then
      problems[#problems + 1] = '- ' .. diagnostic.message
    end
  end
  local prompt = table.concat({
    'Improve this code: fix bugs, then make it clearer and simpler. Keep its behaviour, names, comments and style, and change nothing without a good reason.',
    'Reply with the complete replacement for the code to improve in one code block, then at most 3 short bullets on what changed and why.',
    #problems > 0 and '\nThe editor reports:\n' .. table.concat(problems, '\n') or '',
    '',
    file_start(first) .. ('Code to improve (%s):\n```\n%s\n```'):format(filetype, table.concat(reindent(original, indent, ''), '\n')),
    '',
    'Only the code to improve gets replaced. You cannot add imports or edit other parts of the file, so never say that you did. If one is missing, make the first bullet "You still need to add: ..." instead.',
  }, '\n')

  -- Follow the code if lines are added or removed above it while Qwen works.
  local ns = vim.api.nvim_create_namespace 'qwen-ask'
  local mark = vim.api.nvim_buf_set_extmark(source, ns, first - 1, 0, { end_row = last - 1, end_col = #original[#original], end_right_gravity = true })
  local function get_range()
    if vim.api.nvim_buf_is_loaded(source) then
      local pos = vim.api.nvim_buf_get_extmark_by_id(source, ns, mark, { details = true })
      return pos[1], pos[3] and pos[3].end_row + 1
    end
  end

  local ok, progress = pcall(function()
    return require('fidget.progress').handle.create { title = 'Improving ' .. #original .. ' lines', message = 'asking Qwen4', lsp_client = { name = 'Qwen' } }
  end)
  local function report(message, done)
    if ok then
      progress:report { message = message }
      if done then
        progress:finish()
      end
    end
  end

  ask(prompt, function(text)
    report(#vim.split(text, '\n') .. ' lines written')
  end, function(text, err)
    report(err and 'failed' or 'done', true)
    if err == 'cancelled' then
      return
    elseif err then
      return warn(err)
    end
    local proposal, notes = parse(text)
    if not proposal or #proposal == 0 then
      return warn 'Qwen4 did not return any code. Try again, or select a smaller part.'
    end
    proposal = reindent(proposal, common_indent(proposal), indent)
    if vim.deep_equal(proposal, original) then
      return vim.notify 'Qwen has no improvements to suggest.'
    end
    local function open()
      review(source, original, proposal, notes, filetype, get_range)
    end
    if vim.api.nvim_get_mode().mode == 'n' then
      return open()
    end
    -- Wait until you stop typing instead of taking over the screen.
    vim.notify 'Qwen is ready. Its version opens when you return to normal mode.'
    vim.api.nvim_create_autocmd('ModeChanged', { pattern = '*:n', once = true, callback = vim.schedule_wrap(open) })
  end)
end

return M
