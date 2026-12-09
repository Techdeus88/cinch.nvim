-- The cinch window's keys: what each one does, and the ? screen made from the same
-- list, so the two never disagree. ui/init.lua hands in what the keys act on, and
-- loads this file on the window's first open.

local state = require('cinch.state')

local api = vim.api

local M = {}

---@class cinch.ui.Window what the keys need from the window
---@field ui table its state: view, tall, even, numbers, details, help, selected, canvas, list, ctx
---@field views string[]
---@field render fun()
---@field redraw fun()
---@field read_orphans fun()
---@field scroll_pane fun(down: boolean)
---@field has_pane fun(): boolean the view on show has a details pane
---@field reveal fun(l: integer) on the first or last stop, scroll to the very top or end
---@field scroll fun(by: integer) scroll a list with nothing to stop on, never past its end
---@field find_spec_line fun(p: cinch.Plugin)
---@field newest fun() put the cursor on the last line
---@field open fun(view?: string)
---@field close fun()
---@field ask fun(req: { verb: string, names: string[], done: fun(yes: boolean) }): boolean
---@field answer fun(yes: boolean)
---@field note fun(name: string, note?: { text: string, hl: string })
---@field input fun(req: { prompt: string, text?: string, change?: fun(text: string), done: fun(text?: string) })
---@field in_editor fun(fn: fun()) run fn from the editor window cinch was opened from

---@class cinch.ui.Key
---@field [1] string[] the keys
---@field [2] fun() what they do
---@field [3] string what they do, in words, for ? and the mapping's desc
---@field asked? 'answer'|'no' while a row asks: `answer` still runs, `no` answers no; any other key waits
---@field hide? boolean left off the ? screen
---@field group? string its section on the ? screen, one of `M.groups`; an extension's: its view

-- The sections of the ? screen, in order; a key with any other group comes after them.
M.groups = { 'Move', 'Views and filters', 'Plugins', 'Updates', 'Questions', 'Profile', 'Window' }

---@return table?
local function updates()
  return package.loaded['cinch.features.updates']
end

--- Every key of the window.
---@param w cinch.ui.Window
---@return cinch.ui.Key[]
function M.make(w)
  local ui = w.ui

  --- A key that acts on the plugin under the cursor, in the Plugins view.
  ---@param fn fun(p: cinch.Plugin)
  local function on_plugin(fn)
    return function()
      local p = ui.selected and state.plugins[ui.selected]
      if p and ui.view == 'plugins' then
        -- From your editor window: a plugin that loads now and opens a buffer
        -- opens it there.
        w.in_editor(function()
          fn(p)
        end)
        w.redraw()
      end
    end
  end

  --- What an action in the Plugins view applies to: the plugins you selected, in
  --- declaration order, or else the one under the cursor.
  ---@return string[]
  local function targets()
    if ui.view ~= 'plugins' then
      return {}
    end
    local marked, names = ui.ctx.marked or {}, {}
    if not next(marked) then
      return ui.selected and { ui.selected } or {}
    end
    for _, p in ipairs(state.list) do
      if marked[p.name] then
        names[#names + 1] = p.name
      end
    end
    for _, o in ipairs(ui.ctx.orphans or {}) do
      if marked[o.name] then
        names[#names + 1] = o.name
      end
    end
    return names
  end

  --- An action on the targets, run from your editor window, after which the
  --- selection is done with.
  ---@param fn fun(names: string[])
  local function act(fn)
    return function()
      local names = targets()
      if #names == 0 then
        return
      end
      w.in_editor(function()
        fn(names)
      end)
      ui.ctx.marked = {}
      w.redraw()
    end
  end

  ---@param names string[]
  ---@return string[] those your specs list
  local function in_specs(names)
    return vim.tbl_filter(function(name)
      return state.plugins[name] ~= nil
    end, names)
  end

  --- Those of `names` that `needs` says have work to do. The rest say on their rows
  --- that they are `already <word>`.
  ---@param names string[]
  ---@param needs fun(name: string): boolean
  ---@param word string
  ---@return string[]
  local function todo(names, needs, word)
    return vim.tbl_filter(function(name)
      if needs(name) then
        return true
      end
      w.note(name, { text = 'already ' .. word, hl = 'CinchUpToDate' })
      return false
    end, names)
  end

  --- Run `fn` on `names` from your editor window: once you say yes on their rows when
  --- `confirm` is on, else now. With `always`, whatever `confirm` says.
  ---@param verb string
  ---@param names string[]
  ---@param fn fun(names: string[])
  ---@param always? boolean
  local function confirmed(verb, names, fn, always)
    local function run()
      w.in_editor(function()
        fn(names)
      end)
    end
    if #names == 0 then
      return
    elseif not always and not require('cinch').confirms() then
      return run()
    end
    w.ask({
      verb = verb,
      names = names,
      done = function(yes)
        if yes then
          run()
        end
      end,
    })
  end

  --- Select the row under the cursor, or let go of it, then move to the next row.
  local function toggle()
    local line = api.nvim_win_get_cursor(ui.list)[1]
    local name = ui.view == 'plugins' and ui.canvas and ui.canvas.rows[line]
    if not name then
      return
    end
    ui.ctx.marked = ui.ctx.marked or {}
    ui.ctx.marked[name] = not ui.ctx.marked[name] or nil
    w.render()
    for l = line + 1, #ui.canvas.lines do
      if ui.canvas.rows[l] then
        api.nvim_win_set_cursor(ui.list, { l, 0 })
        break
      end
    end
  end

  ---@param step integer
  local function cycle(step)
    return function()
      local i = 1
      for j, v in ipairs(w.views) do
        if v == ui.view then
          i = j
        end
      end
      w.open(w.views[(i - 1 + step) % #w.views + 1])
    end
  end

  --- Move the cursor `dir` lines that it stops on: rows, section titles, log entries,
  --- never a blank line, a rule or a note. Where nothing is a stop, as in Stats, scroll.
  ---@param dir 1|-1
  local function step(dir)
    return function()
      local c, n = ui.canvas, vim.v.count1
      if not (c and c:has_stops()) then
        return w.scroll(dir * n)
      end
      local l = api.nvim_win_get_cursor(ui.list)[1]
      local last = api.nvim_buf_line_count(api.nvim_win_get_buf(ui.list))
      for _ = 1, n do
        local nxt = l + dir
        while nxt >= 1 and nxt <= last and not c:stop(nxt) do
          nxt = nxt + dir
        end
        if nxt < 1 or nxt > last then
          break
        end
        l = nxt
      end
      api.nvim_win_set_cursor(ui.list, { l, 0 })
      w.reveal(l)
    end
  end

  --- On a section title, fold or open it; on a row, show or hide the details pane.
  local function fold()
    local line = api.nvim_win_get_cursor(ui.list)[1]
    local key = ui.canvas and ui.canvas.sections[line]
    if key then
      ui.ctx.folded[key] = not ui.ctx.folded[key] or nil
      w.render()
      api.nvim_win_set_cursor(ui.list, { math.min(line, api.nvim_buf_line_count(api.nvim_win_get_buf(ui.list))), 0 })
    elseif ui.canvas and ui.canvas.rows[line] and w.has_pane() then
      ui.details = not ui.details
      w.render()
    end
  end

  local function filter()
    ---@param text? string
    local function set(text)
      ui.ctx.filter = text and text ~= '' and text or nil
    end
    -- Applied as you type.
    w.input({ prompt = 'filter: ', text = ui.ctx.filter, change = set, done = set })
  end

  --- Delete the selected plugins, or the one under the cursor, once you confirm. One
  --- your specs list is in use, so it goes with force and installs again on the next start.
  local function delete()
    local names = vim.tbl_filter(function(name)
      return state.plugins[name] ~= nil
        or vim.iter(ui.ctx.orphans or {}):any(function(o) ---@param o cinch.Orphan
          return o.name == name
        end)
    end, targets())
    names = todo(names, function(name)
      return not (state.plugins[name] and state.plugins[name].deleted)
    end, 'deleted')
    confirmed('Delete', names, function(these)
      require('cinch').del(these, { force = #in_specs(these) > 0 })
    end, true)
  end

  --- Apply the pending updates of `names`, once you confirm.
  ---@param names string[]
  local function update(names)
    local u = updates()
    if u then
      confirmed('Update', names, u.apply)
    end
  end

  --- Show the filter before or after the one on show above the Plugins list, round
  --- from the last to the first.
  ---@param dir 1|-1
  local function show(dir)
    return function()
      if ui.view ~= 'plugins' then
        return
      end
      local list = require('cinch.features.ui.rows').filter_counts(ui.ctx.show)
      local at = 1
      for i, f in ipairs(list) do
        if f.key == (ui.ctx.show or 'all') then
          at = i
        end
      end
      local key = list[(at - 1 + dir) % #list + 1].key
      ui.ctx.show = key ~= 'all' and key or nil
      w.render()
    end
  end

  --- Profile: siblings in the order they began, or slowest first.
  local function profile_sort()
    if ui.view == 'profile' then
      ui.ctx.profile_sort = ui.ctx.profile_sort ~= 'time' and 'time' or nil
      w.render()
    end
  end

  --- Profile: hide entries that took less than a number of ms; empty shows them all.
  local function profile_min()
    if ui.view ~= 'profile' then
      return
    end
    local now = ui.ctx.profile_min
    w.input({
      prompt = 'hide entries under (ms): ',
      text = now and tostring(now) or '',
      done = function(text)
        if text then
          local ms = tonumber(text)
          ui.ctx.profile_min = ms and ms > 0 and ms or nil
        end
      end,
    })
  end

  local function goto_spec()
    local p = ui.selected and state.plugins[ui.selected]
    if not (p and p.origin and p.origin.file) then
      return
    end
    w.find_spec_line(p)
    local line = ui.ctx.spec_lines[p.name]
    w.close()
    vim.cmd.edit(vim.fn.fnameescape(p.origin.file))
    if line then
      -- Found before you edited the file, it may be past its end now.
      api.nvim_win_set_cursor(0, { math.min(line, api.nvim_buf_line_count(0)), 0 })
    end
  end

  ---@type cinch.ui.Key[]
  local list = {
    { { 'j', '<Down>' }, step(1), 'down to the next row', group = 'Move' },
    { { 'k', '<Up>' }, step(-1), 'up to the row before', group = 'Move' },
    {
      { '<CR>' },
      fold,
      'show or hide the details; on a section title, fold or open it',
      group = 'Views and filters',
    },
    { { '/' }, filter, 'filter by name, or the log by text; empty clears it', group = 'Views and filters' },
    {
      { 'h' },
      show(-1),
      'the filter before: All, Loaded, Waiting, Disabled, Now, Later, Trigger',
      group = 'Views and filters',
    },
    { { 'l' }, show(1), 'the filter after', group = 'Views and filters' },
    {
      { 'L' },
      function()
        if ui.view == 'triggers' then
          -- Every plugin still waiting on the trigger under the cursor.
          local names = require('cinch.features.ui.triggers').waiting(ui.trigger)
          if #names > 0 then
            w.in_editor(function()
              require('cinch').load(names)
            end)
            w.redraw()
          end
          return
        end
        act(function(names)
          local ready, off = {}, {}
          for _, name in ipairs(in_specs(names)) do
            local p = state.plugins[name]
            if p.state == 'pending' then
              ready[#ready + 1] = name
            elseif p.state == 'disabled' and p.reason == 'cond' then
              -- Off with `cond`: on for this session, and loaded now.
              off[#off + 1] = name
            else
              -- `already loaded`, `already disabled`, `already failed`: nothing for L to do.
              w.note(name, { text = 'already ' .. require('cinch.features.ui.rows').state_of(p), hl = 'CinchUpToDate' })
            end
          end
          require('cinch').load(ready)
          if #off > 0 then
            require('cinch').enable(off, { force = true })
          end
        end)()
      end,
      'load the plugin now, or the ones selected, even if cond turned it off; in Triggers, what waits on the trigger',
      group = 'Plugins',
    },
    {
      { 'i' },
      act(function(names)
        local missing = todo(in_specs(names), function(name)
          return not vim.uv.fs_stat(vim.fs.joinpath(require('cinch.pack').dir, name))
        end, 'installed')
        if #missing > 0 then
          require('cinch').install(missing)
        end
      end),
      'install the plugin, or the ones selected, when not on disk: a failed install, or one you deleted',
      group = 'Plugins',
    },
    {
      { 'b' },
      act(function(names)
        require('cinch').build(in_specs(names))
      end),
      'run its build again, or theirs',
      group = 'Plugins',
    },
    {
      { 'u' },
      act(function(names)
        local u = updates()
        update(todo(names, function(name)
          return u ~= nil and u.results[name] ~= nil
        end, 'up to date'))
      end),
      'apply its pending update, or theirs, once you confirm',
      group = 'Updates',
    },
    {
      { 'U' },
      function()
        local u = updates()
        if not u then
          return
        end
        local pending = vim.tbl_keys(u.results)
        if #pending == 0 then
          return u.apply()
        end
        table.sort(pending)
        update(pending)
      end,
      'apply every pending update, once you confirm',
      group = 'Updates',
    },
    {
      { 'c' },
      function()
        local u = updates()
        if not u then
          return
        end
        -- Never an empty list: C is the key that checks everything.
        local names = in_specs(targets())
        if #names == 0 then
          return
        end
        u.check(names, { notify = true })
        ui.ctx.marked = {}
        w.redraw()
      end,
      'check the plugin, or the ones selected, for updates in the background',
      group = 'Updates',
    },
    {
      { 'C' },
      function()
        local u = updates()
        if u then
          u.check(nil, { notify = true })
          w.redraw()
        end
      end,
      'check every plugin for updates in the background',
      group = 'Updates',
    },
    {
      { 'd' },
      delete,
      'delete the plugin, or the ones selected, from disk, once you confirm: always asks',
      group = 'Plugins',
    },
    {
      { 'y' },
      function()
        w.answer(true)
      end,
      'yes, when a row asks',
      group = 'Questions',
      asked = 'answer',
    },
    {
      { 'n' },
      function()
        w.answer(false)
      end,
      'no, when a row asks',
      group = 'Questions',
      asked = 'answer',
    },
    {
      { 's' },
      function()
        w.in_editor(require('cinch').sync)
        w.redraw()
      end,
      'sync: install what is missing, offer to delete what no spec names, check for updates',
      group = 'Updates',
    },
    {
      { '<S-CR>', '<Space>' },
      toggle,
      'select the plugin under the cursor for L b u c d, or let it go',
      group = 'Plugins',
    },
    {
      { '<C-d>' },
      function()
        w.scroll_pane(true)
      end,
      'scroll the details pane down',
      group = 'Move',
    },
    {
      { '<C-u>' },
      function()
        w.scroll_pane(false)
      end,
      'scroll the details pane up',
      group = 'Move',
    },
    { { 'gf' }, goto_spec, 'open the spec file at the plugin', group = 'Plugins' },
    {
      { 'gx' },
      on_plugin(function(p)
        vim.ui.open(p.src)
      end),
      'open its url',
      group = 'Plugins',
    },
    {
      { 'r' },
      function()
        w.read_orphans()
        w.render()
      end,
      'read what vim.pack knows again',
      group = 'Updates',
    },
    { { 'G' }, w.newest, 'jump to the newest log entry', group = 'Move' },
    { { '<C-s>' }, profile_sort, 'in Profile, sort by time taken or by when each began', group = 'Profile' },
    { { '<C-f>' }, profile_min, 'in Profile, hide entries that took less than some ms', group = 'Profile' },
    {
      { '?' },
      function()
        ui.help = not ui.help
        w.render()
      end,
      'show these keys, or go back to the view',
      group = 'Window',
    },
    { { '<Tab>' }, cycle(1), 'next view', group = 'Views and filters' },
    { { '<S-Tab>' }, cycle(-1), 'previous view', group = 'Views and filters' },
    {
      { '=' },
      function()
        ui.even = not ui.even
        w.render()
      end,
      'switch the list and details between 70/30 and 50/50',
      group = 'Window',
    },
    {
      { '-' },
      function()
        ui.tall = not ui.tall
        w.render()
      end,
      "switch between 75% and 95% of the editor's height",
      group = 'Window',
    },
    {
      { '#' },
      function()
        ui.numbers = not ui.numbers
        w.render()
      end,
      'show or hide a number beside each row',
      group = 'Window',
    },
    {
      { 'q' },
      function()
        -- On the ? screen, back to the view; anywhere else, close the window.
        if ui.help then
          ui.help = false
          return w.render()
        end
        w.close()
      end,
      'close these keys, else the window',
      group = 'Window',
      asked = 'no',
    },
    { { 'Q' }, w.close, 'close the window, from anywhere', group = 'Window', asked = 'no' },
    {
      { '<Esc>' },
      function()
        if ui.help then
          ui.help = false
          return w.render()
        end
        if ui.details and w.has_pane() then
          ui.details = false
          return w.render()
        end
        if next(ui.ctx.marked or {}) then
          ui.ctx.marked = {}
          return w.render()
        end
        w.close()
      end,
      'close these keys, else hide the details, else let go of the selection, else close',
      group = 'Window',
      asked = 'no',
    },
  }
  -- While a row asks, only an answer gets through.
  for _, k in ipairs(list) do
    local fn = k[2]
    k[2] = function()
      if not ui.ctx.ask or k.asked == 'answer' then
        fn()
      elseif k.asked == 'no' then
        w.answer(false)
      end
    end
  end
  return list
end

--- Map every key on the list's buffer.
---@param buf integer
---@param keys cinch.ui.Key[]
function M.map(buf, keys)
  for _, k in ipairs(keys) do
    for _, lhs in ipairs(k[1]) do
      vim.keymap.set('n', lhs, k[2], { buffer = buf, nowait = true, desc = 'cinch: ' .. k[3] })
    end
  end
end

--- The ? screen, made from the same list the keys are mapped from: a section for each
--- group, in the order of `M.groups`, then a table of each key and what it does. The
--- cursor stops on the keys, so j and k go from one to the next.
---@param width integer
---@param keys cinch.ui.Key[]
---@return cinch.ui.Canvas
function M.help(width, keys)
  local canvas = require('cinch.features.ui.canvas')
  local c = canvas.new(width)
  local indent = '   '

  -- The keys of each group, in the order they are made; groups past M.groups as they come.
  local order, by_group = vim.list_extend({}, M.groups), {} ---@type string[], table<string, cinch.ui.Key[]>
  local key_w = #'Key'
  for _, k in ipairs(keys) do
    if not k.hide then
      local group = k.group or 'More'
      if not by_group[group] then
        by_group[group] = {}
        if not vim.list_contains(order, group) then
          order[#order + 1] = group
        end
      end
      table.insert(by_group[group], k)
      key_w = math.max(key_w, canvas.cells(table.concat(k[1], ', ')))
    end
  end
  -- Two cells between the columns; the action wraps in what is left, never under 20.
  key_w = math.min(key_w, 20) + 2
  local action_w = math.max(20, width - #indent - key_w - 1)

  local hint = 'q back · Q close '
  local gap = width - canvas.cells(' Keys') - canvas.cells(hint)
  c:add(gap > 1 and { { ' Keys', 'CinchSection' }, { (' '):rep(gap) }, { hint, 'CinchMuted' } } or {
    { ' Keys', 'CinchSection' },
  })
  c:blank()
  c:add({ { indent .. canvas.fit('Key', key_w - 2) .. '  ', 'CinchMuted' }, { 'Action', 'CinchMuted' } })
  c:add({
    {
      indent .. ('─'):rep(key_w - 2) .. '  ' .. ('─'):rep(math.min(action_w, width - #indent - key_w - 1)),
      'CinchRule',
    },
  })

  for _, group in ipairs(order) do
    local list = by_group[group]
    if list then
      c:blank()
      c:add({ { ' ' .. group, 'CinchSection' } })
      for _, k in ipairs(list) do
        local desc = k[3]:sub(1, 1):upper() .. k[3]:sub(2)
        local lines = canvas.wrap(desc, action_w)
        c:add(
          { { indent .. canvas.fit(table.concat(k[1], ', '), key_w - 2) .. '  ', 'CinchKey' }, { lines[1] or '' } },
          { stop = true }
        )
        for i = 2, #lines do
          c:add({ { indent .. (' '):rep(key_w) .. lines[i] } })
        end
      end
    end
  end
  return c
end

return M
