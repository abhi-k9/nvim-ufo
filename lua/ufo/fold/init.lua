local api = vim.api
local cmd = vim.cmd

local config = require('ufo.config')
local promise = require('ufo.promise')
local utils = require('ufo.utils')
local provider = require('ufo.provider')
local log = require('ufo.lib.log')
local event = require('ufo.lib.event')
local manager = require('ufo.fold.manager')
local disposable = require('ufo.lib.disposable')

---@class UfoFold
---@field initialized boolean
---@field disposables UfoDisposable[]
local Fold = {}

local updateFoldDebounced, debounced

-- Initial folds belong to visible windows. A filetype plugin may select
-- marker or diff folding during the same BufWinEnter, before we get here.
local function hasFoldWindow(bufnr)
    local winid, windows = utils.getWinByBuf(bufnr)
    for _, id in ipairs(windows or {winid}) do
        if utils.isWinValid(id) and not utils.isDiffOrMarkerFold(id) then
            return true
        end
    end
    return false
end

-- Wait for synchronous window setup and the LSP registry to settle. One
-- token covers both queued and in-flight work, so explicit ranges and a
-- detach/attach pair can supersede a refresh before it even starts.
local function scheduleRefresh(bufnr, fb, requireWindow)
    fb:cancelRequest()
    fb.version = -1
    local refresh = {}
    fb.currentRequest = refresh
    vim.schedule(function()
        if manager:get(bufnr) ~= fb or fb.currentRequest ~= refresh then
            return
        end
        fb.currentRequest = nil
        if not requireWindow or hasFoldWindow(bufnr) then
            Fold.update(bufnr)
        end
    end)
end

-- Neovim remembers window-local options per buffer. Restore the local
-- value (including an empty 'fillchars' that inherits the global setting).
local windowOptions = {}
local foldtext = "v:lua.require'ufo.main'.foldtext()"

local function restoreOptions(id)
    local saved = windowOptions[id]
    windowOptions[id] = nil
    if not saved or not utils.isWinValid(id) or api.nvim_win_get_buf(id) ~= saved.bufnr then
        return
    end
    local wo = vim.wo[id][0]
    -- Respect later changes made by the user or another plugin.
    if wo.foldtext == foldtext then
        wo.foldtext = saved.foldtext
    end
    if wo.fillchars == saved.installed then
        wo.fillchars = saved.fillchars
    end
end

local function setWindowOptions(id, bufnr, parent)
    if not config.options.override_foldtext or windowOptions[id] or not manager:get(bufnr) then
        return
    end
    local wo = vim.wo[id][0]
    local saved = {bufnr = bufnr, foldtext = wo.foldtext, fillchars = wo.fillchars}
    -- A split inherits the source window's overrides. Its original values
    -- are the ones we saved for that source before installing the renderer.
    if parent and parent.bufnr == bufnr then
        if wo.foldtext == foldtext then
            saved.foldtext = parent.foldtext
        end
        if wo.fillchars == parent.installed then
            saved.fillchars = parent.fillchars
        end
    end
    windowOptions[id] = saved
    wo.foldtext = foldtext
    utils.winCall(id, function()
        vim.opt_local.fillchars:append({fold = ' '})
    end)
    saved.installed = wo.fillchars
end

local function setFoldText(bufnr)
    local winid, windows = utils.getWinByBuf(bufnr)
    for _, id in ipairs(windows or {winid}) do
        if utils.isWinValid(id) then
            setWindowOptions(id, bufnr)
        end
    end
end

function Fold.update(bufnr)
    bufnr = bufnr or api.nvim_get_current_buf()
    local fb = manager:get(bufnr)
    if not fb or fb.status == 'stop' then
        return promise.resolve()
    end
    fb.queuedUpdate = nil
    local revision = fb.rangeRevision
    local disabled = manager:isFoldMethodsDisabled(fb)
    -- A user selector can pause, detach or apply explicit ranges itself.
    if manager:get(bufnr) ~= fb or fb.status == 'stop' or fb.rangeRevision ~= revision then
        return promise.resolve()
    end
    if disabled then
        fb:cancelRequest()
        fb.selectedProvider = nil
        fb.version = -1
        if not pcall(fb.getRangesFromExtmarks, fb) then
            fb:resetFoldedLines(true)
        end
        return promise.resolve()
    end
    -- A hidden buffer can already have current ranges. Try applying them before
    -- asking a provider to compute the same buffer version again.
    if fb.status == 'pending' and manager:applyFoldRanges(bufnr) ~= -1 then
        fb.status = 'start'
        return promise.resolve()
    end

    local changedtick, ft, bt = fb:changedtick(), fb:filetype(), fb:buftype()
    -- The token identifies this request even when two requests have the same
    -- changedtick (for example, when an LSP client attaches mid-request).
    fb:cancelRequest()
    local request = {}
    fb.currentRequest = request

    local function finishRequest(resolved)
        if fb.currentRequest ~= request or manager:get(bufnr) ~= fb then
            return false
        end
        fb.currentRequest = nil
        if ft ~= fb:filetype() or bt ~= fb:buftype() or resolved and changedtick ~= fb:changedtick() then
            log.debug('update fold again for bufnr:', bufnr)
            updateFoldDebounced(bufnr)
            return false
        end
        return true
    end

    log.info('providers:', fb.providers)
    return provider:requestFoldingRange(fb.providers, bufnr, request):thenCall(function(res)
        if not finishRequest(true) then
            return
        end
        local selected, ranges = res[1], res[2]
        fb.selectedProvider = type(selected) == 'function' and 'external' or selected
        log.info('selected provider:', fb.selectedProvider)
        if not ranges or (#ranges == 0 and #fb.foldRanges == 0) or not utils.isBufLoaded(bufnr) then
            return
        end
        fb.status = manager:applyFoldRanges(bufnr, ranges) == -1 and 'pending' or 'start'
    end, function(err)
        if not finishRequest(false) then
            return
        end
        return promise.reject(err)
    end)
end

---
---@param bufnr number
function Fold.get(bufnr)
    return manager:get(bufnr)
end

function Fold.buffers()
    return manager.buffers
end

function Fold.apply(bufnr, ranges, manual)
    return manager:applyFoldRanges(bufnr, ranges, manual)
end

function Fold.attach(bufnr)
    bufnr = bufnr or api.nvim_get_current_buf()
    if not manager:attach(bufnr) then
        return
    end
    log.debug('attach bufnr:', bufnr)
    setFoldText(bufnr)
    scheduleRefresh(bufnr, manager:get(bufnr), true)
end

function Fold.setStatus(bufnr, status)
    local fb = manager:get(bufnr)
    local old = ''
    if fb then
        old = fb.status
        fb.status = status
        if status == 'stop' then
            fb:cancelRequest()
        end
    end
    return old
end

updateFoldDebounced = (function()
    local lastBufnr
    debounced = require('ufo.lib.debounce')(function(bufnr, ticket)
        -- flush() schedules delivery. A later write or explicit apply can
        -- supersede it even after the timer has closed.
        local fb = manager:get(bufnr)
        if fb and fb.queuedUpdate == ticket then
            Fold.update(bufnr)
        end
    end, 300)
    return function(bufnr, flush, onlyPending)
        bufnr = bufnr or api.nvim_get_current_buf()
        local fb = manager:get(bufnr)
        if not fb or utils.mode() ~= 'n' or
            onlyPending and fb.status ~= 'pending' or fb.status == 'stop' then
            return
        end
        -- All buffers share this timer. Deliver the previous buffer's edit before
        -- replacing the pending arguments with those of the newly active buffer.
        if lastBufnr ~= bufnr then
            debounced:flush()
        end
        lastBufnr = bufnr
        -- Debounce typing without cancelling the in-flight request on every key.
        fb.queuedUpdate = {}
        debounced(bufnr, fb.queuedUpdate)
        if flush then
            debounced:flush()
        end
    end
end)()

local function handleDiffMode(winid, new, old)
    if old == new then
        return
    end
    if not new then
        local bufnr = api.nvim_win_get_buf(winid)
        local fb = manager:get(bufnr)

        if fb then
            fb:resetFoldedLines(true)

            -- Leaving diff mode can disable folding when the old method was manual.
            -- Let Neovim finish restoring the window options before re-enabling it.
            vim.schedule(function()
                if manager:get(bufnr) == fb and utils.isWinValid(winid)
                    and api.nvim_win_get_buf(winid) == bufnr and vim.wo[winid].foldmethod == 'manual' then
                    utils.winCall(winid, function()
                        cmd('silent! %foldopen!')
                    end)
                    vim.wo[winid].foldenable = true
                end
            end)
            scheduleRefresh(bufnr, fb, true)
        end
    end
end

local function refreshLsp(bufnr, fb)
    if fb and fb.providers and vim.tbl_contains(fb.providers, 'lsp') then
        scheduleRefresh(bufnr, fb)
    end
end

---
---@param ns number
---@return UfoFold
function Fold:initialize(ns)
    if self.initialized then
        return self
    end
    self.initialized = true
    self.disposables = {}
    table.insert(self.disposables, disposable:create(function()
        self.initialized = false
        for id in pairs(windowOptions) do
            restoreOptions(id)
        end
    end))
    event:on('BufDetach', function(bufnr)
        for id, saved in pairs(windowOptions) do
            if saved.bufnr == bufnr then
                restoreOptions(id)
            end
        end
    end, self.disposables)
    event:on('WinClosed', function(id)
        windowOptions[id] = nil
    end, self.disposables)
    event:on('WinNew', function(bufnr)
        local parent = windowOptions[vim.fn.win_getid(vim.fn.winnr('#'))]
        setWindowOptions(api.nvim_get_current_win(), bufnr, parent)
    end, self.disposables)
    -- BufWinLeave only fires for the last window displaying a buffer.
    -- During a window switch BufLeave is followed by WinLeave, so reinstall
    -- the overrides in the still-visible window in that case.
    event:on('BufLeave', function()
        restoreOptions(api.nvim_get_current_win())
    end, self.disposables)
    event:on('WinLeave', function(bufnr)
        setWindowOptions(api.nvim_get_current_win(), bufnr)
    end, self.disposables)
    event:on('BufWinEnter', function(bufnr)
        bufnr = bufnr or api.nvim_get_current_buf()
        local fb = manager:get(bufnr)
        if not fb then
            return
        end
        setFoldText(bufnr)
        if fb.scanned and fb.status == 'start' and manager:applyFoldRanges(bufnr) ~= -1 then
            return
        end
        -- A new buffer may have been hidden before its first scheduled turn.
        if not fb.scanned and not fb.providers and not fb.currentRequest and fb.status == 'start' then
            scheduleRefresh(bufnr, fb, true)
        else
            updateFoldDebounced(bufnr, true, true)
        end
    end, self.disposables)
    event:on('FoldWindowEnabled', function(bufnr)
        local fb = manager:get(bufnr)
        if fb and fb.status ~= 'stop' then
            if manager:applyFoldRanges(bufnr) ~= -1 then
                fb.status = 'start'
            else
                updateFoldDebounced(bufnr, true)
            end
        end
    end, self.disposables)
    local function typeChanged(bufnr, new, old)
        local fb = manager:get(bufnr)
        if not fb or new == old or not fb.providers then
            return
        end
        -- FileType and OptionSet may both report the same change.
        fb.providers = nil
        scheduleRefresh(bufnr, fb)
    end
    event:on('FileTypeChanged', typeChanged, self.disposables)
    event:on('BufTypeChanged', typeChanged, self.disposables)
    event:on('LspChanged', function(bufnr)
        if bufnr then
            refreshLsp(bufnr, manager:get(bufnr))
        else
            -- The Coc extension registers its folding command for all buffers.
            for id, fb in pairs(manager.buffers) do
                refreshLsp(id, fb)
            end
        end
    end, self.disposables)
    event:on('BufWritePost', function(bufnr)
        updateFoldDebounced(bufnr, true)
    end, self.disposables)
    event:on('TextChanged', updateFoldDebounced, self.disposables)
    event:on('ModeChangedToNormal', function(bufnr, oldMode)
        local onlyPending = oldMode ~= 'i' and oldMode ~= 't'
        updateFoldDebounced(bufnr, true, onlyPending)
    end, self.disposables)
    event:on('BufAttach', Fold.attach, self.disposables)
    event:on('DiffModeChanged', handleDiffMode, self.disposables)
    table.insert(self.disposables, manager:initialize(ns, config.options.provider_selector,
        config.options.close_fold_kinds_for_ft, config.options.close_fold_current_line_for_ft))
    return self
end

function Fold:dispose()
    debounced:cancel()
    disposable.disposeAll(self.disposables)
    self.disposables = {}
end

return Fold
