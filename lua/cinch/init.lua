-- Public API and the startup sequence:
-- collect specs -> register -> vim.pack.add -> init hooks -> arm -> now, then later.

local events = require('cinch.events')
local extensions = require('cinch.extensions')
local handler = require('cinch.handler')
local keep = require('cinch.keep')
local loader = require('cinch.loader')
local modules = require('cinch.modules')
local pack = require('cinch.pack')
local spec = require('cinch.spec')
local state = require('cinch.state')
local usercmd = require('cinch.usercmd')

local levels, hrtime = vim.log.levels, vim.uv.hrtime

local M = {}

M.on = events.on
M.register_extension = extensions.register

--- What each loaded extension exports, by name: `require('cinch').extensions.groups`.
--- One setup() did not load loads on first touch, with its `extensions` options.
---@type table<string, table>
M.extensions = setmetatable({}, {
  __index = function(_, name)
    local ext = extensions.loaded[name]
    if not ext and M.opts and type(name) == 'string' then
      ext = extensions.load(name, M.opts.extensions[name] or {}, M.opts)
    end
    return ext and ext.exports
  end,
})
M.trigger = handler.register
M.now = handler.now
M.later = handler.later
M.now_if_args = handler.now_if_args

--- `fn`, wrapped so each call is timed: the Profile view totals it under `name`, and
--- the Time event carries each call. Arguments, results and errors pass through as
--- they are; when cinch reports an error, its traceback starts where it was raised.
--- With nothing listening, the wrapper only calls `fn`.
---@generic F: function
---@param name string
---@param fn F
---@return F
function M.time(name, fn)
  vim.validate('name', name, 'string')
  vim.validate('fn', fn, 'callable')
  local function timed(...)
    if not events.has('Time') then
      return fn(...)
    end
    local t = hrtime()
    local res = vim.F.pack_len(xpcall(fn, events.keep_trace, ...))
    local ok = res[1]
    events.emit('Time', { name = name, start = t, ms = (hrtime() - t) / 1e6, ok = ok, err = not ok and res[2] or nil })
    if not ok then
      error(res[2], 0)
    end
    return unpack(res, 2, res.n)
  end
  if type(fn) == 'function' then
    handler.wraps[timed] = fn
  end
  events.rethrows[timed] = true
  return timed
end

---@class cinch.Import
---@field import string|string[] module paths or directories to read, as roots

---@class cinch.Opts
---@field specs? string|(string|cinch.Spec|cinch.Spec[]|cinch.Import)[]|cinch.Import module paths, directories or
---specs, and `import = { 'plugins' }` for more module paths; default { 'plugins' }
---@field confirm? boolean ask before installing or updating; default true. Deleting always asks
---@field budget? integer ms of `later` loading per event-loop tick; default 5
---@field defer? boolean when plugins are missing, install once the UI is up, not during init.lua; default true
---@field build_timeout? integer seconds an async function build may take before it fails; default 300
---@field disable_runtime? string[] Neovim's own plugins not to load: 'netrwPlugin', 'gzip', 'tutor'; default {}
---@field module? boolean require() of a plugin's module loads the plugin; default true
---@field cmd_prefix? string the name of the user command; default 'Cinch'
---@field self? boolean|{ version?: any, tag?: string, branch?: string, commit?: string } keep cinch current through
---vim.pack, in silence, when it lives in vim.pack's folder; a table pins it, as in a spec; default true: its default
---branch
---@field features? string[] modules under cinch.features to load; default { 'messages', 'stats', 'updates', 'ui' }
---@field extensions? table<string, table> extensions to load before any spec is read, each with its options; default {}
---@field [string] table a feature's options, under its name

---@type cinch.Opts
local defaults = {
  specs = { 'plugins' },
  confirm = true,
  budget = 5,
  defer = true,
  build_timeout = 300,
  disable_runtime = {},
  module = true,
  cmd_prefix = usercmd.default,
  self = true,
  dev = '~/projects',
  features = { 'messages', 'stats', 'updates', 'ui' },
  extensions = {},
}

---@type cinch.Opts? set by setup()
M.opts = nil

-- The type each option must have. `specs` and `self` take more than one.
---@type table<string, string[]>
local option_types = {
  specs = { 'table', 'string' },
  confirm = { 'boolean' },
  budget = { 'number' },
  defer = { 'boolean' },
  build_timeout = { 'number' },
  disable_runtime = { 'table' },
  module = { 'boolean' },
  cmd_prefix = { 'string' },
  self = { 'boolean', 'table' },
  dev = { 'string' },
  features = { 'table' },
  extensions = { 'table' },
}

--- Put the default in place of every option of the wrong type, so a typo in
--- setup() is a message from cinch, not a Lua error somewhere inside it.
---@param opts cinch.Opts
---@return string[] what was wrong, one line each
local function validate(opts)
  local wrong = {}
  ---@param name string
  ---@param types string[]
  ---@param default any
  local function check(name, types, default)
    local got = type(opts[name])
    if opts[name] ~= nil and not vim.list_contains(types, got) then
      local using = vim.inspect(default):gsub('%s+', ' ')
      local msg = 'setup(): `%s` should be a %s, got %s; using %s'
      wrong[#wrong + 1] = msg:format(name, table.concat(types, ' or a '), got, using)
      opts[name] = default
    end
  end
  local names = vim.tbl_keys(option_types)
  table.sort(names)
  for _, name in ipairs(names) do
    check(name, option_types[name], vim.deepcopy(defaults[name]))
  end
  -- The old name, not read any more: say so, or its plugins vanish without a word.
  if opts.spec ~= nil then
    wrong[#wrong + 1] = 'setup(): `spec` is now `specs`; `spec` is ignored'
  end
  -- A feature's options, under its name.
  for _, name in ipairs(opts.features) do
    if type(name) == 'string' then
      check(name, { 'table' }, {})
    end
  end
  return wrong
end

--- Neovim's own plugins that disable_runtime kept from loading, by name.
---@type string[]
M.runtime_off = {}

--- Keep the plugins of $VIMRUNTIME/plugin that you name from loading at startup:
--- 'netrwPlugin', 'gzip', 'tarPlugin', 'zip', 'tutor', 'tohtml', 'rplugin' and so on,
--- by file name. They have no common switch to turn them off, so for startup's own
--- pass a SourceCmd autocmd stands in for each of those files and sources only the
--- others. After startup it is gone: :runtime and :source work as usual.
---@param names string[]
local function disable_runtime(names)
  if #names == 0 then
    return
  end
  if vim.v.vim_did_init == 1 then
    return events.report('disable_runtime works only from init.lua, before Neovim loads its plugins', levels.WARN)
  end
  local dir = vim.fs.joinpath(vim.env.VIMRUNTIME, 'plugin')
  local known, off = {}, {}
  for _, f in ipairs(vim.fn.glob(dir .. '/*.{vim,lua}', false, true)) do
    known[vim.fn.fnamemodify(f, ':t:r')] = true
  end
  for _, name in ipairs(names) do
    if known[name] then
      off[name] = true
      M.runtime_off[#M.runtime_off + 1] = name
    else
      local all = vim.tbl_keys(known)
      table.sort(all)
      events.report(
        ('disable_runtime: no runtime plugin `%s`; there are %s'):format(name, table.concat(all, ', ')),
        levels.WARN
      )
    end
  end
  if #M.runtime_off == 0 then
    return
  end
  local id = vim.api.nvim_create_autocmd('SourceCmd', {
    pattern = dir .. '/*',
    desc = 'cinch: skip the runtime plugins in disable_runtime',
    callback = function(ev)
      if off[vim.fn.fnamemodify(ev.match, ':t:r')] then
        return
      end
      -- A SourceCmd stands in for Neovim's own sourcing, which fires these; without
      -- them the Profile view and anything else listening never sees the file.
      local autocmd = { pattern = ev.match, modeline = false }
      vim.api.nvim_exec_autocmds('SourcePre', autocmd)
      local ok, err = pcall(vim.cmd.source, { ev.match, magic = { file = false } })
      vim.api.nvim_exec_autocmds('SourcePost', autocmd)
      if not ok then
        error(err, 0)
      end
    end,
  })
  vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    callback = function()
      pcall(vim.api.nvim_del_autocmd, id)
    end,
  })
end

--- cinch's own folder: three levels up from this file.
M.own_dir = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2))))

---@param name string
---@param start integer hrtime
local function phase(name, start)
  if events.has('Phase') then
    events.emit('Phase', { name = name, ms = (hrtime() - start) / 1e6, start = start })
  end
end

--- Where setup() or add() was called from, for messages about inline specs.
---@return cinch.Origin
local function caller()
  local info = debug.getinfo(3, 'S')
  return { file = info and info.source:gsub('^@', '') or '?' }
end

--- `enabled` or `cond` set to false, or a function returning false, turns a plugin off.
--- A function that raises leaves it on, with a warning.
---@param p cinch.Plugin
---@return boolean on, string? why
local function enabled(p)
  for _, k in ipairs({ 'enabled', 'cond' }) do
    local v = p.data[k]
    if k == 'cond' and p.cond_override then
      -- enable() turned it on for this session: `cond` no longer has a say.
      v = nil
    end
    if type(v) == 'function' then
      local ok, res = pcall(v, p)
      if not ok then
        events.report(('`%s`: %s raised, so it stays on: %s'):format(p.name, k, res), levels.WARN)
      elseif res == false then
        return false, k
      end
    elseif v == false then
      return false, k
    end
  end
  return true
end

--- Whether cinch asks before it installs or updates: the `confirm` option. It never
--- applies to deleting, which always asks.
---@return boolean
function M.confirms()
  return (M.opts or defaults).confirm ~= false
end

---@class cinch.AskReq
---@field verb string
---@field names string[]
---@field done fun(yes: boolean)
---@field question? string
---@field fallback? fun()
---@field footer? boolean

--- Ask yes or no about plugins. A feature that listens to `Ask` and sets `handled`
--- asks its own way, then calls `done`. Without one, `fallback` runs, or Neovim's
--- confirm asks `question`.
--- With `footer`, the question is about cinch itself, which has no row: the footer asks.
---@param req cinch.AskReq
function M.ask(req)
  local d = { verb = req.verb, names = req.names, done = req.done, footer = req.footer }
  if events.has('Ask') then
    events.emit('Ask', d)
  end
  if d.handled then
    return
  elseif req.fallback then
    return req.fallback()
  end
  req.done(vim.fn.confirm(req.question, '&Yes\n&No', 2) == 1)
end

--- Ask before a batch installs, when `confirm` says to and a feature can ask. `cont`
--- gets what is left for vim.pack's own prompt: `confirm` as it was when nothing
--- asked, false after a yes, 'no' after a no.
---@param install cinch.Plugin[]
---@param confirm? boolean
---@param cont fun(confirm?: boolean|'no')
local function ask_install(install, confirm, cont)
  local missing = {}
  for _, p in ipairs(confirm and install or {}) do
    if not vim.uv.fs_stat(pack.path_of(p)) then
      missing[#missing + 1] = p.name
    end
  end
  if #missing == 0 then
    return cont(confirm)
  end
  M.ask({
    verb = 'Install',
    names = missing,
    done = function(yes)
      cont(not yes and 'no')
    end,
    fallback = function()
      cont(confirm)
    end,
  })
end

--- Install a batch in one vim.pack.add call, telling the bus when it starts and ends.
---@param install cinch.Plugin[]
---@param confirm? boolean|'no'
local function install_all(install, confirm)
  local t = hrtime()
  local missing = {}
  for _, p in ipairs(install) do
    if not vim.uv.fs_stat(pack.path_of(p)) then
      missing[#missing + 1] = p.name
    end
  end
  if #missing > 0 and events.has('Installing') then
    events.emit('Installing', { names = missing })
  end
  local failed = {}
  for _, p in ipairs(pack.add(install, confirm)) do
    failed[#failed + 1] = p.name
    -- A plugin that was running when it was deleted stays as it was: nothing moves it to failed.
    if state.can(p, 'failed') then
      p.err = 'not installed'
      state.set(p, 'failed', 'install')
    end
  end
  if #missing > 0 and events.has('Installed') then
    events.emit('Installed', { names = missing, failed = failed, ms = (hrtime() - t) / 1e6 })
  end
  phase('install', t)
end

--- Turn off plugins only ever named as dependencies once every plugin needing them is off.
local function drop_unneeded()
  local changed = true
  while changed do
    changed = false
    local listed, needed = {}, {}
    for _, q in ipairs(state.list) do
      for _, name in ipairs(q.deps) do
        listed[name] = true
        needed[name] = needed[name] or q.state ~= 'disabled'
      end
    end
    for _, p in ipairs(state.list) do
      local waiting = p.state == 'registered' or p.state == 'pending'
      if waiting and p.dep_only and listed[p.name] and not needed[p.name] then
        handler.disarm(p)
        state.set(p, 'disabled', 'unneeded')
        changed = true
      end
    end
  end
end

--- Bring back the dependencies drop_unneeded() turned off, now that a plugin needs them.
---@param install cinch.Plugin[] grows with those that need installing
---@param respecced? cinch.Plugin[]
local function revive_needed(install, respecced)
  local queue = vim.list_extend(vim.list_slice(install), respecced or {})
  local i = 1
  while queue[i] do
    for _, name in ipairs(queue[i].deps) do
      local d = state.plugins[name]
      if d and d.state == 'disabled' and d.reason == 'unneeded' then
        d.reason = nil
        state.set(d, 'registered')
        install[#install + 1] = d
        queue[#queue + 1] = d
      end
    end
    i = i + 1
  end
end

--- Run init hooks, arm every plugin on disk, then load what can load now.
---@param install cinch.Plugin[]
---@param respecced? cinch.Plugin[] pending plugins armed by a spec that has since changed
local function start(install, respecced)
  local t = hrtime()
  for _, p in ipairs(respecced or {}) do
    handler.disarm(p)
    p.triggers = nil
    local on, why = enabled(p)
    if on then
      handler.arm(p)
    else
      state.set(p, 'disabled', why)
    end
  end
  if respecced and #respecced > 0 then
    drop_unneeded()
  end
  for _, p in ipairs(install) do
    if p.state == 'registered' then
      local ok, err = loader.hook(p, 'init')
      if not ok then
        events.report(('`%s` %s'):format(p.name, err), levels.ERROR)
      end
      state.set(p, 'pending')
      handler.arm(p)
    end
  end
  phase('init', t)

  t = hrtime()
  handler.start()
  phase('now', t)
  -- `:Cmd` builds of plugins installed in this batch can run now they are armed.
  pack.run_waiting()
end

--- Whether a UI will attach. Replaceable for tests.
---@return boolean
function M.ui_coming()
  return handler.ui_coming()
end

---@type { plugins: cinch.Plugin[], confirm?: boolean, done?: boolean }? a batch waiting for UIEnter
local deferred

--- Done: setup() has read the specs and loaded the `now` plugins. When a batch
--- waits for the UI, that is once the batch has installed and started.
local function done()
  events.emit('Done', {})
end

--- The plugins to hold until the UI is up, so the window can show them install:
--- none when nothing is missing or no UI is coming; the missing ones; or all of
--- them when the lockfile lists plugins that are not on disk, as on a new machine,
--- because the first vim.pack.add would install those during init.lua anyway.
---@param install cinch.Plugin[]
---@return cinch.Plugin[]
local function to_defer(install)
  if (M.opts or defaults).defer == false or vim.v.vim_did_enter == 1 or not M.ui_coming() then
    return {}
  end
  local missing = vim.tbl_filter(function(p)
    return not vim.uv.fs_stat(pack.path_of(p))
  end, install)
  -- The lockfile matters only before vim.pack's first call of the session.
  if #missing > 0 and not pack.idle() and #pack.locked_missing() > 0 then
    return install
  end
  return missing
end

--- `wait` plus every plugin of `install` that needs one of them, however deeply:
--- one that loaded during init.lua would load without its dependency.
---@param wait cinch.Plugin[]
---@param install cinch.Plugin[]
---@return cinch.Plugin[] in declaration order
local function with_dependents(wait, install)
  local held = {}
  for _, p in ipairs(wait) do
    held[p.name] = true
  end
  local grew = #wait > 0
  while grew do
    grew = false
    for _, p in ipairs(install) do
      if not held[p.name] and vim.iter(p.deps):any(function(d)
        return held[d]
      end) then
        held[p.name], grew = true, true
      end
    end
  end
  return vim.tbl_filter(function(p)
    return held[p.name]
  end, install)
end

--- The plugins `cond` turned off, with the dependencies only they need, however deep:
--- as in lazy.nvim, these install and stay on disk, but never load this session.
--- `enabled = false` is the one that keeps a plugin off disk.
---@param off cinch.Plugin[]
---@return cinch.Plugin[]
local function off_but_on_disk(off)
  local res, seen = {}, {}
  local queue = vim.tbl_filter(function(p)
    return p.state == 'disabled' and p.reason == 'cond'
  end, off)
  local i = 1
  while queue[i] do
    local p = queue[i]
    if not seen[p.name] then
      seen[p.name] = true
      res[#res + 1] = p
      for _, name in ipairs(p.deps) do
        local d = state.plugins[name]
        if d and d.state == 'disabled' and d.reason == 'unneeded' then
          queue[#queue + 1] = d
        end
      end
    end
    i = i + 1
  end
  return res
end

--- Install, init and arm new plugins, then load what can load now. Plugins that
--- must wait for the UI do all of that on UIEnter instead.
---@param added cinch.Plugin[]
---@param confirm? boolean
---@param respecced? cinch.Plugin[]
local function activate(added, confirm, respecced)
  modules.set((M.opts or defaults).module ~= false)
  local install, off = {}, {}
  for _, p in ipairs(added) do
    local on, why = enabled(p)
    if on then
      install[#install + 1] = p
    else
      state.set(p, 'disabled', why)
      off[#off + 1] = p
    end
  end
  revive_needed(install, respecced)
  drop_unneeded()
  install = vim.tbl_filter(function(p)
    return p.state ~= 'disabled'
  end, install)
  -- Off with `cond`: installed with the rest, asked about with the rest, and skipped by
  -- start(), which only inits and arms what is on.
  vim.list_extend(install, off_but_on_disk(off))
  local pinned = #pack.import_lazy_lock(install)
  if pinned > 0 then
    local msg = pinned == 1 and '1 plugin installs at the commit in lazy-lock.json'
      or ('%d plugins install at the commits in lazy-lock.json'):format(pinned)
    events.report(msg)
  end
  if deferred then
    -- add() while a batch waits: it joins the batch.
    vim.list_extend(deferred.plugins, install)
    start({}, respecced)
    return
  end
  if #install == 0 and next(keep.kept) and not pack.idle() then
    -- None of yours to add: cinch and its extensions still go to vim.pack.
    pack.add({})
  end
  local wait = with_dependents(to_defer(install), install)
  local now = #wait == 0 and install
    or vim.tbl_filter(function(p)
      return not vim.list_contains(wait, p)
    end, install)
  if #wait > 0 then
    -- When the whole batch waits (a first start, a new machine), cinch.now() and
    -- cinch.later() functions wait with it; when only some plugins are missing, the rest started.
    handler.held = #now == 0
  end
  ask_install(now, confirm, function(c)
    if #now > 0 then
      install_all(now, c)
    end
    start(now, respecced)
  end)
  if #wait > 0 then
    deferred = { plugins = wait, confirm = confirm }
    vim.api.nvim_create_autocmd('UIEnter', {
      once = true,
      callback = vim.schedule_wrap(function()
        local d = deferred --[[@as table]]
        deferred = nil
        ask_install(d.plugins, d.confirm, function(c)
          install_all(d.plugins, c)
          handler.held = false
          start(d.plugins)
          if d.done then
            done()
          end
        end)
      end),
    })
  end
end

--- Load each feature named in opts.features. A feature that is not there is skipped.
---@param opts cinch.Opts
local function load_features(opts)
  for _, name in ipairs(opts.features) do
    local mod = 'cinch.features.' .. name
    local ok, f = pcall(require, mod)
    if not ok then
      if not tostring(f):find(("module '%s' not found"):format(mod), 1, true) then
        events.report(('feature `%s`: %s'):format(name, f), levels.ERROR)
      end
    elseif type(f) == 'table' and type(f.setup) == 'function' then
      local ran, err = pcall(f.setup, opts[name] or {})
      if not ran then
        events.report(('feature `%s`: %s'):format(name, err), levels.ERROR)
      end
    end
  end
end

--- Read your specs and start your plugins. Call it once, from init.lua.
---@param opts? cinch.Opts
function M.setup(opts)
  if M.opts then
    return events.report('setup() already ran; use add() for more plugins', levels.WARN)
  end
  M.opts = vim.tbl_extend('force', defaults, type(opts) == 'table' and opts or {})
  -- `Cinch`, the API anywhere, `:lua Cinch.stats()` say; a global someone else set stays
  -- theirs. Before any spec: a plugin's config may use it.
  if _G.Cinch == nil then
    _G.Cinch = M
  end
  local wrong = validate(M.opts)
  local named, why = usercmd.check(M.opts.cmd_prefix)
  if not named then
    events.report(('cmd_prefix `%s`: %s; using `%s`'):format(M.opts.cmd_prefix, why, usercmd.default), levels.WARN)
    M.opts.cmd_prefix = usercmd.default
  end
  usercmd.define(M.opts.cmd_prefix)
  handler.budget = M.opts.budget
  spec.dev_dir = M.opts.dev
  disable_runtime(M.opts.disable_runtime)
  pack.timeout = M.opts.build_timeout * 1000
  load_features(M.opts)
  -- Before any spec is read: an extension may change how specs are read.
  extensions.load_all(M.opts.extensions, M.opts)
  -- Now the features are there to show them.
  for _, msg in ipairs(wrong) do
    events.report(msg, levels.WARN)
  end
  local t = hrtime()
  -- cinch and its extensions are kept apart, in silence: none of your plugins.
  keep.collect(M.own_dir, M.opts.self)
  local added, respecced = spec.register(keep.drop(spec.collect(M.opts.specs, caller())))
  phase('specs', t)
  activate(added, M.opts.confirm, respecced)
  -- User CinchDone, for config code that runs once cinch has set everything up: now,
  -- or once a batch that waits for the UI has installed and loaded too.
  if deferred then
    deferred.done = true
  else
    done()
  end
end

--- Add plugins, the way vim.pack.add does: a list of specs, cinch fields allowed.
---@param specs (string|cinch.Spec)[]
---@param opts? { confirm?: boolean }
---@return cinch.Plugin[] added
function M.add(specs, opts)
  local confirm = opts and opts.confirm
  if confirm == nil then
    confirm = (M.opts or defaults).confirm
  end
  local added, respecced = spec.register(keep.drop(spec.collect({ specs }, caller())))
  activate(added, confirm, respecced)
  return added
end

---@param names string|string[]
---@return cinch.Plugin[]
local function resolve(names)
  local res = {}
  for _, name in ipairs(type(names) == 'table' and names or { names }) do
    local p = state.plugins[name]
    if p then
      res[#res + 1] = p
    else
      events.report(('no plugin named `%s`'):format(name), levels.WARN)
    end
  end
  return res
end

--- Load plugins now, whatever they were waiting for.
---@param names string|string[]
---@param reason? string
function M.load(names, reason)
  for _, p in ipairs(resolve(names)) do
    if p.state == 'disabled' and p.reason == 'cond' then
      events.report(
        ('`%s` is off: cond is false; %s loads it this session'):format(p.name, usercmd.text('enable! ' .. p.name))
      )
    else
      loader.load(p, reason or 'manual')
    end
  end
end

--- Turn on plugins `cond` kept off, for this session only: each runs its `init` and
--- loads as its spec says, with the dependencies it brings back. With `force`, they
--- load now, whatever they wait for. The next start asks `cond` again. A plugin off
--- with `enabled = false` stays off.
---@param names string|string[]
---@param opts? { force?: boolean, confirm?: boolean }
---@return cinch.Plugin[] on the plugins it turned on
function M.enable(names, opts)
  opts = opts or {}
  local on = {}
  for _, p in ipairs(resolve(names)) do
    if p.state == 'disabled' and p.reason == 'cond' then
      p.cond_override = true
      p.reason = nil
      state.set(p, 'registered')
      on[#on + 1] = p
    elseif p.state == 'disabled' and p.reason == 'enabled' then
      events.report(('`%s` is off with enabled = false; enable only turns on what cond turned off'):format(p.name))
    elseif p.state == 'disabled' then
      events.report(('`%s` is off because only plugins that are off need it'):format(p.name))
    else
      events.report(('`%s` is not off: cond did not turn it off'):format(p.name))
    end
  end
  if #on == 0 then
    return on
  end
  local confirm = opts.confirm
  if confirm == nil then
    confirm = M.confirms()
  end
  -- The same path as add(): revive_needed brings back its dependencies, anything not
  -- on disk installs, and start() runs init and sets up its triggers.
  activate(on, confirm)
  if opts.force then
    for _, p in ipairs(on) do
      -- Still installing, or waiting for the UI with the rest: it loads as its spec says.
      if p.state == 'pending' then
        loader.load(p, 'manual')
      end
    end
  end
  return on
end

--- Install plugins your specs list that are not on disk: those whose install failed,
--- or that you deleted this session. All of them, or those named. Each then loads as
--- its spec says, the way it would have at startup.
---@param names? string|string[]
---@param opts? { confirm?: boolean }
---@return cinch.Plugin[] missing what it tried to install
function M.install(names, opts)
  local missing = vim.tbl_filter(function(p)
    -- Off with `cond` still belongs on disk; off with `enabled` does not.
    local wanted = p.state ~= 'disabled' or p.reason == 'cond'
    return wanted and not vim.uv.fs_stat(pack.path_of(p))
  end, names and resolve(names) or state.list)
  if #missing == 0 then
    events.report(names and 'already installed' or 'nothing to install: every plugin is on disk')
    return {}
  end
  if deferred then
    events.report('plugins install once the UI is up; these are in that batch')
    return {}
  end
  local confirm = opts and opts.confirm
  if confirm == nil then
    confirm = (M.opts or defaults).confirm
  end
  for _, p in ipairs(missing) do
    -- A failed install goes back through the disk check, like a new plugin.
    if p.state == 'failed' then
      p.err = nil
      state.set(p, 'registered')
    end
  end
  activate(missing, confirm)
  return missing
end

--- Bring the disk in line with your specs: install what is missing, delete what no
--- spec names, once you confirm, then check for updates. It never
--- applies updates, and never deletes a plugin your specs list.
function M.sync()
  M.install()
  local function check()
    local updates = package.loaded['cinch.features.updates']
    if updates then
      updates.check(nil, { notify = true })
    end
  end
  -- The check waits for your answer.
  if #pack.orphans() > 0 and #spec.broken == 0 then
    M.clean({ done = check })
  else
    check()
  end
end

--- Run plugins' builds again.
---@param names string|string[]
function M.build(names)
  vim.tbl_map(pack.build, resolve(names))
end

--- One plugin record, or all of them in declaration order.
---@param name? string
---@return cinch.Plugin|cinch.Plugin[]|nil
function M.get(name)
  if name then
    return state.plugins[name]
  end
  return state.list
end

M.update = pack.update

---@param name string
---@return table?
local function feature(name)
  return package.loaded['cinch.features.' .. name]
end

--- Pending updates, as the last check found them. `count` is 0, and `plugins` empty,
--- before a check, or with the updates feature off.
---@return { count: integer, checking: boolean, checked_at?: integer, plugins: table<string, cinch.Update> }
function M.updates()
  local u = feature('updates')
  local plugins = u and vim.deepcopy(u.results) or {}
  return {
    count = vim.tbl_count(plugins),
    checking = u ~= nil and u.checking,
    checked_at = u and u.checked_at,
    plugins = plugins,
  }
end

--- This session's stats: plugin counts, startup times, load times, disk work. With
--- `history`, past sessions too, oldest first. nil with the stats feature off.
---@param opts? { history?: boolean }
---@return table?
function M.stats(opts)
  local stats = feature('stats')
  if not stats then
    return nil
  end
  local s = stats.summary()
  if opts and opts.history then
    s.history = stats.history()
  end
  return s
end

--- Every message cinch logged, oldest first: those at `level` or above, about `plugin`,
--- from `source`, when given. Empty with the messages feature off.
---@param filter? { level?: integer, plugin?: string, source?: string }
---@return cinch.Message[]
function M.messages(filter)
  local messages = feature('messages')
  filter = filter or {}
  return vim.tbl_map(
    vim.deepcopy,
    vim.tbl_filter(function(m)
      return (not filter.level or m.level >= filter.level)
        and (not filter.plugin or m.plugin == filter.plugin)
        and (not filter.source or m.source == filter.source)
    end, messages and messages.log or {})
  )
end

--- Put plugins back on the commits the lockfile records, after a checkout moved on
--- its own. With `confirm`, each plugin that moved asks on its row first.
---@param names? string[] default: every plugin on disk
---@param opts? { confirm?: boolean }
function M.restore(names, opts)
  if not (opts and opts.confirm) then
    return pack.update(names, { force = true, target = 'lockfile' })
  end
  local locked, moved = pack.locked(), {}
  for _, p in ipairs(names and resolve(names) or state.list) do
    -- Read again: the checkout moved behind cinch's back.
    p.rev = nil
    if p.path and not p.dir and locked[p.name] and pack.rev(p) ~= locked[p.name] then
      moved[#moved + 1] = p.name
    end
  end
  if #moved == 0 then
    return events.report('nothing to restore')
  end
  M.ask({
    verb = 'Restore',
    names = moved,
    done = function(yes)
      if yes then
        pack.update(moved, { force = true, target = 'lockfile' })
      end
    end,
    fallback = function()
      pack.update(moved, { target = 'lockfile' })
    end,
  })
end

--- Delete plugins from disk through vim.pack. A plugin your specs list is in use
--- this session, so vim.pack deletes it only with `force`, and it installs again
--- on the next start unless you take it out of your specs.
---@param names string|string[]
---@param opts? { force?: boolean }
---@return boolean ok, any err
function M.del(names, opts)
  names = type(names) == 'table' and names or { names }
  -- Not cinch itself, the code doing the deleting, nor one of its extensions.
  names = vim.tbl_filter(function(name)
    local k = keep.kept[name]
    if k and k.self then
      events.report(('not deleted: `%s` is cinch itself'):format(name), levels.WARN)
      return false
    elseif k then
      events.report(('not deleted: `%s` is a cinch extension'):format(name), levels.WARN)
      return false
    end
    return true
  end, names)
  if #names == 0 then
    return false, 'nothing to delete'
  end
  local ok, err = pack.del(names, opts)
  if not ok then
    -- vim.pack says which plugins it kept only in its error text; the delete test
    -- pins this wording, so a change upstream fails there, not silently here.
    local active = tostring(err):match('active and were not deleted: (.-)%. Remove')
    local why = ('delete failed: %s'):format((tostring(err):gsub('^[^:]*:%d+: ', '')))
    if active then
      why = ('not deleted: %s is in your specs and in use. Take it out of your specs and restart, '):format(active)
        .. ('or %s deletes it now and it installs again on the next start'):format(usercmd.text('del!'))
    end
    events.report(why, levels.ERROR)
  end
  return ok, err
end

--- Delete plugins once you say yes, on their rows in the window, or in Neovim's prompt
--- without one. Every delete you ask for goes through here: neither the `confirm`
--- option nor a `!` skips the question. `!` (`force`) only lets it delete a plugin your
--- specs list.
---@param names string|string[]
---@param opts? { force?: boolean, done?: fun(deleted: boolean) }
function M.confirm_del(names, opts)
  opts = opts or {}
  names = type(names) == 'table' and names or { names }
  -- cinch and its extensions are never deleted, so there is nothing to ask: del says why.
  local selves = vim.tbl_filter(function(name)
    return keep.kept[name] ~= nil
  end, names)
  if #selves > 0 then
    M.del(selves)
    names = vim.tbl_filter(function(name)
      return not vim.list_contains(selves, name)
    end, names)
  end
  if #names == 0 then
    return
  end
  M.ask({
    verb = 'Delete',
    names = names,
    question = ('Delete %d plugin%s from disk? %s'):format(
      #names,
      #names == 1 and '' or 's',
      table.concat(names, ', ')
    ),
    done = function(yes)
      local ok = yes and M.del(names, { force = opts.force }) or false
      if opts.done then
        opts.done(ok)
      end
    end,
  })
end

--- Delete every plugin on disk that no spec names. Not while a spec file has failed
--- to load, since every plugin it names would look like one, unless `force`.
---@param opts? { force?: boolean, done?: fun() } done: called once you answered. It always
---asks first, on their rows in the window: `confirm = false` does not apply to deleting.
---@return string[] deleted none yet: the answer comes later
function M.clean(opts)
  opts = opts or {}
  local names = vim.tbl_map(function(o)
    return o.name
  end, pack.orphans())
  if #names == 0 then
    events.report('nothing to clean: every plugin on disk is in your specs')
    return {}
  end
  if #spec.broken > 0 and not opts.force then
    events.report('A spec file failed to load, so nothing was deleted', levels.WARN)
    return {}
  end
  local deleted = {}
  M.ask({
    verb = 'Delete',
    names = names,
    question = ('Delete %d plugin%s not in specs? %s'):format(
      #names,
      #names == 1 and '' or 's',
      table.concat(names, ', ')
    ),
    done = function(yes)
      deleted = yes and M.del(names) and names or {}
      if opts.done then
        opts.done()
      end
    end,
  })
  return deleted
end

return M
