local api = vim.api
local cmd = vim.cmd
local fn = vim.fn

local render = require('ufo.render')
local utils = require('ufo.utils')
local floatwin = require('ufo.preview.floatwin')
local scrollbar = require('ufo.preview.scrollbar')
local winbar = require('ufo.preview.winbar')
local keymap = require('ufo.preview.keymap')
local event = require('ufo.lib.event')
local disposable = require('ufo.lib.disposable')
local config = require('ufo.config')
local fold = require('ufo.fold')
local highlight = require('ufo.highlight')

---@class UfoPreview
---@field initialized boolean
---@field detachDisposables UfoDisposable[]
---@field ns number
---@field winid number
---@field bufnr number
---@field lnum number
---@field col number
---@field topline number
---@field sourceFoldLnum number
---@field sourceTick number
---@field foldedLnum number
---@field foldedEndLnum number
---@field renderTimer? uv.uv_timer_t
---@field isAbove boolean
---@field cursorSignName string
---@field cursorSignId number
---@field keyMessages table<string, string>
local Preview = {}

local function showsSource(winid, bufnr)
    return utils.isWinValid(winid) and api.nvim_win_get_buf(winid) == bufnr
end

-- A hidden buffer can stay attached after its window switches buffers.
-- A trace also needs the original cursor and closed fold to still be there.
function Preview:sourceFold()
    local fb = fold.get(self.bufnr)
    if not fb or fb:changedtick() ~= self.sourceTick or not self.validate() then
        return
    end
    local cursor = api.nvim_win_get_cursor(self.winid)
    if cursor[1] == self.lnum and cursor[2] == self.col
        and utils.foldClosed(self.winid, self.sourceFoldLnum) == self.sourceFoldLnum then
        return fb
    end
end

-- WinEnter can move the cursor, switch buffers or replace the whole peek.
-- Never continue a mapping or change window options in the new session.
function Preview:focus(winid)
    local session = self.detachDisposables
    local ok, err = pcall(api.nvim_set_current_win, winid)
    if not ok then
        -- WinEnter can raise after focus moved and mappings were installed.
        if self.detachDisposables == session then self.close() end
        error(err, 0)
    end
    if self.detachDisposables ~= session then return false end
    if api.nvim_get_current_win() ~= winid or not self:sourceFold() then
        self.close()
        return false
    end
    return true
end

function Preview:trace(bufnr)
    local fb = self:sourceFold()
    if not fb then
        self.close()
        return
    end
    local fWinConfig = floatwin.getConfig()
    local wrow = fWinConfig.row
    if fWinConfig.anchor == 'SW' then
        wrow = wrow - fWinConfig.height
        if wrow < 0 then
            wrow = floatwin:borderHasUpLine() and 1 or 0
        else
            if floatwin:borderHasBottomLine() then
                wrow = wrow - 1
            end
        end
    else
        if floatwin:borderHasUpLine() then
            wrow = wrow + 1
        end
    end
    local fLnum, fWrow, col
    if bufnr == self.bufnr then
        fLnum, fWrow = floatwin.topline, 0
        -- The pinned header covers the top row after scrolling. Trace the first
        -- unobscured line when the command came from the source window.
        if winbar:validate() then
            fLnum = fLnum + 1
            fWrow = 1
        end
    else
        local floatCursor = api.nvim_win_get_cursor(floatwin.winid)
        fLnum = floatCursor[1]
        fWrow = fLnum - floatwin.topline
        col = floatCursor[2]
    end
    local lnum = self.foldedLnum + fLnum - 1
    if not self:focus(self.winid) then return end
    local lineSize = fWrow + wrow
    cmd('norm! m`zO')
    api.nvim_win_set_cursor(self.winid, {lnum, 0})
    cmd('norm! zv')
    fb:syncFoldedLines(self.winid)
    if bufnr == self.bufnr then
        local s
        s, col = fb:lines(lnum)[1]:find('^%s+%S')
        col = s and col - 1 or 0
    end
    local topline, topfill = utils.evaluateTopline(self.winid, lnum, lineSize)
    -- Let Neovim translate the byte column to a desired screen column,
    -- including wide characters and window-local tab settings.
    api.nvim_win_set_cursor(self.winid, {lnum, col})
    utils.restView(self.winid, {topline = topline, topfill = topfill})
end

function Preview:winCall(executor)
    local res = false
    if self.validate() then
        floatwin:call(executor)
        res = true
    end
    return res
end

function Preview:scroll(char, toTopLeft)
    if self:winCall(function()
            local ctrlTbl = {B = 0x02, D = 0x04, E = 0x05, F = 0x06, U = 0x15, Y = 0x19}
            cmd(('norm! %c%s'):format(ctrlTbl[char], toTopLeft and 'H_' or ''))
        end) then
        self:viewChanged()
    end
end

function Preview:jumpView(toBottom)
    if self:winCall(function()
            cmd(('norm! %s'):format(toBottom and 'GH_' or 'gg'))
        end) then
        self:viewChanged()
    end
end

function Preview:toggleCursor()
    local bufnr = api.nvim_get_current_buf()
    local floatBufnr = floatwin:getBufnr()
    if self.bufnr == bufnr and self.lnum > self.foldedLnum and self.lnum <= self.foldedEndLnum then
        self.cursorSignId = fn.sign_place(self.cursorSignId or 0, 'UfoPreview',
            self.cursorSignName, floatBufnr, {lnum = self.lnum - self.foldedLnum + 1, priority = 1})
    elseif self.cursorSignId then
        pcall(fn.sign_unplace, 'UfoPreview', {buffer = floatBufnr})
        self.cursorSignId = nil
    end
end

local function onBufRemap(bufnr, str)
    local self = Preview
    local session = self.detachDisposables
    local isNormalBuf = bufnr == self.bufnr
    -- Source mappings are buffer-local and can fire from a different split.
    if str ~= 'onKey' and str ~= 'wheelUp' and str ~= 'wheelDown' then
        local owner = isNormalBuf and self.winid or floatwin.winid
        if api.nvim_get_current_win() ~= owner or not self.validate() then
            self.close()
            return
        end
    end
    if str == 'switch' then
        local target = isNormalBuf and floatwin.winid or self.winid
        if not self:focus(target) then return end
        vim.wo[floatwin.winid].cursorline = isNormalBuf
        self:toggleCursor()
    elseif str == 'trace' or str == '2click' then
        self:trace(bufnr)
    elseif str == 'close' then
        self:close()
    elseif str == 'parentFold' or str == 'childFold' then
        self:navigateFold(str == 'parentFold')
    elseif str == 'jumpTop' then
        self:jumpView(false)
    elseif str == 'jumpBot' then
        self:jumpView(true)
    elseif str == 'scrollB' then
        self:scroll('B', isNormalBuf)
    elseif str == 'scrollF' then
        self:scroll('F', isNormalBuf)
    elseif str == 'scrollU' then
        self:scroll('U', isNormalBuf)
    elseif str == 'scrollD' then
        self:scroll('D', isNormalBuf)
    elseif str == 'scrollE' then
        self:scroll('E', isNormalBuf)
    elseif str == 'scrollY' then
        self:scroll('Y', isNormalBuf)
    elseif str == 'wheelUp' or str == 'wheelDown' then
        vim.schedule(function()
            if self.detachDisposables == session and self.validate() then
                self:viewChanged()
            end
        end)
    elseif str == 'onKey' then
        vim.schedule(function()
            if self.detachDisposables == session then
                self:afterKey()
            end
        end)
    end
end

function Preview:attach(bufnr, winid, foldedLnum, foldedEndLnum, isAbove)
    self:detach()
    local disposables = {}
    self.detachDisposables = disposables
    local function closeLater()
        -- A new peek may own the floats by the time textlock is released
        -- or Neovim finishes closing the source window.
        vim.schedule(function()
            if self.detachDisposables == disposables then
                self.close()
            end
        end)
    end
    event:on('WinClosed', function(closed)
        if closed == winid or closed == floatwin.winid or
            floatwin.showScrollBar and closed == scrollbar.winid then
            closeLater()
        end
    end, disposables)
    event:on('BufDetach', function(buf, textlock)
        if buf == bufnr then
            if textlock then
                closeLater()
            else
                self.close()
            end
        end
    end, disposables)
    -- Buffer callbacks run under textlock. Close on the next turn and let
    -- pending batches reject the changed source tick in the meantime.
    local function sourceChanged(buf)
        if buf == bufnr then closeLater() end
    end
    event:on('BufLinesChanged', sourceChanged, disposables)
    event:on('BufReload', sourceChanged, disposables)
    event:on('BufWinEnter', function()
        if not showsSource(winid, bufnr) then closeLater() end
    end, disposables)
    event:on('OnBufRemap', onBufRemap, disposables)
    event:emit('SetOpenFoldHl', false)
    table.insert(disposables, disposable:create(function()
        event:emit('SetOpenFoldHl')
    end))

    local view = utils.saveView(winid)
    self.winid = winid
    self.bufnr = bufnr
    self.lnum = view.lnum
    self.col = view.col
    self.topline = view.topline
    -- Keep the fold that opened this preview. Navigating to a child changes
    -- the displayed range while the source window stays on the original fold.
    self.sourceFoldLnum = foldedLnum
    self.foldedLnum = foldedLnum
    self.foldedEndLnum = foldedEndLnum
    self.isAbove = isAbove
    winbar.virtTextId = nil
    local floatBufnr = floatwin:getBufnr()
    local winbarBufnr = winbar:getBufnr()
    vim.bo[floatBufnr].iskeyword = vim.bo[bufnr].iskeyword
    vim.bo[floatBufnr].tabstop = vim.bo[bufnr].tabstop
    vim.bo[floatBufnr].shiftwidth = vim.bo[bufnr].shiftwidth
    vim.bo[winbarBufnr].tabstop = vim.bo[bufnr].tabstop
    vim.bo[winbarBufnr].shiftwidth = vim.bo[bufnr].shiftwidth
    table.insert(disposables, disposable:create(function()
        self.winid = nil
        self.bufnr = nil
        self.lnum = nil
        self.col = nil
        self.topline = nil
        self:cancelRender()
        self.sourceFoldLnum = nil
        self.foldedLnum = nil
        self.foldedEndLnum = nil
        self.isAbove = nil
        self.cursorSignId = nil
        self.sourceTick = nil
        self.rangeEnd = nil
    end))
    table.insert(disposables, keymap:attach(bufnr, floatBufnr, self.ns, self.keyMessages, {
        trace = self.keyMessages.trace,
        switch = self.keyMessages.switch,
        parentFold = self.keyMessages.parentFold,
        childFold = self.keyMessages.childFold,
        close = self.keyMessages.close,
        ['2click'] = '<2-LeftMouse>'
    }))
    -- Dispose overlays first. They use the main window's layout and each
    -- owns a separate scratch buffer for the lifetime of this peek.
    table.insert(disposables, scrollbar)
    table.insert(disposables, winbar)
    table.insert(disposables, floatwin)
end

function Preview:detach()
    local session = self.detachDisposables
    if session then
        self.detachDisposables = nil
        disposable.disposeAll(session)
    end
end

function Preview:viewChanged()
    floatwin:refreshTopline()
    scrollbar:update()
    winbar:update()
end

function Preview:display(handler)
    local height = self.foldedEndLnum - self.foldedLnum + 1
    floatwin:display(self.winid, height, self.isAbove, handler)
    scrollbar:display()
    winbar:display()
end

---
---@param enter? boolean
---@param nextLineIncluded? boolean
---@return number? floatWinId
function Preview:peekFoldedLinesUnderCursor(enter, nextLineIncluded)
    local bufnr = api.nvim_get_current_buf()
    local fb = fold.get(bufnr)
    if not fb then
        -- buffer is detached
        return
    end
    local oLnum, oCol = unpack(api.nvim_win_get_cursor(0))
    local lnum = utils.foldClosed(0, oLnum)
    if lnum == -1 then
        return
    end
    local winid = api.nvim_get_current_win()
    local endLnum = utils.foldClosedEnd(0, lnum)
    self:attach(bufnr, winid, lnum, endLnum, fb:lineKind(winid, lnum) == 'comment')
    self.includeNextLine = nextLineIncluded ~= false
    return self:showRange(fb, lnum, endLnum, oLnum, oCol, enter)
end

local function contains(outer, inner)
    return outer.startLine <= inner.startLine and outer.endLine >= inner.endLine
        and (outer.startLine < inner.startLine or outer.endLine > inner.endLine)
end

local function ancestors(ranges, selected)
    local result = {}
    for _, range in ipairs(ranges) do
        if contains(range, selected) then
            table.insert(result, range)
        end
    end
    table.sort(result, function(a, b)
        return a.startLine < b.startLine or a.startLine == b.startLine and a.endLine > b.endLine
    end)
    local path = {}
    for _, range in ipairs(result) do
        if #path == 0 or contains(path[#path], range) then
            table.insert(path, range)
        end
    end
    return path
end

function Preview:navigateFold(parent)
    local fb = self:sourceFold()
    if not fb then
        self.close()
        return
    end
    local selected = {startLine = self.foldedLnum - 1, endLine = self.rangeEnd - 1}
    local cursor = api.nvim_win_get_cursor(floatwin.winid)
    local row = selected.startLine + cursor[1] - 1
    local target
    if parent then
        local path = ancestors(fb.foldRanges, selected)
        target = path[#path]
    else
        -- Prefer the direct child containing the preview cursor, then the next child.
        for _, r in ipairs(fb.foldRanges) do
            if contains(selected, r) and r.endLine >= row then
                if not target or r.startLine < target.startLine
                    or r.startLine == target.startLine and r.endLine > target.endLine then
                    target = r
                end
            end
        end
    end
    if target then
        local first, last = target.startLine + 1, target.endLine + 1
        self:showRange(fb, first, last, math.max(first, math.min(last, row + 1)), cursor[2])
    end
end

function Preview:cancelRender()
    if self.renderTimer then
        self.renderTimer:close()
        self.renderTimer = nil
    end
end

function Preview:showRange(fb, lnum, rangeEnd, oLnum, oCol, enter)
    local bufnr, winid = self.bufnr, self.winid
    local endLnum = rangeEnd
    if self.includeNextLine and not self.isAbove then
        endLnum = math.min(fb:lineCount(), endLnum + 1)
    end
    -- The optional context line belongs to the displayed text only. Use
    -- rangeEnd when matching this fold against its provider parent or children.
    self.foldedLnum, self.foldedEndLnum, self.rangeEnd = lnum, endLnum, rangeEnd
    self.sourceTick = fb:changedtick()
    self:cancelRender()
    local path = ancestors(fb.foldRanges, {startLine = lnum - 1, endLine = rangeEnd - 1})
    local labels = {}
    for _, r in ipairs(path) do
        table.insert(labels, vim.trim(fb:lines(r.startLine + 1)[1]))
    end
    local text = fb:lines(lnum, endLnum)
    table.insert(labels, vim.trim(text[1]))
    floatwin.breadcrumb = table.concat(labels, ' › ')
    floatwin.virtText = self.headerText(winid, fb, lnum, rangeEnd) or {{text[1], 'UfoPreviewWinBar'}}
    api.nvim_buf_clear_namespace(floatwin:getBufnr(), self.ns, 0, -1)
    if floatwin:validate() then
        fn.clearmatches(floatwin.winid)
    end
    utils.winCall(winid, function()
        self:display(function()
            floatwin:setContent(text)
            api.nvim_win_set_cursor(floatwin.winid, {oLnum - lnum + 1, oCol})
            if oLnum > lnum then
                floatwin:call(utils.zz)
            end
            floatwin:refreshTopline()
        end)
    end)
    -- Focus the preview only after its content, cursor and overlays are ready.
    if enter then
        if not self:focus(floatwin.winid) then return end
        vim.wo.cursorline = true
    end
    self:toggleCursor()
    if floatwin.config.border == 'none' then
        api.nvim_echo({{utils.truncateStrByWidth(floatwin.breadcrumb, math.max(1, vim.o.columns - 2))}}, false, {})
    end

    local floatBufnr = floatwin:getBufnr()

    local function doHighlight(s, e)
        render.mapHighlightLimitByRange(bufnr, floatBufnr, lnum - 1,
            {s - 1, 0}, {e - 1, #text[e - lnum + 1]}, text, self.ns)
    end

    -- Window matches use the full scratch range, even when syntax and
    -- extmarks are still being copied in batches around the cursor.
    render.mapMatchByLnum(winid, floatwin.winid, lnum, endLnum)
    local span = 800
    local lower = math.max(lnum, oLnum - span / 2)
    local upper = math.min(endLnum, oLnum + span / 2)
    doHighlight(lower, upper)
    -- Highlight the remaining prefix, then the suffix. An edit or another
    -- peek may supersede this snapshot while the timer callback is queued.
    local function renderSpan(first, finish)
        if first > finish then return end
        local last = math.min(first + span - 1, finish)
        doHighlight(first, last)
        if last < finish then
            local timer
            timer = vim.defer_fn(function()
                if self.renderTimer ~= timer then return end
                self.renderTimer = nil
                if self.validate() and self.sourceTick == fb:changedtick() then
                    renderSpan(last + 1, finish)
                end
            end, 30)
            self.renderTimer = timer
        elseif finish == lower - 1 then
            renderSpan(upper + 1, endLnum)
        end
    end
    if lower > lnum then
        renderSpan(lnum, lower - 1)
    else
        renderSpan(upper + 1, endLnum)
    end
    vim.wo[floatwin.winid].listchars = vim.wo[winid].listchars
    return floatwin.winid
end

function Preview.validate()
    local res = showsSource(Preview.winid, Preview.bufnr) and floatwin:validate()
    if floatwin.showScrollBar then
        res = res and scrollbar:validate()
    end
    return res
end

function Preview.close()
    Preview:detach()
end

function Preview:afterKey()
    local winid = api.nvim_get_current_win()
    if not self:sourceFold() then
        self.close()
    elseif floatwin.winid == winid then
        self:viewChanged()
    elseif winid == self.winid then
        local topline = utils.saveView(winid).topline
        if self.topline ~= topline then
            self:display()
            self.topline = topline
        end
    else
        self.close()
    end
end

function Preview:initialize(namespace, headerText)
    if self.initialized then
        return
    end
    self.initialized = true
    local conf = config.options.preview
    self.keyMessages = conf.mappings
    floatwin:initialize(namespace, conf.win_config)
    self.ns = namespace
    self.headerText = headerText
    self.cursorSignName = highlight.signNames()['UfoPreviewCursorLine']
    return self
end

function Preview:dispose()
    self:detach()
    self.initialized = false
end

return Preview
