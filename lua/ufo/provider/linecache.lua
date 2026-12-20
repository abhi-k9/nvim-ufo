local bufmanager = require('ufo.bufmanager')
local disposable = require('ufo.lib.disposable')
local event = require('ufo.lib.event')
local uv = vim.uv

---@class UfoLineCache
---@field buf UfoBuffer
---@field lines table<number, number|number[]|false> Indent levels or marker tokens, with false for edited lines.
---@field version number
---@field hrtime number

local Cache = {}
Cache.__index = Cache

-- Fetch contiguous gaps together. For many scattered edits a single
-- buffer read is cheaper than one API call per missing span.
function Cache:missing(count)
    local hunks, first, missing = {}, nil, 0
    for i = 1, count do
        if not self.lines[i] then
            first = first or i
            missing = missing + 1
        elseif first then
            table.insert(hunks, {first, i - 1})
            first = nil
        end
    end
    if first then table.insert(hunks, {first, count}) end
    if #hunks > 2 and missing > count / 4 then
        return {{1, count}}
    end
    return hunks
end

-- on_lines uses zero-based exclusive ends. Move the unchanged suffix
-- once, then mark replacement lines as missing in the one-based cache.
local function changeLines(lines, first, last, newLast)
    local delta = newLast - last
    if delta ~= 0 then
        local size = #lines
        if table.move then
            table.move(lines, last + 1, size, newLast + 1)
        elseif delta > 0 then
            for i = size, last + 1, -1 do lines[i + delta] = lines[i] end
        else
            for i = last + 1, size do lines[i + delta] = lines[i] end
        end
        for i = size + delta + 1, size do lines[i] = nil end
    end
    for i = first + 1, newLast do lines[i] = false end
end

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
        changeLines(cache.lines, first, last, lastUpdated)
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
        local cache = setmetatable({buf = buf, lines = {}, version = 0, hrtime = uv.hrtime()}, Cache)
        buffers[bufnr] = cache
        return cache
    end

    return provider
end

return {new = new}
