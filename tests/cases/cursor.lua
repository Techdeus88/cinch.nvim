-- features/ui: the cursor. Each view starts at its very top, the cursor on its first
-- row; j and k stop only on rows, section titles and entries, and on the first or last of
-- those the window shows the very top or end; ? and back keep where the view was; the
-- mouse wheel scrolling up is not pulled back down. No counts: 1 to 5 are the filters.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local api = vim.api

require('cinch').setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim') },
      { H.src('beta.nvim') },
      { H.src('delta.nvim'), cmd = 'DeltaGo' },
      { H.src('dashy'), cmd = 'DashyGo' },
      { H.src('floaty'), cmd = 'FloatyGo' },
    },
  },
})

H.after_startup(function()
  -- Short, so every list scrolls.
  vim.o.lines, vim.o.columns = 16, 100
  vim.cmd('Cinch')
  local w = require('cinch.features.ui').windows()
  local function cur()
    return api.nvim_win_get_cursor(w.list)[1]
  end
  local function top()
    return vim.fn.getwininfo(w.list)[1].topline
  end
  local function lines()
    return api.nvim_buf_get_lines(api.nvim_win_get_buf(w.list), 0, -1, false)
  end
  -- Headless, CursorMoved waits for a redraw that never comes: fire it as a screen would.
  local function moved()
    api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_win_get_buf(w.list) })
  end
  -- Opening starts an update check; let it end, so the list holds still.
  local u = require('cinch.features.updates')
  H.wait(function()
    return not u.checking
  end, 'the check opening started')
  vim.wait(100)
  vim.cmd('Cinch open plugins')
  H.eq(#lines() > api.nvim_win_get_height(w.list), true, 'the list is longer than its window')

  -- Plugins: the first row, past the filters, the window from its very top.
  local first = cur()
  H.eq({ first > 1, lines()[first]:find('%.nvim') ~= nil or lines()[first]:find('dashy') ~= nil, top() }, {
    true,
    true,
    1,
  }, 'Plugins starts on its first row, from the very top')
  H.press(('j'):rep(20))
  H.eq(cur() > first and top() > 1, true, 'j goes down to the last row, the window following')
  H.press(('k'):rep(20))
  H.eq({ cur(), top() }, { first, 1 }, 'k back to the first row shows the filters above it')
  H.press('G')
  moved()
  H.press('gg')
  moved()
  H.eq({ cur(), top() }, { first, 1 }, 'gg: the first row, from the very top')

  -- Another view starts at its top, not where the last one left the cursor.
  H.press('jj')
  H.press('<Tab>')
  H.eq(
    { top(), cur() > 1, lines()[cur()]:find('^ [▾▸]') },
    { 1, true, nil },
    'Triggers: its first row, not a title'
  )
  H.press('jjj')
  H.press('<Tab>')
  H.eq({ cur(), top() }, { 1, 1 }, 'Stats from its top')
  H.press('jjjjj')
  H.eq(top() > 1, true, 'j scrolls Stats, which has nothing to stop on')
  -- Stats with your 'scrolloff', re-drawn after each key as the spinner does.
  vim.o.scrolloff = 2
  local function redrawn()
    vim.cmd('doautocmd VimResized')
    vim.cmd('redraw')
    return top()
  end
  H.eq(vim.wo[w.list].cursorline, false, 'Stats shows no cursor line: nothing to stop on')
  local was = redrawn()
  H.press('j')
  H.eq(redrawn(), was + 1, 'j scrolls Stats one line, and a re-draw keeps it there')
  H.press('k')
  H.eq(redrawn(), was, 'k scrolls it back one line')
  local bottom = #lines() - api.nvim_win_get_height(w.list) + 1
  for _ = 1, #lines() + 5 do
    H.press('j')
    redrawn()
  end
  H.eq(redrawn(), bottom, 'j stops with the last line at the bottom: never past it, never short of it')
  H.press('k')
  H.eq(redrawn(), bottom - 1, 'k from the end scrolls back one line')
  H.press('gg')
  H.eq(redrawn(), 1, 'gg: Stats from its very top')
  vim.o.scrolloff = 0
  H.press('<Tab>')
  H.eq(vim.wo[w.list].cursorline, true, 'Profile shows the cursor line again')
  H.eq({ cur(), top(), lines()[1] }, { 1, 1, ' Order' }, 'Profile from its top, on its first header: Order')
  local order_hl = vim
    .iter(api.nvim_buf_get_extmarks(api.nvim_win_get_buf(w.list), -1, { 0, 0 }, { 0, -1 }, {
      details = true,
    }))
    :find(function(m)
      return m[4].hl_group == 'CinchSection'
    end)
  H.eq(order_hl and order_hl[4].hl_group, 'CinchSection', 'in the section color, as every header')
  H.press('j')
  local profile_first = cur()
  H.eq(profile_first, 2, 'the moments right under Order, no blank row between, as in every section')
  H.eq(
    lines()[profile_first]:find('^   %u%a+ +[%d.]+m?s') ~= nil,
    true,
    'j goes on to the moments of startup, entries too: ' .. lines()[profile_first]
  )
  H.press('j')
  H.eq(cur(), profile_first + 1, 'j goes to the next moment, not past it')
  H.press('kk')
  H.eq(cur(), 1, 'and k back up to Order')
  H.press('j')

  -- ? and back: where the view was.
  H.press('jjj')
  local at, t = cur(), top()
  H.press('?')
  H.eq({ lines()[cur()]:match('^   (j), '), top() }, { 'j', 1 }, '? from its top, on the first key')
  H.press('jjjjj')
  H.press('?')
  H.eq({ cur(), top() }, { at, t }, 'and back where Profile was')

  -- The wheel going up lands on a blank row: up to the entry above, not back down.
  local blank
  for l = at, 1, -1 do
    if lines()[l] == '' and l > profile_first then
      blank = l
      break
    end
  end
  if not blank then
    for l = at, #lines() do
      if lines()[l] == '' then
        blank = l
        break
      end
    end
  end
  api.nvim_win_set_cursor(w.list, { blank + 1, 0 })
  moved()
  api.nvim_win_set_cursor(w.list, { blank, 0 })
  moved()
  H.eq(cur() < blank, true, 'going up, a blank row gives way to the entry above')
  api.nvim_win_set_cursor(w.list, { blank - 1, 0 })
  moved()
  api.nvim_win_set_cursor(w.list, { blank, 0 })
  moved()
  H.eq(cur() > blank, true, 'going down, to the one below')
end)
