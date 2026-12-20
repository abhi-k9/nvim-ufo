local api = vim.api

local buffer = require('ufo.model.foldbuffer')
local event = require('ufo.lib.event')
local disposable = require('ufo.lib.disposable')
local bufmanager = require('ufo.bufmanager')
local utils = require('ufo.utils')
local driver = require('ufo.fold.driver')
local foldingrange = require('ufo.model.foldingrange')
local log = require('ufo.lib.log')

---@class UfoFoldBufferManager
---@field initialized boolean
---@field buffers UfoFoldBuffer[]
---@field paused table<number, boolean>
---@field providerSelector function
---@field closeKindsMap table<string,UfoFoldingRangeKind[]>
---@field disposables UfoDisposable[]
local FoldBufferManager = {}

---
---@param namespace number
---@param selector function
---@param closeKindsMap table<string,UfoFoldingRangeKind[]>
---@return UfoFoldBufferManager
function FoldBufferManager:initialize(namespace, selector, closeKindsMap, closeCurrentLineFoldsMap)
    if self.initialized then
        return self
    end
    self.ns = namespace
    self.providerSelector = selector
    self.closeKindsMap = closeKindsMap
    self.closeCurrentLineFoldsMap = closeCurrentLineFoldsMap
    self.buffers = {}
    self.initialized = true
    self.paused = {}
    self.disposables = {}
    table.insert(self.disposables, disposable:create(function()
        for _, fb in pairs(self.buffers) do
            fb:dispose()
        end
        self.buffers = {}
        self.initialized = false
    end))
    event:on('BufDetach', function(bufnr, textlock)
        local fb = self:get(bufnr)
        -- :edit! can unload and reattach the same buffer synchronously.
        -- Carry only the pause across that turn, never the old model.
        local paused = self.paused
        paused[bufnr] = nil
        if fb then
            if textlock and fb.status == 'stop' then
                paused[bufnr] = true
                vim.schedule(function() paused[bufnr] = nil end)
            end
            fb:dispose()
        end
        self.buffers[bufnr] = nil
    end, self.disposables)
    event:on('BufReload', function(bufnr)
        local fb = self:get(bufnr)
        if fb then
            fb:reset(true)
        end
    end, self.disposables)

    event:on('BufLinesChanged', function(bufnr, _, firstLine, lastLine, lastLineUpdated)
        local fb = self:get(bufnr)
        if fb then
            fb:handleFoldedLinesChanged(firstLine, lastLine, lastLineUpdated)
        end
    end, self.disposables)
    return self
end

---
---@param bufnr number
---@return boolean
function FoldBufferManager:attach(bufnr)
    local fb = self:get(bufnr)
    if not fb then
        self.buffers[bufnr] = buffer:new(bufmanager:get(bufnr), self.ns)
        if self.paused[bufnr] then
            self.paused[bufnr] = nil
            self.buffers[bufnr].status = 'stop'
        end
    end
    return not fb
end

---
---@param bufnr number
---@return UfoFoldBuffer
function FoldBufferManager:get(bufnr)
    return self.buffers[bufnr]
end

function FoldBufferManager:dispose()
    disposable.disposeAll(self.disposables)
    self.disposables = {}
end

function FoldBufferManager:parseBufferProviders(fb, selector)
    if not utils.isBufLoaded(fb.bufnr) then
        return
    end
    local providers = selector
    if type(selector) == 'function' then
        providers = selector(fb.bufnr, fb:filetype(), fb:buftype())
    end
    local res
    if providers == nil then
        res = {'lsp', 'indent'}
    elseif type(providers) == 'table' then
        res = vim.list_slice(providers)
    elseif type(providers) == 'string' or type(providers) == 'function' then
        res = {providers}
    else
        res = {''}
    end
    if fb.status == 'pending' and not vim.deep_equal(fb.providers, res) then
        fb.version = -1
    end
    fb.providers = res
end

function FoldBufferManager:isFoldMethodsDisabled(fb)
    -- A selector can depend on a parser installed since the last update, or
    -- on buffer flags that change without a filetype change.
    if not fb.providers or type(self.providerSelector) == 'function' then
        self:parseBufferProviders(fb, self.providerSelector)
    end
    return not fb.providers or not fb.providers[1] or fb.providers[1] == ''
end

---
---@param bufnr number
---@param ranges? UfoFoldingRange[]
---@param manual? boolean
---@return number winid A window that received the ranges, or -1 if none did.
function FoldBufferManager:applyFoldRanges(bufnr, ranges, manual)
    local fb = self:get(bufnr)
    if not fb then
        return -1
    end
    local changedtick = fb:changedtick()
    -- Save a provider result even when no window can accept it. A later
    -- BufWinEnter can reuse these ranges while the changedtick matches.
    if ranges then
        -- Reject a malformed batch before altering the previous snapshot
        -- or opening any closed folds in the first split.
        if not vim.islist(ranges) then
            error('Expected a list of folding ranges')
        end
        local count = fb:lineCount()
        for i, range in ipairs(ranges) do
            if not foldingrange.isValid(range, count) then
                error(('Invalid folding range at index %d for %d lines'):format(i, count))
            end
        end
        -- An explicit apply supersedes any pending provider response, even
        -- for the same changedtick or a buffer with no eligible window.
        if manual then
            fb:cancelRequest()
        end
        -- Provider kinds can change without a text edit or a new endpoint.
        fb.foldRanges = ranges
        fb.rangeRevision = fb.rangeRevision + 1
        fb.version = changedtick
    elseif changedtick ~= fb.version then
        return -1
    end
    local winid, windows = utils.getWinByBuf(bufnr)
    if winid == -1 or vim.fn.getcmdwintype() ~= '' or utils.mode() ~= 'n' then
        return -1
    end
    local applied = -1
    local firstApply = not fb.scanned
    -- A skipped window may still contain folds from an older provider result.
    -- Keep its last applied ranges to match closed folds when it becomes eligible.
    local visibleRanges = {}
    for _, id in ipairs(windows or {winid}) do
        visibleRanges[id] = fb.windowRanges[id]
        if utils.isWinValid(id) and vim.wo[id].foldenable and not utils.isDiffOrMarkerFold(id) then
            utils.winCall(id, function()
                self:applyToWindow(fb, id, manual, windows ~= nil, firstApply)
            end)
            visibleRanges[id] = fb.foldRanges
            if applied == -1 or id == winid then
                applied = id
            end
        end
    end
    fb.windowRanges = visibleRanges
    if applied ~= -1 then
        fb.appliedRanges = fb.foldRanges
        fb.scanned = true
    end
    return applied
end

-- Match closed provider folds by header when an update changes their end.
-- Manual folds are absent from the old provider result and keep their bounds.
local function reconcileClosedRanges(closed, previous, current)
    if #closed == 0 or not previous or previous == current then
        return false
    end
    local headers = {}
    for _, r in ipairs(closed) do
        headers[r[1]] = {old = {}, new = {}}
    end
    for _, r in ipairs(previous) do
        local header = headers[r.startLine]
        if header then
            header.old[r.endLine] = true
        end
    end
    for _, r in ipairs(current) do
        local header = headers[r.startLine]
        if header then
            table.insert(header.new, r.endLine)
        end
    end
    local changed = false
    for i = #closed, 1, -1 do
        local row, finish = closed[i][1], closed[i][2]
        local header = headers[row]
        if header.old[finish] and not vim.tbl_contains(header.new, finish) then
            local closest
            for _, last in ipairs(header.new) do
                if not closest or math.abs(last - finish) < math.abs(closest - finish) then
                    closest = last
                end
            end
            if closest then
                closed[i][2] = closest
            else
                table.remove(closed, i)
            end
            changed = true
        end
    end
    return changed
end

function FoldBufferManager:applyToWindow(fb, winid, manual, shared, isFirstApply)
    local view = utils.saveView(winid)
    local wrow = isFirstApply and utils.wrow(winid)
    local closed
    if not shared and (fb.soloWindow == winid or isFirstApply and manual) then
        local ok, res = pcall(fb.getRangesFromExtmarks, fb)
        if ok then
            closed = res
        end
    end
    -- Buffer extmarks can only describe one window's fold state.
    local fromWindow = not closed
    local previous = fb.windowRanges[winid] or fb.appliedRanges
    if fromWindow then
        closed = driver:takeClosedRanges(previous and #previous or 0)
    end
    local changed = reconcileClosedRanges(closed, previous, fb.foldRanges)
    if isFirstApply and not manual then
        local ft = fb:filetype()
        local kinds = self.closeKindsMap[ft] or self.closeKindsMap.default
        local closeCurrentLineFolds = self.closeCurrentLineFoldsMap[ft]
        if closeCurrentLineFolds == nil then
            closeCurrentLineFolds = self.closeCurrentLineFoldsMap.default
        end
        local curRow = view.lnum - 1
        for _, range in ipairs(fb.foldRanges) do
            if range.kind and vim.tbl_contains(kinds, range.kind) then
                local startLine, endLine = range.startLine, range.endLine
                if closeCurrentLineFolds or curRow <= startLine or curRow > endLine then
                    table.insert(closed, {startLine, endLine})
                end
            end
        end
    end
    fb.soloWindow = nil
    if not shared then
        fb.soloWindow = winid
        if fromWindow or changed then
            fb:resetFoldedLines(true)
        end
        local ends = {}
        for _, r in ipairs(closed) do
            -- A buffer extmark can represent only one closed level per header.
            if ends[r[1]] and ends[r[1]] ~= r[2] then
                fb.soloWindow = nil
            end
            ends[r[1]] = r[2]
            if not fb:lineIsClosed(r[1] + 1) then
                fb:closeFold(r[1] + 1, r[2] + 1)
            end
        end
    end
    log.info('applying folds:', #fb.foldRanges, 'window:', winid)
    driver:createFolds(winid, fb.foldRanges, closed)
    if fromWindow then
        utils.restView(winid, view)
    end
    if wrow and #closed > 0 and utils.wrow(winid) ~= wrow then
        view.topline, view.topfill = utils.evaluateTopline(winid, view.lnum, wrow)
        utils.restView(winid, view)
    end
end

return FoldBufferManager
