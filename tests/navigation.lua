local api = vim.api
local ufo = require('ufo')
local fold
local function inWindow(win, f)
    return api.nvim_win_call(win, f)
end

local function checkWindowsAndMotions(buf)
    local outer = {startLine = 0, endLine = 9997}
    local tail = {startLine = 9998, endLine = 9999}
    local ranges = {outer, tail}
    local first = api.nvim_get_current_win()
    vim.cmd('vsplit')
    local second = api.nvim_get_current_win()
    assert(ufo.applyFolds(buf, ranges) == second)
    assert(inWindow(first, function() return vim.fn.foldlevel(2) end) == 1)
    vim.cmd('1foldclose')
    inWindow(first, function() vim.cmd('9999foldclose') end)
    ufo.applyFolds(buf, ranges)
    assert(vim.fn.foldclosed(1) == 1 and vim.fn.foldclosed(9999) == -1, 'active split lost fold state')
    inWindow(first, function()
        assert(vim.fn.foldclosed(1) == -1 and vim.fn.foldclosed(9999) == 9999, 'other split lost fold state')
    end)
    vim.wo[second].foldenable = false
    assert(ufo.applyFolds(buf, ranges) == first, 'disabled split blocked its sibling')
    assert(not vim.wo[second].foldenable)
    api.nvim_win_close(second, false)
    ufo.applyFolds(buf, ranges)
    assert(vim.fn.foldclosed(1) == -1 and vim.fn.foldclosed(9999) == 9999)
    vim.cmd('1foldclose')
    api.nvim_win_set_cursor(0, {1, 0})
    -- Count native fold queries to catch a motion probing all 10,000 lines
    -- instead of skipping directly to the end of a closed fold.
    local utils = require('ufo.utils')
    local start, finish = utils.foldClosed, utils.foldClosedEnd
    local calls = 0
    utils.foldClosed = function(...)
        calls = calls + 1
        return start(...)
    end
    utils.foldClosedEnd = function(...)
        calls = calls + 1
        return finish(...)
    end
    ufo.goNextClosedFold()
    assert(api.nvim_win_get_cursor(0)[1] == 9999 and calls <= 3)
    ufo.goPreviousClosedFold()
    assert(api.nvim_win_get_cursor(0)[1] == 1 and calls <= 4)
    utils.foldClosed, utils.foldClosedEnd = start, finish
end

local function checkNestedSplits(buf)
    vim.cmd('silent! %foldopen!')
    local first = api.nvim_get_current_win()
    vim.cmd('vsplit')
    local second = api.nvim_get_current_win()
    local ranges = {{startLine = 1, endLine = 3}, {startLine = 1, endLine = 6}}
    ufo.applyFolds(buf, ranges)
    vim.cmd('2foldclose | 2foldclose')
    local updated = {{startLine = 1, endLine = 3}, {startLine = 1, endLine = 7}}
    ufo.applyFolds(buf, updated)
    assert(vim.fn.foldclosedend(2) == 8, 'closed fold kept its obsolete endpoint')
    assert(inWindow(first, function() return vim.fn.foldclosed(2) == -1 and vim.fn.foldlevel(8) == 1 end))
    api.nvim_win_close(first, false)
    ufo.applyFolds(buf, updated)
    ufo.applyFolds(buf, updated)
    assert(api.nvim_get_current_win() == second and vim.fn.foldclosedend(2) == 8)
    vim.cmd('2foldopen')
    assert(vim.fn.foldclosedend(2) == 4, 'lost closed child sharing its parent header')
    ufo.applyFolds(buf, {})
    assert(vim.fn.foldlevel(2) == 0, 'removed provider range survived the update')
end

local function checkPreview()
    vim.cmd('enew!')
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(buf, 0, -1, true, {'outer', '  child', '    body', '  end', '  sibling', 'end', 'after'})
    vim.wo.foldlevel = 99
    local ranges = {{startLine = 1, endLine = 3}, {startLine = 0, endLine = 5}}
    ufo.applyFolds(buf, ranges)
    vim.cmd('1foldclose')
    api.nvim_win_set_cursor(0, {1, 0})
    local source = api.nvim_get_current_win()
    local win = assert(ufo.peekFoldedLinesUnderCursor(true, false))
    local scratch = api.nvim_win_get_buf(win)
    local function text()
        return api.nvim_buf_get_lines(scratch, 0, -1, false)
    end
    assert(#text() == 6)
    vim.cmd('normal ]f')
    assert(#text() == 3 and text()[1] == '  child', 'child mapping did not change the preview')
    assert(api.nvim_get_current_win() == win and api.nvim_win_get_cursor(source)[1] == 1)
    assert(vim.inspect(api.nvim_win_get_config(win).title):find('outer › child', 1, true))
    vim.cmd('normal [f')
    assert(#text() == 6 and api.nvim_win_get_cursor(win)[1] == 2, 'parent lost the child position')
    vim.cmd('normal ]f')
    api.nvim_win_set_cursor(win, {2, 2})
    require('ufo.lib.event'):emit('OnBufRemap', scratch, 'trace')
    assert(api.nvim_get_current_win() == source and api.nvim_win_get_cursor(source)[1] == 3, 'wrong trace line')
    require('ufo.preview').close()
end

local function checkProviders(buf)
    local provider = require('ufo.provider')
    local promise = require('ufo.promise')
    local order = {}
    local function miss()
        table.insert(order, 1)
        error('UfoFallbackException')
    end
    local function asyncMiss()
        table.insert(order, 2)
        return promise.reject('UfoFallbackException')
    end
    local function empty()
        table.insert(order, 3)
        return {}
    end
    local function broken()
        error('provider failed')
    end
    local function result(chain)
        local done, value, failure
        provider:requestFoldingRange(chain, buf):thenCall(function(res)
            done, value = true, res
        end, function(err)
            done, failure = true, err
        end)
        assert(vim.wait(2000, function() return done end))
        return value, failure
    end
    local res = assert(result({miss, asyncMiss, empty, broken}))
    assert(res[1] == empty and #res[2] == 0 and vim.deep_equal(order, {1, 2, 3}))
    res = assert(result({miss, asyncMiss}))
    assert(res[2] == nil)
    local _, err = result({miss, broken, empty})
    assert(tostring(err):find('provider failed', 1, true))
end

local function checkClosedWindow(buf)
    local live = api.nvim_get_current_win()
    vim.cmd('tabnew')
    local closed = api.nvim_get_current_win()
    vim.cmd('tabclose')
    -- Replay a stale window snapshot with a real invalidated handle.
    local list = api.nvim_list_wins
    local function staleWindows()
        return {closed, live}
    end
    api.nvim_list_wins = staleWindows
    local ok, win, others = pcall(require('ufo.utils').getWinByBuf, buf)
    api.nvim_list_wins = list
    assert(ok and win == live and not others, tostring(win))
end

local function run()
    local buf = api.nvim_get_current_buf()
    checkClosedWindow(buf)
    local lines = {}
    for i = 1, 10000 do lines[i] = tostring(i) end
    api.nvim_buf_set_lines(buf, 0, -1, true, lines)
    vim.wo.foldlevel = 99
    ufo.setup({provider_selector = {'indent', 'treesitter', 'marker'}})
    fold = require('ufo.fold')
    ufo.disableFold(buf)
    local fb = fold.get(buf)
    local manager = require('ufo.fold.manager')
    manager:isFoldMethodsDisabled(fb)
    assert(vim.deep_equal(fb.providers, {'indent', 'treesitter', 'marker'}))
    checkProviders(buf)
    checkWindowsAndMotions(buf)
    checkNestedSplits(buf)
    ufo.detach(buf)
    checkPreview()

    -- Buffer IDs can have gaps. Disabling UFO must still restore the later window.
    local window = require('ufo.decorator').winSessions[api.nvim_get_current_win()]
    window:setCursorFoldedLineHighlight()
    assert(vim.wo.winhl:find('CursorLine:UfoCursorFoldedLine', 1, true))
    ufo.disable()
    assert(not vim.wo.winhl:find('CursorLine:UfoCursorFoldedLine', 1, true))
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Navigation and provider checks passed')
vim.cmd('qa!')
