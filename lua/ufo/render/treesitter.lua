local highlighter = require('vim.treesitter.highlighter')

local M = {}

-- Resolve the same language-qualified group Neovim uses for a capture.
-- Capture IDs are local to a query. Repeated ranges reuse the highlight
-- ID without calling the highlighter's private cache accessor.
local captureIds = setmetatable({}, {__mode = 'k'})

local function highlightId(query, capture, lang)
    local ids = captureIds[query]
    if not ids then
        ids = {}
        captureIds[query] = ids
    end
    if not ids[capture] then
        local name = query.captures[capture]
        ids[capture] = vim.startswith(name, '_') and 0
            or vim.api.nvim_get_hl_id_by_name('@' .. name .. '.' .. lang)
    end
    return ids[capture]
end

function M.rendering(bufnr)
    local data = highlighter.active[bufnr]
    return data ~= nil and data.parsing
end

---
---@param bufnr number
---@param startRange number[] Zero-based source row and byte column.
---@param endRange number[] Zero-based end row and exclusive byte column.
---@param hlGroups? table<number|string, table>
---@return table
function M.getHighlightsByRange(bufnr, startRange, endRange, hlGroups)
    local data = highlighter.active[bufnr]
    if not data then
        return {}
    end
    local res = {}
    local row, col = startRange[1], startRange[2]
    local endRow, endCol = endRange[1], endRange[2]
    -- Injected languages have their own highlight queries. Clip their captures
    -- to the requested portion of the source before handing them to the renderer.
    data.tree:for_each_tree(function(tstree, tree)
        if not tstree then
            return
        end
        local root = tstree:root()
        local rootStartRow, _, rootEndRow, _ = root:range()
        if rootEndRow < row or rootStartRow > endRow then
            return
        end
        local lang = tree:lang()
        local query = data:get_query(lang):query()
        -- Some injected languages may not have highlight queries.
        if not query then
            return
        end
        local iter = query:iter_captures(root, data.bufnr, row, endRow + 1)
        -- Record the last range and priority
        local lsr, lsc, ler, lec, lpriority, last
        for capture, node, metadata in iter do
            if not capture then
                break
            end
            local hlId = highlightId(query, capture, lang)
            local priority = tonumber(metadata.priority) or 100
            local conceal = metadata.conceal
            local sr, sc, er, ec = node:range()
            if row <= er and endRow >= sr then
                if sr < row or sr == row and sc < col then
                    sr, sc = row, col
                end
                if er > endRow or er == endRow and ec > endCol then
                    er, ec = endRow, endCol
                end
                if hlGroups then
                    -- Overlap highlighting if range is equal to last's
                    if lsr == sr and lsc == sc and ler == er and lec == ec then
                        if hlGroups[hlId].fg and lpriority <= priority then
                            last[5], last[6], last[7] = hlId, priority, conceal
                        end
                    else
                        last = {sr, sc, er, ec, hlId, priority, conceal}
                        table.insert(res, last)
                    end
                    lsr, lsc, ler, lec, lpriority = sr, sc, er, ec, priority
                else
                    table.insert(res, {sr, sc, er, ec, hlId, priority, conceal})
                end
            end
        end
    end)
    return res
end

return M
