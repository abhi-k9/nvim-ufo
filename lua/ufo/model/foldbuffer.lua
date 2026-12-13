local api = vim.api
local cmd = vim.cmd

local utils = require('ufo.utils')
local foldedline = require('ufo.model.foldedline')
local render = require('ufo.render')

---@class UfoFoldBuffer
---@field bufnr number
---@field buf UfoBuffer
---@field ns number
---@field status string|'start'|'pending'|'stop'
---@field version number Buffer changedtick for foldRanges.
---@field currentRequest? table
---@field initialUpdate? uv.uv_timer_t
---@field foldRanges UfoFoldingRange[]
---@field foldedLines table<number, UfoFoldedLine|boolean> A list of UfoFoldedLine or boolean
---@field foldedLineCount number
---@field providers table
---@field windowRanges table<number, UfoFoldingRange[]> Last provider ranges applied in each visible window, keyed by winid.
---@field appliedRanges? UfoFoldingRange[] Most recent result applied to at least one window.
---@field soloWindow? number Window whose closed ranges can be recovered from buffer extmarks.
---@field scanned boolean
---@field selectedProvider string
local FoldBuffer = {}
FoldBuffer.__index = FoldBuffer

---@param buf UfoBuffer
---@return UfoFoldBuffer
function FoldBuffer:new(buf, ns)
    local o = setmetatable({}, self)
    o.bufnr = buf.bufnr
    o.buf = buf
    o.ns = ns
    o:reset()
    return o
end

function FoldBuffer:dispose()
    self:reset(true)
end

function FoldBuffer:changedtick()
    return self.buf:changedtick()
end

function FoldBuffer:filetype()
    return self.buf:filetype()
end

function FoldBuffer:buftype()
    return self.buf:buftype()
end

function FoldBuffer:syntax()
    return self.buf:syntax()
end

function FoldBuffer:lineCount()
    return self.buf:lineCount()
end

---
---@param lnum number
---@param endLnum? number
---@return string[]
function FoldBuffer:lines(lnum, endLnum)
    return self.buf:lines(lnum, endLnum)
end

function FoldBuffer:cancelInitialUpdate()
    if self.initialUpdate then
        self.initialUpdate:close()
        self.initialUpdate = nil
    end
end

-- Invalidate first. A client may reply synchronously from cancel_request.
-- Custom promises have no cancellation protocol, so their continuations
-- check the same token before starting another provider or applying ranges.
function FoldBuffer:cancelRequest()
    local request = self.currentRequest
    self.currentRequest = nil
    if request then
        request.cancelled = true
        if request.cancel then
            request.cancel()
        end
    end
end

function FoldBuffer:reset(clear)
    self.status = 'start'
    self.providers = nil
    self.selectedProvider = nil
    self.version = 0
    self:cancelInitialUpdate()
    self:cancelRequest()
    self.foldRanges = {}
    self:resetFoldedLines(clear)
    self.windowRanges = {}
    self.appliedRanges = nil
    self.soloWindow = nil
    self.scanned = false
end

function FoldBuffer:resetFoldedLines(clear)
    self.foldedLines = {}
    self.foldedLineCount = 0
    for _ = 1, self:lineCount() do
        table.insert(self.foldedLines, false)
    end
    if clear then
        pcall(api.nvim_buf_clear_namespace, self.bufnr, self.ns, 0, -1)
    end
end

function FoldBuffer:foldedLine(lnum)
    local fl = self.foldedLines[lnum]
    if not fl then
        return
    end
    return fl
end

---
---@param winid number
---@param lnum number 1-index
---@return UfoFoldingRangeKind|''
function FoldBuffer:lineKind(winid, lnum)
    if utils.isDiffOrMarkerFold(winid) then
        return ''
    end
    local row = lnum - 1
    for _, range in ipairs(self.foldRanges) do
        if row >= range.startLine and row <= range.endLine then
            return range.kind
        end
    end
    return ''
end

-- Window folds move with edits before the next provider result arrives.
-- Translate the previous bounds into those same coordinates so a shifted
-- provider fold cannot be mistaken for a manually created one. on_lines
-- ends are exclusive, whereas the provider's endLine is inclusive.
local function shiftRanges(previous, last, newLast)
    local delta = newLast - last
    local shifted = {}
    for _, range in ipairs(previous) do
        local first, finish = range.startLine, range.endLine
        if finish < math.min(last, newLast) then
            shifted[#shifted + 1] = range
        else
            if first >= last then
                first = first + delta
            elseif first >= newLast then
                first = newLast
            end
            finish = finish >= last and finish + delta or newLast - 1
            if finish >= first then
                shifted[#shifted + 1] = {startLine = first, endLine = finish}
            end
        end
    end
    return shifted
end

function FoldBuffer:handleFoldedLinesChanged(first, last, lastUpdated)
    if last ~= lastUpdated and self.appliedRanges then
        -- Skipped windows may still use an older result. Translate each
        -- distinct snapshot once and leave provider-owned tables untouched.
        local shifted = {}
        local function translate(previous)
            if not shifted[previous] then
                shifted[previous] = shiftRanges(previous, last, lastUpdated)
            end
            return shifted[previous]
        end
        self.appliedRanges = translate(self.appliedRanges)
        for id, previous in pairs(self.windowRanges) do
            self.windowRanges[id] = translate(previous)
        end
    end
    if self.foldedLineCount == 0 then
        return
    end
    local didOpen = false
    for i = first + 1, last do
        didOpen = self:openFold(i) or didOpen
    end
    if didOpen and lastUpdated > first then
        local winid = utils.getWinByBuf(self.bufnr)
        if winid ~= -1 then
            utils.winCall(winid, function()
                cmd(('sil! %d,%dfoldopen!'):format(first + 1, lastUpdated))
            end)
        end
    end
    self.foldedLines = self.buf:handleLinesChanged(self.foldedLines, first, last, lastUpdated)
end

---
---@param lnum number
---@return boolean
function FoldBuffer:lineIsClosed(lnum)
    return self:foldedLine(lnum) ~= nil
end

-- Only inspect headers drawn in this window. Invalidating the rendered
-- chunks must leave the extmark that tracks the closed range in place.
function FoldBuffer:invalidateHeaders(headers, namespaces)
    local changed = false
    for lnum in pairs(headers) do
        local fl = self.foldedLines[lnum]
        if fl and fl.decorations then
            local current = render.lineDecorations(self.bufnr, lnum, #self:lines(lnum)[1], namespaces)
            if not vim.deep_equal(fl.decorations, current) then
                fl.virtText, fl.decorations = nil, nil
                changed = true
            end
        end
    end
    return changed
end

---
---@param winid number
function FoldBuffer:syncFoldedLines(winid)
    for lnum, fl in ipairs(self.foldedLines) do
        if fl and utils.foldClosed(winid, lnum) == -1 then
            self:openFold(lnum)
        end
    end
end

function FoldBuffer:getRangesFromExtmarks()
    local res = {}
    if self.foldedLineCount == 0 then
        return res
    end
    local marks = api.nvim_buf_get_extmarks(self.bufnr, self.ns, 0, -1, {details = true})
    for _, m in ipairs(marks) do
        local row, endRow = m[2], m[4].end_row
        -- extmark may give backward range
        if row > endRow then
            error(('expected forward range, got row: %d, endRow: %d'):format(row, endRow))
        end
        table.insert(res, {row, endRow})
    end
    return res
end

---
---@param lnum number
---@return boolean
function FoldBuffer:openFold(lnum)
    local fl = self.foldedLines[lnum]
    if not fl then
        return false
    end
    fl:deleteExtmark()
    self.foldedLineCount = self.foldedLineCount - 1
    self.foldedLines[lnum] = false
    return true
end

---
---@param lnum number
---@param endLnum number
---@param virtText? UfoExtmarkVirtTextChunk[]
---@param decorations? table
---@return boolean
function FoldBuffer:closeFold(lnum, endLnum, virtText, decorations)
    local lineCount = self:lineCount()
    endLnum = math.min(endLnum, lineCount)
    if endLnum < lnum then
        return false
    end
    local fl = self.foldedLines[lnum]
    if not fl then
        if self.foldedLineCount == 0 and lineCount ~= #self.foldedLines then
            self:resetFoldedLines()
        end
        fl = foldedline:new(self.bufnr, self.ns)
        self.foldedLineCount = self.foldedLineCount + 1
        self.foldedLines[lnum] = fl
    end
    fl:updateVirtText(lnum, endLnum, virtText, decorations)
    return true
end

return FoldBuffer
