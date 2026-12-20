assert(vim.fn.has('nvim-0.12') == 1, 'nvim-ufo requires Neovim 0.12.0 or later')
local api = vim.api

---Public API for configurations, mappings and other plugins.
---@class Ufo
local M = {}

-- Resolve Neovim's current-buffer handle before indexing state or queuing work.
local function bufferNumber(bufnr)
    if bufnr == nil or bufnr == 0 then
        return api.nvim_get_current_buf()
    end
    return bufnr
end

---Preview the closed fold under the cursor. Moving the cursor in the source window closes the preview.
---@param enter? boolean enter the floating window, default value is false
---@param nextLineIncluded? boolean Include a trailing context line for non-comment previews (default true).
---@return number? winid return the winid if successful, otherwise return nil
function M.peekFoldedLinesUnderCursor(enter, nextLineIncluded)
    return require('ufo.preview'):peekFoldedLinesUnderCursor(enter, nextLineIncluded)
end

---Jump to the previous fold header. A count selects an earlier header.
function M.goPreviousStartFold()
    require('ufo.action').goPreviousStartFold()
end

---Jump to the previous closed header in the current window, respecting the count.
function M.goPreviousClosedFold()
    require('ufo.action').goPreviousClosedFold()
end

---Jump to the next closed header in the current window, respecting the count.
function M.goNextClosedFold()
    return require('ufo.action').goNextClosedFold()
end

---Close all folds but keep foldlevel
function M.closeAllFolds()
    return M.closeFoldsWith(0)
end

---Open all folds but keep foldlevel
function M.openAllFolds()
    return require('ufo.action').openFoldsExceptKinds()
end

---Close folds deeper than level while preserving the window's foldlevel setting.
---@param level? number fold level, `v:count` by default
function M.closeFoldsWith(level)
    return require('ufo.action').closeFolds(level or vim.v.count)
end

---Open folds except specified kinds
---@param kinds? UfoFoldingRangeKind[] kind in ranges, get default kinds from `config.close_fold_kinds_for_ft`
function M.openFoldsExceptKinds(kinds)
    if not kinds then
        local byFiletype = require('ufo.config').options.close_fold_kinds_for_ft
        kinds = byFiletype[vim.bo.ft] or byFiletype.default
    end
    return require('ufo.action').openFoldsExceptKinds(kinds)
end

---Inspect ufo information by bufnr
---@param bufnr? number buffer number, current buffer by default
function M.inspect(bufnr)
    bufnr = bufferNumber(bufnr)
    local msg = require('ufo.main').inspectBuf(bufnr)
    if not msg then
        vim.notify(('Buffer %d has not been attached.'):format(bufnr), vim.log.levels.ERROR)
    else
        vim.notify(table.concat(msg, '\n'), vim.log.levels.INFO)
    end
end

---Enable ufo
function M.enable()
    require('ufo.main').enable()
end

---Disable ufo
function M.disable()
    require('ufo.main').disable()
end

---Check whether the buffer has been attached
---@param bufnr? number buffer number, current buffer by default
---@return boolean
function M.hasAttached(bufnr)
    return require('ufo.main').hasAttached(bufferNumber(bufnr))
end

---Attach bufnr to enable all features
---@param bufnr? number buffer number, current buffer by default
function M.attach(bufnr)
    require('ufo.main').attach(bufferNumber(bufnr))
end

---Detach bufnr to disable all features
---@param bufnr? number buffer number, current buffer by default
function M.detach(bufnr)
    require('ufo.main').detach(bufferNumber(bufnr))
end

---Resume provider updates and request fresh ranges for this buffer.
---@param bufnr? number buffer number, current buffer by default
---@return string previousStatus Previous fold status, or an empty string if unattached.
function M.enableFold(bufnr)
    return require('ufo.main').enableFold(bufferNumber(bufnr))
end

---Pause provider updates while keeping the buffer attached.
---@param bufnr? number buffer number, current buffer by default
---@return string previousStatus Previous fold status, or an empty string if unattached.
function M.disableFold(bufnr)
    return require('ufo.main').disableFold(bufferNumber(bufnr))
end

---Request ranges from a single built-in provider for an attached buffer.
---@param bufnr number
---@param providerName UfoProviderEnum|string
---@return UfoFoldingRange[]|UfoPromise|nil
function M.getFolds(bufnr, providerName)
    if type(bufnr) == 'string' and type(providerName) == 'number' then
        -- Older configurations pass the provider name before the buffer number.
        ---@deprecated
        ---@diagnostic disable-next-line: cast-local-type
        bufnr, providerName = providerName, bufnr
    end
    local func = require('ufo.provider'):getFunction(providerName)
    local result = func(bufferNumber(bufnr))

    -- Older callers can check for the exact promise-async type. Adapt only
    -- their public LSP results and only if they already loaded the library.
    -- Automatic requests and synchronous providers never use this bridge.
    local legacy = package.loaded.promise
    if providerName == 'lsp' and type(legacy) == 'table' and type(legacy.isInstance) == 'function'
        and type(legacy.resolve) == 'function' then
        return legacy.resolve(result)
    end
    return result
end

---Apply resolved ranges synchronously to eligible windows showing the buffer.
---This supersedes outstanding provider requests for the same buffer.
---@param bufnr number
---@param ranges UfoFoldingRange[]
---@return number winid return the winid if successful, otherwise return -1
function M.applyFolds(bufnr, ranges)
    vim.validate('bufnr', bufnr, 'number', true)
    vim.validate('ranges', ranges, 'table')
    return require('ufo.fold').apply(bufferNumber(bufnr), ranges, true)
end

---Replace the configuration and restart UFO. Omitted options regain their defaults.
---@param opts? UfoConfig
function M.setup(opts)
    local config = require('ufo.config')
    -- Validate before tearing down the current sessions. Modules stay loaded
    -- across restarts and read the new options when they initialize.
    local options = config.build(opts or {})
    M.disable()
    config.options = options
    M.enable()
end

---@class UfoFoldVirtTextHandlerContext
---@field bufnr number buffer for closed fold
---@field winid number window for closed fold
---@field text string text for the first line of closed fold
---@field get_fold_kind fun(lnum?: number): string? Kind of a containing range. Defaults to the fold header.
---@field get_fold_virt_text? fun(lnum: number): UfoExtmarkVirtTextChunk[] Available when enable_get_fold_virt_text is set.

---@class UfoExtmarkVirtTextChunk
---@field [1] string text
---@field [2] string|number highlight

---@alias UfoTruncate fun(str: string, width: number, startCol?: number): string

---A handler receives the captured header chunks, one-based inclusive line numbers
---and the text area's width in screen cells. truncate(text, width) returns the
---longest prefix that fits. For example, truncate('你a', 2) returns '你'.
---@alias UfoFoldVirtTextHandler fun(virtText: UfoExtmarkVirtTextChunk[], lnum: number, endLnum: number, width: number, truncate: UfoTruncate, ctx: UfoFoldVirtTextHandlerContext): UfoExtmarkVirtTextChunk[]

---Override the global fold text handler for one buffer. Return text/highlight
---pairs to display on the header. An empty list keeps the range extmark and
---omits the custom header text.
---@param bufnr number
---@param handler UfoFoldVirtTextHandler
function M.setFoldVirtTextHandler(bufnr, handler)
    vim.validate('bufnr', bufnr, 'number', true)
    vim.validate('handler', handler, 'function')
    require('ufo.decorator'):setVirtTextHandler(bufferNumber(bufnr), handler)
end

return M
