local api = vim.api

local buffer = require('ufo.model.foldbuffer')
local event = require('ufo.lib.event')
local disposable = require('ufo.lib.disposable')
local bufmanager = require('ufo.bufmanager')
local utils = require('ufo.utils')
local driver = require('ufo.fold.driver')
local log = require('ufo.lib.log')

---@class UfoFoldBufferManager
---@field initialized boolean
---@field buffers UfoFoldBuffer[]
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
    self.disposables = {}
    table.insert(self.disposables, disposable:create(function()
        for _, fb in pairs(self.buffers) do
            fb:dispose()
        end
        self.buffers = {}
        self.initialized = false
    end))
    event:on('BufDetach', function(bufnr)
        local fb = self:get(bufnr)
        if fb then
            fb:dispose()
        end
        self.buffers[bufnr] = nil
    end, self.disposables)
    event:on('BufReload', function(bufnr)
        local fb = self:get(bufnr)
        if fb then
            fb:dispose()
        end
    end, self.disposables)

    local function optChanged(bufnr, new, old)
        if old ~= new then
            local fb = self:get(bufnr)
            if fb then
                fb.providers = nil
                fb.version = -1
            end
        end
    end

    event:on('BufTypeChanged', optChanged, self.disposables)
    event:on('FileTypeChanged', optChanged, self.disposables)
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
    fb.providers = res
end

function FoldBufferManager:isFoldMethodsDisabled(fb)
    if not fb.providers then
        self:parseBufferProviders(fb, self.providerSelector)
    end
    return not fb.providers or not fb.providers[1] or fb.providers[1] == ''
end

function FoldBufferManager:getRowPairs(winid)
    local rowPairs = {}
    -- Neovim omits manual fold commands from :mkview for unnamed buffers.
    if api.nvim_buf_get_name(api.nvim_win_get_buf(winid)) == '' then
        utils.winCall(winid, function()
            local lnum, last = 1, vim.fn.line('$')
            while lnum <= last do
                local finish = vim.fn.foldclosedend(lnum)
                if finish >= lnum then
                    rowPairs[lnum - 1] = finish - 1
                    lnum = finish + 1
                else
                    lnum = lnum + 1
                end
            end
        end)
        return rowPairs
    end
    local pairs, closed = driver:getFoldsAndClosedInfo(winid)
    for _, lnum in ipairs(closed) do
        local endLnum = pairs[lnum]
        rowPairs[lnum - 1] = endLnum - 1
    end
    return rowPairs
end

---
---@param bufnr number
---@param ranges? UfoFoldingRange[]
---@param manual? boolean
---@return number
function FoldBufferManager:applyFoldRanges(bufnr, ranges, manual)
    local fb = self:get(bufnr)
    if not fb then
        return -1
    end
    local changedtick = fb:changedtick()
    if ranges then
        fb.foldRanges = ranges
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
    for _, id in ipairs(windows or {winid}) do
        if utils.isWinValid(id) and vim.wo[id].foldenable and not utils.isDiffOrMarkerFold(id) then
            self:applyToWindow(fb, id, manual, windows ~= nil, firstApply)
            if applied == -1 or id == winid then
                applied = id
            end
        end
    end
    if applied ~= -1 then
        fb.scanned = true
        fb.soloWindow = not windows and applied or nil
    end
    return applied
end

function FoldBufferManager:applyToWindow(fb, winid, manual, shared, isFirstApply)
    local rowPairs = {}
    -- Extmarks belong to the buffer. Read the native window state while splits
    -- share it, and once more when returning to a single window.
    if (shared or fb.soloWindow ~= winid) and not (isFirstApply and manual and not shared) then
        rowPairs = self:getRowPairs(winid)
    else
        local ok, ranges = pcall(fb.getRangesFromExtmarks, fb)
        if ok then
            for _, range in ipairs(ranges) do
                rowPairs[range[1]] = range[2]
            end
        else
            fb:resetFoldedLines(true)
            rowPairs = self:getRowPairs(winid)
        end
    end
    if isFirstApply and not manual then
        local ft = fb:filetype()
        local kinds = self.closeKindsMap[ft] or self.closeKindsMap.default
        local closeCurrentLineFolds = self.closeCurrentLineFoldsMap[ft]
        if closeCurrentLineFolds == nil then
            closeCurrentLineFolds = self.closeCurrentLineFoldsMap.default
        end
        local curRow = api.nvim_win_get_cursor(winid)[1] - 1
        for _, range in ipairs(fb.foldRanges) do
            if range.kind and vim.tbl_contains(kinds, range.kind) then
                local startLine, endLine = range.startLine, range.endLine
                if closeCurrentLineFolds or curRow <= startLine or curRow > endLine then
                    rowPairs[startLine] = endLine
                end
            end
        end
    end
    if not shared then
        if fb.soloWindow ~= winid then
            fb:resetFoldedLines(true)
        end
        for startLine, endLine in pairs(rowPairs) do
            if not fb:lineIsClosed(startLine + 1) then
                fb:closeFold(startLine + 1, endLine + 1)
            end
        end
    end

    local view, wrow
    -- topline may changed after applying folds, restore topline to save our eyes
    if isFirstApply and not vim.tbl_isempty(rowPairs) then
        view = utils.saveView(winid)
        wrow = utils.wrow(winid)
    end
    log.info('apply fold ranges:', fb.foldRanges)
    log.info('apply fold rowPairs:', rowPairs)
    driver:createFolds(winid, fb.foldRanges, rowPairs)
    if view and utils.wrow(winid) ~= wrow then
        view.topline, view.topfill = utils.evaluateTopline(winid, view.lnum, wrow)
        utils.restView(winid, view)
    end
end

return FoldBufferManager
