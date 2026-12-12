local api = vim.api

---@class UfoFoldedLine
---@field id number
---@field bufnr number
---@field ns number
---@field virtText? UfoExtmarkVirtTextChunk[]
---@field decorations? table
local FoldedLine = {}

function FoldedLine:new(bufnr, ns)
    local o = setmetatable({}, self)
    self.__index = self
    o.id = nil
    o.bufnr = bufnr
    o.ns = ns
    o.virtText = nil
    return o
end

function FoldedLine:hasRendered()
    return self.virtText ~= nil
end

function FoldedLine:deleteExtmark()
    if self.id then
        api.nvim_buf_del_extmark(self.bufnr, self.ns, self.id)
    end
end

function FoldedLine:updateVirtText(lnum, endLnum, virtText, decorations)
    -- Anchor both ends at column zero, on the header and the last folded line.
    -- range() reads those rows back as inclusive line numbers after edits.
    self.id = api.nvim_buf_set_extmark(self.bufnr, self.ns, lnum - 1, 0, {
        id = self.id,
        end_row = endLnum - 1,
        end_col = 0,
    })
    self.virtText = virtText
    self.decorations = decorations
end

function FoldedLine:range()
    if not self.id then
        return 0, 0
    end
    local mark = api.nvim_buf_get_extmark_by_id(self.bufnr, self.ns, self.id, {details = true})
    local row, details = mark[1], mark[3]
    ---@diagnostic disable-next-line: need-check-nil
    local endRow = details.end_row
    return row + 1, endRow + 1
end

return FoldedLine
