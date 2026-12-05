-- Update checks: which plugins have new commits, without changing anything on disk.
-- Only git runs, in the background, a few plugins at a time: vim.pack.get would hold
-- Neovim while it waits for git. Applying runs vim.pack.update offline, so it uses what
-- the check fetched. What a check of every plugin finds is saved for your other sessions.

local events = require('cinch.events')
local git = require('cinch.git')
local ops = require('cinch.ops')
local pack = require('cinch.pack')
local progress = require('cinch.progress')
local state = require('cinch.state')

local levels = vim.log.levels
local uv = vim.uv

local M = {}

---@class cinch.updates.Opts
---@field fresh? integer seconds a check stays fresh, in every session: opening the UI checks again only after.
---Default 86400 (a day)
---@field every? integer|false seconds between background checks while Neovim runs, quiet unless
---something is pending. Default 86400 (a day), false: none

---@type cinch.updates.Opts
M.opts = { fresh = 86400, every = 86400 }

-- More than 8 at once and starting them is long enough to notice.
local jobs = 8
-- git's exit code here when a fetch ran out of time.
local timed_out = 124
-- Seconds before opening the UI checks again after a check that reached no remote.
local retry = 300

---@class cinch.Update
---@field rev string checked-out commit
---@field rev_to string the commit an update moves to
---@field pin string the version asked for, as text
---@field commits { hash: string, subject: string }[] what it brings, newest first

---@type table<string, cinch.Update> pending updates by plugin name
M.results = {}
---@type table<string, string> plugins whose fetch failed, with git's message
M.failed = {}
---@type integer? os.time() of the last check of every plugin, by any session
M.checked_at = nil
M.checking = false
---@type table<string, cinch.Refs> what the last check found, by plugin name
M.refs = {}

-- Its modification time is when that check ended.
M.file = vim.fs.joinpath(vim.fn.stdpath('state') --[[@as string]], 'cinch', 'updates.json')

---@type integer? os.time() of the last check that reached no remote
local offline_at
---@type integer hrtime the current check started
local started = 0
---@type table<string, cinch.Update> what the current check has found so far
local found = {}
---@type integer fetches of the current check that timed out
local timeouts = 0
---@type fun()? an update asked for while a check runs, for when it ends
local after_check

local function save()
  local tmp = ('%s.%d'):format(M.file, uv.os_getpid())
  vim.fn.mkdir(vim.fs.dirname(M.file), 'p')
  local f = io.open(tmp, 'w')
  if f then
    f:write(vim.json.encode({ results = M.results, refs = M.refs }))
    f:close()
    uv.fs_rename(tmp, M.file)
  end
end

--- Take over what another session's check found, when it is newer than this one's.
local function load()
  local stat = uv.fs_stat(M.file)
  if not stat or stat.mtime.sec <= (M.checked_at or 0) then
    return
  end
  local f = io.open(M.file)
  local ok, saved = pcall(vim.json.decode, f and f:read('*a') or '')
  if f then
    f:close()
  end
  if not ok or type(saved) ~= 'table' or type(saved.results) ~= 'table' or type(saved.refs) ~= 'table' then
    return
  end
  M.checked_at, M.refs, M.results = stat.mtime.sec, saved.refs, {}
  for name, u in pairs(saved.results) do
    local p = state.plugins[name]
    if p and tostring(p.version) == u.pin then
      -- Read again: another session may have moved it.
      p.rev = nil
      M.results[name] = pack.rev(p) == u.rev and u or nil
    end
  end
  events.emit('Refs', {})
  events.emit('Updates', { results = M.results })
end

--- Whether the last check is recent enough to skip another.
---@return boolean
function M.fresh()
  load()
  local now = os.time()
  return now - (M.checked_at or 0) < M.opts.fresh or now - (offline_at or 0) < retry
end

---@param plugins cinch.Plugin[]
---@param all boolean the check covered every plugin
---@param opts { notify?: boolean, on_done?: fun(results: table<string, cinch.Update>) }
local function finish(plugins, all, opts)
  for _, p in ipairs(plugins) do
    if p.activity == 'checking' then
      state.activity(p, nil)
    end
    -- A failed fetch learned nothing: what an earlier check found still stands.
    if not M.failed[p.name] then
      M.results[p.name] = found[p.name]
    end
  end
  M.checking = false
  if all and #plugins > 0 and vim.tbl_count(M.failed) == #plugins then
    offline_at = os.time()
  elseif all then
    M.checked_at, offline_at = os.time(), nil
    save()
  end
  for name, err in pairs(M.failed) do
    events.report(('could not fetch `%s`: %s'):format(name, err), levels.WARN)
  end
  local done = {
    names = vim.tbl_map(function(p)
      return p.name
    end, plugins),
    failed = vim.tbl_keys(M.failed),
    ms = (uv.hrtime() - started) / 1e6,
    -- Of the plugins this check covered, not every pending result.
    updates = #vim.tbl_filter(function(p)
      return M.results[p.name] ~= nil
    end, plugins),
  }
  table.sort(done.failed)
  events.emit('Checked', done)
  if opts.notify then
    events.report(ops.summary('check', done))
  end
  events.emit('Refs', {})
  events.emit('Updates', { results = M.results })
  if opts.on_done then
    opts.on_done(M.results)
  end
  local fn = after_check
  after_check = nil
  if fn then
    fn()
  end
end

--- Fetch a plugin and note what an update would bring.
---@param p cinch.Plugin
---@param done fun()
local function inspect(p, done)
  -- A network that hangs: the rest would each wait as long.
  if timeouts >= jobs then
    M.failed[p.name] = 'exit ' .. timed_out
    return done()
  end
  local stderr, said = progress.reader(p, 'fetch')
  git.fetch(p.path, function(r)
    if r.code ~= 0 then
      timeouts = timeouts + (r.code == timed_out and 1 or 0)
      local err = vim.trim(r.stderr or said())
      M.failed[p.name] = err ~= '' and err or ('exit ' .. r.code)
      return done()
    end
    progress.set(p, 100)
    git.look(p.path, p.version, function(look)
      M.refs[p.name] = look.refs
      local rev, rev_to = look.rev, look.rev_to
      if not rev or not rev_to or rev == rev_to then
        return done()
      end
      -- Empty when the target is older, a pin moved back; it still counts as an update.
      git.run({ 'log', '--format=%h%x09%s', rev .. '..' .. rev_to }, p.path, function(l)
        local commits = {}
        for line in (l.stdout or ''):gmatch('[^\n]+') do
          local hash, subject = line:match('^(%S+)\t(.*)$')
          if hash then
            commits[#commits + 1] = { hash = hash, subject = subject }
          end
        end
        found[p.name] = { rev = rev, rev_to = rev_to, pin = tostring(p.version), commits = commits }
        done()
      end)
    end)
  end, stderr)
end

--- inspect(), once no update runs.
---@param p cinch.Plugin
---@param done fun()
local function take_turn(p, done)
  if pack.updating > 0 then
    return vim.defer_fn(function()
      take_turn(p, done)
    end, 50)
  end
  pack.fetching = pack.fetching + 1
  inspect(p, function()
    pack.fetching = pack.fetching - 1
    done()
  end)
end

--- Check plugins for updates, in the background.
---@param names? string[] default: every plugin on disk
---@param opts? { notify?: boolean, on_done?: fun(results: table<string, cinch.Update>) }
function M.check(names, opts)
  opts = opts or {}
  if M.checking then
    return opts.notify and events.report('an update check is already running')
  end
  -- cinch and its extensions come along, apart and in silence.
  if not names then
    require('cinch.keep').update()
  end
  local plugins = vim.tbl_filter(function(p)
    return p.path ~= nil and not p.dir and (not names or vim.list_contains(names, p.name))
  end, state.list)
  M.checking, M.failed, found, timeouts, started = true, {}, {}, 0, uv.hrtime()
  events.emit('Checking', {
    names = vim.tbl_map(function(p)
      return p.name
    end, plugins),
  })
  for _, p in ipairs(plugins) do
    -- A plugin already busy, building say, keeps showing that.
    if p.activity == nil then
      state.activity(p, 'checking')
    end
  end
  local n = 0
  git.each(plugins, jobs, function(p, next)
    take_turn(p, function()
      n = n + 1
      if events.has('Progress') then
        events.emit(
          'Progress',
          { title = 'Checking plugins', done = n, total = #plugins, name = p.name, status = 'running' }
        )
      end
      next()
    end)
  end, function()
    finish(plugins, names == nil, opts)
  end)
end

--- Apply pending updates, offline: the commits the last check fetched.
---@param names? string[] default: every plugin with a pending update
function M.apply(names)
  names = names or vim.tbl_keys(M.results)
  if #names == 0 then
    return events.report('nothing to update')
  end
  table.sort(names)
  pack.update(names, { force = true, offline = true })
end

--- Ask on the row of each plugin in `pending`, which the last check found something new
--- for; a yes applies them. Without a window to ask in, vim.pack's review tab does. With
--- `confirm` off, they apply without asking.
---@param pending? string[] default: every plugin with a pending update
---@param names? string[] what vim.pack's review tab covers; default: every plugin
function M.ask(pending, names)
  pending = pending or vim.tbl_keys(M.results)
  if #pending == 0 then
    return
  end
  table.sort(pending)
  local cinch = require('cinch')
  if not cinch.confirms() then
    return M.apply(pending)
  end
  cinch.ask({
    verb = 'Update',
    names = pending,
    done = function(yes)
      if yes then
        M.apply(pending)
      end
    end,
    fallback = function()
      pack.update(names, { offline = true })
    end,
  })
end

--- Check, then ask on the row of each plugin that has something new, as ask() does.
--- While another check runs, this waits for it to end.
---@param names? string[] default: every plugin
---@param force? boolean apply without asking
function M.review(names, force)
  if M.checking then
    after_check = function()
      M.review(names, force)
    end
    return
  end
  M.check(names, {
    notify = true,
    on_done = function(results)
      local pending = vim.tbl_filter(function(name)
        return results[name] ~= nil
      end, names or vim.tbl_keys(results))
      if force then
        M.apply(pending)
      else
        M.ask(pending, names)
      end
    end,
  })
end

---@return string[]
local function names()
  return vim.tbl_map(function(p)
    return p.name
  end, state.list)
end

-- `:Cinch check [names]`, found by command.lua.
M.commands = {
  check = {
    run = function(args)
      M.check(#args > 0 and args or nil, { notify = true })
    end,
    complete = names,
  },
}

---@type uv.uv_timer_t? the background check timer, while `every` is set
M.timer = nil

--- Check once `every` seconds have passed since the last check, by any session. Quiet
--- unless updates are pending; a check already running or vim.pack busy skips a turn.
local function schedule()
  local every = M.opts.every
  if not every or every <= 0 then
    return
  end
  M.timer = uv.new_timer()
  local function wait(seconds)
    M.timer:start(
      seconds * 1000,
      0,
      vim.schedule_wrap(function()
        load()
        local left = every - (os.time() - (M.checked_at or 0))
        wait(left > 0 and left or every)
        if left > 0 or M.checking or not pack.idle() then
          return
        end
        M.check(nil, {
          on_done = function(results)
            local n = vim.tbl_count(results)
            if n > 0 then
              local check = require('cinch.usercmd').text('check')
              events.report(('%d update%s available · %s lists them'):format(n, n == 1 and '' or 's', check))
            end
          end,
        })
      end)
    )
  end
  wait(every)
  -- Only while Neovim runs: a pending timer must not keep it open.
  M.timer:unref()
end

---@param opts? cinch.updates.Opts
function M.setup(opts)
  M.opts = vim.tbl_extend('force', M.opts, opts or {})
  events.define('Updates') -- { results }: a check finished
  events.define('Refs') -- {}: M.refs changed
  events.on('Later', load, { once = true })
  -- An update that landed is no longer pending, whoever applied it.
  events.on('Pack', function(d)
    found[d.name] = nil
    if d.kind ~= 'install' and M.results[d.name] then
      M.results[d.name] = nil
      events.emit('Updates', { results = M.results })
    end
    if d.kind == 'delete' then
      M.refs[d.name] = nil
    end
  end)
  schedule()
end

return M
