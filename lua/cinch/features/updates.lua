-- Update checks: which plugins have new commits, without changing anything on disk.
--   1. `git fetch` every plugin in parallel, in the background, with vim.pack's arguments
--   2. one offline vim.pack.get: vim.pack works out each plugin's target the way an update would;
--      on Neovim 0.12, whose get() does not, git does, plugin by plugin. The checked-out
--      commit always comes from git: get() gives the lockfile's
--   3. `git log` for each plugin that would move, also in parallel
-- Applying runs vim.pack.update offline, so it uses what the check fetched.

local events = require('cinch.events')
local ops = require('cinch.ops')
local pack = require('cinch.pack')
local progress = require('cinch.progress')
local state = require('cinch.state')

local levels = vim.log.levels
local uv = vim.uv

local M = {}

---@class cinch.updates.Opts
---@field fresh? integer seconds a check stays fresh: opening the UI checks again only after. Default 300
---@field every? integer|false seconds between background checks while Neovim runs, quiet unless
---something is pending. Default 86400 (a day), false: none

---@type cinch.updates.Opts
M.opts = { fresh = 300, every = 86400 }

---@class cinch.Update
---@field rev string checked-out commit
---@field rev_to string the commit an update moves to
---@field commits { hash: string, subject: string }[] what it brings, newest first

---@type table<string, cinch.Update> pending updates by plugin name
M.results = {}
---@type table<string, string> plugins whose fetch failed, with git's message
M.failed = {}
---@type integer? os.time() of the last finished check
M.checked_at = nil
M.checking = false

---@class cinch.Refs
---@field branches string[] the remote's branches, its default first
---@field tags string[] newest version first

---@type table<string, cinch.Refs> what vim.pack.get found at the last check, by plugin name
M.refs = {}

--- Keep what vim.pack.get gave beside the revisions: it runs git for them on every call,
--- and waits in vim.wait while it does, so nothing else calls it just for these.
---@param data vim.pack.PlugData[]
local function keep_refs(data)
  for _, d in ipairs(data) do
    M.refs[d.spec.name] = { branches = d.branches or {}, tags = d.tags or {} }
  end
  events.emit('Refs', {})
end

--- git, the way vim.pack runs it: no auto-gc messages, no GIT_DIR from outside.
---@param args string[]
---@param cwd string
---@param cb fun(r: vim.SystemCompleted)
---@param timeout? integer ms before git is killed, so a hung remote never holds an update up
---@param p? cinch.Plugin git runs with --progress, and its row shows how far it is
local function git(args, cwd, cb, timeout, p)
  local env = vim.fn.environ()
  env.GIT_DIR, env.GIT_WORK_TREE, env.GIT_INDEX_FILE = nil, nil, nil
  local cmd = vim.list_extend({ 'git', '-c', 'gc.auto=0' }, args)
  local opts = { cwd = cwd, text = true, env = env, clear_env = true, timeout = timeout }
  local said
  if p then
    opts.stderr, said = progress.reader(p, 'fetch')
  end
  vim.system(cmd, opts, function(r)
    if said then
      r.stderr = said()
    end
    vim.schedule(function()
      cb(r)
    end)
  end)
end

--- A callback that runs `fn` once it has been called `n` times.
---@param n integer
---@param fn fun()
---@return fun()
local function join(n, fn)
  if n == 0 then
    fn()
  end
  return function()
    n = n - 1
    if n == 0 then
      fn()
    end
  end
end

--- Whether the last check is recent enough to skip another.
---@return boolean
function M.fresh()
  return M.checked_at ~= nil and os.time() - M.checked_at < M.opts.fresh
end

---@type integer hrtime the current check started
local started = 0
---@type integer the check's fetches still running
local fetching = 0

---@param plugins cinch.Plugin[]
---@param results table<string, cinch.Update>
---@param opts { notify?: boolean, on_done?: fun(results: table<string, cinch.Update>) }
---@param failed? boolean the check could not read what was fetched: every earlier result stands
local function finish(plugins, results, opts, failed)
  for _, p in ipairs(plugins) do
    if p.activity == 'checking' then
      state.activity(p, nil)
    end
    -- A failed fetch learned nothing: what an earlier check found still stands.
    if not (failed or M.failed[p.name]) then
      M.results[p.name] = results[p.name]
    end
  end
  M.checked_at, M.checking = os.time(), false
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
  events.emit('Updates', { results = M.results })
  if opts.on_done then
    opts.on_done(M.results)
  end
end

---@param ref string
---@param cwd string
---@param cb fun(sha?: string)
local function rev_parse(ref, cwd, cb)
  git({ 'rev-parse', '--verify', '--quiet', ref .. '^{commit}' }, cwd, function(r)
    cb(r.code == 0 and vim.trim(r.stdout or '') or nil)
  end)
end

--- The commit an update would move a plugin to, worked out the way vim.pack does:
--- the default branch, a branch, tag or commit, or the newest tag in a range.
---@param d vim.pack.PlugData
---@param cb fun(sha?: string)
local function target(d, cb)
  local v = d.spec.version
  if v == nil then
    return rev_parse('origin/HEAD', d.path, cb)
  end
  if type(v) == 'string' then
    return rev_parse('refs/remotes/origin/' .. v, d.path, function(sha)
      if sha then
        cb(sha)
      else
        rev_parse(v, d.path, cb)
      end
    end)
  end
  git({ 'tag', '--list' }, d.path, function(r)
    local best, best_ver
    for tag in (r.stdout or ''):gmatch('[^\n]+') do
      local ver = vim.version.parse(tag, { strict = true })
      if ver and v:has(ver) and (not best_ver or ver > best_ver) then
        best, best_ver = tag, ver
      end
    end
    if best then
      rev_parse('refs/tags/' .. best, d.path, cb)
    else
      cb(nil)
    end
  end)
end

--- vim.pack.get() gives the lockfile's `rev`, but an update moves from the checked-out
--- commit, and the two part when git moves a plugin by hand: read `rev` from HEAD.
--- Neovim 0.12's get() has no `rev_to` either: fill it in. Then call `cb`.
---@param data vim.pack.PlugData[]
---@param cb fun()
local function with_revs(data, cb)
  local old = vim.fn.has('nvim-0.13') == 0
  local resolved = join(#data * (old and 2 or 1), cb)
  for _, d in ipairs(data) do
    rev_parse('HEAD', d.path, function(sha)
      d.rev = sha
      resolved()
    end)
    if old then
      target(d, function(sha)
        d.rev_to = sha
        resolved()
      end)
    end
  end
end

---@param plugins cinch.Plugin[]
---@param data vim.pack.PlugData[]
---@param opts table
local function log(plugins, data, opts)
  local moving = vim.tbl_filter(function(d)
    return d.rev and d.rev_to and d.rev ~= d.rev_to and not M.failed[d.spec.name]
  end, data)
  local results = {}
  local logged = join(#moving, function()
    finish(plugins, results, opts)
  end)
  for _, d in ipairs(moving) do
    -- Empty when the target is older, a pin moved back; it still counts as an update.
    git({ 'log', '--format=%h%x09%s', d.rev .. '..' .. d.rev_to }, d.path, function(r)
      local commits = {}
      for line in (r.stdout or ''):gmatch('[^\n]+') do
        local hash, subject = line:match('^(%S+)\t(.*)$')
        if hash then
          commits[#commits + 1] = { hash = hash, subject = subject }
        end
      end
      results[d.spec.name] = { rev = d.rev, rev_to = d.rev_to, commits = commits }
      logged()
    end)
  end
end

---@param plugins cinch.Plugin[]
---@param opts table
local function resolve(plugins, opts)
  -- The fetches may end while vim.pack runs, an update say: read once it returns.
  if pack.busy() then
    return vim.defer_fn(function()
      resolve(plugins, opts)
    end, 50)
  end
  local names = vim.tbl_map(function(p)
    return p.name
  end, plugins)
  local ok, data = pack.get(names, { offline = true })
  if not ok then
    events.report(('update check failed: %s'):format(data), levels.ERROR)
    return finish(plugins, {}, opts, true)
  end
  ---@cast data vim.pack.PlugData[]
  keep_refs(data)
  with_revs(data, function()
    log(plugins, data, opts)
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
    return p.path ~= nil and (not names or vim.list_contains(names, p.name))
  end, state.list)
  M.checking, M.failed, started = true, {}, uv.hrtime()
  events.emit('Checking', {
    names = vim.tbl_map(function(p)
      return p.name
    end, plugins),
  })
  local n = 0
  local fetched = join(#plugins, function()
    resolve(plugins, opts)
  end)
  for _, p in ipairs(plugins) do
    -- A plugin already busy, building say, keeps showing that.
    if p.activity == nil then
      state.activity(p, 'checking')
    end
    -- vim.pack's own fetch: tags too, and conflicting tags follow the remote. With
    -- --progress, not --quiet, which hides how far the download is.
    fetching = fetching + 1
    git({ 'fetch', '--progress', '--tags', '--force', '--recurse-submodules=yes', 'origin' }, p.path, function(r)
      fetching = fetching - 1
      if r.code ~= 0 then
        M.failed[p.name] = vim.trim(r.stderr or ('exit ' .. r.code))
      else
        progress.set(p, 100)
      end
      n = n + 1
      if events.has('Progress') then
        events.emit(
          'Progress',
          { title = 'Checking plugins', done = n, total = #plugins, name = p.name, status = 'running' }
        )
      end
      fetched()
    end, 45000, p)
  end
end

--- Apply pending updates, offline: the commits the last check fetched.
---@param names? string[] default: every plugin with a pending update
function M.apply(names)
  names = names or vim.tbl_keys(M.results)
  if #names == 0 then
    return events.report('nothing to update')
  end
  table.sort(names)
  local ok, err = pack.update(names, { force = true, offline = true })
  if not ok then
    events.report(('update failed: %s'):format(err), levels.ERROR)
  end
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
---@param names? string[] default: every plugin
function M.review(names)
  if M.checking then
    return events.report('an update check is already running')
  end
  M.check(names, {
    notify = true,
    on_done = function(results)
      M.ask(
        vim.tbl_filter(function(name)
          return results[name] ~= nil
        end, names or vim.tbl_keys(results)),
        names
      )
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

--- Check every `every` seconds, in the background. Quiet unless updates are pending;
--- a tick that finds a check running or vim.pack busy waits for the next one.
local function schedule()
  local every = M.opts.every
  if not every or every <= 0 then
    return
  end
  M.timer = uv.new_timer()
  M.timer:start(
    every * 1000,
    every * 1000,
    vim.schedule_wrap(function()
      if M.checking or not pack.idle() then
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
  -- Only while Neovim runs: a pending timer must not keep it open.
  M.timer:unref()
end

---@param opts? cinch.updates.Opts
function M.setup(opts)
  M.opts = vim.tbl_extend('force', M.opts, opts or {})
  events.define('Updates') -- { results }: a check finished
  events.define('Refs') -- {}: M.refs changed
  -- Two fetches in one repo race for its refs, and vim.pack's loses quietly: an update
  -- waits for the check's.
  events.on('PackOpPre', function(d)
    if d.op == 'update' and fetching > 0 then
      vim.wait(60000, function()
        return fetching == 0
      end, 10)
    end
  end)
  -- An update that landed is no longer pending, whoever applied it.
  events.on('Pack', function(d)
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
