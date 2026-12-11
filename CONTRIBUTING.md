# Working on nvim-ufo

## Run a fold from your checkout

With Git and Neovim on your PATH, clone the plugin and its Lua dependency side by side. The commands below use Bash, including Git Bash on Windows. CI runs Neovim 0.12.6 on Linux, macOS and Windows, and 0.13.0 on Linux.

```sh
git clone https://github.com/abhi-k9/nvim-ufo.git
git clone https://github.com/kevinhwang91/promise-async.git
cd nvim-ufo
nvim -u NONE -i NONE --cmd 'set rtp^=. rtp^=../promise-async' lua/ufo/main.lua
```

This loads the checkout directly through Neovim's `runtimepath`. In that session, enter these commands.

```vim
:setlocal shiftwidth=4 foldlevel=99
:lua require('ufo').setup({provider_selector = {'indent'}})
:/^function M\.enable()
```

Run `:UfoInspect` and look for `Selected provider: indent`. At the function header, press `zc` to close it, then `zo` to open it. The indentation provider makes this example work without a parser or language server. Restart the session after editing a module so Lua loads your changes.

## Follow an edit through the plugin

1. [The public API](lua/ufo.lua) passes setup options to [the configuration module](lua/ufo/config.lua). [Startup](lua/ufo/main.lua) registers editor events and their listeners before [the buffer manager](lua/ufo/bufmanager.lua) attaches buffers already on screen.
2. [The buffer model](lua/ufo/model/buffer.lua) receives Neovim's `on_lines` callback. It updates its line cache and sends `BufLinesChanged` to consumers such as the [indent provider](lua/ufo/provider/indent.lua). Separately, the editor's `TextChanged` event schedules [Fold.update](lua/ufo/fold/init.lua), which groups rapid edits into one request.
3. [The provider chain](lua/ufo/provider/init.lua) accepts a list of ranges or a promise for that list. A provider can return `{}` to clear its folds or signal `UfoFallbackException` to try the next provider. Before applying a response, `Fold.update` checks the request identity, buffer identity, filetype, buftype and changedtick. A late response must never overwrite the result of a newer request.
4. [The fold manager](lua/ufo/fold/manager.lua) stores the provider result on the buffer, then visits eligible windows. Two splits can have different folds closed over the same text. The manager recovers each window's closed ranges before [the driver](lua/ufo/fold/driver.lua) rebuilds its manual folds. A buffer extmark can track a closed header across edits, but it has only one endpoint per header and is shared by every split.
5. On redraw, [the decorator](lua/ufo/decorator.lua) finds visible fold headers. [The renderer](lua/ufo/render/init.lua) combines highlights and inline text into the chunks shown on a closed fold. For a peek, [the preview](lua/ufo/preview/init.lua) copies source lines into a scratch buffer. Trace translates the selected scratch line back to its source line.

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
nvim --headless -u NONE -i NONE --cmd 'set rtp^=. rtp^=../promise-async' -c 'luafile tests/folding.lua'
```

| Suite | Start here when changing |
| --- | --- |
| [folding.lua](tests/folding.lua) | Asynchronous updates, fallback, empty results and fold text rendering |
| [lsp.lua](tests/lsp.lua) | Native client attachment, detachment and provider selection |
| [navigation.lua](tests/navigation.lua) | Fold motions, nested preview navigation, trace and provider ordering |
| [split-folds.lua](tests/split-folds.lua) | Independent closed folds, cursor positions and viewports after an edit |

Run the full suite with the same runtime paths. Each script starts with fresh buffers, mappings and provider state.

```sh
for suite in tests/*.lua; do
  nvim --headless -u NONE -i NONE --cmd 'set rtp^=. rtp^=../promise-async' -c "luafile $suite" || exit 1
done
```

For changes to fold application, run the dense and sparse workloads with Neovim 0.12.6. Each reports the median time for a full post-edit application in one and two windows. CI runs the benchmark against both sides of a pull request on the same runner. The supported test matrix and pinned dependency revision are in the [workflow](.github/workflows/test.yml).

```sh
nvim --headless -u NONE -i NONE --cmd 'set rtp^=. rtp^=../promise-async' -c 'luafile benchmarks/split-folds.lua'
```

## Diagnose a missing fold

Start in the affected window. `:UfoInspect` reports the buffer's provider chain, selected provider and fold status. `:setlocal foldenable? foldmethod? foldlevel?` shows that window's options. Compare `:echo foldlevel(line('.'))` (nesting depth) and `:echo foldclosed(line('.'))` (the closed header or `-1`). These checks distinguish a missing range from a fold that is present and open.

For a request that arrives late or falls back unexpectedly, set `UFO_LOG=debug` in the environment before starting Neovim. Run `:lua print(require('ufo.lib.log').path)` to locate the log. The [user reference](doc/ufo.txt) describes the commands, configuration and public API.
