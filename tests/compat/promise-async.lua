-- Run separately with the pinned promise-async checkout on runtimepath.
-- A host can still use the external library for its own providers.
local api = vim.api
local ufo = require('ufo')
local promise = require('ufo.promise')

local function read(p)
    local done, value, failure
    p:thenCall(function(result)
        done, value = true, result
    end, function(err)
        done, failure = true, err
    end)
    assert(vim.wait(1000, function() return done end))
    assert(not failure, vim.inspect(failure))
    return value
end

local function run()
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(buf, 0, -1, true, {'header', '  child', 'end'})
    local ranges = {{startLine = 0, endLine = 2}}
    local getClients = vim.lsp.get_clients
    local client = {}
    function client:request(_, _, reply)
        vim.schedule(function() reply(nil, ranges) end)
        return true, 1
    end
    vim.lsp.get_clients = function() return {client} end

    ufo.setup()
    ufo.disableFold(buf)
    local standalone = ufo.getFolds(buf, 'lsp')
    assert(not package.loaded.promise, 'UFO loaded an optional plugin')
    local legacy = require('promise')
    local async = require('async')
    -- The optional library exports the same wait function it injects as await.
    local wait = assert(rawget(async, 'wait'))
    local public = ufo.getFolds(buf, 'lsp')
    assert(getmetatable(public) == legacy, 'caller expected the original promise type')
    assert(read(async(function() return wait(public) end))[1].endLine == 2)
    assert(read(legacy.resolve(standalone))[1].endLine == 2)
    assert(read(promise.resolve(legacy.resolve(42))) == 42)
    assert(type(ufo.getFolds(buf, 'indent')[1].endLine) == 'number')

    local function miss() return legacy.reject('UfoFallbackException') end
    local function hit()
        return legacy(function(resolve)
            vim.schedule(function() resolve(ranges) end)
        end)
    end
    local provider = require('ufo.provider')
    local result = read(provider:requestFoldingRange({miss, hit}, buf))
    assert(result[1] == hit and result[2] == ranges)
    ufo.disable()
    vim.lsp.get_clients = getClients
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('External promise compatibility checks passed')
vim.cmd('qa!')
