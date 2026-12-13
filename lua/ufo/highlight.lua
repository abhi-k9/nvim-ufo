local cmd = vim.cmd
local api = vim.api
local fn = vim.fn

local event = require('ufo.lib.event')
local disposable = require('ufo.lib.disposable')

---@class UfoHighlight
local Highlight = {}
local initialized

---@type table<number|string, table>
local hlGroups

---@type table<string, string>
local signNames

local function resetHighlightGroup()
    local termguicolors = vim.o.termguicolors
    -- Resolve colors on first use. Replacing the cache on ColorScheme keeps
    -- fold headers from reusing highlights from the previous theme.
    hlGroups = setmetatable({}, {
        __index = function(tbl, k)
            -- Resolve links without creating groups for missing names. The
            -- renderer uses fg/bg in both terminal modes.
            local opts = {link = false, create = false}
            if type(k) == 'number' then
                opts.id = k
            else
                opts.name = k
            end
            local ok, hl = pcall(api.nvim_get_hl, 0, opts)
            if not ok then
                hl = {}
            elseif not termguicolors then
                hl.fg, hl.bg = hl.ctermfg, hl.ctermbg
            end
            rawset(tbl, k, hl)
            return hl
        end
    })
    local hl = hlGroups.Folded
    if hl.bg then
        if termguicolors then
            cmd(('hi default UfoFoldedBg guibg=#%06x'):format(hl.bg))
        else
            cmd(('hi default UfoFoldedBg ctermbg=%d'):format(hl.bg))
        end
    else
        cmd('hi default link UfoFoldedBg Visual')
    end
    hl = hlGroups.Normal
    if hl.fg then
        if termguicolors then
            cmd(('hi default UfoFoldedFg guifg=#%06x'):format(hl.fg))
        else
            cmd(('hi default UfoFoldedFg ctermfg=%d'):format(hl.fg))
        end
    else
        cmd('hi default UfoFoldedFg ctermfg=None guifg=None')
    end

    cmd([[
        hi default link UfoPreviewSbar PmenuSbar
        hi default link UfoPreviewThumb PmenuThumb
        hi default link UfoPreviewWinBar UfoFoldedBg
        hi default link UfoPreviewCursorLine Visual
        hi default link UfoFoldedEllipsis Comment
        hi default link UfoCursorFoldedLine CursorLine
    ]])
end

local function resetSignGroup()
    signNames = setmetatable({}, {
        __index = function(tbl, k)
            assert(fn.sign_define(k, {text = '', linehl = k}) == 0,
                'Define sign name ' .. k .. 'failed')
            rawset(tbl, k, k)
            return k
        end
    })
    return disposable:create(function()
        for _, name in pairs(signNames) do
            pcall(fn.sign_undefine, name)
        end
    end)
end

function Highlight.hlGroups()
    if not initialized then
        Highlight:initialize()
    end
    return hlGroups
end

function Highlight.signNames()
    if not initialized then
        Highlight:initialize()
    end
    return signNames
end

---
---@return UfoHighlight
function Highlight:initialize()
    if initialized then
        return self
    end
    self.disposables = {}
    event:on('ColorScheme', resetHighlightGroup, self.disposables)
    resetHighlightGroup()
    table.insert(self.disposables, resetSignGroup())
    initialized = true
    return self
end

function Highlight:dispose()
    disposable.disposeAll(self.disposables)
    self.disposables = {}
    initialized = false
end

return Highlight
