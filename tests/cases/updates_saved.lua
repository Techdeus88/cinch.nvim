-- phases: 2
-- What a check of every plugin finds is saved, so your next session, or another one open
-- now, shows it without checking again. A check of some plugins, or one that reached no
-- remote, does not count as the day's check.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')

local alpha_src, alpha_dir = H.own('alpha.nvim')
local beta_src, beta_dir = H.own('beta.nvim')

require('cinch').setup({ confirm = false, specs = { { { alpha_src }, { beta_src } } } })

H.after_startup(function()
  local u, ui = require('cinch.features.updates'), require('cinch.features.ui')
  ---@param names? string[]
  local function check(names)
    u.check(names)
    H.wait(function()
      return not u.checking
    end, 'the check')
  end

  if H.phase == 1 then
    vim.fn.rename(alpha_dir, alpha_dir .. '-gone')
    vim.fn.rename(beta_dir, beta_dir .. '-gone')
    check()
    H.eq({ u.checked_at, (vim.uv.fs_stat(u.file)) }, {}, 'no remote reached: not the check of the day')
    H.eq(u.fresh(), true, 'but opening the window does not try again at once')
    vim.fn.rename(alpha_dir .. '-gone', alpha_dir)
    vim.fn.rename(beta_dir .. '-gone', beta_dir)

    H.commit(alpha_dir, 'feat: one')
    H.commit(beta_dir, 'feat: two')
    check({ 'alpha.nvim' })
    H.eq(u.checked_at, nil, 'a check of one plugin does not count either')
    check()
    H.eq(u.checked_at ~= nil, true, 'one of every plugin does')
    return
  end

  H.wait(function()
    return u.checked_at ~= nil
  end, 'what the last session found')
  H.eq(vim.tbl_count(u.results), 2, 'both updates are still pending')
  H.eq(u.refs['alpha.nvim'].branches, { 'main' }, 'with the branches the details pane shows')
  ui.open()
  H.eq(u.checking, false, 'opening the window does not check again')

  -- Another session applies one and checks: this one takes over what it found.
  H.sh({ 'git', 'checkout', '-q', '--detach', 'origin/HEAD' }, H.plugin('beta.nvim').path)
  local later = os.time() + 2
  vim.uv.fs_utime(u.file, later, later)
  H.eq(u.fresh(), true, 'still fresh')
  H.eq(vim.tbl_keys(u.results), { 'alpha.nvim' }, 'and a plugin that moved has no update')

  u.checked_at = os.time() - 86400
  vim.uv.fs_utime(u.file, u.checked_at, u.checked_at)
  H.eq(u.fresh(), false, 'a day later, opening checks again')
end)
