-- Updates apply a few at a time: Neovim answers between batches, and one line at the end
-- counts them all.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')

local names = { 'alpha.nvim', 'beta.nvim', 'delta.nvim', 'early', 'gamma' }
local specs, dirs = {}, {}
for i, name in ipairs(names) do
  local src, dir = H.own(name)
  specs[i], dirs[i] = { src, event = 'User Never' }, dir
end
require('cinch').setup({ confirm = false, specs = { specs } })

H.after_startup(function()
  local u, events = require('cinch.features.updates'), require('cinch.events')
  for _, dir in ipairs(dirs) do
    H.commit(dir, 'feat: newer')
  end
  u.check()
  H.wait(function()
    return not u.checking
  end, 'the check')

  local log, ended = {}, nil
  events.on('PackOp', function(d)
    if d.op == 'update' then
      log[#log + 1] = #d.names
      vim.schedule(function()
        log[#log + 1] = 'free'
      end)
    end
  end)
  events.on('Updated', function(d)
    ended = d
  end)
  u.apply()
  H.eq(ended, nil, 'not all in one go')
  H.wait(function()
    return ended ~= nil
  end, 'every batch')
  H.eq(vim.list_slice(log, 1, 3), { 4, 'free', 1 }, 'four, a moment for Neovim, then the last')
  H.eq({ #ended.updated, ended.failed, ended.total }, { 5, {}, 5 }, 'counted together')
  H.eq(vim.tbl_count(u.results), 0, 'and nothing is pending')
end)
