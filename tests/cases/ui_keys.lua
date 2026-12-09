-- features/ui: the ? screen. Its keys are in sections, in a table of key and action; the
-- cursor stops on each key, so j and k go from one to the next. q leaves it for the view,
-- and closes the window only from a view; Q closes it from anywhere.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local api = vim.api

require('cinch').setup({
  confirm = false,
  specs = { { { H.src('alpha.nvim') }, { H.src('beta.nvim') } } },
})

H.after_startup(function()
  local ui = require('cinch.features.ui')
  vim.o.columns = 120
  ui.open()
  local w = ui.windows()

  ---@return string[]
  local function lines()
    return api.nvim_buf_get_lines(api.nvim_win_get_buf(w.list), 0, -1, false)
  end
  ---@param pattern string
  ---@return integer?
  local function line_of(pattern)
    for l, s in ipairs(lines()) do
      if s:find(pattern) then
        return l
      end
    end
  end
  local function cur()
    return api.nvim_win_get_cursor(w.list)[1]
  end

  H.press('?')
  H.eq(line_of('^ Keys') ~= nil, true, '? shows the keys')
  H.eq(line_of('^   Key +Action$') ~= nil, true, 'as a table of key and action')

  -- Each section once, in order, each with its keys under it.
  local sections = {}
  for _, s in ipairs(lines()) do
    for _, group in ipairs(require('cinch.features.ui.keys').groups) do
      if s == ' ' .. group then
        sections[#sections + 1] = group
      end
    end
  end
  H.eq(sections, require('cinch.features.ui.keys').groups, 'a section for each group, in order')
  local move, window = line_of('^ Move$'), line_of('^ Window$')
  H.eq(lines()[move + 1]:find('^   j, <Down> +Down to the next row') ~= nil, true, 'Move starts with j')
  local q = line_of('^   q +Close these keys')
  H.eq(q ~= nil and q > window, true, 'q is under Window')
  H.eq(line_of('^   %?  ') ~= nil, true, '? is listed too')

  -- Every line fits beside the border.
  local width = api.nvim_win_get_width(w.list)
  for _, s in ipairs(lines()) do
    assert(api.nvim_strwidth(s) <= width, ('%q is wider than %d'):format(s, width))
  end

  -- The cursor is on the first key and j and k go key to key, past the section titles.
  H.eq(cur(), move + 1, 'the cursor starts on the first key')
  H.eq(vim.wo[w.list].cursorline, true, 'its line lit')
  local last_move = line_of('^ Views and filters$') - 2
  api.nvim_win_set_cursor(w.list, { last_move, 0 })
  H.press('j')
  H.eq(cur(), last_move + 3, 'j goes past the blank line and the title to the next key')
  H.press('k')
  H.eq(cur(), last_move, 'and k back')
  H.press('3j')
  H.eq(lines()[cur()]:find('^   %S') ~= nil, true, 'a count lands on a key too')

  -- q goes back to the view, and only from a view does it close the window.
  H.press('q')
  H.eq({ ui.is_open(), line_of('^ Keys') }, { true, nil }, 'q leaves the keys, the window stays')
  H.press('?')
  H.press('<Esc>')
  H.eq({ ui.is_open(), line_of('^ Keys') }, { true, nil }, '<Esc> too')
  H.press('q')
  H.eq(ui.is_open(), false, 'q from a view closes the window')
  ui.open()
  w = ui.windows()
  H.press('?')
  H.press('Q')
  H.eq(ui.is_open(), false, 'Q closes it from the keys')
end)
