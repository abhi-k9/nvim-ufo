local api = vim.api
local ufo = require('ufo')
local fold = require('ufo.fold')
local preview = require('ufo.preview')
local promise = require('promise')
local buf = api.nvim_get_current_buf()

local function checkProvider()
    local complete, order = nil, {}
    local function provider()
        table.insert(order, 'provider')
        return promise(function(resolve)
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
    local drained
    vim.schedule(function() drained = true end)
    assert(vim.wait(1000, function() return drained end) and api.nvim_win_is_valid(second))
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
    checkProvider()
    checkPreview()
    assert(not package.loaded.async and _G.await == nil)
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Scheduling and preview checks passed')
vim.cmd('qa!')
