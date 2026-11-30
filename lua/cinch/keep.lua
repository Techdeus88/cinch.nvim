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
  M.kept[name] = { src = src, path = vim.fs.joinpath(pack.dir, name), version = s and s.version, self = own or nil }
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

--- Fetch each in the background, then move it to what came, offline and in silence.
function M.update()
  local names = vim.tbl_keys(M.kept)
  if M.updating or #names == 0 then
    return
  end
  M.updating = true
  local function apply()
    -- vim.pack takes one call at a time, and cinch's own add must have handed them over.
    if not pack.idle() then
      return vim.defer_fn(apply, 1000)
    end
    pack.quiet(vim.pack.update, names, { force = true, offline = true })
    M.updating = false
  end
  local left = #names
  local function fetched()
    left = left - 1
    if left == 0 then
      vim.schedule(apply)
    end
  end
  for _, name in ipairs(names) do
    local args = { 'git', 'fetch', '--quiet', '--tags', '--force', '--recurse-submodules=yes', 'origin' }
    if not pcall(vim.system, args, { cwd = M.kept[name].path, timeout = 45000 }, fetched) then
      fetched()
    end
  end
end

return M
