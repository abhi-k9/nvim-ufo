# nvim-ufo

nvim-ufo finds foldable ranges in a buffer, highlights closed fold headers, and lets you
preview hidden lines before deciding which fold to open.

[Quickstart](#quickstart) · [Providers](#how-does-nvim-ufo-get-the-folds) ·
[Options](#configuration-options) · [Preview keys](#preview-mappings) ·
[Commands](#commands) · [Lua API](#api) · [Contributing](CONTRIBUTING.md)

## Quickstart

### Requirements

UFO runs on Neovim 0.12.0 or later with no required Lua plugins.
Indentation folding works without a language server or Tree-sitter parser.

### Installation

Add this plugin specification to your lazy.nvim plugin list.

```lua
{ 'abhi-k9/nvim-ufo', opts = {} }
```

**Upgrading from a previous version**

Update UFO before removing `kevinhwang91/promise-async` from its dependencies.
Keep the library if another plugin or your own code still imports `promise` or
`async`. Existing fold settings and mappings can stay as they are.

### Minimal configuration

The lazy.nvim example above calls `setup()` for you. To add the options and
mappings below, use this block in a `config = function() ... end` callback
in place of `opts = {}`. With other managers, run it after the plugin loads.

```lua
local ufo = require('ufo')
vim.o.foldlevel = 99
vim.o.foldlevelstart = 99
vim.o.foldenable = true
vim.o.foldcolumn = '1' -- Show fold markers in the gutter.

ufo.setup()
vim.keymap.set('n', 'zM', ufo.closeAllFolds)
vim.keymap.set('n', 'zR', ufo.openAllFolds)
vim.keymap.set('n', '<leader>p', function() ufo.peekFoldedLinesUnderCursor() end)
```

UFO creates manual folds in each eligible window. A high `foldlevel` keeps
Neovim from closing newly created folds just because of their depth. The `zM` and
`zR` mappings close and open folds while preserving that setting.

### Usage

1. Open a file with nested, indented code. Run `:UfoInspect` to see which
   provider supplied its folding ranges.
2. Press `zM` to close all folds. On a closed fold, press `<leader>p` to
   preview the hidden lines. Use `<Tab>` to focus the preview, move to a
   line, then press `<CR>` to jump there or `q` to dismiss the preview.
3. Use `zc`, `zo`, and `za` to close, open, and toggle the fold under the
   cursor. Press `zR` to open all folds in the current window.

## Documentation

Open `:help ufo` inside Neovim for setup, troubleshooting, and the Lua API.

### How does nvim-ufo get the folds?

On each update, UFO requests one set of ranges for the buffer and applies it to
eligible windows showing that buffer. Each split keeps its own open and closed
folds and renders its headers at the available width. Windows with folding
disabled or with `foldmethod=diff` or `marker` keep native folding.

Providers run in order. The default is `{'lsp', 'indent'}`. This configuration tries LSP, then
Tree-sitter, then indentation.

```lua
require('ufo').setup({provider_selector = {'lsp', 'treesitter', 'indent'}})
```

UFO calls a selector function on each provider update. Keep it cheap. For example,
you can choose a parser installed since the last update without detaching the buffer.
Lists accept provider names and functions that receive a buffer number.
Return a list of ranges, a promise, or a Neovim 0.13+ `vim.async` task that
produces the list. Returning `{}` clears provider folds and ends the search.
To try the next provider, raise or reject with `UfoFallbackException`.
Other errors propagate. Use `:UfoInspect` to see the configured order and selected provider.

If no LSP adapter is ready, UFO immediately tries the next provider.
Attaching or detaching a Neovim client with folding support refreshes
the affected buffer. A hover-only client leaves your closed folds alone.
Starting or stopping the Coc folding extension refreshes buffers that use LSP.
A late response cannot overwrite a newer provider request or a later call
to `ufo.applyFolds(bufnr, ranges)`.

For built-in Neovim LSP, the attached server must support
`textDocument/foldingRange`. If your client configuration needs to advertise
line folding, set the capability before starting the server. This example extends
an existing `gopls` configuration.

```lua
vim.lsp.config('gopls', {
    capabilities = {
        textDocument = {
            foldingRange = { dynamicRegistration = false, lineFoldingOnly = true },
        },
    },
})
vim.lsp.enable('gopls')
```

UFO can also use an initialized coc.nvim client.
For large files or manual folds, return `''` from the selector. UFO skips
provider requests and keeps decorations and previews available. Use
`:UfoDetach` to stop managing the buffer entirely.

#### Tree-sitter fold queries

The Tree-sitter provider needs a parser and a folding query. UFO reads
`queries/<lang>/folds.scm` from the runtime path or a query registered with
`vim.treesitter.query.set()`. UFO retries missing parsers and queries on the
next update. Run `:UfoEnableFold` to retry immediately after installation.

**Compatibility note** — Queries that already use `@fold` need no changes.
If a custom query used another capture to mark a fold, change just that
capture. For example, replace `(function_declaration) @function` with
`(function_declaration) @fold` in a Lua folding query. Keep helper captures
used by predicates or range endpoints. For `#make-range!`, name the range
`"fold"`, as in `(#make-range! "fold" @_start @_end)`.

### Configuration options

Pass these fields to `require('ufo').setup({...})`. Filetype-specific tables
use their `default` entry when the current filetype has no entry.

Calling `setup()` again closes the preview, replaces the configuration and
reattaches visible buffers. Omitted options return to their defaults. Use
`:UfoDisable` and `:UfoEnable` to restart with the existing configuration.
When UFO detaches or shuts down, it restores the window's original `foldtext`
and `fillchars` if those options still have the values UFO installed.

| Option | Default | Purpose |
| --- | --- | --- |
| `provider_selector` | `nil` (LSP, then indent) | Supply an ordered provider list or a function of `(bufnr, filetype, buftype)` that selects providers. |
| `open_fold_hl_timeout` | `400` | Highlight newly opened lines for this many milliseconds. Set to `0` to disable. |
| `close_fold_kinds_for_ft` | `{ default = {} }` | Close these kinds on first display. Use `:UfoInspect` to see kinds such as `imports`, `comment`, or Tree-sitter node types. |
| `close_fold_current_line_for_ft` | `{ default = false }` | Allow those initial folds to hide the cursor line for chosen filetypes. |
| `fold_virt_text_handler` | `nil` | Supply a function that formats the closed fold header. See [Customize fold text](#customize-fold-text). |
| `enable_get_fold_virt_text` | `false` | Make `ctx.get_fold_virt_text(lnum)` available to the header formatter. |
| `override_foldtext` | `true` | Set the window's `foldtext` to UFO's renderer. |
| `preview.win_config` | `{ border = 'rounded', winblend = 12, winhighlight = 'Normal:Normal', maxheight = 20 }` | Configure the preview border, transparency, highlights, and maximum height in rows. |
| `preview.mappings` | See below | Assign keys by action name. Use an empty string to disable a mapping. |

### Preview mappings

| Action in `preview.mappings` | Default | Effect |
| --- | --- | --- |
| `switch` | `<Tab>` | Switch between the source and preview. |
| `trace` | `<CR>` | Open the fold and jump to the preview cursor, or the first visible line below the pinned header from the source. |
| `close` | `q` | Dismiss the preview. |
| `parentFold` | `[f` | Show the enclosing fold. |
| `childFold` | `]f` | Show the child at the preview cursor or the next child below it. |
| `scrollE`, `scrollY` | `<C-E>`, `<C-Y>` | Scroll down or up one line. |
| `scrollF`, `scrollB` | Unset | Scroll forward or back a page. |
| `scrollD`, `scrollU` | Unset | Scroll down or up half a page. |
| `jumpTop`, `jumpBot` | Unset | Jump to the top or bottom of the preview. |

Scroll and jump mappings control the preview from the source window. Inside
the preview, use normal motions, the mouse wheel or a double-click to trace.

The preview shows enclosing headers in its title or in Neovim's message area
when the preview has no border. Use the hierarchy mappings from the source
or preview window. Moving between ranges keeps the source cursor and folds in place.
Set either mapping to an empty string in `preview.mappings` to disable it.

Each preview owns anonymous scratch buffers for its text, header and scrollbar.
Closing the preview releases them and restores any buffer-local mappings it
temporarily replaced. Mappings you edit while the preview is open take precedence.
By default, previews include one following line when available, except for
comment folds. Pass `false` as the second argument to
`peekFoldedLinesUnderCursor` to omit that line.

Set `preview.win_config.maxheight` to a positive integer. A one-row preview
omits the pinned header so you can read and trace that row.

### Commands

| Command | Scope | Action |
| --- | --- | --- |
| `:UfoInspect` | Current buffer | Show the provider order, selected provider, fold kinds, and range under the cursor when available. |
| `:UfoAttach` / `:UfoDetach` | Current buffer | Start or stop managing the buffer. |
| `:UfoEnableFold` / `:UfoDisableFold` | Current buffer | Resume and refresh provider ranges, or pause updates while keeping the buffer attached. |
| `:UfoEnable` / `:UfoDisable` | Plugin | Enable or disable UFO across buffers. |

### API

Call public functions on `require('ufo')`. For example,
`closeFoldsWith(1)` leaves the first fold level open, and
`peekFoldedLinesUnderCursor(true)` enters the preview and returns its window
ID if the cursor is on a closed fold. See `:help nvim-ufo-api` for range
coordinates and return values when writing a provider. If entering a
preview fails, inspect `:verbose autocmd WinEnter`. UFO releases the failed
preview's temporary mappings so you can retry. [Annotated Lua API](./lua/ufo.lua)

A custom provider can use `local promise = require('ufo.promise')` and wrap
a callback with `promise.new(function(resolve, reject) ... end)`.
Use `promise.resolve(ufo.getFolds(bufnr, name))` to consume immediate and
delayed results with `:thenCall()`, `:catch()` and `:finally()`. UFO accepts
external promises and preserves the return type of direct LSP calls when
`require('promise')` is already loaded. See `:help ufo-promise`.

### Customize fold text

A handler receives highlighted chunks, one-based line numbers, the available
width in screen cells, a truncation helper and the window context. This example
shows just the number of hidden lines in the current buffer.

```lua
require('ufo').setFoldVirtTextHandler(0, function(_, first, last, width, truncate)
    return {{truncate(('%d hidden'):format(last - first), width), 'Comment'}}
end)
```

Pass a handler as `fold_virt_text_handler` in `setup()` to use it globally.
[Example recipes](doc/example.lua) show how to keep highlighted text beside
the count, choose providers by filetype, combine peek and hover, and apply
a delayed result safely.

### Highlight groups

| Group | Purpose |
| --- | --- |
| `UfoFoldedFg`, `UfoFoldedBg` | Header foreground and background |
| `UfoFoldedEllipsis` | Default header suffix |
| `UfoCursorFoldedLine` | Closed header under the cursor |
| `UfoPreviewWinBar`, `UfoPreviewCursorLine` | Pinned header and current line in the preview |
| `UfoPreviewSbar`, `UfoPreviewThumb` | Preview scrollbar and thumb |

See the [contributor guide](CONTRIBUTING.md) to diagnose a missing fold, run
the tests or report a reproducible problem. This fork uses the
[BSD 3-Clause license](LICENSE).
