---@alias UfoFoldingRangeKind
---| 'comment'
---| 'imports'
---| 'region'
---| 'marker'

---@class UfoFoldingRange
---@field startLine number Zero-based first line of the fold.
---@field startCharacter? number
---@field endLine number Zero-based last line, inclusive.
---@field endCharacter? number
---@field kind? UfoFoldingRangeKind
local FoldingRange = {}

function FoldingRange.new(startLine, endLine, startCharacter, endCharacter, kind)
    local o = {}
    o.startLine = startLine
    o.endLine = endLine
    o.startCharacter = startCharacter
    o.endCharacter = endCharacter
    o.kind = kind
    return o
end

-- Validate zero-based rows before converting them to Ex addresses or C
-- integers. Single-line ranges can be visible with foldminlines=0.
function FoldingRange.isValid(range, count)
    if type(range) ~= 'table' then return false end
    local first, last = range.startLine, range.endLine
    return type(first) == 'number' and type(last) == 'number'
        and first >= 0 and first <= last and last < count and first % 1 == 0 and last % 1 == 0
end

---
---@param ranges UfoFoldingRange[]
function FoldingRange.sortRanges(ranges)
    if jit then
        return
    end
    -- The Ex driver creates folds bottom-up. At a shared header, create
    -- the shorter (inner) fold before its parent.
    table.sort(ranges, function(a, b)
        return a.startLine == b.startLine and a.endLine < b.endLine or a.startLine > b.startLine
    end)
end

return FoldingRange
