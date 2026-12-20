local api = vim.api
local ufo = require('ufo')

local function snapshot(win)
    return api.nvim_win_call(win, function()
        return {cursor = api.nvim_win_get_cursor(0), view = vim.fn.winsaveview()}
    end)
end

local function check(lineCount)
    local buf = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(buf)
    local lines = {}
    for i = 1, lineCount do lines[i] = ('line %d '):format(i) .. string.rep('x', 100) end
    api.nvim_buf_set_lines(buf, 0, -1, true, lines)
    ufo.attach(buf)
    ufo.disableFold(buf)
    vim.wo.foldlevel = 99
    vim.wo.wrap = false
    local left = api.nvim_get_current_win()
    vim.cmd('vsplit')
    local right = api.nvim_get_current_win()
    local ranges = {{startLine = 30, endLine = 34}, {startLine = 30, endLine = 39}}
    for row = 50, 160, 10 do
        table.insert(ranges, {startLine = row, endLine = row + 4})
    end
    assert(ufo.applyFolds(buf, ranges) == right)
    -- Start closed, then open different provider folds in each split.
    for _, win in ipairs({left, right}) do
        api.nvim_win_call(win, function()
            vim.cmd('31foldclose | 31foldclose | 51foldclose')
        end)
    end
    api.nvim_win_call(left, function()
        vim.cmd('51foldopen') -- 51 is open only here
        vim.cmd('172,178fold')
        vim.fn.winrestview({lnum = 53, col = 62, topline = 48, leftcol = 42})
    end)
    vim.cmd('31foldopen | 31foldopen')
    vim.cmd('182,186fold')
    vim.fn.winrestview({lnum = 33, col = 60, topline = 28, leftcol = 40})
    vim.cmd('redraw')
    local leftBefore, rightBefore = snapshot(left), snapshot(right)

    -- Edit inside the open nested fold. The same lines are hidden in the other split.
    api.nvim_buf_set_text(buf, 32, 60, 32, 61, {'y'})
    local updated = vim.deepcopy(ranges)
    updated[2].endLine = 42
    assert(ufo.applyFolds(buf, updated) == right)
    vim.cmd('redraw')
    assert(api.nvim_get_current_win() == right)
    assert(vim.deep_equal(leftBefore, snapshot(left)), 'inactive split cursor or viewport changed')
    assert(vim.deep_equal(rightBefore, snapshot(right)), 'active split cursor or viewport changed')
    assert(vim.fn.foldlevel(43) == 1 and vim.fn.foldclosed(31) == -1)
    assert(vim.fn.foldclosedend(51) == 55 and vim.fn.foldclosedend(182) == 186)
    assert(vim.fn.foldlevel(172) == 0)
    api.nvim_win_call(left, function()
        assert(vim.fn.foldclosedend(31) == 43 and vim.fn.foldclosed(51) == -1)
        assert(vim.fn.foldclosedend(172) == 178 and vim.fn.foldlevel(182) == 0)
        vim.cmd('31foldopen')
        assert(vim.fn.foldclosedend(31) == 35, 'closed child sharing the outer header was lost')
    end)
    api.nvim_win_close(right, false)
    api.nvim_buf_delete(buf, {force = true})
end

local function checkShift(insert)
    local buf = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(buf)
    api.nvim_buf_set_lines(buf, 0, -1, true, {
        'before', 'group', '  one', '  two', 'end', 'manual', 'manual child', 'other'
    })
    vim.wo.foldlevel = 99
    vim.bo.shiftwidth = 2
    ufo.attach(buf)
    ufo.disableFold(buf)
    local left = api.nvim_get_current_win()
    vim.cmd('vsplit')
    local right = api.nvim_get_current_win()
    local ranges = assert(ufo.getFolds(buf, 'indent'))
    assert(ufo.applyFolds(buf, ranges) == right)
    api.nvim_win_call(left, function()
        vim.cmd('2foldclose | 6,7fold')
    end)

    -- Insert or remove a row above the closed folds, then remove the
    -- provider fold by dedenting its body before the next application.
    local header = insert and 3 or 1
    api.nvim_buf_set_lines(buf, 0, insert and 0 or 1, true, insert and {'new'} or {})
    api.nvim_buf_set_lines(buf, header, header + 2, true, {'one', 'two'})
    local empty = assert(ufo.getFolds(buf, 'indent'))
    assert(#empty == 0 and ufo.applyFolds(buf, empty) == right)
    assert(ranges[1].startLine == 1 and ranges[1].endLine == 3, 'provider result was mutated')
    assert(vim.fn.foldlevel(header + 4) == 0)
    api.nvim_win_call(left, function()
        assert(vim.fn.foldlevel(header) == 0, 'shifted provider fold survived')
        assert(vim.fn.foldclosedend(header + 4) == header + 5, 'manual fold was lost')
    end)
    api.nvim_win_close(right, false)
    api.nvim_buf_delete(buf, {force = true})
end

local function checkHeaders()
    local buf = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(buf)
    api.nvim_buf_set_lines(buf, 0, -1, true, {'header', 'child', 'end'})
    vim.wo.foldlevel = 99
    ufo.setFoldVirtTextHandler(buf, function(_, _, _, width, _, ctx)
        return {{('%d/%d/%s'):format(ctx.winid, width, ctx.get_fold_kind()), 'Normal'}}
    end)
    vim.wo.foldmethod = 'indent'
    local parent = {startLine = 0, endLine = 2, kind = 'region'}
    local ranges = {parent, {startLine = 0, endLine = 1}}
    ufo.applyFolds(buf, ranges)
    assert(vim.fn.foldlevel(2) == 2 and vim.fn.foldlevel(3) == 1, 'child was extended to its parent')
    assert(ranges[1] == parent, 'fold driver reordered provider results')
    ufo.applyFolds(buf, {parent})
    assert(vim.wo.foldmethod == 'manual' and vim.fn.foldlevel(3) == 1)
    vim.cmd('1foldclose | redraw!')
    local first = api.nvim_get_current_win()
    vim.cmd('vsplit | vertical resize 30 | redraw! | redraw!')
    local second = api.nvim_get_current_win()
    local function checkText(kind)
        for _, win in ipairs({first, second}) do
            api.nvim_win_call(win, function()
                local expected = ('%d/%d/%s'):format(win, api.nvim_win_get_width(win), kind)
                assert(vim.fn.foldtextresult(1) == expected, 'stale or shared split header')
            end)
        end
    end
    checkText('region')
    ufo.applyFolds(buf, {{startLine = 0, endLine = 2, kind = 'comment'}})
    vim.cmd('redraw!')
    checkText('comment')
    local log = require('ufo.lib.log')
    local path = log.path
    log.path = vim.fn.tempname()
    ufo.setFoldVirtTextHandler(buf, function() error('private source text') end)
    vim.cmd('redraw!')
    assert(vim.fn.foldtextresult(1) == 'UFO fold text handler failed')
    local logged = table.concat(vim.fn.readfile(log.path))
    assert(logged:find('handler failed') and not logged:find('private source text'))
    vim.fn.delete(log.path)
    log.path = path
    ufo.setFoldVirtTextHandler(buf, function() return {{'replacement', 'Normal'}} end)
    vim.cmd('redraw!')
    assert(vim.fn.foldtextresult(1) == 'replacement')
    api.nvim_win_close(second, false)
    api.nvim_buf_delete(buf, {force = true})
end

local function run()
    ufo.setup({provider_selector = function() return '' end})
    -- Keep the ranges fixed and vary the line count to exercise both traversals.
    check(200)
    check(2000)
    checkShift(true)
    checkShift(false)
    checkHeaders()
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Split edit regression checks passed')
vim.cmd('qa!')
