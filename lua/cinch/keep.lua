-- cinch and its extensions, which cinch keeps on disk and current through vim.pack without
-- a word. They are none of your plugins and have no record: no row, count, load order or
-- stats. vim.pack gets them with your plugins, so its lockfile tracks them and a clean
-- leaves them alone. Each full update check fetches them in the background, and they then
-- move to what it fetched, offline. The new code runs after a restart.

local uv = vim.uv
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
---@param pin? table `version`, `tag`, `branch` or `commit`, as a spec pins
---@param own? boolean cinch itself
local function add(dir, pin, own)
  if vim.fs.dirname(real(dir)) ~= real(pack.dir) then
    return
  end
  local src = origin_of(dir)
  if not src then
    return
  end
  local name = vim.fs.basename(dir)
  local s = spec.normalize(vim.tbl_extend('force', pin or {}, { src = src }))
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
    out[#out + 1] = { src = k.src, name = name, version = k.version }
  end
  return out
end

---@type fun(moved: table<string, string>, errs: table<string, string>)[] waiting for the update under way
local waiting = {}

--- The commit checked out in `path`.
---@param path string
---@return string?
local function head(path)
  local r = vim.system({ 'git', 'rev-parse', 'HEAD' }, { cwd = path, text = true }):wait()
  return r.code == 0 and vim.trim(r.stdout or '') or nil
end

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
  local function finish(moved)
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
  local before = {}
  for _, name in ipairs(names) do
    before[name] = head(M.kept[name].path)
  end
  local function apply()
    -- vim.pack takes one call at a time, and cinch's own add must have handed them over.
    if not pack.idle() then
      return vim.defer_fn(apply, 1000)
    end
    local ok, err = pack.quiet(vim.pack.update, names, { force = true, offline = true })
    if not ok then
      errs['vim.pack'] = tostring(err)
    end
    M.updating = false
    local moved = {}
    for _, name in ipairs(names) do
      local now = head(M.kept[name].path)
      if now and now ~= before[name] then
        moved[name] = now
      end
    end
    finish(moved)
  end
  local left = #names
  local function fetched(name, r)
    if r.code ~= 0 then
      errs[name] = vim.trim(r.stderr or '') ~= '' and vim.trim(r.stderr) or ('exit ' .. r.code)
    end
    left = left - 1
    if left == 0 then
      vim.schedule(apply)
    end
  end
  for _, name in ipairs(names) do
    local args = { 'git', 'fetch', '--quiet', '--tags', '--force', '--recurse-submodules=yes', 'origin' }
    local ok, err = pcall(vim.system, args, { cwd = M.kept[name].path, text = true, timeout = 45000 }, function(r)
      fetched(name, r)
    end)
    if not ok then
      fetched(name, { code = -1, stderr = tostring(err) })
    end
  end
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
        local now = head(k.path)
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
