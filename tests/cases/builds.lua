-- phases: 2
-- pack.lua builds: shell, function, async function and :Cmd builds; a load waits for a
-- running build without blocking; a build cut off by quitting runs again on the next start,
-- once Neovim is up, and a failed one does not; a build that holds Neovim says so.
local H = dofile(vim.env.CINCH_ROOT .. '/tests/helpers.lua')
local events = require('cinch.events')
-- Shell builds run with sh on Unix, whatever 'shell' is.
if vim.fn.has('win32') == 0 then
  vim.o.shell = '/no/such/shell'
end
-- The function build hides the plugin from vim.loader's cache too.
vim.loader.enable()

-- Nothing about a build reaches the command line: its row shows it.
local echoed = {}
local echo = vim.api.nvim_echo
---@diagnostic disable-next-line: duplicate-set-field
vim.api.nvim_echo = function(chunks, history, opts)
  for _, c in ipairs(chunks) do
    echoed[#echoed + 1] = c[1]
  end
  return echo(chunks, history, opts)
end

local built = {}
events.on('Build', function(d)
  built[#built + 1] = d.plugin.name .. (d.ok and '' or ' failed')
end)
events.on('Load', function(d)
  if d.plugin.name == 'delta.nvim' then
    vim.g.made_at_load = vim.uv.fs_stat(d.plugin.path .. '/made') ~= nil
  elseif d.plugin.name == 'beta.nvim' then
    vim.g.async_at_load = vim.g.async_done
  end
end)

require('cinch').setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim'), build = 'echo shell-out && touch built.txt' },
      {
        H.src('builder'),
        module = false,
        cmd = 'BuilderGo',
        build = function()
          vim.g.builder_saw = require('builder') ~= nil
          require('builder').make()
        end,
      },
      {
        H.src('beta.nvim'),
        build = function(_, done)
          vim.defer_fn(function()
            vim.g.async_done = true
            done(true)
          end, 100)
        end,
      },
      -- Its plugin/ file defines the command: the build needs nothing more, so the plugin
      -- waits for its own trigger.
      {
        H.src('cmdy'),
        cmd = 'CmdyGo',
        build = ':CmdyBuild',
        config = function()
          vim.g.cmdy_config = true
        end,
      },
      -- Its config defines the command: the build loads it first.
      {
        H.src('opy'),
        cmd = 'OpyGo',
        build = ':OpyBuild',
        config = function()
          vim.api.nvim_create_user_command('OpyBuild', function()
            vim.g.opy_built = true
          end, {})
        end,
      },
      -- The command is its own trigger too: cinch's stub stands in for it until it loads.
      {
        H.src('argy'),
        cmd = 'ArgySetup',
        build = ':ArgySetup',
        config = function()
          vim.api.nvim_create_user_command('ArgySetup', function()
            vim.g.argy_built = true
          end, {})
        end,
      },
      {
        H.src('delta.nvim'),
        cmd = 'DeltaGo',
        -- Colored, then a progress counter on one line, the way build tools print.
        build = [[printf '\033[32mstep one\033[0m\n' && sleep 0.5 && printf '50%%\r100%%\n' && touch made]],
      },
      { H.src('gamma'), build = 'exit 3' },
      {
        H.src('floaty'),
        cmd = 'FloatyGo',
        -- No `done`, so it holds Neovim while it runs: once the test says so.
        build = function()
          if vim.g.hold then
            vim.uv.sleep(1100)
          end
        end,
      },
    },
  },
})

-- Still in init.lua: the build cut off last time waits for Neovim to be up.
local alpha_waits = H.phase == 2
  and H.plugin('alpha.nvim').activity == 'building'
  and not H.plugin('alpha.nvim').build_log

H.after_startup(function()
  local gamma = H.plugin('gamma')
  if H.phase == 2 then
    H.eq(alpha_waits, true, 'the build cut off by quitting waits until Neovim is up')
    H.wait(function()
      return #built > 0
    end, 'it to run again')
    vim.wait(100)
    H.eq(built, { 'alpha.nvim' }, 'then runs; the one that failed does not')
    H.eq(vim.uv.fs_stat(H.plugin('alpha.nvim').path .. '/.git/cinch-build'), nil, 'and it is unmarked')
    return
  end

  local delta = H.plugin('delta.nvim')
  H.eq(delta.activity, 'building', 'delta is still building')
  H.wait(function()
    return #(delta.build_log or {}) > 0
  end, 'its first line of output')
  H.eq(delta.build_log, { 'step one' }, 'its output streams in as it runs, without colors')
  require('cinch').build({ 'delta.nvim' })
  H.eq(delta.build_log, { 'step one' }, 'building it again while it builds does nothing')
  local plugins = require('cinch.features.ui.plugins')
  local ctx = { folded = {}, tick = 0, spec_lines = {} }
  local row = vim.iter(plugins.list(120, ctx).lines):find(function(l) ---@param l string
    return l:find(' delta%.nvim ') ~= nil
  end)
  H.eq(vim.endswith(row, 'step one'), true, 'the row shows the newest line')
  H.eq(row:find('^   %S') ~= nil, true, 'two cells in, under the working title')
  local lines = plugins.list(120, ctx).lines
  local title = vim.iter(ipairs(lines)):find(function(_, l) ---@param l string
    return l:find('^ ▾ Working') ~= nil
  end)
  local after = title + 1
  while lines[after]:find('^   %S') do
    after = after + 1
  end
  H.eq(lines[after], '', 'and a blank row parts working from the rest')
  H.eq(require('cinch').load('delta.nvim'), nil, 'load returns at once')
  H.eq(delta.state, 'pending', 'and waits for the build')
  H.wait(function()
    return delta.state == 'loaded'
  end, 'delta to load after its build')
  H.eq(vim.g.made_at_load, true, 'the build had finished when it loaded')
  local settled = vim.iter(plugins.list(120, ctx).lines):find(function(l) ---@param l string
    return l:find(' delta%.nvim ') ~= nil
  end)
  H.eq(settled:find('^ %S') ~= nil, true, 'done, it is back in the list without the indent')
  H.eq(delta.build_log, { 'step one', '50%', '100%' }, 'a carriage return ends a line too')
  local pane = table.concat(plugins.pane('delta.nvim', 80, ctx).lines, '\n')
  H.eq(pane:find('Output +step one\n +50%%\n +100%%') ~= nil, true, 'the pane keeps the last build output')
  local waited = vim.tbl_filter(function(l)
    return l.msg == 'manual: delta.nvim waits for its build'
  end, require('cinch.features.messages').log)
  H.eq(#waited, 1, 'the wait is in the log')

  local alpha = H.plugin('alpha.nvim')
  H.wait(function()
    return vim.uv.fs_stat(alpha.path .. '/built.txt') ~= nil and alpha.activity == nil
  end, 'the shell build')
  H.eq(vim.uv.fs_stat(alpha.path .. '/.git/cinch-build'), nil, 'a build that worked is unmarked')
  local build_node
  for _, g in ipairs(require('cinch.features.stats').profile()) do
    for _, n in ipairs(g.name == 'builds and vim.pack' and g.children or {}) do
      build_node = build_node or (n.name == 'build alpha.nvim' and n)
    end
  end
  H.eq(build_node and build_node.kind, 'build', 'the build is in Profile, with builds and vim.pack')

  local builder = H.plugin('builder')
  H.eq({ vim.g.builder_saw, vim.g.builder_made }, { true, true }, 'a function build can require the plugin')
  H.eq(builder.state, 'pending', 'without loading it')
  H.eq(vim.g.builder_plugin, nil, 'its plugin/ did not run')
  H.eq(package.loaded['builder'], nil, 'and its modules are forgotten')
  H.eq(pcall(require, 'builder'), false, 'and vim.loader does not find them either')

  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded'
  end, 'beta')
  H.eq(vim.g.async_at_load, true, 'a later plugin waits for its async build')

  H.wait(function()
    return vim.g.cmdy_built == true
  end, 'the :Cmd build')
  local cmdy = H.plugin('cmdy')
  H.eq(
    { cmdy.state, vim.g.cmdy_config },
    { 'pending', nil },
    'a :Cmd build its plugin/ files define leaves the plugin to its trigger, config not run'
  )
  -- The fixture has no :CmdyGo of its own, so the replay after the load fails.
  pcall(vim.cmd --[[@as function]], 'CmdyGo')
  H.eq({ cmdy.state, cmdy.reason, vim.g.cmdy_config }, { 'loaded', 'cmd CmdyGo', true }, 'which then loads it as usual')
  H.wait(function()
    return vim.g.opy_built == true and vim.g.argy_built == true
  end, 'the :Cmd builds whose config defines the command')
  H.eq(
    { H.plugin('opy').reason, H.plugin('argy').reason },
    { 'build', 'build' },
    'a command only its config defines loads the plugin first, even behind a stub of that name'
  )

  H.wait(function()
    return vim.tbl_contains(built, 'gamma failed')
  end, 'gamma build')
  H.eq(H.noted('build of `gamma` failed'), true, 'a failed build is reported')
  H.eq(vim.uv.fs_stat(gamma.path .. '/.git/cinch-build'), nil, 'and is unmarked: it waits for b, not the next start')
  H.eq(#vim.tbl_filter(function(b)
    return vim.startswith(b, 'delta.nvim')
  end, built), 1, 'delta built once')

  local ui = require('cinch.features.ui')
  H.wait(ui.is_open, 'the failed build to open the window')
  local function row_of(name)
    return vim.iter(plugins.list(120, ctx).lines):find(function(l) ---@param l string
      return l:find(' ' .. vim.pesc(name) .. ' ') ~= nil
    end) or ''
  end
  H.eq(
    row_of('gamma'):find('build failed: exit 3', 1, true) ~= nil,
    true,
    'its row says the build failed: ' .. row_of('gamma')
  )
  vim.g.hold = true
  require('cinch').build({ 'floaty' })
  H.eq(
    H.noted('^build held Neovim 1%.%ds; function%(p, done%) runs it in the background$'),
    true,
    'a build with no done that held Neovim says so'
  )
  vim.wait(50)
  H.eq(row_of('floaty'):find('build held Neovim', 1, true) ~= nil, true, 'on its row too')

  require('cinch').build({ 'alpha.nvim' })
  H.wait(function()
    return row_of('alpha.nvim'):find('built in %d') ~= nil
  end, 'the row to say how long the build took')
  H.eq(row_of('gamma'):find('build failed', 1, true) ~= nil, true, 'a failure stays on its row')
  H.wait(function()
    return row_of('alpha.nvim'):find('built in', 1, true) == nil
  end, 'a build that worked to leave the row', 6000)

  local said = table.concat(echoed, '\n')
  -- Whole words: install progress may name the `builder` plugin.
  H.eq({ said:find('%f[%a]build%f[%A]'), said:find('%f[%a]built%f[%A]') }, {}, 'no build reached the command line')

  ui.close()
  events.report('a note for later')
  vim.wait(50)
  H.eq({ ui.is_open(), said == table.concat(echoed, '\n') }, { false, true }, 'information waits, silently')
  ui.open()
  H.eq(H.footer():find('a note for later', 1, true) ~= nil, true, 'in the footer of the next open')

  -- As if Neovim quit while alpha built: the next start builds it again.
  local f = assert(io.open(H.plugin('alpha.nvim').path .. '/.git/cinch-build', 'w'))
  f:close()
end)
