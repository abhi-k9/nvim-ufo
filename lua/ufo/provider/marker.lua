local uv = vim.uv
local foldingrange = require('ufo.model.foldingrange')
local utils = require('ufo.utils')

-- One line can close a fold and open another. Consume tokens in source order.
local OPEN = -1
local CLOSE = 1

---@class UfoMarkerBuffer : UfoLineCache
---@field lines number[][]
---@field foldmarker? string

local Marker = require('ufo.provider.linecache').new()

function Marker.getFolds(bufnr)
    local winid = utils.getWinByBuf(bufnr)
    if winid < 0 then
        return
    end

    ---@type UfoMarkerBuffer?
    local cache = Marker:getBuffer(bufnr) or Marker:addBuffer(bufnr)
    if not cache then
        return
    end

    local buf = cache.buf
    local foldmarker = vim.wo[winid].foldmarker
    local hunks
    local cnt = buf:lineCount()
    if cache.foldmarker ~= foldmarker then
        cache.foldmarker = foldmarker
        hunks = {{1, cnt}}
    else
        hunks = buf:buildMissingHunk(cache.lines, 1, cnt)
    end
    local markerLines = cache.lines
    local startPat, endPat = unpack(vim.split(foldmarker, ',', {plain = true}))
    for _, hunk in ipairs(hunks) do
        local startLnum, endLnum = hunk[1], hunk[2]
        local lines = buf:lines(startLnum, endLnum)
        for i, line in ipairs(lines) do
            -- open position start, close position start
            local ops, cps = 0, 0
            -- open position end, close position end
            local ope, cpe
            local j = 1
            local res = {}
            local len = #line
            while true do
                if ops <= len and j > ops then
                    ops, ope = line:find(startPat, j, true)
                    if not ops then
                        ops = len + 1
                    end
                end
                if cps <= len and j > cps then
                    cps, cpe = line:find(endPat, j, true)
                    if not cps then
                        cps = len + 1
                    end
                end
                if ops > len and cps > len then
                    break
                end
                if ops <= cps then
                    table.insert(res, OPEN)
                    j = ope + 1
                else
                    table.insert(res, CLOSE)
                    j = cpe + 1
                end
            end
            markerLines[startLnum + i - 1] = res
        end
    end

    cache.version = buf:changedtick()
    cache.hrtime = uv.hrtime()

    local ranges = {}
    local stack = {}
    for lnum, lmarkers in ipairs(markerLines) do
        for _, v in ipairs(lmarkers) do
            if v == OPEN then
                table.insert(stack, lnum)
            else
                local last = stack[#stack]
                if last then
                    table.remove(stack)
                    table.insert(ranges, foldingrange.new(last - 1, lnum - 1,
                        nil, nil, 'marker')
                    )
                end
            end
        end
    end

    while #stack > 0 do
        local last = table.remove(stack)
        table.insert(ranges, foldingrange.new(last - 1, cnt - 1,
            nil, nil, 'marker'))
    end

    return ranges
end

return Marker
