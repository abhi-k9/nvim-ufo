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
    return (range.kind == nil or type(range.kind) == 'string')
        and type(first) == 'number' and type(last) == 'number'
        and first >= 0 and first <= last and last < count and first % 1 == 0 and last % 1 == 0
end

return FoldingRange
