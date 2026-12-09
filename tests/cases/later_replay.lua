-- `replay = true` on a `later` plugin or function: the autocmds it adds also run for the
-- files already open, once each, and nobody else's run again.
-- args: open.lua
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local cinch = require('cinch')

local function path(name)
  return vim.fs.joinpath(H.home, name)
end
for _, name in ipairs({ 'open.lua', 'hidden.lua' }) do
  H.write(path(name), { 'return 1' })
end

---@type table<string, string[]> who -> the events it saw, with the file each was for
local saw = {}
local wrong_buf = 0
local function listen(who)
  saw[who] = {}
  vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufNewFile', 'FileType', 'BufWinEnter', 'BufEnter' }, {
    group = vim.api.nvim_create_augroup(who, {}),
    callback = function(ev)
      if ev.buf ~= vim.api.nvim_get_current_buf() then
        wrong_buf = wrong_buf + 1
      end
      table.insert(saw[who], ev.event .. ' ' .. vim.fs.basename(vim.api.nvim_buf_get_name(ev.buf)))
    end,
  })
end
local function plugin(name, fields)
  return vim.tbl_extend('force', {
    src = H.src('gamma'),
    name = name,
    config = function()
      listen(name)
    end,
  }, fields or {})
end

vim.api.nvim_create_autocmd('VimEnter', {
  callback = function()
    vim.cmd('filetype on')
    vim.cmd.edit()
    local hidden = vim.fn.bufadd(path('hidden.lua'))
    vim.fn.bufload(hidden)
    -- Neovim 0.12 detects no filetype for a buffer loaded from a callback.
    vim.bo[hidden].filetype = 'lua'
    vim.fn.bufload(vim.fn.bufadd(path('new.lua')))
    listen('early')
  end,
})

cinch.setup({
  confirm = false,
  -- No window: it would have the focus, and the file its BufEnter only once you return.
  features = {},
  specs = {
    {
      plugin('plain'),
      plugin('replayed', { replay = true }),
      plugin('needs', { deps = { 'needed' }, replay = false }),
      plugin('needed', { replay = true }),
      plugin('triggered', { event = 'User Never', replay = true }),
      plugin('fails', {
        replay = true,
        config = function()
          listen('fails')
          error('boom')
        end,
      }),
    },
  },
})
cinch.later(function()
  listen('plain function')
end)
cinch.later(function()
  listen('replayed function')
end, { replay = true })
cinch.later(function()
  listen('failing function')
  error('bang')
end, { replay = true })

local all = {
  'BufReadPost open.lua',
  'FileType open.lua',
  'BufWinEnter open.lua',
  'BufEnter open.lua',
  'BufReadPost hidden.lua',
  'FileType hidden.lua',
  'BufNewFile new.lua',
}

H.after_startup(function()
  H.wait(function()
    return saw['failing function'] ~= nil
  end, 'the later queue')
  for _, who in ipairs({ 'replayed', 'needed', 'replayed function' }) do
    H.eq(saw[who], all, who .. ' catches up on every open file')
  end
  for _, who in ipairs({ 'early', 'plain', 'needs', 'plain function', 'fails', 'failing function' }) do
    H.eq(saw[who], {}, who .. ' has nothing replayed')
  end
  H.eq(wrong_buf, 0, 'each autocmd runs in its own file')
  H.eq(H.noted('later function at later_replay.lua:%d+ failed'), true, 'an error names the function you wrote')
  H.eq(H.noted('triggered` sets `replay`'), true, 'a plugin with a trigger is told it has no effect')

  vim.cmd.edit(path('next.lua'))
  H.eq(#saw.early > 0, true, 'a file opened after that fires as usual')
end)
