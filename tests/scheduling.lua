local api = vim.api
local ufo = require('ufo')
local fold = require('ufo.fold')
local preview = require('ufo.preview')
local promise = require('ufo.promise')
local buf = api.nvim_get_current_buf()

local function drain()
    local done
    vim.schedule(function() done = true end)
    assert(vim.wait(1000, function() return done end))
end

local function checkAttachment()
    local calls = 0
    local opts = {provider_selector = {function(id)
        if id == buf then calls = calls + 1 end
        return {}
    end}}
    -- Start after synchronous window setup, without a fixed wall-clock wait.
    ufo.setup(opts)
    assert(calls == 0)
    drain()
    assert(calls == 1, 'first refresh missed the next editor turn')
    ufo.disable()

    ufo.setup(opts)
    vim.wo.foldmethod = 'marker'
    drain()
    assert(calls == 1, 'overrode a native marker window')
    ufo.disable()
    vim.wo.foldmethod = 'manual'

    -- Replacing setup or applying explicit ranges must retire queued work.
    ufo.setup(opts)
    ufo.setup(opts)
    ufo.applyFolds(buf, {{startLine = 0, endLine = 1}})
    drain()
    assert(calls == 1 and vim.fn.foldlevel(2) == 1)
    ufo.disable()

    -- A rapid switch can hide a new buffer before its initial refresh.
    ufo.setup(opts)
    local other = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(other)
    drain()
    assert(calls == 1, 'queried a hidden buffer on attachment')
    api.nvim_set_current_buf(buf)
    drain()
    assert(calls == 2, 'first visible window never requested folds')
    api.nvim_buf_delete(other, {force = true})
    ufo.disable()
end

local function checkQueuedEdits()
    local calls = 0
    ufo.setup({provider_selector = {function()
        calls = calls + 1
        return {}
    end}})
    drain()
    assert(calls == 1)
    -- A write flushes the timer, but its callback still needs an editor turn.
    api.nvim_exec_autocmds('BufWritePost', {buffer = buf})
    ufo.applyFolds(buf, {{startLine = 0, endLine = 1}})
    drain()
    assert(calls == 1 and vim.fn.foldlevel(2) == 1, 'a queued write superseded explicit folds')

    api.nvim_exec_autocmds('BufWritePost', {buffer = buf})
    api.nvim_exec_autocmds('BufWritePost', {buffer = buf})
    drain()
    assert(calls == 2, 'multiple queued writes ran for one buffer')
    ufo.disable()
end

local function checkProvider()
    local complete, order = nil, {}
    local function provider()
        table.insert(order, 'provider')
        return promise.new(function(resolve)
            complete = resolve
        end)
    end
    ufo.setup({provider_selector = {provider}})
    local done
    fold.update(buf):thenCall(function()
        assert(not vim.in_fast_event())
        table.insert(order, 'applied')
        done = true
    end)
    assert(vim.deep_equal(order, {'provider'}))
    local reply = assert(complete)
    local timer = assert(vim.uv.new_timer())
    timer:start(0, 0, function()
        timer:close()
        reply({{startLine = 0, endLine = 2}})
        reply({})
        table.insert(order, 'reply')
    end)
    assert(vim.wait(1000, function() return done end))
    assert(vim.deep_equal(order, {'provider', 'reply', 'applied'}))
    assert(vim.fn.foldlevel(2) == 1)
    ufo.disable()
end

local function checkPreview()
    local lines = {}
    for i = 1, 3200 do lines[i] = 'line ' .. i end
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    ufo.setup({provider_selector = function() return '' end})
    ufo.applyFolds(buf, {{startLine = 0, endLine = #lines - 1}})
    vim.cmd('1foldclose')
    api.nvim_win_set_cursor(0, {1, 0})
    local first = assert(ufo.peekFoldedLinesUnderCursor())
    local scratch = api.nvim_win_get_buf(first)
    vim.cmd('normal q')
    local second = assert(ufo.peekFoldedLinesUnderCursor())
    assert(not api.nvim_buf_is_valid(scratch))
    local timer = preview.renderTimer
    assert(timer and timer:is_active(), 'missing deferred highlight batch')
    -- The old WinClosed cleanup must leave the second preview alone.
    drain()
    assert(api.nvim_win_is_valid(second))
    api.nvim_buf_set_lines(buf, 3, 4, false, {'changed'})
    assert(vim.wait(1000, function() return not api.nvim_win_is_valid(second) end),
        'preview kept a stale snapshot after a source edit')
    assert(timer:is_closing() and not preview.renderTimer)
    assert(vim.fn.maparg('q', 'n') == '')
    vim.cmd('split')
    vim.cmd('silent! 1foldclose')
    local source = api.nvim_get_current_win()
    local win = assert(ufo.peekFoldedLinesUnderCursor())
    api.nvim_win_close(source, true)
    assert(vim.wait(1000, function() return not api.nvim_win_is_valid(win) end))
    ufo.disable()
end

local function run()
    vim.wo.foldlevel = 99
    api.nvim_buf_set_lines(buf, 0, -1, false, {'root', '  child', 'end'})
    checkAttachment()
    checkQueuedEdits()
    checkProvider()
    checkPreview()
    assert(not package.loaded.async and rawget(_G, 'await') == nil)
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Scheduling and preview checks passed')
vim.cmd('qa!')
