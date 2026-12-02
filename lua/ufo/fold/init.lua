local api = vim.api
local cmd = vim.cmd

local config = require('ufo.config')
local promise = require('promise')
local async = require('async')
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

local updateFoldDebounced

---@param bufnr number
---@return Promise
local function tryUpdateFold(bufnr)
    local fb = manager:get(bufnr)
    return async(function()
        -- Give other plugins time to set window-local fold methods.
        await(utils.wait(50))
        if manager:get(bufnr) ~= fb then
            return
        end
        local winid, windows = utils.getWinByBuf(bufnr)
        for _, id in ipairs(windows or {winid}) do
            if utils.isWinValid(id) and not utils.isDiffOrMarkerFold(id) then
                await(Fold.update(bufnr))
                return
            end
        end
    end)
end

local function setFoldText(bufnr)
    if not config.override_foldtext then
        return
    end
    local winid, windows = utils.getWinByBuf(bufnr)
    for _, id in ipairs(windows or {winid}) do
        if utils.isWinValid(id) then
            utils.winCall(id, function()
                cmd([[
                    setl foldtext=v:lua.require'ufo.main'.foldtext()
                    setl fillchars+=fold:\ ]])
            end)
        end
    end
end

function Fold.update(bufnr)
    bufnr = bufnr or api.nvim_get_current_buf()
    local fb = manager:get(bufnr)
    if not fb or fb.status == 'stop' then
        return promise.resolve()
    end
    if manager:isFoldMethodsDisabled(fb) then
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
    return provider:requestFoldingRange(fb.providers, bufnr):thenCall(function(res)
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
    tryUpdateFold(bufnr)
end

function Fold.setStatus(bufnr, status)
    local fb = manager:get(bufnr)
    local old = ''
    if fb then
        old = fb.status
        fb.status = status
        if status == 'stop' then
            fb.currentRequest = nil
        end
    end
    return old
end

updateFoldDebounced = (function()
    local lastBufnr
    local debounced = require('ufo.lib.debounce')(Fold.update, 300)
    return function(bufnr, flush, onlyPending)
        bufnr = bufnr or api.nvim_get_current_buf()
        local fb = manager:get(bufnr)
        if not fb or utils.mode() ~= 'n' or
            onlyPending and fb.status ~= 'pending' or fb.status == 'stop' then
            return
        end
        if lastBufnr ~= bufnr then
            debounced:flush()
        end
        lastBufnr = bufnr
        debounced(bufnr)
        if flush then
            debounced:flush()
        end
    end
end)()

local function handleDiffMode(winid, new, old)
    if old == new then
        return
    end
    if not utils.has10() then
        new, old = new == '1', old == '1'
    end
    if not new then
        local bufnr = api.nvim_win_get_buf(winid)
        local fb = manager:get(bufnr)

        if fb then
            fb:resetFoldedLines(true)

            -- TODO
            -- buffer go back normal mode from diff mode will disable `foldenable` if the foldmethod was
            -- `manual` before entering diff mode. Unfortunately, foldmethod will always be `manual` if
            -- enable ufo, `foldenable` will be disabled.

            -- `set foldenable` forcedly, feel free to open an issue if ufo is evil.
            promise.resolve():thenCall(function()
                if utils.isWinValid(winid) and vim.wo[winid].foldmethod == 'manual' then
                    utils.winCall(winid, function()
                        cmd('silent! %foldopen!')
                    end)
                    vim.wo[winid].foldenable = true
                end
            end)
            tryUpdateFold(bufnr)
        end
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
    end))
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
        updateFoldDebounced(bufnr, true, true)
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
    table.insert(self.disposables, manager:initialize(ns, config.provider_selector,
        config.close_fold_kinds_for_ft, config.close_fold_current_line_for_ft))
    return self
end

function Fold:dispose()
    disposable.disposeAll(self.disposables)
    self.disposables = {}
end

return Fold
