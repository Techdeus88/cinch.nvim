-- The detail pane of the Plugins view: what the plugin under the cursor is, how it
-- loads, where it lives, its updates, dependencies and config. The window draws what
-- this returns; nothing here changes state.

local canvas = require('cinch.features.ui.canvas')
local rows = require('cinch.features.ui.rows')
local state = require('cinch.state')

local fit, cells = canvas.fit, canvas.cells
local feature, glyph, join, mark, trigger_items = rows.feature, rows.glyph, rows.join, rows.mark, rows.trigger_items
local dependents, load_ms, section_of = rows.dependents, rows.load_ms, rows.section_of

local M = {}

local key_w = 10

---@param c cinch.ui.Canvas
---@param key string
---@param chunks { [1]: string, [2]?: string }[]
local function kv(c, key, chunks)
  local w = c.width - key_w - 2
  -- One value that does not fit wraps under itself instead of being cut.
  if #chunks == 1 and cells(chunks[1][1]) > w then
    for i, part in ipairs(canvas.wrap(chunks[1][1], w)) do
      c:add({ { ' ' .. fit(i == 1 and key or '', key_w), 'CinchMuted' }, { part, chunks[1][2] } })
    end
    return
  end
  local out = { { ' ' .. fit(key, key_w), 'CinchMuted' } }
  for _, ch in ipairs(chunks) do
    local text = fit(ch[1], math.min(w, cells(ch[1])))
    w = w - cells(text)
    out[#out + 1] = { text, ch[2] }
  end
  c:add(out)
end

--- A value in parts, each its own color, cut to more lines at the pane's width: a
--- folder or a url has no spaces to wrap at.
---@param c cinch.ui.Canvas
---@param key string
---@param chunks { [1]: string, [2]: string }[]
local function kv_parts(c, key, chunks)
  local w = c.width - key_w - 2
  local lines, row, used = {}, {}, 0
  for _, ch in ipairs(chunks) do
    local text = ''
    for _, char in ipairs(vim.fn.split(ch[1], [[\zs]])) do
      local n = cells(char)
      if used > 0 and used + n > w then
        if text ~= '' then
          row[#row + 1] = { text, ch[2] }
        end
        lines[#lines + 1], row, used, text = row, {}, 0, ''
      end
      text, used = text .. char, used + n
    end
    if text ~= '' then
      row[#row + 1] = { text, ch[2] }
    end
  end
  lines[#lines + 1] = row
  for i, r in ipairs(lines) do
    c:add({ { ' ' .. fit(i == 1 and key or '', key_w), 'CinchMuted' }, unpack(r) })
  end
end

--- A path: its parent folders dimmed, its last part bold.
---@param c cinch.ui.Canvas
---@param key string
---@param shown string the path as shown
---@param suffix? string after the last part, `:12` say
local function kv_path(c, key, shown, suffix)
  local parents = shown:match('^(.*/)') or ''
  kv_parts(c, key, { { parents, 'CinchDir' }, { shown:sub(#parents + 1) .. (suffix or ''), 'CinchDirName' } })
end

--- A url, underlined: its scheme and host dimmed, then the path on it.
---@param c cinch.ui.Canvas
---@param src string
local function kv_url(c, src)
  local host = src:match('^%a[%w+.-]*://[^/]*/') or src:match('^[^@/]+@[^:/]+:') or ''
  kv_parts(c, 'Source', { { host, 'CinchUrl' }, { src:sub(#host + 1), 'CinchUrlPath' } })
end

--- How it loads: its icon and load type, `now`, `later` or `dep`, or its triggers. In
--- its own color, never one Status takes.
---@param p cinch.Plugin
---@return { [1]: string, [2]?: string }[]
local function load_line(p)
  if p.dep_only then
    return { { glyph('dep') .. ' dep', 'CinchLoadType' } }
  elseif p.when == 'trigger' then
    local chunks = join(trigger_items(p))
    for i, ch in ipairs(chunks) do
      if ch[2] and ch[2]:find('^CinchKind.*Text$') then
        chunks[i] = { ch[1], 'CinchLoadType' }
      end
    end
    return chunks
  end
  return { { glyph(p.when) .. ' ' .. p.load, 'CinchLoadType' } }
end

--- The name on top, alone, and a rule under it.
---@param c cinch.ui.Canvas
---@param name string
local function pane_title(c, name)
  c:add({ { ' ' .. fit(name, c.width - 2), 'CinchTitle' } })
  c:add({ { ' ' .. ('─'):rep(c.width - 2), 'CinchRule' } })
end

--- Its light, state and load time; for a failed plugin, the error in full.
---@param c cinch.ui.Canvas
---@param p cinch.Plugin
---@param sec string
local function pane_status(c, p, sec)
  local ic, ic_hl = mark(p, 0)
  local status = ic .. ' ' .. (sec == 'working' and (p.activity or 'loading') or rows.state_of(p))
  local ms = load_ms(p)
  if ms then
    status = status .. ' · ' .. canvas.ms(ms)
  end
  kv(c, 'Status', { { status, ic_hl } })
  if sec ~= 'failed' then
    return
  end
  -- Wrapped, not cut: an error is the one thing to read in full.
  local n = 0
  for _, line in ipairs(vim.split(p.err or '', '\n', { trimempty = true })) do
    for _, part in ipairs(canvas.wrap(line, c.width - key_w - 2)) do
      n = n + 1
      kv(c, n == 1 and 'Error' or '', { { part, 'CinchFailed' } })
    end
  end
  if (p.err or ''):find('set `main`') then
    kv(c, 'Fix', { { "set main = '<module>' in the spec" } })
  end
  kv(c, 'Failed in', { { p.failed_in or '?' } })
end

--- How it loads; once loaded, its place in the load order and when. A plugin that is
--- off says why instead.
---@param c cinch.ui.Canvas
---@param p cinch.Plugin
---@param sec string
local function pane_load(c, p, sec)
  if sec == 'disabled' then
    local why = rows.off_reason(p)
    if why and p.reason == 'cond' then
      return kv(c, 'Load', { { why }, { ' · L loads it this session', 'CinchMuted' } })
    end
    return kv(c, 'Load', why and { { why } } or join(rows.load_items(p, dependents()[p.name] or {})))
  end
  local chunks = load_line(p)
  if sec == 'loaded' then
    local stats = feature('stats')
    local at = stats and stats.plugins[p.name] and stats.plugins[p.name].at
    local order = vim.trim((p.order and ('#' .. p.order) or '') .. (at and (' at ' .. canvas.ms(at)) or ''))
    if order ~= '' then
      chunks[#chunks + 1] = { ' · ' .. order, 'CinchMuted' }
    end
  end
  kv(c, 'Load', chunks)
end

--- One of a list and how many more: `main, +3`.
---@param first string
---@param all string[]
---@return { [1]: string, [2]?: string }[]
local function one_and_more(first, all)
  local chunks = { { first } }
  if #all > 1 then
    chunks[2] = { (', +%d'):format(#all - 1), 'CinchMuted' }
  end
  return chunks
end

--- Where it comes from and lives, and what it is at: its url, its folder, the version
--- you asked for, the commit on disk, whether an update waits, and its branches and
--- tags. Branches and tags are what the last update check found, and none
--- for a plugin installed since; a line with nothing to show is left out.
---@param c cinch.ui.Canvas
---@param p cinch.Plugin
local function pane_where(c, p)
  kv_url(c, p.src)
  local path = p.path or require('cinch.pack').path_of(p)
  if vim.uv.fs_stat(path) then
    kv_path(c, 'Path', vim.fn.fnamemodify(path, ':~'))
  end
  if p.version ~= nil then
    kv(c, 'Version', { { canvas.value(p.version) } })
  end
  if p.rev then
    kv(c, 'Revision', { { p.rev:sub(1, 7), 'CinchCommit' } })
  end
  local updates = feature('updates')
  local refs = updates and updates.refs[p.name]
  local u = updates and updates.results[p.name]
  if u then
    kv(c, 'Update', { { ('↑ %d commit%s'):format(#u.commits, #u.commits == 1 and '' or 's'), 'CinchUpdate' } })
    for i, commit in ipairs(u.commits) do
      if i > 8 then
        kv(c, '', { { ('… %d more'):format(#u.commits - 8), 'CinchMuted' } })
        break
      end
      kv(c, '', { { commit.hash .. ' ', 'CinchMuted' }, { commit.subject } })
    end
  elseif refs and not updates.failed[p.name] then
    kv(c, 'Update', { { 'up to date', 'CinchUpToDate' } })
  end
  if refs and #refs.branches > 0 then
    -- The branch it follows first: the one you named, else the default.
    local named = type(p.version) == 'string' and vim.list_contains(refs.branches, p.version)
    kv(c, 'Branches', one_and_more(named and p.version or refs.branches[1], refs.branches))
  end
  if refs and #refs.tags > 0 then
    kv(c, 'Tags', one_and_more(refs.tags[1], refs.tags))
  end
end

---@param c cinch.ui.Canvas
---@param p cinch.Plugin
local function pane_config(c, p)
  local d = p.data
  local opts = p.state == 'loaded' and p.opts_used or d.opts
  if type(d.config) == 'function' then
    kv(c, 'Config', { { canvas.value(d.config) } })
  elseif p.main_used then
    kv(c, 'Config', { { ("require('%s').setup(opts)"):format(p.main_used) } })
  elseif d.config == true or d.opts ~= nil then
    kv(c, 'Config', { { ("require('%s').setup(opts)"):format(d.main or '…'), 'CinchMuted' } })
  end
  if type(opts) == 'function' then
    kv(c, 'Opts', { { canvas.value(opts), 'CinchMuted' }, { '  runs when it loads', 'CinchMuted' } })
  elseif type(opts) == 'table' and next(opts) == nil then
    kv(c, 'Opts', { { '{}', 'CinchMuted' } })
  elseif type(opts) == 'table' then
    local flat = canvas.flatten(opts)
    local kw = 0
    for _, pair in ipairs(flat) do
      kw = math.max(kw, cells(pair[1]))
    end
    -- Keys keep their width; values give way first.
    kw = math.min(kw, c.width - key_w - 14)
    for i, pair in ipairs(flat) do
      kv(c, i == 1 and 'Opts' or '', { { fit(pair[1], kw) .. ' = ', 'CinchKey' }, { pair[2] } })
    end
  end
  for _, hook in ipairs({ 'init', 'build', 'after' }) do
    if d[hook] ~= nil then
      local key = hook:sub(1, 1):upper() .. hook:sub(2)
      kv(c, key, { { type(d[hook]) == 'string' and d[hook] or canvas.value(d[hook]), 'CinchMuted' } })
    end
  end
end

---@param c cinch.ui.Canvas
---@param p cinch.Plugin
local function pane_deps(c, p)
  if #p.deps > 0 then
    local chunks = {}
    for i, name in ipairs(p.deps) do
      local ic, hl = mark(state.plugins[name], 0)
      chunks[#chunks + 1] = { (i > 1 and ', ' or '') .. name .. ' ' }
      chunks[#chunks + 1] = { ic, hl }
    end
    kv(c, 'Deps', chunks)
  end
  local needed = dependents()[p.name]
  if needed then
    kv(c, 'Needed by', { { table.concat(needed, ', '), 'CinchDep' } })
  end
end

--- The last lines of its build's output: live while it builds, else the last build's.
---@param c cinch.ui.Canvas
---@param p cinch.Plugin
local function pane_output(c, p)
  local log = p.build_log or {}
  local first = math.max(1, #log - 11)
  for i = first, #log do
    kv(c, i == first and 'Output' or '', { { log[i], 'CinchMuted' } })
  end
end

--- The detail pane for one plugin, `width` cells wide: its name on top, then Status,
--- Load, Source, Path, Version, Revision, Update, Branches, Tags and Config, what else
--- it has, and Spec last.
---@param name? string
---@param width integer
---@param ctx cinch.ui.Ctx
---@return cinch.ui.Canvas
function M.pane(name, width, ctx)
  local c = canvas.new(width)
  local p = name and state.plugins[name]
  local orphan = not p
    and name
    and vim.iter(ctx.orphans or {}):find(function(o) ---@param o cinch.Orphan
      return o.name == name
    end)
  if orphan then
    pane_title(c, orphan.name)
    kv(c, 'Status', { { 'not in specs', 'CinchWarn' } })
    kv_url(c, orphan.src)
    kv_path(c, 'Path', vim.fn.fnamemodify(orphan.path, ':~'))
    if orphan.rev then
      kv(c, 'Revision', { { orphan.rev:sub(1, 7), 'CinchCommit' } })
    end
    kv(c, 'Delete', { { 'd deletes it from disk; no spec will install it again', 'CinchMuted' } })
    return c
  elseif not p then
    c:add({ { ' move to a plugin to see it here', 'CinchMuted' } })
    return c
  end
  local sec = section_of(p)
  pane_title(c, p.name)
  pane_status(c, p, sec)
  pane_load(c, p, sec)
  pane_where(c, p)
  pane_config(c, p)
  pane_deps(c, p)
  pane_output(c, p)
  -- What extensions add.
  local ui = feature('ui')
  for _, fn in ipairs(ui and ui.ext.pane_lines or {}) do
    pcall(fn, p, function(key, chunks)
      kv(c, key, chunks)
    end)
  end
  if p.origin and p.origin.file then
    local line = ctx.spec_lines[p.name]
    kv_path(c, 'Spec', canvas.short_path(p.origin.file), line and (':' .. line) or nil)
  end
  return c
end

return M
