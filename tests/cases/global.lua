-- phases: 2
-- setup() sets the global `Cinch` to the API, before any spec, so a plugin's config can
-- use it, and :Cinch still opens the window. Phase 2: a `Cinch` someone else set first
-- stays theirs, and :Cinch is just as before.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')

if H.phase == 2 then
  _G.Cinch = { mine = true }
end
require('cinch').setup({
  confirm = false,
  specs = {
    {
      {
        H.src('alpha.nvim'),
        load = 'now',
        config = function()
          vim.g.cinch_in_config = _G.Cinch == require('cinch')
        end,
      },
    },
  },
})

H.after_startup(function()
  if H.phase == 1 then
    H.eq(_G.Cinch, require('cinch'), 'Cinch is the API')
    H.eq(vim.g.cinch_in_config, true, 'there already when a plugin config runs')
    H.eq(type(_G.Cinch.stats()), 'table', 'and works: Cinch.stats()')
  else
    H.eq(_G.Cinch, { mine = true }, 'a Cinch set first stays as it was')
  end
  vim.cmd('Cinch')
  H.eq(require('cinch.features.ui').is_open(), true, ':Cinch still opens the window')
end)
