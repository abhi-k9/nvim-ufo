local api = vim.api
local fn = vim.fn
local ufo = require('ufo')
local preview = require('ufo.preview')
local buf = api.nvim_get_current_buf()
local source = api.nvim_get_current_win()

local function peek(enter)
    ufo.applyFolds(buf, {{startLine = 2, endLine = 2001}, {startLine = 4, endLine = 6}})
    vim.cmd('silent! 3foldclose')
    api.nvim_win_set_cursor(source, {3, 0})
    return ufo.peekFoldedLinesUnderCursor(enter, false)
end

local function checkMatches()
    fn.matchadd('ErrorMsg', 'line', 9)
    fn.matchaddpos('Search', {1, {3, 2, 4}, 5, 6, 7, 8, 9, 10, 900, 1999, 2003}, 15)
    local original = fn.getmatches(source)
    local win = assert(peek(true))
    assert(vim.wait(1500, function() return not preview.renderTimer end))
    local matches = fn.getmatches(win)
    assert(#matches == 2 and matches[1].pattern == 'line', 'lost a match between highlight batches')
    local m = matches[2]
    assert(m.priority == 15 and vim.deep_equal(m.pos1, {1, 2, 4}) and m.pos8[1] == 898
        and m.pos9[1] == 1997 and not m.pos10, 'preview positions used the wrong source range')
    vim.cmd('normal ]f')
    matches = fn.getmatches(win)
    assert(#matches == 2 and matches[2].pos1[1] == 1 and matches[2].pos3[1] == 3 and not matches[2].pos4)
    assert(vim.deep_equal(original, fn.getmatches(source)))
    preview.close()
    fn.clearmatches(source)
end

local function trace(win)
    require('ufo.lib.event'):emit('OnBufRemap', api.nvim_win_get_buf(win), 'trace')
end

local function checkSource()
    vim.wo.cursorline = false
    api.nvim_create_autocmd('WinEnter', {once = true, callback = preview.close})
    assert(not peek(true), 'returned a window that closed during entry')
    assert(api.nvim_get_current_win() == source and not vim.wo.cursorline)

    api.nvim_create_autocmd('WinEnter', {
        once = true,
        callback = function() error('preview entry failed') end
    })
    local ok, err = pcall(peek, true)
    assert(not ok and tostring(err):find('preview entry failed', 1, true), 'lost WinEnter error')
    assert(not preview.detachDisposables and not preview.renderTimer, 'failed entry retained preview state')
    assert(api.nvim_get_current_win() == source and fn.maparg('q', 'n') == '', 'failed entry retained mappings')

    local win = assert(peek(true))
    local other = api.nvim_create_buf(true, false)
    api.nvim_buf_set_lines(other, 0, -1, true, {'first', 'second', 'last'})
    api.nvim_win_set_buf(source, other)
    api.nvim_win_call(source, function() vim.cmd('1,3fold') end)
    api.nvim_win_set_cursor(source, {1, 0})
    -- The trace mapping can run before deferred teardown.
    trace(win)
    assert(not api.nvim_win_is_valid(win), 'trace kept a preview of a replaced source')
    assert(api.nvim_win_get_cursor(source)[1] == 1 and fn.foldclosed(1) == 1, 'changed an unrelated buffer')
    api.nvim_win_set_buf(source, buf)
    api.nvim_buf_delete(other, {force = true})

    win = assert(peek(true))
    api.nvim_create_autocmd('WinEnter', {
        once = true,
        callback = function() api.nvim_win_set_cursor(source, {1, 0}) end
    })
    trace(win)
    assert(api.nvim_win_get_cursor(source)[1] == 1 and fn.foldclosed(3) == 3,
        'trace overrode a cursor move during WinEnter')
    assert(not api.nvim_win_is_valid(win))

    win = assert(peek(false))
    vim.cmd('split')
    local split = api.nvim_get_current_win()
    trace(split)
    assert(api.nvim_get_current_win() == split and not api.nvim_win_is_valid(win))
    assert(fn.foldclosed(3) == 3)
    api.nvim_win_close(split, true)

    win = assert(peek(false))
    vim.cmd('hide enew')
    assert(vim.wait(1000, function() return not api.nvim_win_is_valid(win) end),
        'a hidden source kept the preview and its mappings')
    api.nvim_set_current_buf(buf)
end

local function checkScroll(height)
    ufo.setup({
        provider_selector = function() return '' end,
        preview = {win_config = {maxheight = height}, mappings = {jumpBot = 'G'}}
    })
    local win = assert(peek(false))
    vim.cmd('normal G')
    local top = fn.line('w0', win)
    assert(top > 1 and api.nvim_win_get_height(win) == height)
    local pinned = require('ufo.preview.winbar'):validate()
    assert(pinned == (height > 1), 'pinned header obscured the only preview row')
    trace(source)
    local expected = 2 + top + (pinned and 1 or 0)
    assert(api.nvim_win_get_cursor(source)[1] == expected, 'trace missed the first visible preview line')
    preview.close()
end

local function checkView()
    local ns = api.nvim_create_namespace('ufo_test_fill')
    api.nvim_buf_set_extmark(buf, ns, 1, 0, {
        virt_lines = {{{'above', 'Normal'}}, {{'above', 'Normal'}}},
        virt_lines_above = true
    })
    local evaluate = require('ufo.utils').evaluateTopline
    local top, fill = evaluate(source, 3, 2)
    assert(top == 2 and fill == 1, 'lost partially visible virtual lines')
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    local prefix = '界界'
    api.nvim_buf_set_lines(buf, 3, 5, true, {prefix .. 'x', '0123456789'})
    local win = assert(peek(true))
    api.nvim_win_set_cursor(win, {2, #prefix})
    trace(win)
    assert(api.nvim_win_get_cursor(source)[2] == #prefix)
    preview.close()
    vim.cmd('normal! j')
    assert(api.nvim_win_get_cursor(source)[2] == 4, 'trace counted UTF-8 bytes as screen cells')
end

local function checkReload()
    local path = fn.tempname()
    api.nvim_buf_set_name(buf, path)
    fn.writefile({'new contents'}, path)
    local win = assert(peek(false))
    vim.cmd('edit!')
    fn.delete(path)
    assert(vim.wait(1000, function() return not api.nvim_win_is_valid(win) end),
        'reload kept a stale preview')
    assert(fn.maparg('q', 'n') == '')
end

local function run()
    local lines = {}
    for i = 1, 2003 do lines[i] = 'line ' .. i end
    api.nvim_buf_set_lines(buf, 0, -1, true, lines)
    vim.wo.foldlevel = 99
    ufo.setup({provider_selector = function() return '' end})
    checkMatches()
    checkSource()
    checkView()
    checkScroll(4)
    checkScroll(1)
    checkReload()
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Preview checks passed')
vim.cmd('qa!')
