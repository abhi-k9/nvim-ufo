local api = vim.api
local ufo = require('ufo')

local function checkPreview(buf)
    -- Users can have ordinary modified buffers with any of the old scratch names.
    local existing = {}
    for _, name in ipairs({'UfoPreviewFloatWin', 'UfoPreviewWinBar', 'UfoPreviewScrollBar'}) do
        local other = api.nvim_create_buf(true, false)
        api.nvim_buf_set_name(other, name)
        api.nvim_buf_set_lines(other, 0, -1, false, {'unsaved text'})
        table.insert(existing, other)
    end

    local function original() return '<Esc>' end
    vim.keymap.set('n', '<Tab>', original, {buffer = buf, expr = true, desc = 'original', silent = true})
    vim.keymap.set('n', 'q', 'gg', {desc = 'global'})
    local function peek(kind)
        ufo.applyFolds(buf, {{startLine = 0, endLine = 3, kind = kind}})
        vim.cmd('silent! 1foldclose')
        api.nvim_win_set_cursor(0, {1, 0})
        local win = assert(ufo.peekFoldedLinesUnderCursor())
        local scratch = api.nvim_win_get_buf(win)
        assert(vim.bo[scratch].buftype == 'nofile' and not vim.bo[scratch].buflisted)
        assert(api.nvim_buf_line_count(scratch) == (kind == 'comment' and 4 or 5))
        return win, scratch
    end

    local win, scratch = peek('region')
    vim.keymap.set('n', '[f', 'G', {buffer = buf, desc = 'replacement'})
    vim.cmd('normal q')
    assert(not api.nvim_win_is_valid(win) and not api.nvim_buf_is_valid(scratch))
    local tab = vim.fn.maparg('<Tab>', 'n', false, true)
    assert(tab.callback == original and tab.desc == 'original' and tab.silent == 1)
    assert(tab.expr == 1 and tab.replace_keycodes == 1)
    assert(vim.fn.maparg('[f', 'n', false, true).desc == 'replacement')
    assert(vim.fn.maparg('q', 'n', false, true).buffer == 0)

    win, scratch = peek('comment')
    api.nvim_win_close(win, true)
    assert(vim.wait(1000, function() return not api.nvim_buf_is_valid(scratch) end))
    win, scratch = peek('region')
    ufo.detach(buf)
    assert(not api.nvim_win_is_valid(win) and not api.nvim_buf_is_valid(scratch))
    assert(vim.fn.maparg('<Tab>', 'n', false, true).callback == original)
    ufo.attach(buf)
    peek('region')
    ufo.disable()
    for _, other in ipairs(existing) do
        assert(api.nvim_buf_is_valid(other) and vim.bo[other].modified)
        assert(api.nvim_buf_get_lines(other, 0, -1, false)[1] == 'unsaved text')
    end
end

local function checkInlay(buf)
    local ns = api.nvim_create_namespace('ufo_test_header')
    local function mark(text)
        api.nvim_buf_set_extmark(buf, ns, 0, 0, {id = 1, virt_text = {{text}}, virt_text_pos = 'inline'})
        vim.cmd('redraw!')
    end
    ufo.disableFold(buf)
    mark('old ')
    ufo.applyFolds(buf, {{startLine = 0, endLine = 3}})
    vim.cmd('1foldclose | redraw!')
    assert(vim.fn.foldtextresult(1):find('old first', 1, true))
    mark('new ')
    -- Allow the idle decorator to check an in-place change to the same ID.
    assert(vim.wait(2000, function()
        return vim.fn.foldtextresult(1):find('new first', 1, true) ~= nil
    end), 'header kept stale inline text')
    assert(vim.fn.foldclosedend(1) == 4)
    vim.cmd('1foldopen')
end

local function checkSetup(buf)
    local function expect(provider)
        assert(vim.wait(1500, function()
            return require('ufo.fold').get(buf).selectedProvider == provider
        end), 'expected ' .. provider)
    end
    local opts = {provider_selector = {'indent'}, preview = {mappings = {switch = ''}}}
    ufo.setup(opts)
    expect('indent')
    assert(opts.preview.mappings.switch == '')
    assert(not pcall(ufo.setup, {preview = {win_config = {border = 'invalid'}}}))
    for _, height in ipairs({0, -1, 1.5}) do
        assert(not pcall(ufo.setup, {preview = {win_config = {maxheight = height}}}))
    end
    assert(ufo.hasAttached(buf))
    ufo.setup({provider_selector = {'marker'}, override_foldtext = false})
    expect('marker')
    assert(vim.wo.foldtext == "'my header'")
    assert(require('ufo.preview').keyMessages.switch == '<Tab>')
    ufo.disable()
    ufo.enable()
    expect('marker')
    ufo.disable()
    ufo.setup({provider_selector = {'indent'}})
    expect('indent')
    ufo.disable()
end

local function checkLogging()
    local log = require('ufo.lib.log')
    local path = log.path
    log.setLevel('unknown')
    assert(log.isEnabled('warn') and not log.isEnabled('info'))
    log.path = vim.fn.tempname()
    log.warn('first\nsecond', nil)
    local lines = vim.fn.readfile(log.path)
    assert(#lines == 1 and lines[1]:find('first\\nsecond nil', 1, true))
    if vim.fn.has('win32') == 0 then
        assert(vim.fn.getfperm(log.path) == 'rw-------')
    end
    vim.fn.delete(log.path)
    log.path = log.path .. '/missing/ufo.log'
    log.error('unwritable')
    log.path = path
    log.setLevel(vim.env.UFO_LOG)
end

local function run()
    checkLogging()
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(buf, 0, -1, true, {'first', 'second', 'third', 'last', 'context'})
    vim.wo.foldlevel = 99
    local custom = "'my header'"
    vim.wo[0][0].foldtext = custom
    vim.wo[0][0].fillchars = 'fold:+'
    ufo.setup({provider_selector = function() return '' end, preview = {win_config = {maxheight = 2}}})
    checkInlay(buf)
    checkPreview(buf)
    assert(vim.wo.foldtext == custom and vim.wo.fillchars == 'fold:+')
    assert(vim.fn.foldtextresult(1) == 'my header')

    ufo.enable()
    local first = api.nvim_get_current_win()
    vim.cmd('vsplit')
    assert(vim.wo.foldtext ~= custom)
    vim.wo[0][0].fillchars = 'fold:*'
    ufo.detach(buf)
    assert(vim.wo.foldtext == custom and vim.wo.fillchars == 'fold:*')
    assert(vim.wo[first].foldtext == custom and vim.wo[first].fillchars == 'fold:+')
    ufo.disable()
    checkSetup(buf)

    -- on_detach holds textlock, unlike an explicit ufo.detach().
    ufo.setup({provider_selector = function() return '' end})
    ufo.applyFolds(buf, {{startLine = 0, endLine = 3}})
    vim.cmd('silent! 1foldclose')
    api.nvim_win_set_cursor(0, {1, 0})
    local preview = assert(ufo.peekFoldedLinesUnderCursor())
    local scratch = api.nvim_win_get_buf(preview)
    api.nvim_buf_delete(buf, {force = true})
    assert(vim.wait(1000, function() return not api.nvim_buf_is_valid(scratch) end))
    assert(not api.nvim_win_is_valid(preview))
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Lifecycle checks passed')
vim.cmd('qa!')
