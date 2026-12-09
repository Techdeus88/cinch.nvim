-- cinch.enable() and :Cinch enable: a plugin cond turned off, on for this session. It
-- runs init, brings back the dependencies only it needs, and loads as its spec says,
-- or now with force, `!` or L in the window. enabled = false stays off.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local api = vim.api
local cinch = require('cinch')

cinch.setup({
  confirm = false,
  specs = {
    {
      {
        H.src('alpha.nvim'),
        cond = false,
        deps = { H.src('beta.nvim') },
        init = function()
          vim.g.alpha_init = (vim.g.alpha_init or 0) + 1
        end,
      },
      {
        H.src('delta.nvim'),
        cond = function()
          return false
        end,
      },
      { H.src('gamma'), enabled = false },
      { H.src('twomods'), cond = false },
    },
  },
})

---@param win integer
---@param pat string
---@return integer?
local function line_of(win, pat)
  for i, l in ipairs(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)) do
    if l:find(pat) then
      return i
    end
  end
end

H.after_startup(function()
  local alpha, beta, delta = H.plugin('alpha.nvim'), H.plugin('beta.nvim'), H.plugin('delta.nvim')
  H.eq({ alpha.state, beta.state, delta.state }, { 'disabled', 'disabled', 'disabled' }, 'cond keeps them off')

  cinch.load('alpha.nvim')
  H.eq(alpha.state, 'disabled', 'load leaves a cond plugin off')
  H.eq(H.noted('alpha%.nvim` is off: cond is false; `:Cinch enable! alpha%.nvim`'), true, 'and says what turns it on')

  H.eq(#cinch.enable('gamma'), 0, 'enable leaves enabled = false off')
  H.eq(H.plugin('gamma').state, 'disabled', 'gamma stays off')
  H.eq(H.noted('gamma` is off with enabled = false'), true, 'and says why')

  -- Without force it loads as its spec says: no trigger, so later.
  H.eq(#cinch.enable('delta.nvim'), 1, 'enable turns on a cond() plugin')
  H.wait(function()
    return delta.state == 'loaded'
  end, 'delta to load later')
  H.eq(delta.cond_override, true, 'cond no longer has a say this session')

  vim.cmd('Cinch enable! alpha.nvim')
  H.eq({ alpha.state, beta.state }, { 'loaded', 'loaded' }, 'enable! loads it now, and its dependency')
  H.eq({ vim.g.alpha_init, vim.g.alpha_after }, { 1, 1 }, 'init ran, then the plugin loaded once')
  H.eq(alpha.reason, 'manual', 'loaded by hand')
  H.eq(require('cinch.command').complete('', 'Cinch enable '), { 'twomods' }, 'completion lists what cond keeps off')

  -- L in the window on a cond row: on for this session, and loaded now.
  vim.cmd('Cinch')
  local w = require('cinch.features.ui').windows()
  api.nvim_win_set_cursor(w.list, { assert(line_of(w.list, ' twomods '), 'twomods row'), 0 })
  api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_win_get_buf(w.list) })
  vim.wait(20)
  H.press('<CR>')
  local pane = table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(w.pane), 0, -1, false), '\n')
  H.eq(pane:find('cond = false · L loads it this session', 1, true) ~= nil, true, 'the pane says L loads it')
  H.press('L')
  H.eq(H.plugin('twomods').state, 'loaded', 'L loads a plugin cond turned off')
end)
