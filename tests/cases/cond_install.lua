-- cond = false, as in lazy.nvim: the plugin installs and stays on disk, its dependencies
-- too, but never loads this session. enabled = false is the one that keeps it off disk.
-- A missing cond = false plugin is asked about like any other, and `i` installs it.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local api = vim.api
local cinch = require('cinch')

cinch.setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim'), cond = false, deps = { H.src('beta.nvim') } },
      {
        H.src('delta.nvim'),
        cond = function()
          return false
        end,
      },
      { H.src('gamma'), enabled = false },
      { H.src('vimmy'), load = 'now' },
    },
  },
})

local function on_disk(name)
  return vim.uv.fs_stat(vim.fs.joinpath(require('cinch.pack').dir, name)) ~= nil
end

---@param text string
---@return boolean
local function shows(text)
  local w = require('cinch.features.ui').windows()
  local lines = w.list and api.nvim_buf_get_lines(api.nvim_win_get_buf(w.list), 0, -1, false) or {}
  return table.concat(lines, '\n'):find(text, 1, true) ~= nil
end

H.after_startup(function()
  H.eq({ on_disk('alpha.nvim'), on_disk('delta.nvim') }, { true, true }, 'cond = false installs')
  H.eq(on_disk('beta.nvim'), true, 'and its dependency with it')
  H.eq(on_disk('gamma'), false, 'enabled = false does not')
  H.eq(on_disk('vimmy'), true, 'a plugin that is on installs as always')
  local alpha, beta = H.plugin('alpha.nvim'), H.plugin('beta.nvim')
  H.eq({ alpha.state, alpha.reason }, { 'disabled', 'cond' }, 'but it stays off')
  H.eq({ beta.state, beta.reason }, { 'disabled', 'unneeded' }, 'and so does its dependency')
  H.eq(vim.g.alpha_after, nil, 'neither loads')
  H.eq(vim.o.rtp:find('alpha.nvim', 1, true), nil, 'nor is it on the runtimepath')
  H.eq(require('cinch.pack').orphans(), {}, 'and neither is a plugin to clean')

  -- Added later with confirm on: its row asks, like any missing plugin.
  cinch.add({ { H.src('twomods'), cond = false } }, { confirm = true })
  H.eq(shows('Install twomods Yes (y) or No (n)'), true, 'a missing cond = false plugin is asked about')
  H.press('y')
  H.wait(function()
    return on_disk('twomods')
  end, 'twomods to install')
  H.eq({ H.plugin('twomods').state, H.plugin('twomods').reason }, { 'disabled', 'cond' }, 'and stays off')
end)
