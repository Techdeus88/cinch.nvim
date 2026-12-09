# cinch.nvim

A plugin manager for Neovim, built on `vim.pack`.

<!-- TODO: replace with a screenshot or short recording of the cinch window. -->
_Screenshot coming soon._

`vim.pack` owns the disk: installing, the lockfile, updating and deleting. cinch owns the session. It decides when each plugin loads, runs builds, measures what everything costs, and shows it all in one window. Every spec is a `vim.pack.Spec`, so anything you write for cinch also works with `vim.pack.add`.

- **Four ways to load.** `now` loads during startup. `later` loads once the UI is up, a few plugins per tick. `now_if_args` is `now` when Neovim starts with a file and `later` when it doesn't. `trigger` loads on an event, a filetype, a command or a key.
- **A first start you can watch.** On a new machine, cinch waits until the UI is up, opens its window, and installs everything in one parallel batch while each plugin's row goes from cloning to installed. Your colorscheme applies the moment its plugin lands.
- **Builds in the background.** A shell build, and a function build that takes `done`, runs in the background. A plugin whose build is still running loads when the build ends, and a key or command that fired meanwhile is replayed after.
- **Your messages.** cinch shows `vim.pack`'s progress and errors as its own, in its window and never on the command line, without Lua stack noise, and logs every step it takes: each install, build, load and trigger.
- **Stats.** Startup time measured from when the process began, each phase of cinch's startup, every plugin's load time, and a history across sessions.
- **Update checks** fetch in the background and list each plugin's new commits. You apply them from the window.

## Requirements

- Neovim 0.12 or newer.
- `git` on your `PATH`.

## Install

Put this at the top of your `init.lua`:

```lua
vim.loader.enable()

local path = vim.fn.stdpath('data') .. '/site/pack/core/opt/cinch.nvim'
if not vim.uv.fs_stat(path) then
  local out = vim.fn.system({ 'git', 'clone', '--filter=blob:none', 'https://github.com/Techdeus88/cinch.nvim', path })
  if vim.v.shell_error ~= 0 then
    vim.api.nvim_echo({ { 'Failed to clone cinch.nvim:\n', 'ErrorMsg' }, { out } }, true, {})
    return
  end
end
vim.cmd.packadd('cinch.nvim')

require('cinch').setup({ confirm = false })
```

cinch is cloned with `git` rather than installed with `vim.pack.add` for one reason. The first `vim.pack.add` of a session reads your lockfile and installs every plugin it lists that is missing on disk. That call should be cinch's, so the install carries your `confirm` setting and cinch shows its progress.

cinch keeps itself up to date without telling you. Living in `vim.pack`'s folder, where the clone above puts it, it hands itself to `vim.pack` along with your plugins, from that folder's `origin` remote, so your lockfile tracks it. It isn't one of your plugins: no list, count, load order or stat includes it. Each full update check also fetches it in the background, then moves it to what came, with nothing shown and nothing asked. The new code runs after a restart. To update it now instead, run `:Cinch update cinch`: the footer asks `Update cinch Yes (y) or No (n)`, unless you add `!` or have `confirm = false`, then says `cinch updated to a1b2c3d · restart to use it`, or `cinch is up to date`. Its extensions come along. It never deletes itself, and `:Cinch update` with no names and `:Cinch clean` leave it out. It follows releases, the newest `1.x` tag, and never moves back to an older one, so a checkout ahead of it waits for the next release. To stay on a tag or follow a branch, give `self` the pin a spec takes: `self = { tag = 'v1.0.0' }` or `{ branch = 'main' }`. Listing it in your specs changes only its pin, and only when `self` gives none. `self = false` in setup turns this off, and a checkout anywhere else, such as one you develop in, is left alone.

## Specs

By default cinch reads every file under `lua/plugins/` in your config folder, in subfolders too, in alphabetical order. A file returns one spec or a list of them. A module path like `'plugins'` is looked up in your config's `lua/` folder only, not on the runtimepath, so a plugin that ships a `lua/plugins/` of its own for lazy.nvim isn't read as your specs. For specs elsewhere, give a folder path.

To read more roots, list them under `import`, as in lazy.nvim: `specs = { import = { 'plugins', 'lang' } }`. An `{ import = 'lang' }` can also sit in the list beside other roots and inline specs. Imported roots are read first.

```lua
-- lua/plugins/editor.lua
return {
  { 'folke/tokyonight.nvim', load = 'now', config = function() vim.cmd.colorscheme('tokyonight') end },
  { 'nvim-telescope/telescope.nvim', cmd = 'Telescope', deps = { 'nvim-lua/plenary.nvim' }, opts = {} },
  { 'lewis6991/gitsigns.nvim', event = 'BufReadPre', opts = {} },
  { 'folke/which-key.nvim', opts = {} },
}
```

`owner/repo` expands to a GitHub URL. Any other `src` goes to `vim.pack` as it is.

cinch fields can sit at the top level, as above, or inside `data`, the way `vim.pack.Spec` holds extra fields. cinch moves top-level fields into `data` before anything else reads the spec, and when both places set a field, `data` wins. `vim.pack.add` receives `src`, `name`, `version` and a copy of `data`, so `vim.pack.get()` and the `PackChanged` events show your cinch fields. The copy is made so Neovim can pass it through autocmd event data: a table with both list items and named fields, like a lazy-style key `{ 'gx', fn, desc = '…' }`, keeps its list items under `"1"`, `"2"` and so on, and anything that can't cross, such as a cycle or a timer, becomes text. cinch itself reads your spec as you wrote it.

### Fields

| Field | What it does |
| --- | --- |
| `[1]` or `src` | Where the plugin comes from |
| `name` | The plugin's name. Defaults to the last part of `src`, the same way `vim.pack` names it |
| `version` | A branch, tag, commit, or `vim.version.range()`. A string range like `'^1.2'`, `'*'` or `'>=1.0.0'` becomes `vim.version.range()`, since `vim.pack` would read it as a branch or tag name. `'1.x'` can be a branch too, so cinch leaves it as written and warns: write `vim.version.range('1.x')` or `branch = '1.x'`. `false` is no version |
| `commit`, `tag`, `branch` | Become `version`. When more than one is set, `commit` beats `tag`, which beats `version`, which beats `branch`, and the losers are named in a warning |
| `load` | `'now'`, `'later'`, `'now_if_args'` or `'trigger'`. See below |
| `lazy` | lazy.nvim's field. `false` is `load = 'now'` and `true` is `load = 'trigger'`. A `load` on the same spec wins |
| `event` | `'BufReadPost'`, or `'User MyEvent'` for an event with a pattern. A string or a list |
| `ft` | A filetype or a list of them |
| `cmd` | A command or a list of them |
| `keys` | `'<leader>f'`, or `{ '<leader>f', rhs, mode = 'n', desc = '...' }` for a mapping the spec defines, or a list of either. `ft = 'lua'` or a list of filetypes maps the key only in buffers of those filetypes, as in lazy.nvim, both before and after the plugin loads. A plugin that loads another way, with `load = 'now'` say, still gets the mappings the spec defines |
| `deps` | Plugins that load before this one. `'owner/repo'` or a table is a spec. A bare name like `'plenary.nvim'` refers to a spec declared elsewhere. `dependencies` works too |
| `enabled` | `false`, or a function returning `false`, turns the plugin off: it is not installed and never loads. A function that raises leaves the plugin on, with a warning |
| `cond` | `false`, or a function returning `false`, turns the plugin off for this session only, as in lazy.nvim: it still installs, asked about like any missing plugin, and stays on disk with its dependencies, but never loads. Use it for plugins you only want in some places, such as `cond = not vim.g.vscode`. `:Cinch enable {names}` turns it on anyway, until you quit. A function that raises leaves the plugin on, with a warning |
| `init` | `function(plugin)`, run at every startup before the plugin loads |
| `build` | Runs after an install or an update. A shell command runs in the background from the plugin's folder, with `sh -c` on Unix whatever your `'shell'` is. `':Cmd'` runs an Ex command with the plugin on the runtimepath and its `plugin/` files sourced, which define most commands; its `config` still waits for its trigger. `function(plugin)` runs with the plugin on the runtimepath but not loaded, and keys wait while it runs: one that holds Neovim over a second says so. `function(plugin, done)` runs in the background and finishes when it calls `done(ok, msg)`, or fails after `build_timeout` |
| `opts` | A table, or `function(plugin, opts)` that returns one or fills in the table it is given |
| `main` | The module whose `setup()` gets `opts`. cinch guesses it from the plugin's name, or takes the only module in its `lua/` folder |
| `config` | `function(plugin, opts)`, run after the plugin loads, in place of `require(main).setup(opts)`. `config = true` calls `setup()` with no opts |
| `after` | `function(plugin)`, run after `config` |
| `replay` | `true` on a `later` plugin: the autocmds it adds also run for files already open. See [Files already open](#files-already-open) |
| `module` | `false` keeps `require()` of this plugin's modules from loading it |
| `dir` | A local folder to load the plugin from, as in `{ dir = '~/code/mine.nvim' }`. See [Local plugins](#local-plugins) |
| `dev` | `true`: `dir` is the folder named like the plugin under setup's `dev`, `~/projects` by default |

Specs with the same `name` merge into one before the plugin loads, in the order cinch reads them, so you can declare a plugin in one file and adjust it in another. It works like `vim.tbl_deep_extend('force', ...)`: `opts` and other nested tables merge key by key, and when two specs set the same field the later one wins. A list counts as one value, so a later `keys`, `cmd`, `event` or `ft` replaces the earlier list. `deps` is the exception: every spec's dependencies are kept, because a dependency dropped from the list and with no trigger of its own would never load. `opts` functions are the exception. Tables and functions that take no `opts` argument build the base, in the order cinch reads them. Then functions that take `opts`, like `function(_, opts)`, run in order over that base, whichever file they are in. So `{ opts = function(_, opts) opts.b = 2 end }` in one file and `{ opts = { a = 1 } }` in a file read later give `{ a = 1, b = 2 }`, and a value such a function sets beats the same key from any table. A table a function returns merges in like any other, so nothing is dropped. To remove a key, a function sets it to `nil` on `opts` and returns nothing or that same `opts`. To add to a list, use a function that takes `opts`, since a later list replaces the earlier one.

Files under a folder are read in sorted order. A later `add()` merges too, while the plugin is still waiting to load, and its triggers and `load` change to match. Once the plugin has started loading, a new spec warns and applies on restart. A plain `deps = { 'owner/repo' }` only names the dependency and changes nothing in its spec.

A spec nested in another plugin's `deps` applies over the dependency's own spec, whichever file cinch reads first, and wins any conflict with it. Other top-level specs still apply in the order cinch reads them.

A field cinch does not know gets a warning naming the spec file, and is ignored.

The `plugin` table your hooks receive has `name`, `src`, `version`, `load`, `path` and `rev`, the commit that is checked out.

### When a plugin loads

When `load` is not set:

| The spec has | It loads |
| --- | --- |
| A trigger: `event`, `ft`, `cmd`, `keys`, or a custom one | `trigger`: when one of them fires |
| Nothing, and it is only ever named as another plugin's dependency | `trigger`, with no triggers of its own: when the plugin that needs it loads |
| Anything else | `later` |

`event = 'VeryLazy'` from lazy.nvim means `later`. Beside other events, as in `event = { 'VeryLazy', 'BufReadPre' }`, the plugin loads on whichever comes first: one of those events, or its turn in the `later` queue.

An explicit `load` always wins. `load = 'now'` with a `cmd` loads at startup, and cinch warns that the `cmd` is ignored.

Whatever `load` says, `require()` of a plugin's module loads a plugin that has not loaded yet. Its dependencies, `config` and events run as they do for any load, and the reason, such as `require telescope.builtin`, shows in the log and the window. `module = false` turns this off in `setup()` or on one spec.

`now` plugins load while `init.lua` runs, in the order you declared them, dependencies first. On a first start they load right after the install instead (see below). Neovim then sources their `plugin/` files in its normal startup pass, so a `now` plugin's `config` runs before its own `plugin/` files. A plugin whose `config` needs something its `plugin/` file defines should use `later`.

### The first start

When plugins are missing, cinch doesn't install them while `init.lua` runs, because there's no screen to show the install on yet. It waits for `UIEnter`, opens its window, and installs then. Exactly what waits depends on why plugins are missing:

| Situation | What happens |
| --- | --- |
| Nothing missing | A normal start. Nothing waits |
| A new spec, or one whose `src` doesn't exist | Plugins already on disk start during `init.lua` as usual. Only the missing ones wait for the UI |
| Your lockfile lists plugins that aren't on disk, as on a new machine with your dotfiles | Everything waits. `vim.pack`'s first call would install those during `init.lua` anyway |
| No UI coming: headless, silent Ex mode (`-es`), a `-l` script, or `defer = false` | Installs during `init.lua`, as `vim.pack` does |

While the batch installs, the keys you press are held until it's done: `vim.pack.add` waits for git, and so does Neovim's input.

### Local plugins

A plugin with `dir` or `dev = true` loads from your folder as it is. `vim.pack` never gets it, so it is not installed, updated, checked, deleted or written to the lockfile. Everything else works: triggers, `require()`, `opts`, `config` and `deps`. Its `build` runs only when you ask, with `b` or `:Cinch build`. cinch writes no help tags for it.

## Coming from lazy.nvim

Your spec files work as they are. cinch reads `lua/plugins/` the way lazy.nvim does, and these mean the same thing: `dependencies`, `event` with `VeryLazy`, `ft`, `cmd`, `keys`, `init`, `opts`, `main`, `config`, `build`, `enabled`, `cond`, `commit`, `tag`, `branch`, `version`, `dir` and `dev = true`.

| lazy.nvim | In cinch |
| --- | --- |
| `lazy = false` | `load = 'now'` |
| `lazy = true` | `load = 'trigger'`: it loads on a trigger, a `require()`, or with a plugin that depends on it |
| `version = '^1.2'`, `'*'` | `vim.version.range()` of the same string |
| `version = false` | No version: the default branch |
| `lazy-lock.json` | A plugin that is not installed yet installs at the commit it records |

cinch reads `lazy-lock.json` from your config folder, and only before the first `vim.pack` call of a session. Each plugin your specs list that is neither on disk nor in `vim.pack`'s lockfile gets its commit written there, and `vim.pack` installs from it. So the first start after you switch gives you the commits you had, and from then on `nvim-pack-lock.json` is the only lockfile: delete `lazy-lock.json` whenever you like.

A plugin with no trigger and no `lazy` loads `later`, where lazy.nvim loads it during startup. `import`, `optional`, `opts_extend`, `specs`, `priority` and a `dev` setup table are not supported, and each gets the unknown-field warning. Nor are luarocks dependencies: a plugin's rockspec is not read.

## Setup

```lua
require('cinch').setup({
  specs = { 'plugins' },         -- module paths, folders, specs, or { import = { 'plugins' } }; default lua/plugins/
  confirm = true,                -- ask before installing or updating: on the rows in the window, or with vim.pack's prompt during init.lua. Deleting always asks
  budget = 5,                    -- ms of `later` loading per event-loop tick
  defer = true,                  -- install missing plugins once the UI is up
  build_timeout = 300,           -- seconds an async function build may take before it fails
  disable_runtime = {},          -- Neovim's own plugins not to load: { 'netrwPlugin', 'gzip', 'tutor' }
  module = true,                 -- require() of a plugin's module loads the plugin
  cmd_prefix = 'Cinch',          -- the name of the user command: 'Pack' gives :Pack update
  self = true,                   -- keep cinch itself on its newest release, in silence; a table pins it: { tag = 'v1.0.0' }
  dev = '~/projects',            -- where `dev = true` plugins live
  features = { 'messages', 'stats', 'updates', 'ui' },
  extensions = {},               -- extensions to load before any spec is read, each with its options

  -- each feature's options, under its name
  messages = { level = vim.log.levels.INFO, progress = true, history = 1000 },
  stats = { zero = 'process', persist = true, history = 50, profile = true }, -- zero: 'init' counts startup from `vim.g.start` (set `vim.g.start = vim.uv.hrtime()` on the first line of init.lua) instead of the OS process start; profile: time phases, loads, their steps and sourced files for the Profile view; 'functions' also times every Lua function
  updates = { fresh = 86400, every = 86400 }, -- seconds before opening the window checks again; a background check every `every` seconds (false: none)
  ui = {
    size = 0.75,                 -- share of the editor
    tall = 0.95,                 -- share of the editor's height after `-`
    start_tall = false,          -- open at the tall height; `-` still switches
    split = 0.7,                 -- the list's share of the width beside the pane; 0.5 after `=`
    start_even = false,          -- open with the list and the pane 50/50; `=` still switches
    side_by_side = 130,          -- window width from which the pane sits beside the list, not under it
    border = nil,                -- default: your 'winborder', or rounded
    open_on_install = true,      -- open the window when plugins install
    colorscheme = nil,           -- e.g. 'tokyonight': applied as soon as its plugin is on disk
    backdrop = 60,               -- how much the editor shows through the dark backdrop, 0-100; false for none
    rounded = true,              -- rounded ends on chips and pills, drawn with Nerd Font glyphs
    icons = {},                  -- your own for any of: now, later, event, ft, cmd, keys, dep, trigger, off
    show = nil,                  -- 'numbers': a number beside each row of the list; `#` still switches
  },
})
```

`require('cinch').add(specs)` takes the same list `vim.pack.add` does, with cinch fields allowed, and works without `setup()`.

### Your own code on the same schedule

`now`, `later` and `now_if_args` also take a function, for config that isn't a plugin spec: options, keymaps, autocmds.

```lua
local cinch = require('cinch')

cinch.now(function() vim.o.number = true end)
cinch.later(function() require('my.keymaps') end)
cinch.now_if_args(function() vim.cmd.colorscheme('tokyonight') end)
```

- `now(fn)` runs at once. Called before `setup()`, it runs right after the `now` plugins load, so it can `require()` them. On a first start, when every plugin waits for the UI, it waits too.
- `later(fn)` joins the `later` queue once the UI is up, in turn with `later` plugins, in the order you call it.
- `now_if_args(fn)` is `now` when Neovim starts with a file argument and `later` when it doesn't.

An error in one of these functions is reported with the file and line where you defined it, and the others still run. Each one that runs is in the log.

### Files already open

A `later` plugin or function starts after the file you opened has had its events, so an autocmd it adds on `BufReadPost` first runs for the next file. Many plugins look for open files themselves. For one that doesn't, set `replay`:

```lua
{ 'owner/plugin', replay = true }

cinch.later(function() require('my.linters') end, { replay = true })
```

Once it has loaded, each open file's `BufReadPre`, `BufReadPost` or `BufNewFile`, `FileType`, `BufWinEnter`, `BufEnter` and `LspAttach` run for the autocmds it added, and for no others. A plugin that already handles open files would do its work twice, so leave `replay` off there. A plugin with an `event` or `ft` trigger has that event replayed anyway.

### Timing your own functions

`cinch.time(name, fn)` returns `fn` wrapped so every call is timed. Arguments, results and errors pass through unchanged, so it can replace the function it wraps, a method included:

```lua
local builtin = require('telescope.builtin')
builtin.find_files = cinch.time('find_files', builtin.find_files)
```

The Profile view lists each name under **timed**: how long all its calls took together, how many there were, the slowest one, and whether any raised. Each call also fires the `Time` event with its `start` and `ms`, for timings of your own. Calls made before `setup()`, or with the stats feature off, are not timed. The wrapper only times until `fn` returns, so work it hands to a callback or a job is not counted.

## Commands

These use the default name. `cmd_prefix` in `setup()` renames the command, so `cmd_prefix = 'Pack'` gives `:Pack`, `:Pack update` and the rest, and cinch's messages use the new name. `:Cinch` then no longer exists. The name must start with a capital and have only letters and digits, and it can't be a command that already exists. Otherwise cinch warns and keeps `:Cinch`. The Lua API, `User Cinch*` events and highlight groups keep their names.

| Command | Does |
| --- | --- |
| `:Cinch` | Open the window |
| `:Cinch open [plugins\|triggers\|stats\|profile\|log]` | Open it on a view |
| `:Cinch load {names}` | Load plugins now |
| `:Cinch enable {names}` | Turn on plugins `cond` turned off, for this session: each runs its `init` and loads as its spec says, with its dependencies. `:Cinch enable!` loads them now. The next start asks `cond` again. `L` in the window does the same as `enable!`. A plugin off with `enabled = false` stays off |
| `:Cinch install [names]` | Install plugins your specs list that aren't on disk: a failed install, or one deleted this session. They then load as their specs say; one already loaded this session stays loaded |
| `:Cinch build {names}` | Run their builds again |
| `:Cinch check [names]` | Check for updates in the background |
| `:Cinch update [names]` | Check, then ask on the row of each plugin that has something new. `:Cinch update!` applies without asking. Both open the window and show the progress and how it ended. With the `updates` feature off, it is `vim.pack`'s review tab |
| `:Cinch update cinch` | Update cinch and its extensions now, rather than at the next check. The footer asks first; `!` skips the question. The new code runs after a restart |
| `:Cinch restore [names]` | Put plugins back on the revisions the lockfile records, after a checkout moved on its own. Each plugin that moved asks on its row. `:Cinch restore!` does not ask |
| `:Cinch del {names}` | Delete plugins from disk, once you say yes: it always asks, whatever `confirm` says. One your specs list is in use, so it needs `:Cinch del!`, and it installs again on the next start |
| `:Cinch clean` | Delete every plugin on disk that no spec names, once you say yes on their rows: it always asks, whatever `confirm` says. Not while a spec file has failed to load, since its plugins would look like strays. `:Cinch clean!` skips that check, not the question |
| `:Cinch sync` | Install what is missing, offer to delete what no spec names, then check for updates. It never applies an update, and never deletes a plugin your specs list |
| `:Cinch stats` | Open the Stats view. Without the `ui` feature, print this session's stats |
| `:checkhealth cinch` | Neovim, git, `sh` for shell builds, the lockfile, plugin states, orphans, features, whether startup timing came from the OS, and the background update check |

## The window

Four bordered windows at 75% of the editor, over a dark backdrop that dims the editor behind it: a header, the list, the details pane beside it once you press `<CR>` on a row, and a footer. The cursor stays in the window: moving to an editor window, with a click or `<C-w>`, comes back to the list, while a prompt or picker a plugin opens keeps focus. The header is one line: when Neovim started and when its UI came up on the left, such as `startup 42ms · ui 58ms`, the name in the middle and the five views on the right: plugins, triggers, stats, profile and log. When it is short of room, the ui time goes first, then startup, then the name; the views stay. The footer is for global messages only, centered. An install, a check or an update shows its overall progress in it, like `Installing plugins (18/48)` with a bar, and names no plugin: each plugin's row shows how far that plugin is, like `37%` with a meter, from what git reports. Then comes a line that says how it ended, such as `Checked 61 plugins in 2.1s · 3 updates`, for a moment. So does any message about no plugin in particular, for 4 seconds, or 10 for a warning or an error. A message about one plugin goes on that plugin's row instead: the row drops everything but its light and name, shows the message while it is in progress and for a moment after, then returns with its updated details. The Log keeps every message. cinch never writes to the command line: a warning or an error opens the window to show it, and anything else waits for the next time you open it. The footer also shows what you type at a prompt, and how many plugins are selected. The keys are on the `?` screen.

The **Plugins** view is the list, and the details pane beside it once you ask. The list starts with the one filter on show, with its mark and how many plugins it shows, like ` All (64)`. `l` goes to the next filter and `h` to the one before, round in this order: All, Loaded, Waiting, Disabled, then by how a plugin loads, Now, Later and Trigger, and Failed while something has failed. The list shows only those plugins; plugins on disk that no spec names show only under All. A rule parts it from the rest, as in the pane. Then comes **Updates (n)**, which only appears when there are updates: each plugin with its name and how many commits it is behind, like `2 commits`, and `u` applies the one under the cursor. A plugin on disk that no spec names is also listed, with `not in specs`, and `d` deletes it. A plugin that is working, failed or off stays in that section, with `↑n` on its row. Plugins that are installing get a row in an **Installing** section on top, with how far each is, and leave it for their place in the list as they land. While they install, the list stays at its top, the cursor on the first plugin still installing; once the install is over, the cursor goes to the first row. The rest of the list keeps a title only for **Working**, the plugins building or loading. The filters count the other states, so failed, loaded, waiting and disabled follow in that order with no titles. Rows under a title, which are Installing, Updates and Working, sit two cells in, and a blank row parts the section from the rest of the list. When its work is done a plugin goes back to its place in the list, without the indent. A plugin being checked or updated stays in its section, its row showing how far it is, `37%` and a meter; one being deleted says so on its row. A build moves a plugin to working, and an install gives it a row in installing. A check never opens the window; an install and `:Cinch update!` do. Each row puts its parts one after the other: a status light (lit once loaded, a spinner while it works), the name, its load time and a load-time bar once it has loaded, then how it loads: a Nerd Font icon and its name for `now` and `later`, and for a trigger plugin each trigger type with its icon and values, the value that loaded it on a chip. A plugin that is only a dependency shows the plugins that need it. Pending commits and a message come last, and only when there is something to say: an error, the newest line a build is printing, how its last build went (`built in 1.2s` for a moment, or `build failed: exit 3` until it builds again), why it is off. `<CR>` on a row opens the details pane on the right; it follows the cursor until `<CR>` again or `<Esc>` hides it. It shows the plugin's name alone on top, then one field per line: **Status** (its light, state and load time, and the error when it failed), **Load** (its load type, `now`, `later` or `dep`, or its triggers, in a color no state uses, and once loaded its place in the load order and when, like `now · #1 at 38ms`), **Source** (its url, underlined), **Path** (its folder, the name bold), **Version** (when you pinned one), **Revision** (the commit on disk), **Update** (the pending commits, or `up to date`), **Branches** (the one it follows and how many more, like `main, +3`), **Tags** (the newest and how many more), **Config** and **Opts**, then **Init**, **Build** and **After** when it has them, **Deps** and **Needed by**, the last lines of its build **Output**, live while it builds, and **Spec** last, styled like Path. A line with nothing to show is left out: Branches, Tags and Update come from the last update check. The pane's bottom border shows the keys for the plugin, each on its shade: `c/C` Check, `u/U` Update, `d` Delete, `s` Sync and `?` Help. `gx` opens the url. In a window narrower than 130 columns, where the list could not fit a whole row beside the pane, the pane sits under the list instead.

**Triggers** shows what makes each plugin load, with a details pane like Plugins. The list has a row per trigger, grouped into events, filetypes, commands, keys and your own, then the schedule: `now`, `later` and dependencies. A row shows a light (waiting to fire, fired, or never fired because its plugins loaded another way), the trigger, a dot per plugin behind it, and what happened. `<CR>` on a row opens the pane, which follows the cursor: when that trigger fires in plain words, the `:help` topic for it, its plugins with their load times and whatever else would load them, and for `now` what it cost your startup. `L` loads every plugin still waiting on the trigger under the cursor.

**Stats** shows a startup timeline split into Neovim's own time, each of cinch's phases and `later`, then counts, the slowest plugins, and startup times from past sessions. **Profile** opens with the moments of startup in the order they happened (VimEnter, UIEnter, CinchStart, CinchDone and when `later` is done), each with the time since the one before, then shows where this session's time went, as a tree, one group for each way plugins load: cinch's own phases with the `init` hooks, then `now` with its plugins and your `cinch.now` functions, every plugin with its dependencies and the steps of its load (`packadd`, `opts`, `config`, `after`), each step with the files it sourced, the `plugin/` files Neovim sourced at startup grouped by plugin, `runtime` and `config`, then the `later` queue with your `cinch.later` functions, and anything loaded after startup. Functions you wrapped with `cinch.time()` follow under **timed**, then builds and vim.pack runs (install, update, get) in a group of their own, since they run beside everything else. Files are timed with `SourcePre` and `SourcePost`, during startup and later only while a plugin loads. With `stats = { profile = 'functions' }` a last group times every Lua function that ran in those same windows, by plugin: its own time, its time with what it called, and how many times it ran, the slowest 40 per plugin. It hooks every call, so startup takes about twice as long while it is on. **Log** shows every step and message, oldest first.

| Key | Does |
| --- | --- |
| `j`, `k` | Move up/down between rows and section titles only, never a blank line, a rule or the filters; in Log between entries, and in Stats they scroll. The details pane, when open, follows. A click, `gg` or the mouse wheel landing on a blank line moves on to the nearest row, the way it was going. On the first row the window shows everything above it, the filters included, and on the last everything below. Each view starts at its very top, the cursor on its first row; `?` and back keep your place |
| `<CR>` | Toggle details on a row; on a section title, or a Profile entry, fold or open it |
| `h`, `l` | The filter before or after the one on show: All, Loaded, Waiting, Disabled, Now, Later, Trigger, and Failed while something has failed |
| `/` | Filter plugins by name, Profile entries by name or path, or the log by text, as you type. The text shows in the footer: `<CR>` keeps it, `<Esc>` gives it up, `<C-u>` empties it, and an empty filter clears it |
| `L` | Load the plugin under the cursor. One `cond` turned off is turned on for this session and loads now |
| `i` | Install it, or the ones selected, when not on disk |
| `b` | Run its build |
| `u` | Apply its pending update. Its row asks first |
| `U` | Apply every pending update. Their rows ask first |
| `c` | Check the plugin under the cursor for updates, or the ones selected |
| `C` | Check every plugin for updates |
| `d` | Delete the plugin under the cursor from disk. Its row asks first |
| `y`, `n` | Answer a row that asks. `q` and `<Esc>` are a no, and other keys wait |
| `s` | Sync, as `:Cinch sync` does |
| `<S-CR>`, `<Space>` | Select the plugin under the cursor, shading its row; `L`, `b`, `u`, `c` and `d` then act on every selected plugin, and `<Esc>` lets go of them |
| `<C-d>`, `<C-u>` | Scroll the details pane; the mouse wheel scrolls it too |
| `gf` | Open the plugin's spec file at its line |
| `gx` | Open the plugin's url |
| `r` | Read what `vim.pack` knows again |
| `G` | Jump to the newest log entry |
| `<C-s>` | In Profile, sort each level by time taken, or back to the order things began |
| `<C-f>` | In Profile, hide entries that took less than the ms you enter; empty shows them all |
| `?` | Show every key, by section: a table of each key and what it does. `j` and `k` go from key to key; `?`, `q` or `<Esc>` go back to the view |
| `<Tab>`, `<S-Tab>` | Next or previous view |
| `=` | Switch the list and details between 70/30 and 50/50 |
| `-` | Switch between 75% and 95% of the editor's height |
| `#` | Show or hide a number beside each row |
| `q` | On the keys, back to the view; anywhere else, close |
| `Q` | Close, from anywhere |
| `<Esc>` | Leave the keys, else hide the details pane, else let go of the selection, else close |

Opening the window starts an update check when the last check of every plugin, in any Neovim session, is more than a day old. Checks run in the background, 8 plugins at a time, and updates apply 4 at a time. An update you ask for during a check starts once the check's current fetches end.

### Questions

cinch asks every yes or no itself, on the row of the plugin it is about: `Delete real-icons.nvim Yes (y) or No (n)`. `y` goes ahead and `n`, `q` or `<Esc>` does not; until you answer, other keys do nothing. With `confirm = true`, the default, installing, updating and restoring all ask this way, and a command that asks opens the window to do it. With `confirm = false` none of them asks: the key or command goes ahead. Deleting and cleaning always ask, whatever `confirm` says, and neither `!` nor an option skips the question. A key with nothing to do says so on the row instead: `already installed`, `already loaded`, `already up to date` or `already deleted`. A deleted plugin your specs still list keeps its row, which says `deleted`.

Neovim's own prompt is left for two cases: the `ui` feature is off, or an install happens during `init.lua` before there is a window (headless, or `defer = false`).

## Features

The core installs, loads and updates plugins on its own. Everything else is a feature under `lua/cinch/features/`, loaded by name from `features`. `features = {}` turns them all off, and reports then go to `vim.notify`.

| Feature | What it adds |
| --- | --- |
| `messages` | Takes over every message cinch sends and `vim.pack`'s output while cinch calls it. Progress updates in place. Every step cinch takes, notices, and git warnings go to the log. With the `ui` feature on, the window shows what this would echo |
| `stats` | Counts, startup phases, load times, the Profile view's timings, `:Cinch stats`, and one summary per session in `stdpath('state')/cinch/stats.json` |
| `updates` | `:Cinch check`, applying updates from the window, and a background check every `every` seconds that reports only what is pending. What a check finds is kept in `stdpath('state')/cinch/updates.json`, which your sessions share |
| `ui` | The window, the first start shown in it, and every message cinch has |

stats asks the OS when Neovim started, so its startup time includes loading the binary, which `--startuptime` leaves out. On macOS with Neovim 0.13-dev it read 6 to 7.5 ms higher than `--startuptime` in the same run; other systems are unmeasured. Compare it with the `Embedded` section of a `--startuptime` file, the process that runs your config. The first section is the UI client, which finishes before any plugin loads.

## Extensions

An extension is a plugin that adds to cinch from outside it. It ships `lua/cinch/extensions/<name>.lua`, and you turn it on with its options under `extensions`, the way Telescope takes its extensions' options:

```lua
require('cinch').setup({
  extensions = { groups = { git = { event = 'BufReadPost' } } },
})
```

cinch loads each one before it reads a spec, after the features, so an extension can change how specs are read. One cinch knows the repo of, such as `groups` ([cinch-groups.nvim](https://github.com/techdeus88/cinch-groups.nvim)), is installed when it's missing, and one in `vim.pack`'s folder is kept like cinch itself: installed and updated in silence, and none of your plugins. One that fails to load is reported and skipped.

Writing one:

```lua
-- lua/cinch/extensions/hello.lua
return require('cinch').register_extension({
  setup = function(opts, cinch_opts) end, -- `extensions.hello`, and all of setup()'s options
  exports = { hi = function() return 'hi' end }, -- require('cinch').extensions.hello
  health = function() vim.health.ok('hello is fine') end, -- under :checkhealth cinch
})
```

What an extension can hook into:

- **Specs:** the `Collect` and `Collected` events (below), and `require('cinch.spec').field(name, { trigger = false })` for a spec field of its own that is not a trigger.
- **Triggers:** `cinch.trigger()`. `require('cinch.handler').seen(event)` and `.replay(event, args, seen)` let a trigger that loads a plugin in the middle of an event run what that plugin added for it.
- **The window**, through `require('cinch.features.ui')`:
  - `add_view(name, { list, pane? }, { before? })`: a tab of its own.
  - `add_key({ lhs, view, run, desc })`: a key in one view.
  - `add_chip(fn)`: a chip on each Plugins row.
  - `add_pane_lines(fn)`: lines in the Plugins pane.
  - `add_filter(prefix, fn)`: a `/<prefix>:<value>` filter.
  - `add_grouping(name, def)`: another way to split the Plugins list into sections.

## Events

Everything cinch does goes out on an event bus. Subscribers run in priority order, lower first, and get the payload.

```lua
local cinch = require('cinch')

-- Keep a heavy plugin from loading over SSH
cinch.on('LoadPre', function(ev)
  if vim.env.SSH_TTY and ev.plugin.name == 'copilot.lua' then
    ev.cancel, ev.cancel_reason = true, 'over ssh'
  end
end)
```

| Event | Payload |
| --- | --- |
| `Collect` | `value`, `origin`, `root`: what a spec file, an inline spec or `add()` gave, before it is split into specs. Set `value` to replace it. `root` is the spec root of a file, nil for inline specs and `add()` |
| `Collected` | `entries`, `origin`: every spec one read found, before any registers. Set `entries` to change, add or drop them |
| `Register` | `plugin` |
| `State` | `plugin`, `from`, `to`, `reason` |
| `Activity` | `plugin`, `from`, `to`: `installing`, `updating`, `deleting`, `building`, `checking` |
| `LoadWait` | `plugin`, `reason`, `build`: the load waits for `build`'s build to end, the plugin's own or a dependency's |
| `LoadPre` | `plugin`, `reason`. Set `cancel = true` to stop the load |
| `Load` | `plugin`, `reason`, `ms = { packadd, config }` |
| `Step` | `plugin`, `name` (`init`, `packadd`, `opts`, `config` or `after`), `start` (its `hrtime()`), `ms`, `ok`: one part of a load |
| `LoadError` | `plugin`, `reason`, `err` |
| `PackPre`, `Pack` | `kind`, `name`, `plugin`, `spec`, `path`: from `PackChangedPre` and `PackChanged`, after cinch has updated its state |
| `PackOpPre`, `PackOp` | `op`, `names`, and after the call `ok`, `ms`, `err` |
| `Build` | `plugin`, `ok`, `ms`, `err`, `output` |
| `Done` | setup() is done: specs read, `now` plugins loaded. When plugins were missing, that is after they installed and started on `UIEnter`. Also `User CinchDone` |
| `BuildOutput` | `plugin`, `lines`: new lines from a shell build as it runs |
| `Phase` | `name`, `ms`, `start`: a startup step finished; `start` is its `vim.uv.hrtime()` |
| `Later` | The `later` queue is empty |
| `Run` | `when`, `where`, `ok`, `ms`, `err`: one of your `now`/`later` functions ran |
| `Time` | `name`, `start`, `ms`, `ok`, `err`: a function wrapped with `cinch.time()` returned; `start` is its `vim.uv.hrtime()` |
| `Installing`, `Installed` | `names`, and after the batch `failed` and `ms`: a batch of installs starts and ends |
| `Checking`, `Checked` | `names`, and after the check `failed`, `ms` and `updates`: an update check starts and ends |
| `Updating`, `Updated` | `names`, and after it `updated`, `failed`, `total`, `ms` and `restart`: updates applied without the review tab start and end |
| `Deleting`, `Deleted` | `names`, and after it `deleted`, `failed` and `ms` |
| `Progress` | `title`, `done`, `total`, `name`, `status`, `percent`, `build`: `vim.pack`'s progress, an update check's, and a build's. A subscriber that shows it sets `handled` |
| `Report` | `msg`, `level`, `plugin`, `source`, `shown`: something for you to read, and the plugin it is about. A subscriber that shows it sets `handled`; `shown` means it is on the command line already, to log only |
| `Ask` | `verb`, `names`, `done`: a yes or no about plugins. Set `handled = true` and call `done(yes)` to ask it your own way |

The messages feature adds `Message` (`time`, `level`, `msg`, `source`, `plugin`: an entry added to the log). The updates feature adds `Updates` (`results`: the pending updates by plugin name, after a check and whenever one lands).

`Load`, `LoadError` and `Later` also fire as `User CinchLoad`, `User CinchLoadError` and `User CinchLater` autocmds. `Updates` fires as `User CinchUpdates`, with `count` in its data, and `Message` as `User CinchMessage`, with `msg`, `level`, `source` and `name`, the plugin it is about.

### Custom triggers

A trigger's name is also its spec field.

```lua
require('cinch').trigger('lsp', {
  arm = function(plugin, servers)
    vim.api.nvim_create_autocmd('LspAttach', {
      callback = function(ev)
        local client = vim.lsp.get_client_by_id(ev.data.client_id)
        if client and vim.list_contains(servers, client.name) then
          require('cinch.handler').fire(plugin, 'lsp ' .. client.name)
          return true
        end
      end,
    })
  end,
})

-- spec: { 'some/plugin', lsp = { 'lua_ls' } }
```

A trigger can also define `parse(value)`, `disarm(plugin, values)` to remove what `arm` set up, and `loaded(plugin, values)`.

A trigger that loads a plugin in the middle of an event, as this one does in `LspAttach`, can let the plugin see that event too. Take `local seen = require('cinch.handler').seen('LspAttach')` before the load, then call `require('cinch.handler').replay('LspAttach', ev, seen)` once it has loaded. That runs only the autocmds the plugin added.

## Lua API

`setup()` also sets the global `Cinch` to this API, before it reads any spec, so `:lua Cinch.stats()` works anywhere and a plugin's `config` can use it. A `Cinch` global something else set first is left alone, and `:Cinch` still opens the window: commands and Lua globals don't share names.

```lua
local cinch = require('cinch')
cinch.setup(opts)
cinch.add(specs, { confirm = false })
cinch.load(names, reason)
cinch.enable(names, { force = true }) -- plugins cond turned off, on this session; force loads them now
cinch.install(names, { confirm = false }) -- what your specs list that isn't on disk; all of it without names
cinch.build(names)
cinch.get(name)           -- one plugin record, or all of them
cinch.update(names, opts) -- vim.pack.update through cinch
cinch.del(names, opts)    -- vim.pack.del through cinch; says why when it refuses
cinch.clean({ force = true }) -- delete every plugin on disk that no spec names, once you confirm; force ignores a broken spec file
cinch.restore(names, { confirm = true }) -- back to the commits the lockfile records
cinch.sync()              -- install what is missing, offer to clean, check for updates
cinch.ask({ verb, names, done }) -- a yes or no on the plugins' rows: `<Verb> <name> Yes (y) or No (n)`
cinch.confirms()          -- whether `confirm` is on, so cinch asks before it installs or updates; deleting always asks
cinch.now(fn)
cinch.later(fn, { replay = true }) -- replay: the autocmds it adds also run for files already open
cinch.now_if_args(fn)
cinch.time(name, fn)      -- fn, wrapped so each call is timed for the Profile view
cinch.on(event, fn, { priority = 50, once = false })
cinch.trigger(name, def)
cinch.register_extension(def) -- what an extension's module returns; see Extensions
cinch.extensions.<name>   -- an extension's exports
cinch.updates()           -- { count, checking, checked_at, plugins }: what the last check found
cinch.stats({ history = true }) -- this session's counts and times; past sessions with history
cinch.messages({ level, plugin, source }) -- everything cinch logged, oldest first
```

### Components

`require('cinch.components')` has pieces for your statusline, winbar or dashboard.

```lua
local c = require('cinch.components')
c.updates_text()  -- '↑ 3 updates' when updates are ready, else ''
c.updates()       -- the same, colored and clickable, for 'statusline' or 'winbar'
c.open_updates()  -- the window on Plugins, each row with an update asking `Update <name> Yes (y) or No (n)`
c.startup_text()  -- 'startup 42ms · ui 58ms'
```

In a plain statusline: `vim.o.statusline = "%f %= %{%v:lua.require'cinch.components'.updates()%}"`. Clicking it calls `open_updates()`; with `confirm = false` the updates apply at once. A finished check redraws the statuslines and winbars. In lualine: `{ c.updates_text, on_click = c.open_updates, color = 'CinchUpdate' }`. In a dashboard, show `updates_text()` or `startup_text()` and give `open_updates` as the action.

## Things to know

- Lua modules cannot be unloaded. Updating a plugin that has already loaded takes effect when you restart, and cinch says so.
- A `':Cmd'` build needs the plugin's own command, so it waits for `VimEnter` during startup. It puts the plugin on the runtimepath and sources its `plugin/` files, the way Neovim would at startup, but doesn't load it: `config` runs when its trigger fires, so `build = ':TSUpdate'` leaves nvim-treesitter to load on its event. Only when the command still doesn't exist, because the plugin's `config` defines it, does the build load the plugin first.
- A build cut off by quitting runs again at the next startup, once Neovim is up. A build that fails waits for `b`, `:Cinch build` or the plugin's next update, and its row says why it failed.
- `pcall(require, 'foo')` loads the plugin that has `foo`, so it no longer tells you whether a plugin has loaded. Use `require('cinch').get(name).state` for that, or `module = false`.
- `require()` has to return at once, so it cannot wait for a build the way a key or a command can. During a build it fails with `still building`, and a later `require()` loads the plugin. It also fails, with the reason in the error, when the plugin is disabled, not installed or failed, when `LoadPre` cancels the load, and when it runs in a fast event. A plugin whose `config` raises fails that first `require()`, and later ones find the module on the runtimepath.
- When two plugins have the same module, `require()` loads the first declared and warns once.
- A `require()` during startup loads the plugin right then, however the spec says to load it. Stats and the log show it as `require <module>`.
- A plugin that is only ever named as a dependency turns off when every plugin needing it is off, however deep: it isn't installed, `require()` won't load it, and its row keeps its `dep` chip and the plugins that need it. If a later `add()` needs it, it comes back and installs. A dependency with its own spec, or needed by a plugin that is on, stays on.
- A plugin loads only once everything it depends on has, however deep. It waits for a build running anywhere below it, and fails with the reason when a dependency is disabled, failed, cancelled or not installed yet. On a start that installs a new dependency once the UI is up, the plugins that need it wait too.
- `keys = false`, `cmd = false` and the like turn that trigger off, as in lazy.nvim. With no trigger left, the plugin loads `later`.
- A `keys` or `cmd` stub is cinch's only while it is still the mapping or the command. One you or another plugin set since is left alone, and when the plugin loads another way cinch warns that the trigger was taken. A mapping of yours that a stub replaced comes back when the stub goes. A command that already exists when cinch arms a `cmd` trigger is never replaced: cinch warns that it won't load the plugin, since a command, unlike a mapping, can't be put back.
- A `setup()` option of the wrong type gets a warning and its default, such as ``setup(): `budget` should be a number, got string; using 5``.
- Plugins behind the same trigger load in the order you declared them. A key replayed in operator-pending mode keeps its operator, count and register, and a command keeps the exact text you typed.
- `disable_runtime` keeps Neovim's own plugins in `$VIMRUNTIME/plugin` from loading, by file name: `netrwPlugin`, `gzip`, `tarPlugin`, `zip`, `tutor`, `rplugin` and the rest. They share no switch to turn them off, so during startup a `SourceCmd` autocmd stands in for those files. After startup it is gone, and `:runtime` works as usual. Stats lists what is off.
- The window's colors come from your colorscheme: the diagnostic colors where it gives them a hue, otherwise the hues it keeps elsewhere, such as the color of a diagnostic's underline, `Title`, or its syntax. A colorscheme that keeps its diagnostics gray, like Ashen, still colors the window. A `Cinch*` highlight group you set yourself is left as you set it.
- In the Plugins view each way of loading has a chip of its own color: `now`, `later`, and every trigger kind. The value that fired is bold and underlined. A plugin that is only a dependency has its name in italics and a `dep` chip, then the plugins that need it. A plugin of yours that others also need shows how many.
- Stats shows the moments of startup the way lazy.nvim does: CinchStart, CinchDone, UIEnter and when `later` is done, each with the time since the one before.
- cinch copies your spec tables before it reads them, so a table you share or read again is left as you wrote it.

## Development

```sh
nvim -l tests/run.lua [case]   # each case is the init.lua of its own headless Neovim
stylua --check lua plugin tests
luacheck lua plugin tests
VIMRUNTIME=$(nvim --clean --headless +'lua io.write(vim.env.VIMRUNTIME)' +qa) lua-language-server --check . --checklevel=Warning
```

The cases live in `tests/cases/`. The runner builds local git repos to install from, so the suite needs no network, and gives every case its own data, state and config folders. A case passes only when it exits after all its checks ran. A first line of `-- phases: N` runs a case N times over the same folders, to test what carries from one session to the next. A header line of `-- args: notes.md` opens that file, as if you passed it on the command line.

## License

[MIT](LICENSE)
