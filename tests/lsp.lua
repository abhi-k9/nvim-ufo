local api = vim.api
local ufo = require('ufo')
local fold
local attached = {}
local requests = {}

local function clientFor(buf)
    local client = {server_capabilities = {foldingRangeProvider = true}}
    function client:request(method, params, callback, requestedBuf)
        assert(method == 'textDocument/foldingRange' and requestedBuf == buf)
        table.insert(requests, buf)
        callback(nil, {{}, {startLine = 1, endLine = 999}, {startLine = 0, endLine = 2}})
        return true, 1
    end
    return client
end

local function waitFor(buf, selected)
    assert(vim.wait(5000, function()
        local fb = fold.get(buf)
        return fb and fb.selectedProvider == selected
    end), 'expected ' .. selected .. ' for buffer ' .. buf)
end

local function run()
    local first = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(first, 0, -1, true, {'root', '  nested', 'end'})
    vim.bo.filetype = 'lua'
    ufo.setup({provider_selector = function() return {'lsp', 'indent', 'marker'} end})
    fold = require('ufo.fold')
    -- A missing adapter must fall through immediately on every request.
    -- Exercise this before touching vim.lsp, which loads it lazily.
    assert(vim.wait(1000, function() return fold.get(first).selectedProvider == 'indent' end))
    local done
    fold.update(first):thenCall(function() done = true end)
    assert(vim.wait(1000, function() return done end), 'repeated LSP fallback stalled')

    -- Model the registry while exercising the actual attach/detach events.
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.lsp.get_clients = function(filter)
        assert(filter.method == 'textDocument/foldingRange')
        local client = attached[filter.bufnr]
        return client and {client} or {}
    end
    vim.cmd('1foldclose')
    api.nvim_exec_autocmds('LspAttach', {buffer = first, data = {client_id = 9}})
    local drained
    vim.schedule(function() drained = true end)
    assert(vim.wait(1000, function() return drained end))
    assert(not fold.get(first).currentRequest and vim.fn.foldclosed(1) == 1,
        'hover-only client refreshed closed folds')
    vim.cmd('new')
    local second = api.nvim_get_current_buf()
    vim.bo.filetype = 'lua'
    api.nvim_buf_set_lines(second, 0, -1, true, {'root', '  nested', 'end'})
    waitFor(second, 'indent')
    attached[first] = clientFor(first)
    api.nvim_exec_autocmds('LspAttach', {buffer = first})
    waitFor(first, 'lsp')
    assert(#fold.get(first).foldRanges == 1 and fold.get(first).foldRanges[1].endLine == 2)
    assert(fold.get(second).selectedProvider == 'indent' and requests[#requests] == first)
    -- Neovim fires LspDetach before removing the client from the registry.
    api.nvim_exec_autocmds('LspDetach', {buffer = first})
    attached[first] = nil
    waitFor(first, 'indent')
    -- Coc readiness applies to both buffers, even after native LSP was used.
    local coc = require('ufo.provider.lsp.coc')
    local original = vim.fn.CocActionAsync
    vim.fn.CocActionAsync = function(_, _, _, callback)
        callback('Plugin not ready')
    end
    coc.handleInitNotify()
    local doneFallback
    fold.update(first):thenCall(function() doneFallback = true end)
    assert(vim.wait(1000, function() return doneFallback end))
    assert(fold.get(first).selectedProvider == 'indent', 'Coc startup blocked fallback')
    vim.fn.CocActionAsync = original
    coc.runCommand = function(command)
        assert(command == 'ufo.foldingRange')
        return require('ufo.promise').resolve({{startLine = 0, endLine = 2}})
    end
    coc.handleInitNotify()
    waitFor(first, 'lsp')
    waitFor(second, 'lsp')
    coc.handleDisposeNotify()
    waitFor(first, 'indent')
    waitFor(second, 'indent')
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('LSP attachment checks passed')
vim.cmd('qa!')
