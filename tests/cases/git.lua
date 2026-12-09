-- git.lua: where an update would move a plugin, for each way to pin one, and each(), which
-- runs a few at a time. A check waits for git in the background, never in vim.wait.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local git = require('cinch.git')

local alpha_src, alpha_dir = H.own('alpha.nvim')
require('cinch').setup({ confirm = false, specs = { { { alpha_src } } } })

H.after_startup(function()
  local path = H.plugin('alpha.nvim').path
  local function sha(ref)
    return H.sh({ 'git', 'rev-parse', ref .. '^{commit}' }, alpha_dir)
  end
  local id = { '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'tag.gpgsign=false' }
  local first = sha('HEAD')
  H.sh({ 'git', 'tag', 'v1.2.0' }, alpha_dir)
  H.commit(alpha_dir, 'feat: two')
  H.sh(vim.list_extend(vim.list_extend({ 'git' }, id), { 'tag', '-a', 'v1.10.0', '-m', 'x' }), alpha_dir)
  H.sh({ 'git', 'branch', 'dev' }, alpha_dir)
  H.commit(alpha_dir, 'feat: three')
  H.sh({ 'git', 'tag', 'v2.0.0' }, alpha_dir)

  local fetched
  git.fetch(path, function(r)
    fetched = r.code
  end)
  H.wait(function()
    return fetched ~= nil
  end, 'the fetch')
  H.eq(fetched, 0, 'fetched')

  ---@param version? string|vim.VersionRange
  local function look(version)
    local res
    git.look(path, version, function(l)
      res = l
    end)
    H.wait(function()
      return res ~= nil
    end, 'the look')
    return res
  end
  local default = look()
  H.eq({ default.rev, default.rev_to }, { first, sha('main') }, 'no version: the default branch')
  H.eq(
    default.refs,
    { branches = { 'main', 'dev' }, tags = { 'v2.0.0', 'v1.10.0', 'v1.2.0' } },
    'default and newest first'
  )
  H.eq(look('dev').rev_to, sha('dev'), 'a branch')
  H.eq(look('v1.10.0').rev_to, sha('v1.10.0'), 'an annotated tag: its commit')
  H.eq(look(first:sub(1, 10)).rev_to, first, 'a commit')
  H.eq(look(vim.version.range('1')).rev_to, sha('v1.10.0'), 'the newest tag in a range')
  H.eq(look(vim.version.range('9')).rev_to, nil, 'none in range')
  H.eq(look('nope').rev_to, nil, 'a version that is not there')

  local running, most, seen, ended = 0, 0, {}, 0
  git.each({ 'a', 'b', 'c', 'd', 'e' }, 2, function(x, next)
    running = running + 1
    most = math.max(most, running)
    vim.defer_fn(function()
      running = running - 1
      seen[#seen + 1] = x
      next()
    end, 5)
  end, function()
    ended = ended + 1
  end)
  H.wait(function()
    return ended > 0
  end, 'all five')
  H.eq({ #seen, most, ended }, { 5, 2, 1 }, 'each one once, two at a time, then done once')

  -- Anything that waits for git inside the check would hold Neovim.
  local u, wait, get, held = require('cinch.features.updates'), vim.wait, vim.pack.get, {}
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.pack.get = function(...)
    held[#held + 1] = 'vim.pack.get'
    return get(...)
  end
  u.check()
  wait(5000, function()
    return not u.checking
  end, 10)
  vim.pack.get = get
  H.eq({ u.results['alpha.nvim'] ~= nil, held }, { true, {} }, 'a check finds the update without vim.pack')
end)
