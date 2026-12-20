local cmd = vim.cmd

local utils = require('ufo.utils')

local function convertToFoldRanges(ranges, closed)
    local closedEnds = {}
    for _, r in ipairs(closed) do
        closedEnds[r[1]] = closedEnds[r[1]] or {}
        closedEnds[r[1]][r[2]] = true
    end
    -- Closed ranges are created in a second pass after restoring foldlevel.
    -- Convert the remaining inclusive provider rows to native line numbers here.
    local lastStartLine, lastEndLine
    local foldRanges = {}
    local minLines = vim.wo.foldminlines
    for _, r in ipairs(ranges) do
        local startLine, endLine = r.startLine, r.endLine
        if not (closedEnds[startLine] and closedEnds[startLine][endLine]) and endLine - startLine >= minLines and
            (lastStartLine ~= startLine or lastEndLine ~= endLine) then
            lastStartLine, lastEndLine = startLine, endLine
            table.insert(foldRanges, {startLine + 1, endLine + 1})
        end
    end
    return foldRanges
end

local Driver = {}
local native
if jit then
    local ok, module = pcall(require, 'ufo.wffi')
    if ok then native = module end
end

local function takeClosedAt(line, closed)
    while vim.fn.foldclosed(line) == line do
        table.insert(closed, {line - 1, vim.fn.foldclosedend(line) - 1})
        cmd(('silent keepjumps %dfoldopen'):format(line))
    end
end

-- Read window-local state immediately before rebuilding the folds. Opening each
-- closed level reveals nested folds, including levels that share a header.
function Driver:takeClosedRanges(previousRangeCount)
    local closed = {}
    if vim.wo.foldmethod ~= 'manual' then
        return closed
    end
    local lineCount = vim.api.nvim_buf_line_count(0)
    -- A foldclosed() probe is cheaper than a Normal-mode motion. Scan only
    -- when the last provider result suggests at most 32 rows per range.
    if lineCount <= previousRangeCount * 32 then
        for line = 1, lineCount do
            takeClosedAt(line, closed)
        end
        return closed
    end

    vim.api.nvim_win_set_cursor(0, {1, 0})
    local line = 1
    while true do
        takeClosedAt(line, closed)
        cmd('silent keepjumps normal! zj')
        local nextLine = vim.api.nvim_win_get_cursor(0)[1]
        if nextLine <= line then
            break
        end
        line = nextLine
    end
    return closed
end

-- Ex creates a fold around any closed folds it touches. Build children
-- first, including when a parent and child share the same start line.
local function innerFirst(a, b)
    return a[1] == b[1] and a[2] < b[2] or a[1] > b[1]
end

local function closedFoldRanges(closed)
    local ranges = {}
    for _, r in ipairs(closed) do
        table.insert(ranges, {r[1] + 1, r[2] + 1})
    end
    table.sort(ranges, innerFirst)
    for i = #ranges, 2, -1 do
        if ranges[i][1] == ranges[i - 1][1] and ranges[i][2] == ranges[i - 1][2] then
            table.remove(ranges, i)
        end
    end
    return ranges
end

local function createFolds(winid, ranges)
    if #ranges == 0 then return end
    if native then return native.createFolds(winid, ranges) end
    local commands = {}
    for i, pair in ipairs(ranges) do
        commands[i] = ('%d,%dfold'):format(pair[1], pair[2])
    end
    cmd(table.concat(commands, '|'))
end

-- Both drivers build open folds first and restore the user's foldlevel
-- before recreating closed folds. zE requires manual folding on entry.
function Driver:createFolds(winid, ranges, closed)
    utils.winCall(winid, function()
        local wo = vim.wo
        local level = wo.foldlevel
        wo.foldmethod = 'manual'
        if native then
            native.clearFolds(winid)
        else
            local view = utils.saveView(0)
            cmd('normal! zE')
            utils.restView(0, view)
        end
        local open = convertToFoldRanges(ranges, closed)
        if not native then table.sort(open, innerFirst) end
        createFolds(winid, open)
        wo.foldenable = true
        wo.foldlevel = level
        createFolds(winid, closedFoldRanges(closed))
    end)
end

return Driver
