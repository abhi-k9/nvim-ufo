local event = require('ufo.lib.event')

local api = vim.api

---@class UfoBuffer
---@field bufnr number
---@field attached boolean
---@field bt string
---@field ft string
---@field _syntax string
local Buffer = {}

function Buffer:new(bufnr)
    local o = setmetatable({}, self)
    self.__index = self
    o.bufnr = bufnr
    o:reload()
    return o
end

function Buffer:reload()
    self._changedtick = api.nvim_buf_get_changedtick(self.bufnr)
end

-- Lua attachments can only unsubscribe from inside a callback. Keep one
-- subscription per loaded buffer across detach/attach and setup cycles.
-- false means it has no owner and will retire on the next edit or unload.
---@type table<number, UfoBuffer|false>
local owners = {}

function Buffer:dispose()
    if owners[self.bufnr] == self then
        owners[self.bufnr] = false
    end
    self.attached = false
    self.bt = nil
    self.ft = nil
    self._syntax = nil
end

local function onLines(_, bufnr, changedtick, first, last, newLast, byteCount)
    local buf = owners[bufnr]
    if not buf then
        owners[bufnr] = nil
        return true
    end
    if first == last and last == newLast and byteCount == 0 then
        return
    end
    -- Recomputing expression folds can send a duplicate notification.
    if buf._changedtick == changedtick then
        return
    end
    buf._changedtick = changedtick
    event:emit('BufLinesChanged', bufnr, changedtick, first, last, newLast, byteCount)
end

local function onChangedtick(_, bufnr, changedtick)
    local buf = owners[bufnr]
    if buf then
        buf._changedtick = changedtick
    end
end

local function onDetach(_, bufnr)
    local buf = owners[bufnr]
    owners[bufnr] = nil
    if buf then
        -- Neovim holds textlock here. Window cleanup must be deferred.
        event:emit('BufDetach', bufnr, true)
    end
end

local function onReload(_, bufnr)
    local buf = owners[bufnr]
    if buf then
        buf:reload()
        event:emit('BufReload', bufnr)
    end
end

function Buffer:attach()
    local bt = vim.bo[self.bufnr].buftype
    if bt == 'terminal' or bt == 'prompt' then
        return false
    end
    if owners[self.bufnr] == nil and not api.nvim_buf_attach(self.bufnr, false, {
        on_lines = onLines,
        on_changedtick = onChangedtick,
        on_detach = onDetach,
        on_reload = onReload
    }) then
        return false
    end
    owners[self.bufnr] = self
    self.attached = true
    event:emit('BufAttach', self.bufnr)
    return self.attached
end

---Group uncached lines into inclusive spans for bulk reads. Small gaps are cheap
---to reread when fetching many separate spans would require more API calls.
---@param lines table<number, any|boolean>
---@param lnum number
---@param endLnum number
---@return table[]
function Buffer:buildMissingHunk(lines, lnum, endLnum)
    local hunks = {}
    local s, e
    local cnt = 0
    for i = lnum, endLnum do
        if not lines[i] then
            cnt = cnt + 1
            if not s then
                s = i
            end
            e = i
        elseif e then
            table.insert(hunks, {s, e})
            s, e = nil, nil
        end
    end
    if e then
        table.insert(hunks, {s, e})
    end
    -- scan backward
    if #hunks > 0 then
        local firstHunk = hunks[1]
        local fhLnum = firstHunk[1]
        if fhLnum == lnum then
            local i = lnum - 1
            while i > 0 do
                if lines[i] then
                    break
                end
                i = i - 1
            end
            fhLnum = i + 1
            cnt = cnt + lnum - fhLnum
            firstHunk[1] = fhLnum
            lnum = fhLnum
        end
    end
    if cnt > (endLnum - lnum) / 4 and #hunks > 2 then
        hunks = {{lnum, endLnum}}
    end
    return hunks
end

function Buffer:sliceLines(lines, firstLine, lastLine, lastLineUpdated)
    local newLines = {}
    for i = 1, firstLine do
        table.insert(newLines, lines[i])
    end
    for _ = firstLine + 1, lastLineUpdated do
        table.insert(newLines, false)
    end
    for i = lastLine + 1, #lines do
        table.insert(newLines, lines[i])
    end
    return newLines
end

---
---@param lines any[]
---@param firstLine number
---@param lastLine number
---@param lastLineUpdated number
---@return any[]
function Buffer:handleLinesChanged(lines, firstLine, lastLine, lastLineUpdated)
    -- on_lines reports zero-based, half-open ranges for the old and new text.
    -- The line caches use one-based indices, so the unchanged prefix ends at firstLine.
    local delta = lastLineUpdated - lastLine
    if delta == 0 then
        for i = firstLine + 1, lastLine do
            lines[i] = false
        end
    elseif delta > 0 then
        if #lines > 800 and delta > 10 then
            lines = self:sliceLines(lines, firstLine, lastLine, lastLineUpdated)
        else
            for i = firstLine + 1, lastLine do
                lines[i] = false
            end
            for i = firstLine + 1, firstLine + delta do
                table.insert(lines, i, false)
            end
        end
    else
        if #lines > 800 and -delta > 10 then
            lines = self:sliceLines(lines, firstLine, lastLine, lastLineUpdated)
        else
            for i = lastLine, lastLineUpdated + 1, -1 do
                table.remove(lines, i)
            end
            for i = firstLine + 1, lastLineUpdated do
                lines[i] = false
            end
        end
        if #lines == 0 then
            lines = {false}
        end
    end
    return lines
end

---
---@return number
function Buffer:changedtick()
    return self._changedtick
end

---
---@return string
function Buffer:filetype()
    if self.attached and not self.ft then
        self.ft = vim.bo[self.bufnr].ft
    end
    return self.ft
end

---
---@return string
function Buffer:buftype()
    if self.attached and not self.bt then
        self.bt = vim.bo[self.bufnr].bt
    end
    return self.bt
end

function Buffer:syntax()
    if self.attached and not self._syntax then
        self._syntax = vim.bo[self.bufnr].syntax
    end
    return self._syntax
end

---
---@return number
function Buffer:lineCount()
    if self:buftype() == 'quickfix' then
        self:reload()
    end
    return api.nvim_buf_line_count(self.bufnr)
end

---@param lnum number
---@param endLnum? number
---@return string[]
function Buffer:lines(lnum, endLnum)
    -- Providers cache their parsed lines independently. A header near EOF
    -- needs just that line, even when no provider has read the buffer yet.
    endLnum = endLnum or lnum
    if endLnum < 0 then
        endLnum = self:lineCount() + endLnum + 1
    end
    return api.nvim_buf_get_lines(self.bufnr, lnum - 1, endLnum, true)
end

return Buffer
