-- Copy the functions you need into your configuration. Loading this file
-- alone does not install mappings or run setup().
local examples = {}

-- Preserve syntax highlights, leaving room for a count in each split.
function examples.header(chunks, first, last, width, truncate)
    local suffix = (' +%d'):format(last - first)
    local available = width - vim.fn.strdisplaywidth(suffix)
    if available <= 0 then
        return {{truncate(suffix, width), 'MoreMsg'}}
    end
    local result, used = {}, 0
    for _, chunk in ipairs(chunks) do
        local text = truncate(chunk[1], available - used, used)
        table.insert(result, {text, chunk[2]})
        used = used + vim.fn.strdisplaywidth(text, used)
        if text ~= chunk[1] or used == available then break end
    end
    table.insert(result, {suffix, 'MoreMsg'})
    return result
end

-- Use one setup call. An unlisted filetype returns nil for LSP then indent.
function examples.setup()
    local function firstThreeLines(bufnr)
        if vim.api.nvim_buf_line_count(bufnr) >= 3 then
            return {{startLine = 0, endLine = 2}}
        end
        return {}
    end

    local byType = {
        lua = {'treesitter', 'indent'},
        vim = 'indent',
        git = '', -- Keep manual folds and previews.
        gitcommit = firstThreeLines
    }
    require('ufo').setup({
        provider_selector = function(_, filetype) return byType[filetype] end,
        close_fold_kinds_for_ft = {default = {'imports', 'comment'}},
        fold_virt_text_handler = examples.header,
        preview = {mappings = {scrollU = '<C-U>', scrollD = '<C-D>'}}
    })
end

-- Bind this function to K to keep LSP hover outside a closed fold.
function examples.peekOrHover()
    if not require('ufo').peekFoldedLinesUnderCursor() then
        vim.lsp.buf.hover()
    end
end

-- For automatic updates prefer provider_selector. A one-off action owns
-- its own result, including the decision to close folds in the source split.
function examples.applyAndClose(provider)
    local api, ufo = vim.api, require('ufo')
    local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
    if not ufo.hasAttached(buf) then return end
    local tick = api.nvim_buf_get_changedtick(buf)
    local result = require('ufo.promise').resolve(ufo.getFolds(buf, provider))
    return result:thenCall(function(ranges)
        if not ranges or api.nvim_get_current_win() ~= win or api.nvim_get_current_buf() ~= buf
            or not ufo.hasAttached(buf) or api.nvim_buf_get_changedtick(buf) ~= tick then
            return
        end
        if ufo.applyFolds(buf, ranges) == win then
            ufo.closeAllFolds()
        end
    end)
end

return examples
