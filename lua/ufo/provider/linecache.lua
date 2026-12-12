local bufmanager = require('ufo.bufmanager')
local disposable = require('ufo.lib.disposable')
local event = require('ufo.lib.event')
local uv = vim.uv

---@class UfoLineCache
---@field buf UfoBuffer
---@field lines table<number, number|number[]|false> Indent levels or marker tokens, with false for edited lines.
---@field version number
---@field hrtime number

-- Each provider owns its caches and subscribes only while it has buffers.
-- Switching providers must not invalidate another provider's cached lines.
local function new()
    local provider = {}
    local buffers = {}
    local subscriptions = {}

    function provider:dispose()
        disposable.disposeAll(subscriptions)
        subscriptions = {}
        buffers = {}
    end

    local function removeBuffer(bufnr)
        if buffers[bufnr] then
            buffers[bufnr] = nil
            if not next(buffers) then
                provider:dispose()
            end
        end
    end

    local function onLinesChanged(bufnr, changedtick, first, last, lastUpdated)
        local cache = buffers[bufnr]
        if not cache then
            return
        end
        -- Stop tracking an inactive provider after both 20 edits and 20 seconds.
        if changedtick > cache.version + 20 and uv.hrtime() - cache.hrtime > 20 * 1e9 then
            removeBuffer(bufnr)
            return
        end
        cache.lines = cache.buf:handleLinesChanged(cache.lines, first, last, lastUpdated)
    end

    ---@return UfoLineCache?
    function provider:getBuffer(bufnr)
        return buffers[bufnr]
    end

    ---@return UfoLineCache?
    function provider:addBuffer(bufnr)
        local buf = bufmanager:get(bufnr)
        if not buf then
            return
        end
        if not next(buffers) then
            event:on('BufLinesChanged', onLinesChanged, subscriptions)
            event:on('BufDetach', removeBuffer, subscriptions)
            event:on('BufReload', removeBuffer, subscriptions)
        end
        local cache = {buf = buf, lines = {}, version = 0, hrtime = uv.hrtime()}
        buffers[bufnr] = cache
        return cache
    end

    return provider
end

return {new = new}
