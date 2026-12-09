-- features/ui: start_tall and start_even open the window as `-` and `=` leave it, and
-- the keys still switch back. The details pane is hidden until <CR> on a row, follows
-- the cursor, and <CR> again or <Esc> hides it; <Esc> then closes the window.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local api = vim.api

require('cinch').setup({
  confirm = false,
  specs = { { { H.src('alpha.nvim') } } },
  ui = { start_tall = true, start_even = true },
})

H.after_startup(function()
  -- Wide enough for the pane beside the list: 150 columns at 75%.
  vim.o.columns = 200
  vim.cmd('Cinch')
  local w = require('cinch.features.ui').windows()
  local lines_h = vim.o.lines - vim.o.cmdheight
  local function height()
    local head, foot = api.nvim_win_get_config(w.header), api.nvim_win_get_config(w.footer)
    return foot.row + foot.height + 2 - head.row
  end
  local function widths()
    return { api.nvim_win_get_config(w.list).width + 2, api.nvim_win_get_config(w.pane).width + 2 }
  end
  local function hidden()
    return api.nvim_win_get_config(w.pane).hide
  end
  local function pane()
    return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(w.pane), 0, -1, false), '\n')
  end
  H.eq(height(), math.floor(lines_h * 0.95), 'start_tall opens it 95% tall')
  H.eq({ hidden(), api.nvim_win_get_config(w.list).width + 2 }, { true, 150 }, 'no pane on open: the list is whole')
  local ui = require('cinch.features.ui')
  local l = vim.fn.match(api.nvim_buf_get_lines(api.nvim_win_get_buf(w.list), 0, -1, false), ' alpha\\.nvim ') + 1
  api.nvim_win_set_cursor(w.list, { l, 0 })
  H.press('<CR>')
  H.eq(hidden(), false, '<CR> on a row shows the pane')
  H.eq(pane():find('alpha.nvim', 1, true) ~= nil, true, 'with that plugin')
  local function footer()
    local f = api.nvim_win_get_config(w.pane).footer
    return type(f) == 'table' and table.concat(vim.tbl_map(function(ch)
      return ch[1]
    end, f)) or f
  end
  H.eq(footer(), ' c/C  Check  u/U  Update  d  Delete  s  Sync  ?  Help ', 'its bottom border shows the keys')
  H.eq(api.nvim_win_get_config(w.pane).footer[1][2], 'CinchHintKey', 'each key on its shade')
  H.press('<Tab>')
  H.eq(footer() or '', '', 'only in the Plugins view')
  H.press('<S-Tab>')
  H.eq(widths(), { 75, 75 }, 'start_even opens the list and the pane 50/50')
  H.press('<CR>')
  H.eq(hidden(), true, '<CR> again hides it')
  H.press('<CR>')
  H.press('<Esc>')
  H.eq({ hidden(), ui.is_open() }, { true, true }, '<Esc> hides it first')
  H.press('<Esc>')
  H.eq(ui.is_open(), false, 'then closes the window')
  vim.cmd('Cinch')
  w = ui.windows()
  H.eq(hidden(), true, 'and it opens hidden again')
  H.press('<CR>')
  H.press('-')
  H.eq(height(), math.floor(lines_h * 0.75), '- goes back to 75%')
  H.press('=')
  H.eq(widths(), { 105, 45 }, '= goes back to 70/30')
end)
