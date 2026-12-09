-- features/ui: `show = 'numbers'` numbers the list's rows in a column of cinch's own, from
-- 1 in each view, blank beside anything else; the text fits beside it. `#` switches it, and
-- it stays switched when the window opens again. Only the list gets the column.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local api = vim.api

require('cinch').setup({
  confirm = false,
  specs = { { { H.src('alpha.nvim') }, { H.src('beta.nvim') } } },
  ui = { show = 'numbers' },
})

H.after_startup(function()
  local ui = require('cinch.features.ui')
  vim.o.columns = 120
  ui.open()
  local w = ui.windows()
  local stc = "%!v:lua.require'cinch.features.ui'.number_column()"

  ---@return string[]
  local function lines()
    return api.nvim_buf_get_lines(api.nvim_win_get_buf(w.list), 0, -1, false)
  end
  --- What the column shows beside line `l`.
  ---@param l integer
  local function column(l)
    return api.nvim_eval_statusline(vim.wo[w.list].statuscolumn, { winid = w.list, use_statuscol_lnum = l }).str
  end
  --- The line of the row that shows `text`.
  ---@param text string
  local function line_of(text)
    for l, s in ipairs(lines()) do
      if s:find(text, 1, true) then
        return l
      end
    end
    error('no line with ' .. text .. ':\n' .. table.concat(lines(), '\n'))
  end
  --- Every line fits the width less `less`.
  ---@param less integer
  ---@param what string
  local function fits(less, what)
    local width = api.nvim_win_get_width(w.list) - less
    for _, s in ipairs(lines()) do
      assert(api.nvim_strwidth(s) <= width, ('%s: %q is wider than %d'):format(what, s, width))
    end
  end

  H.eq(vim.wo[w.list].statuscolumn, stc, 'the list has the column')
  for _, k in ipairs({ 'header', 'pane', 'footer' }) do
    H.eq(vim.wo[w[k]].statuscolumn, '', 'the ' .. k .. ' has none')
  end
  H.eq(vim.wo[w.list].number, false, "and not 'number'")
  H.eq({ column(line_of(' alpha.nvim ')), column(line_of(' beta.nvim ')) }, { '  1 ', '  2 ' }, 'rows from 1')
  H.eq(column(1), '    ', 'the line above them is blank')
  fits(4, 'Plugins')

  H.press('<Tab>')
  local numbers = {}
  for l = 1, #lines() do
    local n = vim.trim(column(l))
    if n ~= '' then
      numbers[#numbers + 1] = n
    end
  end
  H.eq(numbers[1], '1', 'Triggers starts again from 1')
  H.press('<Tab>')
  H.eq(vim.wo[w.list].statuscolumn, stc, 'Stats keeps the column')
  for l = 1, #lines() do
    H.eq(column(l), '    ', 'with nothing in it')
  end
  fits(4, 'Stats')
  H.press('<S-Tab>')
  H.press('<S-Tab>')

  H.press('#')
  H.eq(vim.wo[w.list].statuscolumn, '', '# takes it away')
  fits(0, 'no column')
  H.press('#')
  H.eq(vim.wo[w.list].statuscolumn, stc, '# again brings it back')

  -- A plugin decorates every open window.
  vim.wo[w.list].number = true
  vim.wo[w.list].statuscolumn = '%l '
  ui.open()
  H.eq({ vim.wo[w.list].number, vim.wo[w.list].statuscolumn }, { false, stc }, 'the next redraw puts ours back')

  H.press('#')
  ui.close()
  ui.open()
  w = ui.windows()
  H.eq(vim.wo[w.list].statuscolumn, '', 'switched off, it stays off when the window opens again')
end)
