-- phases: 4
-- cinch keeps itself: its folder in vim.pack's directory, where the install clones it,
-- goes to vim.pack with your plugins and stays current in silence. It has no record, so
-- no row, count, load order or stats, and it never deletes itself. Phase 2 lists cinch in
-- your own specs, which changes none of that. Phase 3 pins it with `self`, and phase 4
-- turns it off: then vim.pack never gets it, and a clean still leaves it alone.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local cinch, pack = require('cinch'), require('cinch.pack')

-- Where cinch comes from, and its clone in vim.pack's folder, as the install makes it.
local origin = vim.fs.joinpath(H.home, 'cinch-origin')
local dir = vim.fs.joinpath(pack.dir, 'cinch.nvim')
if H.phase == 1 then
  H.write(vim.fs.joinpath(origin, 'plugin', 'cinch-self.lua'), {
    'vim.g.self_sourced = (vim.g.self_sourced or 0) + 1',
  })
  H.sh({ 'git', 'init', '-q', '-b', 'main' }, origin)
  H.sh({ 'git', 'add', '-A' }, origin)
  H.commit(origin, 'init')
  H.sh({ 'git', 'tag', 'v1' }, origin)
  H.sh({ 'git', 'clone', '-q', 'file://' .. origin, dir })
end
vim.opt.rtp:prepend(dir)
cinch.own_dir = dir

local specs = { { H.src('alpha.nvim') } }
if H.phase == 2 then
  specs[#specs + 1] = { 'file://' .. origin, name = 'cinch.nvim' }
end
local self_opt = ({ true, true, { tag = 'v1' }, false })[H.phase]

-- What vim.pack says past cinch: nothing, when cinch keeps itself.
local from_pack = {}
local echo, notify = vim.api.nvim_echo, vim.notify
---@diagnostic disable-next-line: duplicate-set-field
vim.api.nvim_echo = function(chunks, history, o)
  if type(o) == 'table' and o.source == 'vim.pack' then
    from_pack[#from_pack + 1] = chunks[1] and chunks[1][1]
  end
  return echo(chunks, history, o)
end
---@diagnostic disable-next-line: duplicate-set-field
vim.notify = function(msg, ...)
  if type(msg) == 'string' and msg:find('^vim%.pack') then
    from_pack[#from_pack + 1] = msg
  end
  return notify(msg, ...)
end

cinch.setup({ confirm = false, self = self_opt, specs = { specs } })

--- Whatever the Log holds about cinch.nvim.
local function logged()
  return vim.tbl_filter(function(e)
    return e.msg:find('cinch.nvim', 1, true) ~= nil
  end, require('cinch.features.messages').log)
end

H.after_startup(function()
  local orphans = vim.tbl_map(function(o)
    return o.name
  end, pack.orphans())
  H.eq(require('cinch.state').plugins['cinch.nvim'], nil, 'cinch has no record')
  H.eq(vim.list_contains(orphans, 'cinch.nvim'), false, 'and is never a plugin to clean')
  if H.phase == 4 then
    H.eq(vim.pack.get({ 'alpha.nvim' })[1] ~= nil, true, 'your plugins are there')
    H.eq(vim.pack.get({ 'cinch.nvim' })[1].active, false, '`self = false`: vim.pack never gets it')
    return
  end
  local d = vim.pack.get({ 'cinch.nvim' })[1]
  H.eq({ d.active, d.spec.src }, { true, 'file://' .. origin }, 'vim.pack keeps it, from its origin')
  H.eq(vim.g.self_sourced, 1, 'handing it over did not run its files again')
  H.eq(pack.locked()['cinch.nvim'] ~= nil, true, 'in the lockfile')
  H.eq(from_pack, {}, 'and vim.pack said nothing, not even that it repaired the lock data')
  if H.phase == 3 then
    H.eq(d.spec.version, 'v1', '`self` pins it')
    return
  end
  if H.phase == 2 then
    -- A new session runs what phase 1 moved to: nothing newer.
    vim.cmd('Cinch update cinch')
    H.wait(function()
      return not require('cinch.keep').updating and H.noted('cinch is up to date')
    end, 'cinch is up to date')
    return
  end

  -- None of your plugins: no row, no count, no load order.
  local view = require('cinch.features.ui.plugins')
  local ctx = { folded = {}, tick = 0, spec_lines = {} }
  local function list()
    return table.concat(view.list(100, ctx).lines, '\n')
  end
  H.eq(list():find('cinch', 1, true), nil, 'no row in the Plugins view')
  H.eq(require('cinch.features.stats').summary().plugins.total, 1, 'not counted')
  H.eq(require('cinch.features.stats').plugins['cinch.nvim'], nil, 'no stats')
  H.eq(H.plugin('alpha.nvim').order, 1, 'and your first plugin loaded is #1')

  local u, keep = require('cinch.features.updates'), require('cinch.keep')
  local function settled()
    H.wait(function()
      return not u.checking and not keep.updating
    end, 'the check')
  end
  settled()
  local before = vim.pack.get({ 'cinch.nvim' }, { info = false })[1].rev
  H.commit(origin, 'feat: not released yet')
  u.check()
  settled()
  vim.wait(50)
  H.eq(vim.pack.get({ 'cinch.nvim' }, { info = false })[1].rev, before, 'only a release moves it')
  H.commit(origin, 'feat: newer cinch')
  H.sh({ 'git', 'tag', 'v1.1.0' }, origin)
  local messages = #logged()
  from_pack = {}
  u.check()
  settled()
  vim.wait(50)
  H.eq(vim.pack.get({ 'cinch.nvim' }, { info = false })[1].rev ~= before, true, 'the check moves it on')
  H.eq(u.results['cinch.nvim'], nil, 'with no pending update')
  H.eq(list():find('Updates', 1, true), nil, 'and no row in Updates')
  H.eq({ #logged(), from_pack }, { messages, {} }, 'and not a word')

  pack.update(nil, { force = true, offline = true })
  H.eq(#logged(), messages, ':Cinch update names only your plugins')

  -- The check moved it first: this session still runs the old code, so it is not up to date.
  local moved_to = vim.pack.get({ 'cinch.nvim' }, { info = false })[1].rev
  vim.cmd('Cinch update cinch')
  H.wait(function()
    return not keep.updating and H.noted('cinch updated to ' .. moved_to:sub(1, 7))
  end, 'restart to use what the check moved to')
  H.eq(H.noted('cinch is up to date'), false, 'never up to date while older code runs')

  -- :Cinch update cinch: now, not at the next check; the footer asks, then says how it went.
  local function footer()
    local w = require('cinch.features.ui').windows()
    return w.footer and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w.footer), 0, 1, false)[1] or ''
  end
  H.commit(origin, 'feat: newest cinch')
  H.sh({ 'git', 'tag', 'v1.2.0' }, origin)
  before = vim.pack.get({ 'cinch.nvim' }, { info = false })[1].rev
  keep.update_now(true)
  H.eq(footer():find('Update cinch Yes (y) or No (n)', 1, true) ~= nil, true, 'the footer asks, as a row would')
  H.press('n')
  H.eq({ footer():find('Yes (y)', 1, true), keep.updating }, { nil, false }, 'n: nothing happens')
  vim.cmd('Cinch update cinch')
  H.wait(function()
    return not keep.updating and H.noted('cinch updated to')
  end, 'the update')
  local now = vim.pack.get({ 'cinch.nvim' }, { info = false })[1].rev
  H.eq(now ~= before, true, 'confirm = false: it updates at once')
  H.eq(H.noted('cinch updated to ' .. now:sub(1, 7) .. ' · restart to use it'), true, 'and says to what')

  -- Checked out past the newest release, as a fresh clone of main is: it stays.
  H.commit(dir, 'feat: ahead of the release')
  local ahead = H.sh({ 'git', 'rev-parse', 'HEAD' }, dir)
  u.check()
  settled()
  vim.wait(50)
  H.eq(H.sh({ 'git', 'rev-parse', 'HEAD' }, dir), ahead, 'never back to an older release')

  -- A fetch that fails says so, with git's message, rather than up to date.
  local url = vim.trim(vim.fn.system({ 'git', '-C', dir, 'remote', 'get-url', 'origin' }))
  H.sh({ 'git', 'remote', 'set-url', 'origin', 'file://' .. H.home .. '/no-such-repo' }, dir)
  vim.cmd('Cinch update cinch')
  H.wait(function()
    return not keep.updating and H.noted('could not update cinch: .*no%-such%-repo')
  end, 'the failed fetch')
  H.eq(H.noted('cinch is up to date'), false, 'and never up to date')
  H.sh({ 'git', 'remote', 'set-url', 'origin', url }, dir)
  H.eq(
    vim.list_contains(vim.fn.getcompletion('Cinch update ', 'cmdline'), 'cinch'),
    true,
    ':Cinch update completes cinch'
  )

  vim.cmd('Cinch del! cinch.nvim')
  H.eq(vim.uv.fs_stat(dir) ~= nil, true, 'it never deletes itself')
  H.eq(H.noted('`cinch.nvim` is cinch itself'), true, 'and says why')
end)
