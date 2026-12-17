local fn = vim.fn

local M = {}

-- getmatches() returns whole lines as {lnum} and partial lines as
-- {lnum, col, length}. Keep byte columns while shifting the line numbers.
local function positions(match, first, last)
    local result = {}
    local i = 1
    while match['pos' .. i] do
        local pos = match['pos' .. i]
        if pos[1] >= first and pos[1] <= last then
            pos[1] = pos[1] - first + 1
            table.insert(result, pos)
        end
        i = i + 1
    end
    return result
end

function M.mapHighlightsByLnum(srcWinid, dstWinid, first, last)
    -- Match IDs are local to the source window. Let the preview allocate
    -- its own IDs. setmatches() truncates a positional match after pos8.
    for _, m in ipairs(fn.getmatches(srcWinid)) do
        local opts = {window = dstWinid, conceal = m.conceal}
        if m.pattern then
            fn.matchadd(m.group, m.pattern, m.priority, -1, opts)
        else
            local rows = positions(m, first, last)
            if #rows > 0 then
                fn.matchaddpos(m.group, rows, m.priority, -1, opts)
            end
        end
    end
end

return M
