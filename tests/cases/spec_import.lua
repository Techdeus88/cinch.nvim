-- setup({ specs = { import = ... } }): roots named the lazy.nvim way, on the list or as
-- an item of it, read like any other root. And the old `spec` name is ignored, out loud.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local spec = require('cinch.spec')

H.write('lua/plugins/a.lua', { "return { 'owner/a' }" })
H.write('lua/lang/b.lua', { "return { 'owner/b' }" })
H.write('lua/extra/c.lua', { "return { 'owner/c' }" })

---@param roots any
---@return string[]
local function srcs(roots)
  return vim.tbl_map(function(e)
    return e.spec[1]
  end, spec.collect(roots, { file = 'init.lua' }))
end

H.eq(srcs({ import = 'plugins' }), { 'owner/a' }, 'import takes one module path')
H.eq(srcs({ import = { 'plugins', 'lang' } }), { 'owner/a', 'owner/b' }, 'or a list of them')
H.eq(
  srcs({ import = 'plugins', 'extra', { import = 'lang' }, { 'owner/inline' } }),
  { 'owner/a', 'owner/c', 'owner/b', 'owner/inline' },
  'the list import first, then items in order: roots, item imports, inline specs'
)
H.eq(srcs({ { 'owner/x', import = 'lang' } }), { 'owner/x' }, 'a spec with an import field stays a spec')
H.eq(srcs({ import = 5 }), {}, 'a wrong import reads nothing')
H.eq(H.noted('`import` takes a module path or a list of them, got number'), true, 'and says so')

H.write('lua/plugins/a.lua', { ("return { { '%s', load = 'now' } }"):format(H.src('alpha.nvim')) })
---@diagnostic disable-next-line: missing-fields
require('cinch').setup({ confirm = false, spec = { 'nothing' }, specs = { import = { 'plugins' } } })

H.after_startup(function()
  H.eq(H.plugin('alpha.nvim').state, 'loaded', 'setup() reads what specs imports')
  H.eq(H.noted('setup%(%): `spec` is now `specs`; `spec` is ignored'), true, 'and warns about the old name')
end)
