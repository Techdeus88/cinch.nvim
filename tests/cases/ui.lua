-- features/ui: the header, the two panes and the footer, sizes, views, folding, filtering,
-- the pane following the cursor, the action keys, gf, and closing.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local api = vim.api

local beta_src, beta_dir = H.own('beta.nvim')
require('cinch').setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim'), opts = { style = 'night' } },
      { beta_src },
      { H.src('delta.nvim'), cmd = 'DeltaGo', deps = { H.src('gamma') } },
      { H.src('dashy'), cmd = 'DashyGo' },
      { H.src('floaty'), cmd = 'FloatyGo' },
    },
  },
})

---@param win integer
---@return string[]
local function lines(win)
  return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
end

---@param win integer
---@param pat string
---@return integer?
local function line_of(win, pat)
  for i, l in ipairs(lines(win)) do
    if l:find(pat) then
      return i
    end
  end
end

--- Put the cursor on a line of the list, as j/k would, so the pane follows.
---@param win integer
---@param pat string
local function go(win, pat)
  api.nvim_win_set_cursor(win, { assert(line_of(win, pat), pat), 0 })
  api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_win_get_buf(win) })
  vim.wait(20)
end

local function floats()
  return #vim.tbl_filter(function(w)
    return api.nvim_win_get_config(w).relative ~= ''
  end, api.nvim_list_wins())
end

H.after_startup(function()
  local ui = require('cinch.features.ui')
  H.eq(package.loaded['cinch.features.ui.plugins'], nil, 'the drawing code waits for the first open')
  H.commit(beta_dir, 'feat: from ui')

  -- The backdrop blends, which needs 'termguicolors'.
  vim.o.termguicolors = true
  vim.cmd('Cinch')
  local w = ui.windows()
  local bd = api.nvim_win_get_config(w.backdrop)
  H.eq(
    { bd.width, bd.height, bd.zindex < api.nvim_win_get_config(w.header).zindex, vim.wo[w.backdrop].winblend },
    { vim.o.columns, vim.o.lines - vim.o.cmdheight, true, 60 },
    'a backdrop over the editor, under the window'
  )
  local lines_h = vim.o.lines - vim.o.cmdheight
  --- The cells the four windows take, borders included: { width, height }.
  local function size()
    local head, foot = api.nvim_win_get_config(w.header), api.nvim_win_get_config(w.footer)
    return { head.width + 2, foot.row + foot.height + 2 - head.row }
  end
  H.eq(size(), { math.floor(vim.o.columns * 0.75), math.floor(lines_h * 0.75) }, 'four windows at 75%')
  H.eq(
    { api.nvim_win_get_config(w.pane).hide, api.nvim_win_get_config(w.list).width + 2 },
    { true, math.floor(vim.o.columns * 0.75) },
    'no details pane until <CR> on a row: the list takes the whole width'
  )
  H.press('<CR>')
  local head_cfg, list_cfg = api.nvim_win_get_config(w.header), api.nvim_win_get_config(w.list)
  local pane_cfg, foot_cfg = api.nvim_win_get_config(w.pane), api.nvim_win_get_config(w.footer)
  H.eq(
    { list_cfg.row, pane_cfg.row, foot_cfg.row, head_cfg.height, foot_cfg.height },
    { head_cfg.row + 3, list_cfg.row + list_cfg.height + 2, pane_cfg.row + pane_cfg.height + 2, 1, 1 },
    'the header on top, one line, then the list, the pane under it, and the footer, one line'
  )
  H.eq(api.nvim_get_current_win(), w.list, 'the cursor is in the list')
  H.eq(api.nvim_win_get_config(w.pane).hide, false, 'the pane shows')
  H.eq(pane_cfg.col, list_cfg.col, 'the pane under the list, in an 80-column editor')
  H.eq(#lines(w.header), 1, 'the header is one line')
  local title = lines(w.header)[1]
  H.eq(
    title:find('^ startup [%d.]+m?s ') ~= nil and title:find('plugins  triggers  stats  profile  log $') ~= nil,
    true,
    'startup on the left of the header, the tabs on the right: ' .. title
  )
  H.eq(vim.fn.strdisplaywidth(title), head_cfg.width, 'all of it in view, in an 80-column editor')
  local layout_ = require('cinch.features.ui.layout')
  --- The footer's line, `width` cells, with `op` under way.
  local function foot_text(width, op)
    local chunks = layout_.footer(width, { views = ui.views, view = 'plugins', op = op, marked = 0 })
    return table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks))
  end
  H.eq(vim.trim(foot_text(148)), '', 'the footer is for messages only: no keys')
  H.eq(lines(w.footer)[1]:find('Checking plugins', 1, true) ~= nil, true, 'then the check that opening started')
  local check = { kind = 'check', total = 6, done = 0, status = {} }
  local r = foot_text(148, check)
  local at, len = r:find('Checking', 1, true), vim.fn.strdisplaywidth(vim.trim(r))
  local pad = vim.fn.strdisplaywidth(r:match('^ *'))
  H.eq(at ~= nil and math.abs(pad - (148 - pad - len)) <= 1, true, 'what is under way, in the middle: ' .. r)
  H.eq(foot_text(40, check):find('Checking', 1, true) ~= nil, true, 'and still there in a narrow footer')
  local stats = require('cinch.features.stats')
  local was_ui = stats.marks.uienter
  stats.marks.uienter = (stats.marks.vimenter or 0) + 16
  local both = table.concat(vim.tbl_map(function(c)
    return c[1]
  end, layout_.header(148, { views = ui.views, view = 'plugins' })))
  H.eq(both:find('^ startup [%d.]+m?s · ui [%d.]+m?s ') ~= nil, true, 'and the ui time after it: ' .. both)
  local tight = table.concat(vim.tbl_map(function(c)
    return c[1]
  end, layout_.header(60, { views = ui.views, view = 'plugins' })))
  H.eq(
    { tight:find(' ui ', 1, true) == nil, tight:find('log $') ~= nil },
    { true, true },
    'short of room, the ui time goes first and the tabs stay: ' .. tight
  )
  stats.marks.uienter = was_ui

  -- In a wide header the name sits in the middle, on a banner.
  local layout = require('cinch.features.ui.layout')
  local shape = { opts = ui.opts, view = 'plugins', views = ui.views, help = false, split = true }
  local head = layout.header(148, shape)
  local before, banner_at, total = 0, nil, 0
  for i, c in ipairs(head) do
    if c[2] == 'CinchBanner' and vim.trim(c[1]) == 'cinch' then
      banner_at = i
    end
  end
  assert(banner_at, 'the name is on a banner')
  local first = banner_at - (head[banner_at - 1][2] == 'CinchBannerCap' and 1 or 0)
  local last = banner_at + (head[banner_at + 1][2] == 'CinchBannerCap' and 1 or 0)
  local name_w = 0
  for i, c in ipairs(head) do
    local w_ = vim.fn.strdisplaywidth(c[1])
    total = total + w_
    if i < first then
      before = before + w_
    elseif i <= last then
      name_w = name_w + w_
    end
  end
  H.eq(total, 148, 'the header line fills its window')
  H.eq(math.abs(before - (total - before - name_w)) <= 1, true, 'with the name in the middle')
  local sel = layout.footer(148, vim.tbl_extend('force', shape, { marked = 2 }))
  H.eq(
    vim.tbl_map(
      function(c)
        return vim.trim(c[1])
      end,
      vim.tbl_filter(function(c)
        return c[2] == 'CinchBanner'
      end, sel)
    ),
    { '2 selected' },
    'the footer counts the selection, on a banner'
  )
  local side = table.concat(vim.tbl_map(function(c)
    return c[1]
  end, layout.footer(148, vim.tbl_extend('force', shape, { marked = 2, notice = { text = 'hi', level = 2 } }))))
  H.eq(vim.trim(side):find('2 selected .* hi$') ~= nil, true, 'and a message beside it: ' .. side)
  H.eq(vim.fn.strdisplaywidth(side), 148, 'the footer line fills its window')

  local u = require('cinch.features.updates')
  H.eq(u.checking, true, 'opening starts an update check')
  H.wait(function()
    return not u.checking
  end, 'the check')
  vim.wait(50)
  H.eq(
    lines(w.list)[line_of(w.list, ' beta%.nvim ')]:find('beta.nvim 1 commit', 1, true) ~= nil,
    true,
    'commits behind'
  )

  -- Above the list, the filters and a rule under them, as the pane has under its title.
  local by = { loaded = 0, waiting = 0, disabled = 0 }
  for _, p in ipairs(require('cinch.state').list) do
    local k = (p.state == 'pending' or p.state == 'registered') and 'waiting' or p.state
    by[k] = (by[k] or 0) + 1
  end
  local function sub()
    return lines(w.list)[1]
  end
  local n_all = #require('cinch.state').list
  H.eq(sub(), ('  \u{f03a} All (%d) '):format(n_all), 'one filter on show, All first: ' .. sub())
  H.eq(lines(w.list)[2]:gsub('─', ''), ' ', 'then a rule')
  ---@return boolean whether every plugin row shows `mark`, and there is one
  local function only(mark)
    local n = 0
    for i, l in ipairs(lines(w.list)) do
      local row_mark = i > 2
        and vim.iter({ '●', '○', '✕', '✗' }):find(function(m)
          return vim.startswith(l, ' ' .. m .. ' ')
        end)
      if row_mark then
        n = n + 1
        if row_mark ~= mark then
          return false
        end
      end
    end
    return n > 0
  end
  go(w.list, ' floaty ')
  H.press('l')
  H.eq({ sub(), only('●') }, { ('  ● Loaded (%d) '):format(by.loaded), true }, 'l: the next filter, Loaded')
  local under = vim.api.nvim_get_current_line():match('^ ● (%S+)')
  H.eq(
    lines(w.pane)[1]:match('^ (%S+)'),
    under,
    'the plugin it hid leaves the pane: the pane shows the one under the cursor'
  )
  H.press('l')
  H.eq({ sub(), only('○') }, { ('  ○ Waiting (%d) '):format(by.waiting), true }, 'then Waiting')
  H.press('l')
  H.eq(sub():find('Disabled (' .. by.disabled .. ')', 1, true) ~= nil, true, 'then Disabled')
  local when = {}
  for _, p in ipairs(require('cinch.state').list) do
    when[p.when] = (when[p.when] or 0) + 1
  end
  for _, k in ipairs({ { 'now', 'Now' }, { 'later', 'Later' }, { 'trigger', 'Trigger' } }) do
    H.press('l')
    H.eq(sub():find(('%s (%d)'):format(k[2], when[k[1]] or 0), 1, true) ~= nil, true, 'then ' .. k[2] .. ': ' .. sub())
  end
  H.press('l')
  H.eq(sub():find('All', 1, true) ~= nil, true, 'and round to All; Failed only while something has failed')
  H.press('h')
  H.eq(sub():find('Trigger', 1, true) ~= nil, true, 'h goes back')
  H.press('l')
  local one = require('cinch.state').list[1]
  local was = one.state
  one.state = 'failed'
  H.press('h')
  H.eq({ sub():find('Failed (1)', 1, true) ~= nil, only('✗') }, { true, true }, 'a failed plugin gets its own filter')
  one.state = was
  H.press('l')

  -- A row: the status light, the name, its load time and bar, then how it loads,
  -- each kind on a chip of its own color.
  local icons = require('cinch.features.ui.plugins').icons
  ---@param l integer
  ---@return table<string, true> the groups on that line of the list
  local function groups(l)
    local res = {}
    local marks = api.nvim_buf_get_extmarks(
      api.nvim_win_get_buf(w.list),
      -1,
      { l - 1, 0 },
      { l - 1, -1 },
      { details = true }
    )
    for _, m in ipairs(marks) do
      res[m[4].hl_group or m[4].line_hl_group or ''] = true
    end
    return res
  end
  local alpha_at = assert(line_of(w.list, ' alpha%.nvim '))
  local alpha_row = lines(w.list)[alpha_at]
  H.eq(alpha_row:find('● alpha.nvim (', 1, true) ~= nil, true, 'the lit light left of the name, then its load time')
  H.eq(alpha_row:find(icons.later .. ' later', 1, true) ~= nil, true, 'later: its icon and name')
  H.eq(groups(alpha_at).CinchKindLaterText, true, 'in the later color, with no shade behind it')
  H.eq(groups(alpha_at).CinchKindLater, nil, 'and no chip')
  H.eq(alpha_row:find('\u{e0b6}', 1, true), nil, 'square, with no rounded ends')
  local delta_at = assert(line_of(w.list, ' delta%.nvim '))
  H.eq(lines(w.list)[delta_at]:find(icons.cmd .. ' cmd.* DeltaGo') ~= nil, true, 'a trigger: its chip, then its value')
  H.eq(groups(delta_at).CinchKindCmdText, true, 'in the command color')
  local gamma_at = assert(line_of(w.list, ' gamma '))
  H.eq(
    lines(w.list)[gamma_at]:find(icons.dep .. ' dep.* delta%.nvim') ~= nil,
    true,
    'a dependency: dep, then who needs it'
  )
  H.eq(groups(gamma_at).CinchDepName, true, 'its name in the dependency style')
  go(w.list, ' gamma ')
  H.eq(line_of(w.pane, '^ Load +' .. icons.dep .. ' dep$') ~= nil, true, 'its pane: just its load type')
  H.eq(line_of(w.pane, '^ Needed by +delta%.nvim') ~= nil, true, 'and which they are')
  H.eq(table.concat(lines(w.list), '\n'):find('by later', 1, true), nil, 'no "by later"')

  -- Working plugins sit on top, and the cursor moves freely while their spinner turns.
  local state = require('cinch.state')
  state.activity(H.plugin('beta.nvim'), 'building')
  vim.wait(50)
  local working = line_of(w.list, '▾ Working 1')
  H.eq(working ~= nil and working < line_of(w.list, ' alpha%.nvim '), true, 'working comes first, under its title')
  H.eq(lines(w.list)[working + 1]:find('beta%.nvim .*building…') ~= nil, true, 'with what it is doing')
  H.eq(line_of(w.list, '▾ Loaded'), nil, 'the states the filters count have no title')
  go(w.list, '▾ Working')
  H.press('<CR>')
  H.eq(line_of(w.list, '▸ Working 1') ~= nil and line_of(w.list, 'building…') == nil, true, 'it folds')
  H.press('<CR>')
  go(w.list, ' alpha%.nvim ')
  vim.wait(250)
  H.eq(
    api.nvim_win_get_cursor(w.list)[1],
    line_of(w.list, ' alpha%.nvim '),
    'the spinner leaves the cursor where it is'
  )
  -- Down out of the working section: j skips the blank row under it for the next plugin,
  -- and the spinner's redraws must not pull the cursor back up.
  go(w.list, ' beta%.nvim ')
  H.press('j')
  vim.wait(250)
  local blank = working + 2
  H.eq(lines(w.list)[blank], '', 'a blank row parts the working section from the rest')
  H.eq(api.nvim_win_get_cursor(w.list)[1], blank + 1, 'j skips it for the next plugin, and stays there')
  H.press('k')
  H.eq(api.nvim_win_get_cursor(w.list)[1], blank - 1, 'k skips it back up')
  -- Only rows and section titles: never the filters, a blank row or a rule.
  H.press('gg')
  -- Headless, CursorMoved waits for a redraw that never comes: fire it as a screen would.
  api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_win_get_buf(w.list) })
  local first_row = api.nvim_win_get_cursor(w.list)[1]
  H.eq(first_row > 1 and lines(w.list)[first_row] ~= '', true, 'gg lands on the first row, past the filters')
  H.press('k')
  H.eq(api.nvim_win_get_cursor(w.list)[1], first_row, 'k on the first row stays')
  api.nvim_win_set_cursor(w.list, { blank, 0 })
  api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_win_get_buf(w.list) })
  H.eq(api.nvim_win_get_cursor(w.list)[1], blank + 1, 'a click on a blank row moves to the row under it')
  state.activity(H.plugin('beta.nvim'), nil)
  vim.wait(50)

  go(w.list, ' alpha%.nvim ')
  H.eq(lines(w.pane)[1]:find('alpha', 1, true) ~= nil, true, 'the pane follows the cursor')
  H.eq(line_of(w.pane, "require%('alpha'%)%.setup%(opts%)") ~= nil, true, 'with what config called')
  H.eq(line_of(w.pane, 'style = "night"') ~= nil, true, 'and the opts it got')
  -- Long paths wrap under themselves; read them whole.
  local function whole_pane()
    return (table.concat(lines(w.pane), '\n'):gsub('\n' .. (' '):rep(11), ''))
  end
  H.eq(whole_pane():find('ui%.lua:%d+') ~= nil, true, 'and where its spec is')
  local function top()
    return vim.fn.getwininfo(w.pane)[1].topline
  end
  H.press('<C-d>')
  H.eq(top() > 1, true, '<C-d> scrolls the pane')
  H.press('<C-u>')
  H.eq(top(), 1, '<C-u> back up')
  H.press('<C-d>')
  go(w.list, ' beta%.nvim ')
  H.eq(top(), 1, 'another plugin starts at its top')
  go(w.list, ' alpha%.nvim ')
  local pane = whole_pane()
  H.eq(pane:find('Path +[^\n]*/pack/core/opt/alpha%.nvim\n') ~= nil, true, 'its folder')
  H.eq(pane:find('Source +file://[^\n]*alpha%.nvim\n') ~= nil, true, 'its url')
  -- The name alone on top, then its fields in one order, Spec last.
  local shown = lines(w.pane)
  H.eq(vim.trim(shown[1]), 'alpha.nvim', 'the name alone on the top line: its status moved down')
  local order = { 'Status', 'Load', 'Source', 'Path', 'Version', 'Revision', 'Update', 'Branches', 'Tags', 'Config' }
  local keys = {}
  for _, line in ipairs(shown) do
    local key = line:match('^ (%u%a*)  ')
    if key and vim.list_contains(order, key) or key == 'Spec' then
      keys[#keys + 1] = key
    end
  end
  H.eq(
    { keys[1], keys[2], keys[3], keys[#keys] },
    { 'Status', 'Load', 'Source', 'Spec' },
    'Status, Load, Source first, Spec last: ' .. table.concat(keys, ' ')
  )
  local prev = 0
  for _, key in ipairs(keys) do
    local i = key == 'Spec' and #order + 1 or vim.fn.index(order, key) + 1
    H.eq(i > prev, true, 'in order: ' .. table.concat(keys, ' '))
    prev = i
  end
  H.eq(
    line_of(w.pane, '^ Status +%S+ loaded · [%d.]+m?s$') ~= nil,
    true,
    'its light, state and load time under Status'
  )
  H.eq(line_of(w.pane, '^ Readme'), nil, 'no readme')
  H.eq(
    line_of(w.pane, '^ Load +%S+ %l[%l_]* · #%d+ at [%d.]+m?s$') ~= nil,
    true,
    'Load: its load type, then its place in the load order and when'
  )
  local load_hl, loaded_hl =
    api.nvim_get_hl(0, { name = 'CinchLoadType' }), api.nvim_get_hl(0, { name = 'CinchLoaded' })
  H.eq(load_hl.fg ~= nil and load_hl.fg ~= loaded_hl.fg, true, 'in a color apart from Status')
  -- The folder and the url each look their own way: the text in each group, in order.
  ---@param width integer
  ---@return table<string, string>
  local function parts(width)
    local c = require('cinch.features.ui.plugins').pane('alpha.nvim', width, { folded = {}, tick = 0, spec_lines = {} })
    -- The key each line is under; a wrapped line is under the one before it.
    local key_of, key = {}, nil
    for l, line in ipairs(c.lines) do
      key = line:match('^ (%u[%a ]-)  ') or key
      key_of[l] = key
    end
    local out = {}
    for _, h in ipairs(c.hls) do
      local k = key_of[h[1] + 1]
      if (k == 'Path' or k == 'Source') and h[4]:find('^Cinch[DU][ir][rl]') then
        out[h[4]] = (out[h[4]] or '') .. c.lines[h[1] + 1]:sub(h[2] + 1, h[3])
      end
    end
    return out
  end
  local dir = vim.fn.fnamemodify(H.plugin('alpha.nvim').path, ':~')
  local wide = parts(200)
  H.eq(
    { wide.CinchDir .. wide.CinchDirName, wide.CinchDirName, wide.CinchUrl },
    -- On Windows the drive stands where the host would: file://C:/
    { dir, 'alpha.nvim', H.plugin('alpha.nvim').src:match('^file://[^/]*/') },
    "the folder's name apart from its parents, the url's host from its path"
  )
  H.eq(wide.CinchUrl .. wide.CinchUrlPath, H.plugin('alpha.nvim').src, 'the whole url')
  H.eq(parts(30), wide, 'a narrow pane cuts them to more lines, each part keeping its look')
  local full = require('cinch.features.ui.plugins').pane('alpha.nvim', 200, { folded = {}, tick = 0, spec_lines = {} })
  local spec = vim.iter(full.hls):find(function(h)
    return h[4] == 'CinchDirName' and full.lines[h[1] + 1]:find('^ Spec ') ~= nil
  end)
  H.eq(spec ~= nil, true, 'Spec looks like Path: its file bold after its folders')
  local dir_hl, url_hl = api.nvim_get_hl(0, { name = 'CinchDirName' }), api.nvim_get_hl(0, { name = 'CinchUrlPath' })
  H.eq(
    { dir_hl.bold, dir_hl.underline, url_hl.underline, dir_hl.fg ~= url_hl.fg },
    { true, nil, true, true },
    'the name bold, the url underlined, in another hue'
  )
  H.eq(line_of(w.pane, '^ Revision +' .. H.plugin('alpha.nvim').rev:sub(1, 7)) ~= nil, true, 'the commit on disk')
  H.wait(function()
    return line_of(w.pane, '^ Branches +main$') ~= nil
  end, 'the branch it follows, from what vim.pack.get gave the check')
  H.eq(line_of(w.pane, '^ Update +up to date$') ~= nil, true, 'and nothing to update')

  -- Select two, and L loads both; the selection is done with after.
  ---@return integer rows with the selection shade
  local function shaded()
    local marks = api.nvim_buf_get_extmarks(api.nvim_win_get_buf(w.list), -1, 0, -1, { details = true })
    return #vim.tbl_filter(function(m)
      return m[4].line_hl_group == 'CinchMarked'
    end, marks)
  end
  go(w.list, ' alpha%.nvim ')
  H.press('<S-CR>')
  H.eq(shaded(), 1, '<S-CR> shades the plugin row it selects')
  go(w.list, ' delta%.nvim ')
  H.press('<S-CR>')
  H.eq(shaded(), 2, 'and the next')
  H.press('L')
  H.eq(H.plugin('delta.nvim').state, 'loaded', 'L loads every selected plugin')
  H.eq(shaded(), 0, 'and lets go of them')

  go(w.list, ' floaty ')
  H.press('u')
  H.eq(line_of(w.list, ' floaty .*already up to date') ~= nil, true, 'u with no update says so on the row')
  H.eq(H.footer():find('already', 1, true), nil, 'not in the footer')
  H.eq(groups(assert(line_of(w.list, ' floaty '))).CinchUpToDate, true, 'in a color of its own')
  go(w.list, ' alpha%.nvim ')
  H.press('L')
  H.eq(line_of(w.list, ' alpha%.nvim .*already loaded') ~= nil, true, 'L on a loaded plugin says so on the row')
  H.press('i')
  H.eq(line_of(w.list, ' alpha%.nvim .*already installed') ~= nil, true, 'i on one on disk says so too')
  H.eq(H.footer():find('already', 1, true), nil, 'neither in the footer')
  local function fg(group)
    return api.nvim_get_hl(0, { name = group, link = false }).fg
  end
  local canvas = require('cinch.features.ui.canvas')
  for _, kind in ipairs({ 'now', 'later', 'event', 'ft', 'cmd', 'keys', 'dep', 'trigger', 'off' }) do
    local _, text = canvas.kind_hl(kind)
    H.eq(fg('CinchUpToDate') ~= fg(text), true, 'not the color of ' .. kind)
  end
  H.press('-')
  H.eq(size(), { math.floor(vim.o.columns * 0.75), math.floor(lines_h * 0.95) }, '- makes it 95% tall')
  H.press('-')
  H.eq(size(), { math.floor(vim.o.columns * 0.75), math.floor(lines_h * 0.75) }, '- again goes back')
  -- Wide enough for the pane beside the list: 150 columns at 75%.
  local cols = vim.o.columns
  vim.o.columns = 200
  vim.wait(20)
  local function widths()
    return { api.nvim_win_get_config(w.list).width + 2, api.nvim_win_get_config(w.pane).width + 2 }
  end
  H.eq(widths(), { 105, 45 }, 'the list and the pane 70/30')
  H.press('=')
  H.eq(widths(), { 75, 75 }, '= makes them 50/50')
  H.press('=')
  H.eq(widths(), { 105, 45 }, '= again goes back')
  vim.o.columns = cols
  vim.wait(20)

  go(w.list, '▾ Updates')
  H.press('<CR>')
  H.eq(line_of(w.list, '▸ Updates') ~= nil and line_of(w.list, ' beta%.nvim ') == nil, true, '<CR> folds a section')
  H.press('<CR>')
  H.eq(line_of(w.list, ' beta%.nvim ') ~= nil, true, 'and opens it again')

  -- cinch takes the text itself: no input prompt of Neovim's or a plugin's.
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.ui.input = function()
    error('vim.ui.input was called')
  end
  ---@return string
  local function footer()
    return lines(w.footer)[1]
  end
  -- Queued, then read by cinch key by key.
  local typing = {}
  api.nvim_feedkeys(vim.keycode('ab<BS>c<CR>'), 't', false)
  ui.input({
    prompt = 'filter: ',
    change = function()
      typing[#typing + 1] = footer()
    end,
    done = function(text)
      typing[#typing + 1] = text
    end,
  })
  H.eq(typing[#typing], 'ac', 'cinch reads what you type, key by key')
  H.eq(table.concat(typing, '|'):find('filter: ab▏', 1, true) ~= nil, true, 'and shows it in the footer as you type')
  H.press('/del<CR>')
  H.eq(line_of(w.list, ' alpha%.nvim ') == nil and line_of(w.list, ' delta%.nvim ') ~= nil, true, '/ filters by name')
  H.eq(footer():find('filter:', 1, true), nil, 'and the prompt leaves the footer')
  go(w.list, ' delta%.nvim ')
  H.press('L')
  H.eq(H.plugin('delta.nvim').state, 'loaded', 'L loads the plugin under the cursor')
  H.press('/<C-u><CR>')
  H.eq(line_of(w.list, ' alpha%.nvim ') ~= nil, true, 'an empty filter clears it')
  H.press('/zzz<Esc>')
  H.eq(line_of(w.list, ' alpha%.nvim ') ~= nil, true, '<Esc> gives the filter up')

  -- Plugins that grab the current window as they load must not close or take over cinch.
  local editor = vim.fn.win_getid(1)
  go(w.list, ' dashy ')
  H.press('L')
  H.eq(ui.is_open(), true, 'a plugin opening a buffer as it loads leaves the window open')
  H.eq(vim.b[api.nvim_win_get_buf(editor)].dashy, true, 'its buffer opened in your editor window')
  H.eq(vim.bo[api.nvim_win_get_buf(w.list)].filetype, 'cinch', 'not in cinch')
  go(w.list, ' floaty ')
  H.press('L')
  H.eq(ui.is_open(), true, 'a plugin opening a focused float leaves the window open')
  api.nvim_win_close(vim.g.floaty_win, true)
  api.nvim_set_current_win(w.list)
  api.nvim_set_current_win(editor)
  vim.wait(30)
  H.eq(api.nvim_get_current_win(), w.list, 'the cursor cannot leave for an editor window')

  go(w.list, ' beta%.nvim ')
  H.press('u')
  H.eq(u.results['beta.nvim'], nil, 'u applies its update')

  H.press('<Tab>')
  H.eq(line_of(w.list, ' Commands %d') ~= nil, true, '<Tab> goes to triggers')
  H.eq(api.nvim_win_get_config(w.pane).hide, false, 'with the details pane')
  go(w.list, ':DeltaGo')
  H.eq(lines(w.pane)[1]:find('cmd :DeltaGo', 1, true) ~= nil, true, 'which follows the trigger under the cursor')
  H.eq(line_of(w.pane, 'delta%.nvim') ~= nil, true, 'and shows its plugins')
  H.press('<Tab>')
  H.eq(api.nvim_win_get_config(w.pane).hide, true, 'stats uses the whole width')
  H.eq(line_of(w.list, '^ Startup') ~= nil and line_of(w.list, '^ Slowest') ~= nil, true, 'then stats')
  H.press('<Tab>')
  H.eq(api.nvim_win_get_config(w.pane).hide, true, 'profile uses the whole width')
  H.eq(line_of(w.list, '^ Order') ~= nil and line_of(w.list, '^ ▾ Cinch ') ~= nil, true, 'then profile')
  H.eq(line_of(w.list, '^ profile'), nil, 'its name only in the header')
  local start_at, done_at = line_of(w.list, '^   CinchStart '), line_of(w.list, '^   CinchDone ')
  local enter_at = line_of(w.list, '^   VimEnter ')
  H.eq(start_at ~= nil and done_at ~= nil and enter_at ~= nil, true, 'the moments of startup')
  H.eq(start_at < done_at and done_at < enter_at, true, 'in the order they happened')
  H.eq(lines(w.list)[done_at]:find('(+', 1, true) ~= nil, true, 'each with the time since the one before')
  H.eq(line_of(w.list, '^ ▾ Plugin Files at Startup ') ~= nil, true, 'with the files sourced at startup')
  H.eq(line_of(w.list, '^   ▾ .*alpha%.nvim  later') ~= nil, true, 'a later plugin under later')
  H.eq(line_of(w.list, '^     ▾ packadd ') ~= nil, true, 'the steps of its load')
  H.eq(line_of(w.list, '^         plugin/alpha%.lua ') ~= nil, true, 'holding the files they sourced')
  H.press('<C-s>')
  H.eq(line_of(w.list, '^ By Time') ~= nil, true, '<C-s> sorts by time')
  H.press('<C-s>')
  H.eq(line_of(w.list, '^ Order') ~= nil, true, 'and back to order')
  H.press('<C-f>100000<CR>')
  H.eq(line_of(w.list, 'alpha%.nvim') == nil and line_of(w.list, ' Over ') ~= nil, true, '<C-f> hides what took less')
  H.press('<C-f><C-u><CR>')
  H.eq(line_of(w.list, 'alpha%.nvim') ~= nil, true, 'empty shows it all again')
  go(w.list, '^ ▾ Later ')
  H.press('<CR>')
  local later_alpha = '^   ▾ .*alpha%.nvim  later'
  H.eq(line_of(w.list, '^ ▸ Later ') ~= nil and line_of(w.list, later_alpha) == nil, true, '<CR> folds a node')
  H.press('<CR>')
  H.eq(line_of(w.list, later_alpha) ~= nil, true, 'and opens it')
  H.eq(line_of(w.list, '^ ▾ Builds and vim%.pack ') ~= nil, true, 'then builds and vim.pack runs')
  H.eq(line_of(w.list, '^     update beta%.nvim ') ~= nil, true, 'an update, by its plugin')
  H.press('<Tab>')
  H.eq(line_of(w.list, '^ %d%d:%d%d:%d%d ') ~= nil, true, 'then log')
  H.press('<Tab>')
  H.eq(api.nvim_win_get_config(w.pane).hide, false, 'then back to plugins, with the pane')
  H.press('<S-Tab>')
  H.eq(line_of(w.list, '^ %d%d:%d%d:%d%d ') ~= nil, true, '<S-Tab> goes back')
  H.press('?')
  H.eq(line_of(w.list, '^ Keys') ~= nil, true, '? shows the keys')
  H.press('?')

  vim.cmd('Cinch open plugins')
  go(w.list, ' alpha%.nvim ')
  H.press('gf')
  vim.wait(30)
  H.eq(ui.is_open(), false, 'gf closes the window')
  H.eq(api.nvim_buf_get_name(0):find('ui%.lua$') ~= nil, true, 'and opens the spec file')
  H.eq(api.nvim_get_current_line():find('alpha.nvim', 1, true) ~= nil, true, 'at the plugin')

  vim.cmd('Cinch open stats')
  H.eq(floats(), 5, 'backdrop, header, list, pane and footer')
  H.press('q')
  vim.wait(30)
  H.eq(floats(), 0, 'q closes all five')
end)
