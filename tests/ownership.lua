local api = vim.api
local ufo = require('ufo')
local fold = require('ufo.fold')
local promise = require('ufo.promise')
local buf = api.nvim_get_current_buf()
local replies, cancellations = {}, {}
local client = {id = 1}

function client:request(method, _, reply, id)
    assert(method == 'textDocument/foldingRange' and id == buf)
    table.insert(replies, reply)
    return true, #replies
end

function client:cancel_request(id)
    table.insert(cancellations, id)
    -- A cancellation may synchronously re-enter the response handler.
    replies[id]({code = vim.lsp.protocol.ErrorCodes.RequestCancelled})
end

local function signal(event, id)
    api.nvim_exec_autocmds(event, {buffer = buf, data = {client_id = id}})
end

local function barrier()
    local done
    vim.schedule(function() done = true end)
    assert(vim.wait(1000, function() return done end))
end

local function run()
    local clients = {}
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.lsp.get_clients = function(filter)
        assert(filter.method == 'textDocument/foldingRange')
        return clients
    end
    vim.wo.foldlevel = 99
    api.nvim_buf_set_lines(buf, 0, -1, true, {'root', '  child', 'end', 'tail'})
    ufo.setup()
    local fb = fold.get(buf)
    assert(vim.wait(1500, function() return fb.selectedProvider == 'indent' end))
    clients = {client}
    signal('LspAttach', client.id)
    barrier()
    assert(#replies == 1)
    signal('LspDetach', client.id)
    signal('LspAttach', client.id)
    barrier()
    assert(#replies == 2 and vim.deep_equal(cancellations, {1}), 'duplicate refresh or missing cancellation')
    replies[2](nil, {{startLine = 1, endLine = 3}})
    assert(vim.wait(1500, function() return fb.selectedProvider == 'lsp' end))
    replies[1](nil, {{startLine = 0, endLine = 1}})
    clients = {client, {id = 2}}
    local pending = fold.update(buf)
    local settled = false
    ufo.disableFold(buf)
    assert(cancellations[2] == 3)
    pending:thenCall(function() settled = true end)
    assert(vim.wait(1000, function() return settled end), 'cancelled update never settled')
    assert(fb.foldRanges[1].startLine == 1)
    -- Calls made through the public API belong to the caller, even on detach.
    local public = assert(ufo.getFolds(buf, 'lsp'))
    assert(getmetatable(public) == promise)
    ufo.detach(buf)
    assert(#cancellations == 2)
    local result, finished, recovered
    public:thenCall(function(ranges)
        result = ranges
        error('recover me')
    end):catch(function(err)
        assert(tostring(err):find('recover me', 1, true))
        return promise.resolve(42)
    end):finally(function() finished = true end):thenCall(function(value)
        recovered = value
    end)
    replies[4](nil, {})
    assert(not finished, 'synchronous promise callback')
    replies[4](nil, {{startLine = 0, endLine = 2}})
    assert(vim.wait(1000, function() return recovered ~= nil end))
    assert(finished and recovered == 42 and #result == 0)
    ufo.disable()

    local reject, called
    ufo.setup({provider_selector = {
        function()
            return promise.new(function(_, fail) reject = fail end)
        end,
        function() called = true end
    }})
    local obsolete = fold.update(buf)
    ufo.detach(buf)
    reject('UfoFallbackException')
    local done
    obsolete:thenCall(function() done = true end)
    assert(vim.wait(1000, function() return done end))
    assert(not called, 'fallback started after detach')
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('LSP request ownership checks passed')
vim.cmd('qa!')
