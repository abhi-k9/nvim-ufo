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

---@type UfoFoldDriverNonFFI|UfoFoldDriverFFI
local FoldDriver

---@class UfoFoldDriverBase
local FoldDriverBase = {}
FoldDriverBase.__index = FoldDriverBase

local function takeClosedAt(line, closed)
    while vim.fn.foldclosed(line) == line do
        table.insert(closed, {line - 1, vim.fn.foldclosedend(line) - 1})
        cmd(('silent keepjumps %dfoldopen'):format(line))
    end
end

-- Read window-local state immediately before rebuilding the folds. Opening each
-- closed level reveals nested folds, including levels that share a header.
function FoldDriverBase:takeClosedRanges(previousRangeCount)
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

local function closedFoldRanges(closed)
    local ranges = {}
    for _, r in ipairs(closed) do
        table.insert(ranges, {r[1] + 1, r[2] + 1})
    end
    table.sort(ranges, function(a, b)
        return a[1] == b[1] and a[2] < b[2] or a[1] > b[1]
    end)
    for i = #ranges, 2, -1 do
        if ranges[i][1] == ranges[i - 1][1] and ranges[i][2] == ranges[i - 1][2] then
            table.remove(ranges, i)
        end
    end
    return ranges
end

---@class UfoFoldDriverFFI:UfoFoldDriverBase
---@field _wffi UfoWffi
local FoldDriverFFI = {}
FoldDriverFFI.__index = FoldDriverFFI
setmetatable(FoldDriverFFI, FoldDriverBase)

function FoldDriverFFI:new(wffi)
    local o = setmetatable({}, self)
    self._wffi = wffi
    return o
end

---
---@param winid number
---@param ranges UfoFoldingRange[]
---@param closed number[][] Zero-based inclusive pairs to recreate as closed folds.
function FoldDriverFFI:createFolds(winid, ranges, closed)
    utils.winCall(winid, function()
        local wo = vim.wo
        local level = wo.foldlevel
        self._wffi.clearFolds(winid)
        local foldRanges = convertToFoldRanges(ranges, closed)
        self._wffi.createFolds(winid, foldRanges)
        wo.foldmethod = 'manual'
        wo.foldenable = true
        wo.foldlevel = level
        foldRanges = closedFoldRanges(closed)
        self._wffi.createFolds(winid, foldRanges)
    end)
end

---@class UfoFoldDriverNonFFI:UfoFoldDriverBase
local FoldDriverNonFFI = {}
FoldDriverNonFFI.__index = FoldDriverNonFFI
setmetatable(FoldDriverNonFFI, FoldDriverBase)

function FoldDriverNonFFI:new()
    local o = setmetatable({}, self)
    return o
end

---
---@param winid number
---@param ranges UfoFoldingRange[]
---@param closed number[][] Zero-based inclusive pairs to recreate as closed folds.
function FoldDriverNonFFI:createFolds(winid, ranges, closed)
    utils.winCall(winid, function()
        local level = vim.wo.foldlevel
        local cmds = {}
        local foldRanges = convertToFoldRanges(ranges, closed)
        for _, r in ipairs(foldRanges) do
            table.insert(cmds, ('%d,%d:fold'):format(r[1], r[2]))
        end
        local view = utils.saveView(0)
        cmd('norm! zE')
        utils.restView(0, view)
        table.insert(cmds, 'setl foldmethod=manual')
        table.insert(cmds, 'setl foldenable')
        table.insert(cmds, 'setl foldlevel=' .. level)
        foldRanges = closedFoldRanges(closed)
        for _, r in ipairs(foldRanges) do
            table.insert(cmds, ('%d,%dfold'):format(r[1], r[2]))
        end
        cmd(table.concat(cmds, '|'))
    end)
end

local function init()
    if jit ~= nil then
        FoldDriver = FoldDriverFFI:new(require('ufo.wffi'))
    else
        FoldDriver = FoldDriverNonFFI:new()
    end
end

init()

return FoldDriver
