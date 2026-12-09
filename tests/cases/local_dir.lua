-- `dir` and `dev` plugins load from a folder of yours, which vim.pack never gets: now,
-- later on a trigger with plugin/, after/ and ftdetect/, and by require().
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local cinch, pack = require('cinch'), require('cinch.pack')

local function path(name)
  return vim.fs.joinpath(H.home, 'projects', name)
end
H.write(path('mine/plugin/mine.lua'), { 'vim.g.mine = (vim.g.mine or 0) + 1' })
H.write(path('mine/lua/mine.lua'), { 'return { setup = function(o) vim.g.mine_opts = o end }' })
H.write(path('lazy/plugin/lazy.lua'), { 'vim.g.lazy_plugin = (vim.g.lazy_plugin or 0) + 1' })
H.write(path('lazy/after/plugin/lazy.lua'), { 'vim.g.lazy_after = (vim.g.lazy_after or 0) + 1' })
H.write(path('lazy/ftdetect/lz.lua'), { "vim.filetype.add({ extension = { lz = 'lazyft' } })" })
H.write(path('owned/lua/owned.lua'), { 'return {}' })

cinch.setup({
  confirm = false,
  dev = vim.fs.joinpath(H.home, 'projects'),
  specs = {
    {
      { dir = path('mine/'), load = 'now', opts = { a = 1 } },
      { dir = path('lazy'), cmd = 'LazyGo' },
      { 'someone/owned', dev = true },
      { dir = path('nothing') },
    },
  },
})

H.after_startup(function()
  H.eq(H.plugin('mine').state, 'loaded', 'loaded at startup')
  H.eq({ vim.g.mine, vim.g.mine_opts }, { 1, { a = 1 } }, 'plugin/ once, and set up')
  H.eq(H.plugin('owned').path, vim.fs.normalize(path('owned')), '`dev` looks under setup()`s `dev`')
  H.eq(require('owned'), {}, 'require() loads it')
  H.eq(H.plugin('nothing').state, 'failed', 'a folder that is not there')

  H.eq(vim.g.lazy_plugin, nil, 'waits for its trigger')
  cinch.load('lazy')
  H.eq({ vim.g.lazy_plugin, vim.g.lazy_after }, { 1, 1 }, 'plugin/ and after/plugin/ once')
  H.eq(vim.filetype.match({ filename = 'a.lz' }), 'lazyft', 'ftdetect/')

  for _, name in ipairs({ 'mine', 'lazy', 'owned' }) do
    H.eq(vim.uv.fs_stat(vim.fs.joinpath(pack.dir, name)), nil, name .. ': nothing installed')
    H.eq(pack.locked()[name], nil, name .. ': not in the lockfile')
  end
  cinch.del('mine', { force = true })
  H.eq(vim.uv.fs_stat(path('mine/lua/mine.lua')) ~= nil, true, 'your folder is never deleted')
end)
