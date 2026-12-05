-- cinch and its extensions, which cinch keeps on disk and current through vim.pack without
-- a word. They are none of your plugins and have no record: no row, count, load order or
-- stats. vim.pack gets them with your plugins, so its lockfile tracks them and a clean
-- leaves them alone. Each full update check fetches them in the background, and they then
-- move to what it fetched, offline. The new code runs after a restart.

local uv = vim.uv
local git = require('cinch.git')
local pack = require('cinch.pack')
local spec = require('cinch.spec')

local M = {}

---@class cinch.Kept
---@field src string its origin remote
---@field path string
---@field version? string|vim.VersionRange the pin, from `self` or a spec of yours
---@field self? true cinch itself, not an extension
---@field loaded? string the commit checked out at startup: the code this session runs

---@type table<string, cinch.Kept> by name
M.kept = {}

-- What cinch itself follows when nothing pins it: releases, never a branch.
M.releases = vim.version.range('1.*')

---@param k cinch.Kept
---@return string|vim.VersionRange?
local function pin(k)
  if k.version == nil and k.self then
    return M.releases
  end
  return k.version
end

--- A background update is under way.
M.updating = false

---@param path string
---@return string
local function real(path)
  -- Normalized: on Windows fs_realpath gives backslashes, vim.fs.dirname forward slashes.
  return vim.fs.normalize(uv.fs_realpath(path) or path)
end

--- The url of a repo's origin remote, read from its .git/config.
---@param dir string
---@return string?
local function origin_of(dir)
  local f = io.open(vim.fs.joinpath(dir, '.git', 'config'))
  if not f then
    return
  end
  local text = f:read('*a')
  f:close()
  local section = text:match('%[remote "origin"%](.-)\n%[') or text:match('%[remote "origin"%](.*)$')
  return section and section:match('\n%s*url%s*=%s*(%S+)')
end

--- The commit checked out in `dir`, read from its .git files: no git process at startup.
---@param dir string
---@return string?
local function head_file(dir)
  local function read(name)
    local f = io.open(vim.fs.joinpath(dir, '.git', name))
    if not f then
      return ''
    end
    local text = f:read('*a')
    f:close()
    return text
  end
  local h = vim.trim(read('HEAD'))
  local ref = h:match('^ref:%s*(%S+)')
  if not ref then
    return h:match('^%x+$')
  end
  return vim.trim(read(ref)):match('^%x+$') or (read('packed-refs') .. '\n'):match('(%x+) ' .. vim.pesc(ref) .. '\n')
end

--- Keep the repo at `dir`, when it is in vim.pack's folder: a checkout anywhere else is yours.
---@param dir string
---@param opts? table `version`, `tag`, `branch` or `commit`, as a spec pins
---@param own? boolean cinch itself
local function add(dir, opts, own)
  if vim.fs.dirname(real(dir)) ~= real(pack.dir) then
    return
  end
  local src = origin_of(dir)
  if not src then
    return
  end
  local name = vim.fs.basename(dir)
  local s = spec.normalize(vim.tbl_extend('force', opts or {}, { src = src }))
  M.kept[name] = {
    src = src,
    path = vim.fs.joinpath(pack.dir, name),
    version = s and s.version,
    self = own or nil,
    loaded = head_file(dir),
  }
end

--- Seed the lockfile with each one missing from it, as vim.pack would write it. Otherwise
--- vim.pack finds a folder it never installed, cinch cloned by your bootstrap say, and
--- says it repaired the lock data.
local function seed()
  local file = pack.lockfile()
  local f = io.open(file)
  local lock = {}
  if f then
    local ok, res = pcall(vim.json.decode, f:read('*a'))
    f:close()
    if not ok or type(res) ~= 'table' then
      return
    end
    lock = res
  end
  lock.plugins = type(lock.plugins) == 'table' and lock.plugins or {}
  local wrote = false
  for name, k in pairs(M.kept) do
    if lock.plugins[name] == nil then
      local r = vim.system({ 'git', 'rev-parse', 'HEAD' }, { cwd = k.path, text = true }):wait()
      local rev = r.code == 0 and vim.trim(r.stdout or '') or ''
      if rev:find('^%x+$') then
        lock.plugins[name], wrote = { src = k.src, rev = rev }, true
      end
    end
  end
  if wrote then
    vim.fn.mkdir(vim.fs.dirname(file), 'p')
    vim.fn.writefile(vim.split(vim.json.encode(lock, { indent = '  ', sort_keys = true }), '\n'), file)
  end
end

--- Find what to keep: cinch, unless `self` is false, and each extension setup() loaded.
---@param own_dir string cinch's folder
---@param self_opt boolean|table `self`: a table pins it
function M.collect(own_dir, self_opt)
  M.kept = {}
  if self_opt ~= false then
    add(own_dir, type(self_opt) == 'table' and self_opt or nil, true)
  end
  for _, dir in vim.spairs(require('cinch.extensions').dirs) do
    add(dir)
  end
  if next(M.kept) then
    seed()
  end
end

--- Your specs, less any of cinch or an extension: those are kept here, with the pin the
--- spec gives when `self` gives none.
---@param entries cinch.Entry[]
---@return cinch.Entry[]
function M.drop(entries)
  if not next(M.kept) then
    return entries
  end
  return vim.tbl_filter(function(e)
    local s = spec.normalize(e.spec)
    local k = s and M.kept[spec.name(s)]
    if not k then
      return true
    end
    if k.version == nil then
      k.version = s.version
    end
    return false
  end, entries)
end

--- The vim.pack specs, to add beside your plugins.
---@return vim.pack.Spec[]
function M.specs()
  local out = {}
  for name, k in vim.spairs(M.kept) do
    out[#out + 1] = { src = k.src, name = name, version = pin(k) }
  end
  return out
end

---@type fun(moved: table<string, string>, errs: table<string, string>)[] waiting for the update under way
local waiting = {}

--- Fetch each in the background, then move it to what it fetched, offline and in
--- silence. `done` gets the ones that moved, each with its new commit, and the ones that
--- failed, each with git's or vim.pack's message; one asked for while an update is under
--- way gets that update's.
---@param done? fun(moved: table<string, string>, errs: table<string, string>)
function M.update(done)
  waiting[#waiting + 1] = done
  if M.updating then
    return
  end
  local names = vim.tbl_keys(M.kept)
  local errs = {}
  ---@type table<string, string> the commit each one behind moves to
  local behind = {}
  local function finish(moved)
    M.updating = false
    local cbs = waiting
    waiting = {}
    for _, cb in ipairs(cbs) do
      cb(moved, errs)
    end
  end
  if #names == 0 then
    return finish({})
  end
  M.updating = true
  local function apply()
    local these = vim.tbl_keys(behind)
    -- vim.pack holds Neovim while it works, so only when there is something new.
    if #these == 0 then
      return finish({})
    end
    -- vim.pack takes one call at a time, and cinch's own add must have handed them over.
    if not pack.idle() then
      return vim.defer_fn(apply, 1000)
    end
    local ok, err = pack.quiet(vim.pack.update, these, { force = true, offline = true })
    if not ok then
      errs['vim.pack'] = tostring(err)
    end
    local moved = {}
    git.each(these, #these, function(name, next)
      git.look(M.kept[name].path, pin(M.kept[name]), function(look)
        moved[name] = look.rev == behind[name] and look.rev or nil
        next()
      end)
    end, function()
      finish(moved)
    end)
  end
  git.each(names, #names, function(name, next)
    local k = M.kept[name]
    git.fetch(k.path, function(r)
      if r.code ~= 0 then
        local err = vim.trim(r.stderr or '')
        errs[name] = err ~= '' and err or ('exit ' .. r.code)
        return next()
      end
      git.look(k.path, pin(k), function(look)
        behind[name] = look.rev ~= look.rev_to and look.rev_to or nil
        if not behind[name] or not (k.self and k.version == nil) then
          return next()
        end
        -- The newest release can be older than what is checked out, as on a fresh
        -- clone of the default branch: never move back on your behalf.
        git.run({ 'merge-base', '--is-ancestor', behind[name], 'HEAD' }, k.path, function(a)
          if a.code == 0 then
            behind[name] = nil
          end
          next()
        end)
      end)
    end)
  end, apply)
end

--- `:Cinch update cinch`: update cinch and its extensions now, as each full check does in
--- the background, and say on the footer how it went. With `confirm`, the footer asks
--- first. The new code runs after a restart.
---@param confirm? boolean
function M.update_now(confirm)
  local events = require('cinch.events')
  local function go()
    local ui = package.loaded['cinch.features.ui']
    if ui then
      ui.open()
    end
    M.update(function(moved, errs)
      for _, err in vim.spairs(errs) do
        events.report(('could not update cinch: %s'):format(err), vim.log.levels.ERROR)
      end
      -- Against the code running, not what this update moved: a check may have moved it first.
      local rev, newer
      for name, k in vim.spairs(M.kept) do
        local now = head_file(k.path)
        if now and (moved[name] or (k.loaded and now ~= k.loaded)) then
          newer = newer or now
        end
        rev = k.self and now or rev
      end
      if not newer then
        if next(errs) == nil then
          events.report('cinch is up to date')
        end
        return
      end
      -- cinch's own commit; with `self = false`, the extension that moved.
      events.report(('cinch updated to %s · restart to use it'):format((rev or newer):sub(1, 7)))
    end)
  end
  if not confirm then
    return go()
  end
  require('cinch').ask({
    verb = 'Update',
    names = { 'cinch' },
    footer = true,
    question = 'Update cinch?',
    done = function(yes)
      if yes then
        go()
      end
    end,
  })
end

return M
