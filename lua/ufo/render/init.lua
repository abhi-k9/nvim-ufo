local api = vim.api
local fn = vim.fn

local highlight = require('ufo.highlight')
local extmark = require('ufo.render.extmark')
local treesitter = require('ufo.render.treesitter')
local match = require('ufo.render.match')

local M = {}

-- Each slot represents one source byte. All bytes in a concealed span point
-- back to its first column so captureVirtText emits the replacement only once.
local function fillSlots(marks, len, concealLevel)
    local res = {}
    local prioritySlots = {}
    local hlGroups = highlight.hlGroups()
    local concealEnabled = concealLevel > 0
    for _, m in ipairs(marks) do
        ---@type 'string'|'number'
        local hlGroup = m[5]
        local cchar = m[7]
        local isConcealSlot = concealEnabled and cchar
        if isConcealSlot or hlGroup and hlGroups[hlGroup].fg then
            local col, endCol, priority = m[2], m[4], m[6]
            if endCol == -1 then
                endCol = len
            end
            if isConcealSlot and concealLevel == 3 then
                cchar = ''
            end
            local e = isConcealSlot and {col + 1, cchar, hlGroup} or hlGroup
            for i = col + 1, endCol do
                local oPriority = prioritySlots[i]
                local oType = type(res[i])
                if oType == 'nil' then
                    res[i], prioritySlots[i] = e, priority
                elseif oType == 'string' or oType == 'number' then
                    if isConcealSlot or oPriority <= priority then
                        res[i], prioritySlots[i] = e, priority
                    end
                else
                    if isConcealSlot and oPriority <= priority then
                        res[i], prioritySlots[i] = e, priority
                    end
                end
            end
        end
    end
    return res
end

local function handleSyntaxSlot(slotData, slotLen, bufnr, lnum, syntax, concealEnabled)
    if not syntax and not concealEnabled then
        return
    end
    api.nvim_buf_call(bufnr, function()
        local lastConcealId = -1
        local lastConcealCol = 0
        for i = 1, slotLen do
            if concealEnabled then
                local concealed = fn.synconcealed(lnum, i)
                if concealed[1] == 1 then
                    local cchar, concealId = concealed[2], concealed[3]
                    if concealId ~= lastConcealId then
                        if type(slotData[i]) ~= 'table' or slotData[i][1] ~= i then
                            slotData[i] = {i, cchar, 'Conceal'}
                        end
                        lastConcealCol = i
                        lastConcealId = concealId
                    else
                        slotData[i] = {lastConcealCol, cchar, 'Conceal'}
                    end
                end
            end
            if syntax and not slotData[i] then
                local hlGroupId = fn.synID(lnum, i, true)
                if hlGroupId ~= 0 then
                    slotData[i] = hlGroupId
                end
            end
        end
    end)
end

-- 1-indexed
local function syntaxToRowHighlightRange(res, lnum, startCol, endCol)
    local lastIndex = 1
    local lastHlId
    for c = startCol, endCol do
        local hlId = fn.synID(lnum, c, true)
        if lastHlId and lastHlId ~= hlId then
            table.insert(res, {lnum, lastIndex, c - 1, lastHlId})
            lastIndex = c
        end
        lastHlId = hlId
    end
    table.insert(res, {lnum, lastIndex, endCol, lastHlId})
end

local function mapHighlightMarkers(bufnr, startRow, marks, hlGroups, ns)
    for _, m in ipairs(marks) do
        local hlGroup = m[5]
        if next(hlGroups[hlGroup]) then
            local sr, sc = m[1] - startRow, m[2]
            local er, ec = m[3] - startRow, m[4]
            extmark.setHighlight(bufnr, ns, sr, sc, er, ec, hlGroup, m[6])
        end
    end
end

local function mapInlayMarkers(bufnr, startRow, marks, ns)
    for _, m in ipairs(marks) do
        local sr, sc = m[1] - startRow, m[2]
        extmark.setVirtText(bufnr, ns, sr, sc, m[3], {
            priority = m[4],
            virt_text_pos = 'inline'
        })
    end
end

M.rendering = treesitter.rendering

function M.mapHighlightLimitByRange(srcBufnr, dstBufnr, baseRow, startRange, endRange, text, ns)
    local startRow, startCol = startRange[1], startRange[2]
    local endRow, endCol = endRange[1], endRange[2]
    local nss = {}
    for _, namespace in pairs(api.nvim_get_namespaces()) do
        if ns ~= namespace then
            table.insert(nss, namespace)
        end
    end
    local hlGroups = highlight.hlGroups()
    local hlMarks, inlayMarks = extmark.getHighlightsAndInlayByRange(srcBufnr, startRange, endRange, nss)
    mapHighlightMarkers(dstBufnr, baseRow, hlMarks, hlGroups, ns)
    hlMarks = treesitter.getHighlightsByRange(srcBufnr, startRange, endRange, hlGroups)
    mapHighlightMarkers(dstBufnr, baseRow, hlMarks, hlGroups, ns)
    if vim.bo[srcBufnr].syntax ~= '' then
        api.nvim_buf_call(srcBufnr, function()
            local res = {}
            local lnum, endLnum = startRow + 1, endRow + 1
            if lnum == endLnum then
                syntaxToRowHighlightRange(res, lnum, startCol + 1, endCol)
            else
                for l = lnum, endLnum - 1 do
                    syntaxToRowHighlightRange(res, l, 1, #text[l - baseRow])
                end
                syntaxToRowHighlightRange(res, endLnum, 1, endCol)
            end
            for _, r in ipairs(res) do
                local row = r[1] - baseRow - 1
                extmark.setHighlight(dstBufnr, ns, row, r[2] - 1, row, r[3], r[4], 1)
            end
        end)
    end
    mapInlayMarkers(dstBufnr, baseRow, inlayMarks, ns)
end

M.mapMatchByLnum = match.mapHighlightsByLnum

function M.setVirtText(bufnr, ns, row, col, virtText, opts)
    return extmark.setVirtText(bufnr, ns, row, col, virtText, opts)
end

-- Keep the exact decorations used for a header. A provider may change the
-- text, priority or position of a mark without changing its ID.
function M.lineDecorations(bufnr, lnum, len, namespaces)
    local highlights, inlays = extmark.getHighlightsAndInlayByRange(
        bufnr, {lnum - 1, 0}, {lnum - 1, len}, namespaces)
    return {highlights = highlights, inlays = inlays}
end

function M.captureVirtText(bufnr, text, lnum, syntax, namespaces, concealLevel)
    local len = #text
    local decorations = M.lineDecorations(bufnr, lnum, len, namespaces)
    local extMarks = decorations.highlights
    -- Sorting and consuming inline chunks must leave the snapshot intact.
    local inlayMarks = vim.list_slice(decorations.inlays)
    if len == 0 and #inlayMarks == 0 then
        return {{'', 'UfoFoldedFg'}}, decorations
    end
    local tsMarks = treesitter.getHighlightsByRange(bufnr, {lnum - 1, 0}, {lnum - 1, len})

    local marks = {}
    for _, m in ipairs(extMarks) do
        table.insert(marks, m)
    end
    for _, m in ipairs(tsMarks) do
        table.insert(marks, m)
    end

    table.sort(inlayMarks, function(a, b)
        local aCol, bCol, aPriority, bPriority = a[2], b[2], a[4], b[4]
        if aCol == bCol then
            return aPriority > bPriority
        else
            return aCol > bCol
        end
    end)

    local sData = fillSlots(marks, len, concealLevel)
    handleSyntaxSlot(sData, len, bufnr, lnum, syntax, concealLevel > 0)
    local virtText = {}
    local inlayMark = table.remove(inlayMarks)
    local shouldInsertChunk = true
    -- Extmark columns are zero-based byte offsets, including the end of the line.
    for col = 0, len do
        while inlayMark and inlayMark[2] == col do
            for _, chunk in ipairs(inlayMark[3]) do
                table.insert(virtText, chunk)
            end
            inlayMark = table.remove(inlayMarks)
            shouldInsertChunk = true
        end
        if col == len then
            break
        end
        local i = col + 1
        local e = sData[i] or 'UfoFoldedFg'
        local eType = type(e)
        if eType == 'table' then
            local startCol, cchar, hlGroup = e[1], e[2], e[3]
            if startCol == i then
                table.insert(virtText, {cchar, hlGroup})
            end
            shouldInsertChunk = true
        else
            local lastChunk = virtText[#virtText] or {}
            if shouldInsertChunk or e ~= lastChunk[2] then
                table.insert(virtText, {{i, i}, e})
                shouldInsertChunk = false
            else
                lastChunk[1][2] = i
            end
        end
    end

    for _, chunk in ipairs(virtText) do
        local e1, e2 = chunk[1], chunk[2]
        if type(e1) == 'table' then
            local sc, ec = e1[1], e1[2]
            chunk[1] = text:sub(sc, ec)
        end
        if e2 == 'Normal' then
            chunk[2] = 'UfoFoldedFg'
        end
    end
    return virtText, decorations
end

local highlights = {}

local function expire(timer)
    -- Closing the timer cannot retract a callback already on the editor
    -- queue. Release the IDs once, before a later setup can reuse them.
    local item = highlights[timer]
    if not item then return end
    highlights[timer] = nil
    if not timer:is_closing() then timer:close() end
    item.clear()
end

function M.clearOpenFoldHighlights(bufnr, winid)
    for timer, item in pairs(highlights) do
        if (not bufnr or item.bufnr == bufnr) and (not winid or item.winid == winid) then
            expire(timer)
        end
    end
end

---Use a window-local match for a shared buffer so opening a fold in
---one split does not highlight the same rows in every other split.
---@param handle number
---@param hlGroup string
---@param ns number
---@param start number
---@param finish number
---@param delay? number
---@param shared? boolean
---@return uv.uv_timer_t
function M.highlightLinesWithTimeout(handle, hlGroup, ns, start, finish, delay, shared)
    vim.validate('handle', handle, 'number')
    vim.validate('hlGroup', hlGroup, 'string')
    vim.validate('ns', ns, 'number')
    vim.validate('start', start, 'number')
    vim.validate('finish', finish, 'number')
    vim.validate('delay', delay, 'number', true)
    vim.validate('shared', shared, 'boolean', true)
    local clearHighlight
    if shared then
        local rows = {}
        for i = start, finish do
            table.insert(rows, {i})
        end
        local id = fn.matchaddpos(hlGroup, rows, 10, -1, {window = handle})
        clearHighlight = function()
            pcall(fn.matchdelete, id, handle)
        end
    else
        local ids = {}
        local o = {hl_group = hlGroup}
        for i = start, finish do
            local row, col = i - 1, 0
            o.end_row = i
            o.end_col = 0
            table.insert(ids, api.nvim_buf_set_extmark(handle, ns, row, col, o))
        end
        clearHighlight = function()
            for _, id in ipairs(ids) do
                pcall(api.nvim_buf_del_extmark, handle, ns, id)
            end
        end
    end
    local timer
    timer = vim.defer_fn(function() expire(timer) end, delay or 300)
    highlights[timer] = {
        bufnr = shared and api.nvim_win_get_buf(handle) or handle,
        winid = shared and handle or nil,
        clear = clearHighlight
    }
    return timer
end

return M
