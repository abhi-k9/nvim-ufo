local uv = vim.uv
local foldingrange = require('ufo.model.foldingrange')

---@class UfoIndentBuffer : UfoLineCache
---@field lines number[]
---@field tabstop? number
---@field shiftWidth? number

local Indent = require('ufo.provider.linecache').new()

function Indent.getFolds(bufnr)
    ---@type UfoIndentBuffer?
    local cache = Indent:getBuffer(bufnr) or Indent:addBuffer(bufnr)
    if not cache then
        return
    end
    local buf = cache.buf
    local ts, sw = vim.bo[bufnr].ts, vim.bo[bufnr].sw
    local hunks
    local cnt = buf:lineCount()
    if ts ~= cache.tabstop or sw ~= cache.shiftWidth then
        cache.tabstop, cache.shiftWidth = ts, sw
        hunks = {{1, cnt}}
    else
        hunks = buf:buildMissingHunk(cache.lines, 1, cnt)
    end
    if sw == 0 then
        sw = ts
    end
    local levels = cache.lines
    for _, hunk in ipairs(hunks) do
        local startLnum, endLnum = hunk[1], hunk[2]
        local lines = buf:lines(startLnum, endLnum)
        for i, line in ipairs(lines) do
            local level = -1
            local n = 0
            for col = 1, #line do
                -- compare byte is slightly faster than a char in the string
                local b = line:byte(col, col)
                if b == 0x20 then
                    -- ' '
                    n = n + 1
                elseif b == 0x09 then
                    -- '\t'
                    n = n + (ts - (n % ts))
                else
                    level = math.ceil(n / sw)
                    break
                end
            end
            levels[startLnum + i - 1] = level
        end
    end

    cache.version = buf:changedtick()
    cache.hrtime = uv.hrtime()

    local ranges = {}
    local stack = {}

    local function pop(curLevel, lastLnum)
        while #stack > 0 do
            local data = stack[#stack]
            local level, lnum = data[1], data[2]
            if level >= curLevel then
                table.insert(ranges, foldingrange.new(lnum - 1, lastLnum - 1))
                table.remove(stack)
            else
                break
            end
        end
    end

    -- Keep the previous nonblank line as a possible header. An indent pushes it
    -- onto the stack and a dedent finishes the intervening folds.
    local lastLnum = 1
    local lastLevel = levels[1]
    for i, level in ipairs(levels) do
        if level >= 0 then
            if level > 0 and level > lastLevel then
                table.insert(stack, {lastLevel, lastLnum})
            elseif level < lastLevel then
                pop(level, lastLnum)
            end
            lastLevel = level
            lastLnum = i
        end
    end
    pop(0, lastLnum)
    return ranges
end

return Indent
