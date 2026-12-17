# nvim-ufo

nvim-ufo finds foldable ranges in a buffer, highlights closed fold headers, and lets you
preview hidden lines before deciding which fold to open.

To run the plugin from a checkout, trace a fold update, or run the tests, see the
[contributor guide](CONTRIBUTING.md).

<https://user-images.githubusercontent.com/17562139/173796287-9842fb3a-37c2-47fb-8968-6e7600c0fcef.mp4>

To use the fold column icons from the demo, choose a font with these glyphs.

```lua
vim.o.fillchars = 'eob: ,fold: ,foldopen:,foldsep: ,foldclose:'
```

---

## Table of contents

- [Table of contents](#table-of-contents)
- [Features](#features)
- [Quickstart](#quickstart)
  - [Requirements](#requirements)
  - [Installation](#installation)
  - [Minimal configuration](#minimal-configuration)
  - [Usage](#usage)
- [Documentation](#documentation)
  - [How does nvim-ufo get the folds?](#how-does-nvim-ufo-get-the-folds)
  - [Configuration options](#configuration-options)
  - [Preview mappings](#preview-mappings)
  - [Commands](#commands)
  - [API](#api)
  - [Highlight groups](#highlight-groups)
- [Advanced configuration](#advanced-configuration)
  - [Customize configuration](#customize-configuration)
  - [Customize fold text](#customize-fold-text)
- [Feedback](#feedback)
- [License](#license)

## Features

- Use folding ranges from a language server, Tree-sitter, indentation, or markers.
- Select providers by filetype and try a fallback when a provider is unavailable.
- Keep independent folds in splits showing the same buffer.
- Preview a closed fold, navigate its nested ranges, and jump to a hidden line.

## Quickstart

### Requirements

UFO runs on Neovim 0.12.0 or later with no required Lua plugins.
Indentation folding works without a language server or Tree-sitter parser.

### Installation

Add this plugin specification to your lazy.nvim plugin list.

```lua
{ 'abhi-k9/nvim-ufo', opts = {} }
```

With Packer, add this declaration inside the startup function.

```lua
use 'abhi-k9/nvim-ufo'
```

**Upgrading from a previous version**

Update UFO before removing `kevinhwang91/promise-async` from its dependencies.
Keep the library if another plugin or your own code still imports `promise` or
`async`. Existing fold settings and mappings can stay as they are.

### Minimal configuration

The lazy.nvim example above calls `setup()` for you. To add the options and
mappings below, use this block in a `config = function() ... end` callback
instead of `opts = {}`. With Packer, run it after the plugin loads.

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
eligible windows showing that buffer. Each split keeps its own open and closed folds. Windows with folding disabled
or with `foldmethod=diff` or `marker` keep their native folding behavior.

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
the affected buffer. A hover-only client leaves your closed folds alone. Starting or stopping the Coc folding extension refreshes all buffers
that use the LSP provider. A late response cannot overwrite a newer provider
request or a later call to `ufo.applyFolds(bufnr, ranges)`.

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
To opt out of provider folding for a filetype, return `''` from the selector.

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

<!-- markdownlint-disable MD013 -->

| Function | Action                                                                                         | Def Key |
| -------- | ---------------------------------------------------------------------------------------------- | ------- |
| scrollB  | Type `CTRL-B` in preview window                                                                |         |
| scrollF  | Type `CTRL-F` in preview window                                                                |         |
| scrollU  | Type `CTRL-U` in preview window                                                                |         |
| scrollD  | Type `CTRL-D` in preview window                                                                |         |
| scrollE  | Type `CTRL-E` in preview window                                                                | `<C-E>` |
| scrollY  | Type `CTRL-Y` in preview window                                                                | `<C-Y>` |
| jumpTop  | Jump to top region in preview window                                                           |         |
| jumpBot  | Jump to bottom region in preview window                                                        |         |
| parentFold | Preview the nearest enclosing fold and keep the current line in view | `[f` |
| childFold | Preview the child containing the preview cursor, or the next child below it | `]f` |
| close    | In normal window: Close preview window<br>In preview window: Close preview window              | `q`     |
| switch   | In normal window: Go to preview window<br>In preview window: Go to normal window               | `<Tab>` |
| trace    | In normal window: Trace code based on topline<br>In preview window: Trace code based on cursor | `<CR>`  |

<!-- markdownlint-enable MD013-->

The preview shows the enclosing fold headers in its title, or in Neovim's message area
when the preview has no border. Use the hierarchy mappings from the source
or preview window. Moving between ranges keeps the source cursor and folds in place.
Set either mapping to an empty string in `preview.mappings` to disable it.

Each preview owns anonymous scratch buffers for its text, header and scrollbar.
Closing the preview releases them and restores any buffer-local mappings it
temporarily replaced. Mappings you edit while the preview is open take precedence.
By default, previews include one following line when available, except for
comment folds. Pass `false` as the second argument to
`peekFoldedLinesUnderCursor` to omit that line.

The preview also supports these mouse actions.

1. `<ScrollWheelUp>` and `<ScrollWheelDown>`: Scroll preview window.
2. `<2-LeftMouse>`: Same as `trace` action in preview window.

Tracing opens the fold recursively. Press `<CR>` in the preview to jump to
its cursor, or in the source window to jump to the first visible line below
the pinned header. Set `preview.win_config.maxheight` to a positive integer.
A one-row preview omits the pinned header so you can read and trace that row.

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
coordinates and return values when writing a provider. [Annotated Lua API](./lua/ufo.lua)

For custom providers, `require('ufo.promise')` supplies `new`, `resolve` and
`reject`. For example, this function wraps a callback that supplies an error
and a list of ranges.

```lua
local promise = require('ufo.promise')

local function provider(bufnr)
    return promise.new(function(resolve, reject)
        -- Replace fetch_ranges with your callback-based source.
        fetch_ranges(bufnr, function(err, ranges)
            if err then
                reject(err)
            else
                resolve(ranges)
            end
        end)
    end)
end

require('ufo').setup({provider_selector = {provider, 'indent'}})
```

To consume a result, use `promise.resolve(ufo.getFolds(bufnr, name))` for
both immediate and delayed ranges. Chain `:thenCall()`, `:catch()` and
`:finally()` as before. UFO accepts results from `promise-async` and keeps
its return type for direct LSP calls if the caller has already loaded
`require('promise')`. See `:help ufo-promise` and [the examples](doc/example.lua).

### Highlight groups

```vim
" hi default UfoFoldedFg guifg=Normal.foreground
" hi default UfoFoldedBg guibg=Folded.background
hi default link UfoPreviewSbar PmenuSbar
hi default link UfoPreviewThumb PmenuThumb
hi default link UfoPreviewWinBar UfoFoldedBg
hi default link UfoPreviewCursorLine Visual
hi default link UfoFoldedEllipsis Comment
hi default link UfoCursorFoldedLine CursorLine
```

- `UfoFoldedFg`: Foreground for raw text of folded line.
- `UfoFoldedBg`: Background of folded line.
- `UfoPreviewSbar`: Scroll bar of preview window, only take effect if the border is missing right
  horizontal line, like `border = 'none'`.
- `UfoPreviewCursorLine`: Highlight current line in preview window if it isn't the start of folded
  lines.
- `UfoPreviewWinBar`: Virtual winBar of preview window.
- `UfoPreviewThumb`: Thumb of preview window.
- `UfoFoldedEllipsis`: Ellipsis at the end of folded line, invalid if `fold_virt_text_handler` is
  set.
- `UfoCursorFoldedLine`: Highlight the folded line under the cursor

## Advanced configuration

Configuration can be found at [example.lua](./doc/example.lua)

### Customize configuration

```lua
local ftMap = {
    vim = 'indent',
    python = {'indent'},
    git = ''
}
require('ufo').setup({
    open_fold_hl_timeout = 150,
    close_fold_kinds_for_ft = {
        default = {'imports', 'comment'},
        json = {'array'},
        c = {'comment', 'region'}
    },
    close_fold_current_line_for_ft = {
        default = true,
        c = false
    },
    preview = {
        win_config = {
            border = {'', '─', '', '', '', '─', '', ''},
            winhighlight = 'Normal:Folded',
            winblend = 0
        },
        mappings = {
            scrollU = '<C-u>',
            scrollD = '<C-d>',
            -- Leave [f and ]f available for parent and child navigation.
            jumpTop = 'gg',
            jumpBot = 'G'
        }
    },
    provider_selector = function(bufnr, filetype, buftype)
        -- An unlisted filetype uses the default LSP/indent chain.
        return ftMap[filetype]
    end
})
vim.keymap.set('n', 'zR', require('ufo').openAllFolds)
vim.keymap.set('n', 'zM', require('ufo').closeAllFolds)
vim.keymap.set('n', 'zr', require('ufo').openFoldsExceptKinds)
vim.keymap.set('n', 'zm', require('ufo').closeFoldsWith) -- closeAllFolds == closeFoldsWith(0)
vim.keymap.set('n', 'K', function()
    local winid = require('ufo').peekFoldedLinesUnderCursor()
    if not winid then
        -- For coc.nvim, use vim.fn.CocActionAsync('definitionHover') here.
        vim.lsp.buf.hover()
    end
end)
```

### Customize fold text

This handler adds the number of hidden lines to the fold header.

<p align="center">
    <img width="864px" src=https://user-images.githubusercontent.com/17562139/174121926-e90a962d-9fc9-428a-bd53-274ed392c68d.png>
</p>

```lua
local handler = function(virtText, lnum, endLnum, width, truncate)
    local newVirtText = {}
    local suffix = (' 󰁂 %d '):format(endLnum - lnum)
    local sufWidth = vim.fn.strdisplaywidth(suffix)
    local targetWidth = width - sufWidth
    local curWidth = 0
    for _, chunk in ipairs(virtText) do
        local chunkText = chunk[1]
        local chunkWidth = vim.fn.strdisplaywidth(chunkText)
        if targetWidth > curWidth + chunkWidth then
            table.insert(newVirtText, chunk)
        else
            chunkText = truncate(chunkText, targetWidth - curWidth)
            local hlGroup = chunk[2]
            table.insert(newVirtText, {chunkText, hlGroup})
            chunkWidth = vim.fn.strdisplaywidth(chunkText)
            -- str width returned from truncate() may less than 2nd argument, need padding
            if curWidth + chunkWidth < targetWidth then
                suffix = suffix .. (' '):rep(targetWidth - curWidth - chunkWidth)
            end
            break
        end
        curWidth = curWidth + chunkWidth
    end
    table.insert(newVirtText, {suffix, 'MoreMsg'})
    return newVirtText
end

-- global handler
-- `handler` is the 2nd parameter of `setFoldVirtTextHandler`,
-- check out `./lua/ufo.lua` and search `setFoldVirtTextHandler` for detail.
require('ufo').setup({
    fold_virt_text_handler = handler
})

-- buffer scope handler
-- will override global handler if it is existed
-- local bufnr = vim.api.nvim_get_current_buf()
-- require('ufo').setFoldVirtTextHandler(bufnr, handler)
```

## Sponsors

A special thanks to [zmto](https://zmto.com) for sponsoring nvim-ufo! Their support is greatly appreciated and helps drive the project forward.

## Feedback

- If you get an issue or come up with an awesome idea, don't hesitate to open an issue in github.
- If you think this plugin is useful or cool, consider rewarding it a star.

## License

The project is licensed under a BSD-3-clause license. See [LICENSE](./LICENSE) file for details.
