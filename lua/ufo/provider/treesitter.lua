local bufmanager = require('ufo.bufmanager')
local foldingrange = require('ufo.model.foldingrange')

---@class UfoTreesitterProvider
local Treesitter = {}

-- Query packs can still use #make-range! even when nvim-treesitter no longer
-- registers it. Read its two named captures when collecting folds below.
if not vim.tbl_contains(vim.treesitter.query.list_directives(), 'make-range!') then
    vim.treesitter.query.add_directive('make-range!', function() end, {})
end

local function addFold(ranges, first, last, kind, range)
    local startRow, endRow, endCol
    if range then
        startRow, endRow, endCol = range[1], range[3], range[4]
    else
        startRow = first:start()
        endRow, endCol = last:end_()
    end
    -- A node ending at column zero excludes that row. UFO endpoints are inclusive.
    if endCol == 0 then
        endRow = endRow - 1
    end
    if endRow > startRow then
        table.insert(ranges, foldingrange.new(startRow, endRow, nil, nil, kind))
    end
end

local function collectFolds(ranges, bufnr, root, query)
    local firstRow, _, lastRow = root:range()
    for pattern, match, metadata in query:iter_matches(root, bufnr, firstRow, lastRow + 1) do
        -- Helper captures can span many lines. Leave them available to
        -- predicates and #make-range! without treating them as folds.
        for id, nodes in pairs(match) do
            if query.captures[id] == 'fold' then
                local capture = metadata[id]
                addFold(ranges, nodes[1], nodes[#nodes], nodes[1]:type(), capture and capture.range)
            end
        end
        for _, pred in pairs(query.info.patterns[pattern] or {}) do
            if pred[1] == 'make-range!' and pred[2] == 'fold' and #pred == 4 then
                local starts, ends = match[pred[3]], match[pred[4]]
                if starts and ends then
                    addFold(ranges, starts[1], ends[#ends])
                end
            end
        end
    end
end

function Treesitter.getFolds(bufnr)
    local buf = bufmanager:get(bufnr)
    if not buf then
        return
    end
    local bt = buf:buftype()
    if bt ~= '' and bt ~= 'acwrite' then
        if bt == 'nofile' then
            error('UfoFallbackException')
        end
        return
    end
    -- Parsers and queries can be registered after the first request. Let
    -- Neovim cache successful lookups and retry misses on the next update.
    local parser = vim.treesitter.get_parser(bufnr)
    if not parser then
        error('UfoFallbackException')
    end
    parser:parse()

    local ranges = {}
    -- Each injected language has its own root and folding query. An available
    -- query with no matches is a successful empty result, so it clears old folds.
    local hasQuery = false
    parser:for_each_tree(function(tree, langTree)
        -- query.set() can supply folds without a folds.scm file.
        local query = vim.treesitter.query.get(langTree:lang(), 'folds')
        if query then
            hasQuery = true
            collectFolds(ranges, bufnr, tree:root(), query)
        end
    end)
    if not hasQuery then
        error('UfoFallbackException')
    end
    foldingrange.sortRanges(ranges)
    return ranges
end

return Treesitter
