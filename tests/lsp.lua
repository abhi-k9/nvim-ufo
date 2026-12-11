local api = vim.api
local lsp = vim.lsp
local ufo = require('ufo')
local fold
local attached = {}
local requests = {}

-- Model the native client registry. Exercise UFO's actual event handlers, provider
-- selection, request callback, fallback chain and application of ranges.
---@diagnostic disable-next-line: duplicate-set-field
lsp.get_clients = function(filter)
    assert(filter.method == 'textDocument/foldingRange')
    local client = attached[filter.bufnr]
    return client and {client} or {}
end

local function clientFor(buf)
    local client = {server_capabilities = {foldingRangeProvider = true}}
    function client:request(method, params, callback, requestedBuf)
        assert(method == 'textDocument/foldingRange' and requestedBuf == buf)
        table.insert(requests, buf)
        callback(nil, {{startLine = 0, endLine = 2}})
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
    waitFor(first, 'indent')
    vim.cmd('new')
    local second = api.nvim_get_current_buf()
    vim.bo.filetype = 'lua'
    api.nvim_buf_set_lines(second, 0, -1, true, {'root', '  nested', 'end'})
    waitFor(second, 'indent')
    attached[first] = clientFor(first)
    api.nvim_exec_autocmds('LspAttach', {buffer = first})
    waitFor(first, 'lsp')
    assert(fold.get(second).selectedProvider == 'indent' and requests[#requests] == first)
    -- Neovim fires LspDetach before removing the client from the registry.
    api.nvim_exec_autocmds('LspDetach', {buffer = first})
    attached[first] = nil
    waitFor(first, 'indent')
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('LSP attachment checks passed')
vim.cmd('qa!')
