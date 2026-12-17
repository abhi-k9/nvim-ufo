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

local function checkOpenFold()
    local ns = require('ufo.decorator').hlNs
    local function count()
        return #api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    end
    local function open()
        ufo.applyFolds(0, {{startLine = 0, endLine = 2}})
        vim.cmd('1foldclose | redraw!')
        vim.cmd('1foldopen | redraw!')
        assert(count() == 3, 'missing temporary open-fold highlights')
    end

    vim.cmd('enew!')
    api.nvim_buf_set_lines(0, 0, -1, true, {'first', 'second', 'third', 'after'})
    vim.wo.foldlevel = 99
    local opts = {open_fold_hl_timeout = 60000, provider_selector = function() return '' end}
    ufo.setup(opts)
    open()
    ufo.detach(0)
    assert(count() == 0, 'detach left temporary highlights')
    ufo.attach(0)
    open()
    opts.open_fold_hl_timeout = 10
    ufo.setup(opts)
    assert(count() == 0, 'setup inherited temporary highlights')
    open()
    assert(vim.wait(1000, function() return count() == 0 end), 'highlights did not expire')
    -- Schedule the highlight for a non-current split. Closing that split
    -- must retire its timer without changing matches in the current window.
    local other = api.nvim_get_current_win()
    vim.cmd('split')
    local defer, timer = vim.defer_fn
    vim.defer_fn = function(callback, delay)
        timer = defer(callback, delay)
        return timer
    end
    require('ufo.render').highlightLinesWithTimeout(other, 'UfoFoldedBg', ns, 1, 3, 60000, true)
    vim.defer_fn = defer
    assert(timer:is_active() and #vim.fn.getmatches(other) == 1 and #vim.fn.getmatches() == 0)
    api.nvim_win_close(other, true)
    assert(timer:is_closing(), 'a closed window kept its highlight timer')
    ufo.disable()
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
    checkOpenFold()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Highlight compatibility checks passed')
vim.cmd('qa!')
