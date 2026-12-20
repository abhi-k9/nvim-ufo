# Working on nvim-ufo

## Run a fold from your checkout

With Git and Neovim on your PATH, clone UFO and run it directly. These commands
use Bash, including Git Bash on Windows. CI runs Neovim 0.12.0, 0.12.7 and
0.13.0 on Linux, plus 0.12.7 on macOS and Windows.

```sh
git clone https://github.com/abhi-k9/nvim-ufo.git
cd nvim-ufo
nvim -u NONE -i NONE --cmd 'set rtp^=.' lua/ufo/main.lua
```

This loads the checkout directly through Neovim's `runtimepath`. In that session, enter these commands.

```vim
:setlocal shiftwidth=4 foldlevel=99
:lua require('ufo').setup({provider_selector = {'indent'}})
:/^function M\.enable()
```

Run `:UfoInspect` and look for `Selected provider: indent`. At the function header, press `zc` to close it, then `zo` to open it. The indentation provider makes this example work without a parser or language server. Restart the session after editing a module so Lua loads your changes.

## Format a change

Follow [.editorconfig](.editorconfig) and nearby code. Use four spaces,
single quotes where practical and compact tables such as `{bufnr = buf}`.
[.stylua.toml](.stylua.toml) gives StyLua the LuaJIT syntax, quoting and
indentation settings explicitly. It preserves existing one-line statements
and optional call parentheses.

Use `stylua --check --verify path/to/file.lua` to review suggestions
(tested with StyLua 2.7.0). StyLua does not implement the EditorConfig
setting for compact tables. It also changes wrapping and trailing commas.
Keep unrelated lines intact and check the patch with `git diff --check`.
A whole-tree StyLua check is advisory.

## Follow an edit through the plugin

1. [The public API](lua/ufo.lua) passes setup options to [the configuration module](lua/ufo/config.lua). [Startup](lua/ufo/main.lua) registers editor events and their listeners before [the buffer manager](lua/ufo/bufmanager.lua) attaches buffers already on screen.
2. [The buffer model](lua/ufo/model/buffer.lua) receives Neovim's `on_lines` callback. It records the changedtick and sends `BufLinesChanged` to consumers such as the [indent provider](lua/ufo/provider/indent.lua). Separately, the editor's `TextChanged` event schedules [Fold.update](lua/ufo/fold/init.lua), which groups rapid edits into one request.
3. [The provider chain](lua/ufo/provider/init.lua) accepts ranges, a promise or a Neovim 0.13+ task. A provider can return `{}` to clear its folds or signal `UfoFallbackException` to try the next provider. Before applying a response, `Fold.update` checks the request identity, buffer identity, filetype, buftype and changedtick. A late response must never overwrite a newer request or an explicit `applyFolds()` call.
4. [The fold manager](lua/ufo/fold/manager.lua) stores the provider result on the buffer, then visits eligible windows. Two splits can have different folds closed over the same text. Row insertions and deletions move each distinct snapshot of previously applied ranges. Matching those bounds against the window distinguishes provider folds from manual folds. The manager recovers each window's closed ranges before [the driver](lua/ufo/fold/driver.lua) rebuilds its manual folds. A buffer extmark can track a closed header across edits, but it has only one endpoint per header and is shared by every split.
5. On redraw, [the decorator](lua/ufo/decorator.lua) caches visible headers on the [window](lua/ufo/model/window.lua). The [renderer](lua/ufo/render/init.lua) combines highlights and inline text. Compare their contents after redraw because an extmark can change in place. A width, conceal level, handler, syntax or fold kind change can also invalidate a header without changing the text.
6. The [preview](lua/ufo/preview/init.lua) uses the source window's header and owns its scratch buffers and temporary mappings. Trace translates the selected scratch line back to its source line.

The fold driver resolves its optional native symbols before changing any
folds. If a symbol is unavailable, the Ex driver builds inner folds first.
Keep ordering in the driver so custom providers work in either case and
caller-owned tables keep their original order.

### Buffer ownership and memory

Neovim holds the callbacks registered by `nvim_buf_attach` until unload or
until a callback returns true. UFO looks up the current model by buffer
number. Detach releases that model immediately. If the buffer is reattached
before the next edit, the existing subscription serves the new model. If it
stays detached, the next edit retires the subscription without sending an
event. A real wipe also drops the explicit detach flag after the editor
invalidates the handle. A rename can fire the same event with a valid handle.

The buffer reads requested spans directly from Neovim. Only providers
that scan a buffer build their own per-line results. Closed headers use a
sparse table. After a row change, move the surviving keys to match the
extmarks Neovim has already moved. Use `pairs` to visit these headers because
the first closed fold can be anywhere in the buffer. The indentation and
marker providers share [cache logic](lua/ufo/provider/linecache.lua). Each
owns its results. Move the intact suffix once per edit and mark changed
rows with `false` until the provider next reads them.

## Trace asynchronous work

A fold buffer owns one automatic request, including its time in the queue.
On attachment, `scheduleRefresh` gives synchronous window setup a chance to
choose marker or diff folding. On the next editor turn it checks the token
and looks for an eligible window. If the buffer was hidden in the meantime,
`BufWinEnter` retries when the buffer becomes visible.

An edit waiting on the shared debounce timer has a separate per-buffer
ticket. This lets typing coalesce while a request is in flight. A write
flushes the timer into the editor queue. Check the ticket again there
because `applyFolds()` or another write can run before delivery.

`FoldBuffer:cancelRequest()` invalidates the token before asking the native
LSP client to cancel. Clients can reply during cancellation or never reply.
Settle the local request once in either case. Custom providers and Coc need
no cancellation API. Their old results cannot start fallback or update folds.

### Preview and highlight lifetimes

A preview belongs to the source window, buffer, cursor and closed fold.
The displayed child can have different bounds. Recheck the source after
changing focus because `WinEnter` can close or replace the session. Buffer
callbacks can run under textlock, so schedule cleanup and check the session
again before touching its windows.

Copy window matches once per displayed range. Each positional match uses
the first displayed line as its origin. Only syntax and extmark rendering
use smaller batches around the preview cursor.

Closing a timer cannot retract a callback already on the editor queue.
The preview checks its current render timer before continuing a batch.
Temporary open-fold highlights have independent timers. Remove each timer
from the registry before clearing its extmark or window match IDs.

### Follow a provider result

Start in [the provider chain](lua/ufo/provider/init.lua). It chooses which
provider to call and whether to fall back. [ufo.promise](lua/ufo/promise.lua)
knows how to deliver a value or an error. It has no knowledge of buffers,
folds, LSP clients or cancellation tokens.

1. `promise.new` calls its executor immediately. The first reply owns the
   result, even if it points to more asynchronous work.
2. `adopt` accepts plain values, follows another promise's `thenCall`, or
   subscribes to a Neovim 0.13+ task through `on_complete`. A libuv callback
   can run in a fast event, so move back to the editor loop before calling
   methods on another plugin's result.
3. `settle` schedules each listener with `vim.schedule`. Each `:thenCall`
   creates an independent chain. A thrown error rejects that chain. A missing
   handler passes the original value or error to the next link.

The public LSP result supports `thenCall`, `catch` and `finally`. Only the
[public API](lua/ufo.lua) checks for an already loaded external promise module.
Keep that compatibility logic out of the built-in providers. See the
[ownership tests](tests/ownership.lua) for cancellation and
[promise tests](tests/promise.lua) for callback order and error handling.

## Keep track of coordinates

| Where | Convention | Example |
| --- | --- | --- |
| Provider ranges | Zero-based rows, both endpoints included | `{startLine = 2, endLine = 5}` folds lines 3 through 6. |
| Window folds and cursors | `foldclosed()` and Ex commands use one-based lines. A window cursor has a one-based line and a zero-based byte column. | `3,6fold` creates the same fold. |
| Buffer edits | `nvim_buf_get_lines` and `on_lines` use zero-based rows with an exclusive end. | Read those four lines with `nvim_buf_get_lines(buf, 2, 6, true)`. |
| Fold text | Extmark columns are byte offsets. The virtual text handler receives the available width in screen cells. | A wide character can occupy three UTF-8 bytes and two screen cells. |
| Preview | Scratch line 1 is the first displayed source line. | For a preview starting at source line 3, tracing scratch line 2 jumps to source line 4. |

## Run the tests

From the plugin root, run one suite in a fresh process. A passing run prints a success message and exits with status zero.

```sh
nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -c 'luafile tests/folding.lua'
```

| Suite | Start here when changing |
| --- | --- |
| [attachment.lua](tests/attachment.lua) | Callback ownership, sparse headers, reloads, explicit detach and buffer handle zero |
| [folding.lua](tests/folding.lua) | Asynchronous updates, fallback, empty results and fold text rendering |
| [highlights.lua](tests/highlights.lua) | Cursor and timer cleanup, linked groups, terminal colors and language-specific captures |
| [lifecycle.lua](tests/lifecycle.lua) | Preview ownership, local mappings, window options, inlay hints and setup reloads |
| [lsp.lua](tests/lsp.lua) | Immediate fallback, native client attachment, detachment and Coc readiness |
| [navigation.lua](tests/navigation.lua) | Fold motions, nested preview navigation, trace and provider ordering |
| [ownership.lua](tests/ownership.lua) | Cancellation, reconnects and public promise chains |
| [preview.lua](tests/preview.lua) | Batched highlights, nested ranges, trace ownership and source reloads |
| [promise.lua](tests/promise.lua) | Result delivery, error handling, cycles and native tasks |
| [scheduling.lua](tests/scheduling.lua) | Initial refresh, rapid buffer switches, fast events and preview cleanup |
| [selection.lua](tests/selection.lua) | Filetype changes, buffer flags and late parsers or queries |
| [split-folds.lua](tests/split-folds.lua) | Independent closed folds, cursor positions and viewports after an edit |

Run all standalone suites in fresh Neovim processes with `make test`.
To exercise the Ex driver on a LuaJIT build and the Coc adapter with a
controlled document and server, run these additional checks.

```sh
nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' --cmd 'lua jit=nil' -c 'luafile tests/split-folds.lua'
node --test tests/compat/coc.js
```

### Static checks

Run `make lint` with `nvim` and `lua-language-server` on your PATH. The
Makefile queries that Neovim for its runtime and isolates each diagnostic
run. After editing help, run `nvim --headless -u NONE -i NONE -c 'helptags doc' -c qa`.
The generated tags are ignored. Run `make clean` to remove them.

### Optional compatibility check

Run [this separate test](tests/compat/promise-async.lua) when changing the
public promise API or provider chain. It exercises a configuration that still
uses the external library. From the UFO checkout, use the same revision as CI.

```sh
git clone https://github.com/kevinhwang91/promise-async.git ../promise-async
git -C ../promise-async checkout --detach 119e8961014c9bfaf1487bf3c2a393d254f337e2
nvim --headless -u NONE -i NONE --cmd 'set rtp^=. rtp^=../promise-async' -c 'luafile tests/compat/promise-async.lua'
```

## Measure performance

Run each benchmark in a fresh process. Keep timing results separate from suite outcomes.

- [attachment.lua](benchmarks/attachment.lua) measures 36 detach/attach, disable/enable and setup cycles on 20,000 lines, then a 300,000-line buffer with providers disabled. It drains scheduled refreshes and forces two full collections before each snapshot. The JSON includes Lua heap and process RSS in KiB, synchronous setup, mean cycle and first-edit times in microseconds, registrations and first-edit callbacks. RSS includes Neovim's text storage and allocator overhead. Compare the change from each workload's own baseline.
- [split-folds.lua](benchmarks/split-folds.lua) measures dense and sparse buffers. Each result is the median of 101 samples after 20 warm-ups. The apply-only cases edit a character before timing. Two-window cases also close alternating folds in each split. The row-shift case includes the insertion or deletion above the folds so the measurement covers `on_lines` and application.
- [provider.lua](benchmarks/provider.lua) measures elapsed time from setup to the first rendered header without a language server. It then reports the median of three updates through redraw. Calling `Fold.update` directly excludes the edit debounce.

On PRs, the Linux 0.13.0 job in the [workflow](.github/workflows/test.yml) runs the candidate's benchmark scripts against both revisions with the same Neovim. Only the base gets the pinned external library on its runtime path so older revisions still load. The order is ABBA then BAAB, with A for the PR base and B for the candidate. Compare the four per-revision medians for each workload on the same runner. No timing threshold determines success.

```sh
nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -c 'luafile benchmarks/attachment.lua'
nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -c 'luafile benchmarks/split-folds.lua'
nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -c 'luafile benchmarks/provider.lua'
```

Pull requests, pushes to `main` and manual runs verify the same five platform and version combinations, including the standalone and optional dependency tests. Only a PR has a base revision for benchmarks. When updating the matrix, copy the SHA-256 digest for each matching release archive and check the workflow with `actionlint`. The fork uses read-only checks and does not upload to LuaRocks.

## Diagnose a missing fold

Start in the affected window. `:UfoInspect` reports the buffer's provider chain, selected provider and fold status. `:setlocal foldenable? foldmethod? foldlevel?` shows that window's options. Compare `:echo foldlevel(line('.'))` (nesting depth) and `:echo foldclosed(line('.'))` (the closed header or `-1`). These checks distinguish a missing range from a fold that is present and open.

For a request that arrives late or falls back unexpectedly, set `UFO_LOG=debug` in the environment before starting Neovim. Run `:lua print(require('ufo.lib.log').path)` to locate the log. The default level is `warn`. Review logs and screenshots for private paths, source text and credentials before sharing a [bug report](.github/ISSUE_TEMPLATE/bug_report.yml).
