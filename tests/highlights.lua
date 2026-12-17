local api = vim.api
local ufo = require('ufo')
local highlight = require('ufo.highlight')

local function checkWindow()
    local session = require('ufo.model.window'):new(api.nvim_get_current_win())
    local original = 'Normal:Search,CursorLine:UfoCursorFoldedLineCustom'
    vim.wo.winhl = original
    session:setCursorFoldedLineHighlight()
    session:clearCursorFoldedLineHighlight()
    assert(vim.wo.winhl == original, 'removed a similarly named highlight')
    vim.wo.winhl = ''
    session:setCursorFoldedLineHighlight()
    vim.wo.winhl = original
    session:clearCursorFoldedLineHighlight()
    assert(vim.wo.winhl == original, 'removed a replacement mapping')
    vim.wo.winhl = ''
end

local function run()
    checkWindow()
    vim.o.termguicolors = true
    api.nvim_set_hl(0, 'UfoTestColor', {fg = 0x001234, bg = 0x005678, ctermfg = 2, ctermbg = 5})
    api.nvim_set_hl(0, 'UfoTestLink', {link = 'UfoTestColor'})
    ufo.setup()
    local id = api.nvim_get_hl_id_by_name('UfoTestLink')
    local groups = highlight.hlGroups()
    assert(groups[id].fg == 0x001234 and groups.UfoTestLink.bg == 0x005678)
    assert(not next(groups.UfoMissingColor) and vim.fn.hlexists('UfoMissingColor') == 0)
    vim.o.termguicolors = false
    api.nvim_exec_autocmds('ColorScheme', {})
    groups = highlight.hlGroups()
    assert(groups[id].fg == 2 and groups.UfoTestLink.bg == 5)

    -- Highlight queries may include private captures for predicates.
    -- Only the public capture should supply a language-qualified color.
    local buf = api.nvim_get_current_buf()
    vim.bo.filetype = 'lua'
    api.nvim_buf_set_lines(buf, 0, -1, false, {'local value = 1'})
    vim.treesitter.query.set('lua', 'highlights', '(identifier) @variable (number) @_ignored')
    vim.treesitter.start(buf, 'lua')
    assert(vim.treesitter.get_parser(buf, 'lua')):parse()
    local marks = require('ufo.render.treesitter').getHighlightsByRange(buf, {0, 0}, {0, 15})
    assert(#marks == 2 and marks[1][5] == api.nvim_get_hl_id_by_name('@variable.lua'))
    assert(marks[2][5] == 0)
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Highlight compatibility checks passed')
vim.cmd('qa!')
