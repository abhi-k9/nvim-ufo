---@class UfoUtils
local M = {}
local api = vim.api
local fn = vim.fn
local cmd = vim.cmd

---
---@return string
function M.mode()
    return api.nvim_get_mode().mode
end

---
---@param bufnr number
---@return number winid Current window if it shows the buffer, another match, or -1.
---@return number[]? windows All matching windows when the buffer has multiple views.
function M.getWinByBuf(bufnr)
    local curBufnr
    if not bufnr then
        curBufnr = api.nvim_get_current_buf()
        bufnr = curBufnr
    end
    local winids = {}
    for _, winid in ipairs(api.nvim_list_wins()) do
        -- A tab can close while its windows are being torn down.
        if api.nvim_win_is_valid(winid) and bufnr == api.nvim_win_get_buf(winid) then
            table.insert(winids, winid)
        end
    end
    if #winids == 0 then
        return -1
    elseif #winids == 1 then
        return winids[1]
    else
        if not curBufnr then
            curBufnr = api.nvim_get_current_buf()
        end
        local winid = curBufnr == bufnr and api.nvim_get_current_win() or winids[1]
        return winid, winids
    end
end

---
---@param winid number
---@param f fun(): any
---@return any
function M.winCall(winid, f)
    if winid == 0 or winid == api.nvim_get_current_win() then
        return f()
    else
        return api.nvim_win_call(winid, f)
    end
end

---
---@param winid number
---@param lnum number
---@return number
function M.foldClosed(winid, lnum)
    return M.winCall(winid, function()
        return fn.foldclosed(lnum)
    end)
end

---
---@param winid number
---@param lnum number
---@return number
function M.foldClosedEnd(winid, lnum)
    return M.winCall(winid, function()
        return fn.foldclosedend(lnum)
    end)
end

function M.zz()
    local lnum1, lcount = api.nvim_win_get_cursor(0)[1], api.nvim_buf_line_count(0)
    local zb = 'keepj norm! %dzb'
    if lnum1 == lcount then
        cmd(zb:format(lnum1))
        return
    end
    cmd('norm! zvzz')
    lnum1 = api.nvim_win_get_cursor(0)[1]
    cmd('norm! L')
    local lnum2 = api.nvim_win_get_cursor(0)[1]
    if lnum2 + fn.getwinvar(0, '&scrolloff') >= lcount then
        cmd(zb:format(lnum2))
    end
    if lnum1 ~= lnum2 then
        cmd('keepj norm! ``')
    end
end

---
---@param winid number
---@return boolean
function M.isDiffOrMarkerFold(winid)
    local method = vim.wo[winid].foldmethod
    return method == 'diff' or method == 'marker'
end

---
---@param winid number
---@return table<string, number>
function M.getWinInfo(winid)
    local winfos = fn.getwininfo(winid)
    assert(type(winfos) == 'table' and #winfos == 1,
        '`getwininfo` expected 1 table with single element.')
    return winfos[1]
end

---@param str string
---@param targetWidth number
---@param startCol? number Screen column of the chunk, for tab stops.
---@return string
function M.truncateStrByWidth(str, targetWidth, startCol)
    if targetWidth <= 0 then return '' end
    -- Avoid passing NUL bytes to Vimscript as a Blob.
    str = str:gsub('%z', '^@')
    startCol = startCol or 0
    if fn.strdisplaywidth(str, startCol) <= targetWidth then
        return str
    end
    local width = 0
    local byteOff = 0
    while byteOff < #str do
        local part = fn.strpart(str, byteOff, 1, true)
        width = width + fn.strdisplaywidth(part, startCol + width)
        if width > targetWidth then
            break
        end
        byteOff = byteOff + #part
    end
    return str:sub(1, byteOff)
end

---
---@param winid number
---@return number
function M.textoff(winid)
    return M.getWinInfo(winid).textoff
end

---
---@param winid number
---@return boolean
function M.isWinValid(winid)
    return type(winid) == 'number' and winid > 0 and api.nvim_win_is_valid(winid)
end

---
---@param bufnr number
---@return boolean
function M.isBufLoaded(bufnr)
    return type(bufnr) == 'number' and bufnr > 0 and api.nvim_buf_is_loaded(bufnr)
end

---Walk backward by screen rows to put line at its previous height in the window.
---A closed fold takes one row. Wrapping and diff filler can add rows to a line.
---@param winid number
---@param line number One-based source line.
---@param lsizes number Desired number of screen rows above the line.
---@return number topline
---@return number topfill
function M.evaluateTopline(winid, line, lsizes)
    local function height(lnum)
        return api.nvim_win_text_height(winid, {start_row = lnum - 1, end_row = lnum - 1})
    end

    local header = M.foldClosed(winid, line)
    local top = header == -1 and line or header
    local remaining = math.max(0, lsizes)
    local fill = math.min(remaining, height(top).fill)
    remaining = remaining - fill
    while remaining > 0 and top > 1 do
        header = M.foldClosed(winid, top - 1)
        local previous = header == -1 and top - 1 or header
        local size = height(previous)
        -- A wrapped line must fit as a whole. Virtual lines and diff
        -- filler above it can be partially visible at the top of a window.
        local rows = size.all - size.fill
        if rows > remaining then break end
        top = previous
        remaining = remaining - rows
        fill = math.min(remaining, size.fill)
        remaining = remaining - fill
    end
    return top, fill
end

---
---@param winid number
---@return table
function M.saveView(winid)
    return M.winCall(winid, fn.winsaveview)
end

---
---@param winid number
---@param view table
function M.restView(winid, view)
    M.winCall(winid, function()
        fn.winrestview(view)
    end)
end

---
---@param winid number
---@return number
function M.wrow(winid)
    return M.winCall(winid, fn.winline) - 1
end

return M
