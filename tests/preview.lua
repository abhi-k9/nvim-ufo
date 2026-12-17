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
    return assert(ufo.peekFoldedLinesUnderCursor(enter, false))
end

local function checkMatches()
    fn.matchadd('ErrorMsg', 'line', 9)
    fn.matchaddpos('Search', {1, {3, 2, 4}, 5, 6, 7, 8, 9, 10, 900, 1999, 2003}, 15)
    local original = fn.getmatches(source)
    local win = peek(true)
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

local function run()
    local lines = {}
    for i = 1, 2003 do lines[i] = 'line ' .. i end
    api.nvim_buf_set_lines(buf, 0, -1, true, lines)
    vim.wo.foldlevel = 99
    ufo.setup({provider_selector = function() return '' end})
    checkMatches()
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Preview checks passed')
vim.cmd('qa!')
