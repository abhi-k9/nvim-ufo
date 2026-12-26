-- Run in headless Neovim with this plugin on runtimepath:
-- nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -c 'luafile tests/folding.lua'
local api = vim.api
local ufo = require('ufo')
local promise = require('ufo.promise')
local requests = {}
local function provider()
    return promise.new(function(resolve)
        table.insert(requests, resolve)
    end)
end

local function settle(p)
    local done, failure
    p:thenCall(function()
        done = true
    end, function(err)
        done, failure = true, err
    end)
    assert(vim.wait(2000, function() return done end), 'promise still pending')
    assert(not failure, tostring(failure))
end

local function checkFallback(bufnr, ranges)
    local providers = require('ufo.provider')
    local client = {request = function() return false end}
    local function main()
        return require('ufo.provider.lsp.nvim').request(client, 'textDocument/foldingRange', {}, bufnr)
    end
    local function fallback()
        return promise.resolve(ranges)
    end
    settle(providers:requestFoldingRange({main, fallback}, bufnr):thenCall(function(result)
        assert(result[1] == fallback and result[2] == ranges, 'asynchronous fallback lost its ranges')
    end))

    local function failingFallback()
        return promise.reject('fallback failed')
    end
    settle(providers:requestFoldingRange({main, failingFallback}, bufnr):thenCall(function()
        error('fallback rejection was swallowed')
    end, function(err)
        assert(err == 'fallback failed', tostring(err))
    end))
end

local function checkLineHighlights()
    local render = require('ufo.render')
    local buf = api.nvim_create_buf(false, true)
    local ns = api.nvim_create_namespace('ufo_test_line_highlights')
    api.nvim_set_hl(0, 'UfoTestHeading', {fg = 0xabcdef, ctermfg = 11})
    api.nvim_set_hl(0, 'UfoTestWord', {fg = 0x456789, ctermfg = 9})
    api.nvim_buf_set_lines(buf, 0, -1, true, {'αBc', 'next'})
    local function chunks()
        return render.captureVirtText(buf, 'αBc', 1, false, {ns}, 0)
    end
    -- A line mark can be anchored away from column zero. Its priority
    -- competes with the word highlight across the entire header.
    local id = api.nvim_buf_set_extmark(buf, ns, 0, 2, {line_hl_group = 'UfoTestHeading', priority = 400})
    api.nvim_buf_set_extmark(buf, ns, 0, 2, {end_col = 3, hl_group = 'UfoTestWord', priority = 200})
    -- Preview ranges may start partway through an intermediate line.
    local marks = require('ufo.render.extmark').getHighlightsAndInlayByRange(buf, {0, 2}, {1, 1}, {ns})
    local line = vim.tbl_filter(function(m) return m[5] == 'UfoTestHeading' end, marks)
    assert(#line == 1 and line[1][2] == 2 and line[1][4] == 4 and line[1][8] == ns)
    local high, before = chunks()
    assert(#high == 1 and high[1][1] == 'αBc' and high[1][2] == 'UfoTestHeading',
        'fold header lost its whole-line foreground')
    api.nvim_buf_set_extmark(buf, ns, 0, 2, {id = id, line_hl_group = 'UfoTestHeading', priority = 100})
    local low, after = chunks()
    assert(not vim.deep_equal(before, after), 'priority change did not invalidate the header')
    assert(#low == 3 and low[1][2] == 'UfoTestHeading' and low[2][2] == 'UfoTestWord'
        and low[3][2] == 'UfoTestHeading', vim.inspect(low))
    api.nvim_buf_delete(buf, {force = true})
end

local function checkRendering()
    local truncate = require('ufo.utils').truncateStrByWidth
    assert(truncate('a\tb', 8) == 'a\t' and truncate('\tb', 7, 1) == '\t')
    assert(truncate('你a', 2) == '你' and truncate('你', 1) == '')
    local header = require('ufo.decorator').defaultVirtTextHandler
    assert(header({{'text', 'Normal'}}, 1, 2, 1, truncate)[1][1] == '⋯')
    local buf = api.nvim_create_buf(false, true)
    local ns = api.nvim_create_namespace('ufo_test_rendering')
    api.nvim_buf_set_lines(buf, 0, -1, true, {'xy', ''})
    api.nvim_buf_set_extmark(buf, ns, 0, 0, {end_row = 0, end_col = 2, hl_group = 'Comment'})
    local extmark = require('ufo.render.extmark')
    local marks = extmark.getHighlightsAndInlayByRange(buf, {0, 0}, {0, 1}, {ns})
    assert(marks[1][3] == 0 and marks[1][4] == 1, 'highlight was clipped to the wrong row or column')
    for col, label in ipairs({'A', 'B', 'C'}) do
        api.nvim_buf_set_extmark(buf, ns, 0, col - 1, {virt_text_pos = 'inline', virt_text = {{label}}})
    end
    api.nvim_buf_set_extmark(buf, ns, 1, 0, {virt_text_pos = 'inline', virt_text = {{'D'}}})
    local function renderedText(lnum, text)
        local chunks = require('ufo.render').captureVirtText(buf, text, lnum, false, {ns}, 0)
        local parts = {}
        for _, chunk in ipairs(chunks) do
            table.insert(parts, chunk[1])
        end
        return table.concat(parts)
    end
    assert(renderedText(1, 'xy') == 'AxByC', 'inline hints were lost or misplaced')
    assert(renderedText(2, '') == 'D', 'inline hint was lost on an empty line')
    api.nvim_buf_delete(buf, {force = true})
end

local function checkTreesitterRange()
    local buf = api.nvim_create_buf(false, false)
    api.nvim_buf_set_lines(buf, 0, -1, true, {'do', '  print(1)', 'end'})
    vim.bo[buf].filetype = 'ufo_late_lua'
    ufo.attach(buf)
    local ok, err = pcall(ufo.getFolds, buf, 'treesitter')
    assert(not ok and tostring(err):find('UfoFallbackException'))
    vim.treesitter.language.register('lua', 'ufo_late_lua')
    -- Query packs can use #make-range! to fold between two single-line captures.
    vim.treesitter.query.set('lua', 'folds', [[
        ((do_statement "do" @_start "end" @_end)
          (#make-range! "fold" @_start @_end))
    ]])
    local ranges = assert(ufo.getFolds(buf, 'treesitter'))
    assert(#ranges == 1 and ranges[1].startLine == 0 and ranges[1].endLine == 2,
        'Tree-sitter lost the range between captures')
    -- Multi-line helper captures can constrain @fold without creating a child.
    api.nvim_buf_set_lines(buf, 0, -1, true, {'do', '  print(1)', '  print(2)', 'end'})
    vim.treesitter.query.set('lua', 'folds', [[
        ((do_statement "do" @_start (block) @_body "end" @_end) @fold
          (#make-range! "context" @_start @_end))
    ]])
    ranges = assert(ufo.getFolds(buf, 'treesitter'))
    assert(#ranges == 1 and ranges[1].startLine == 0 and ranges[1].endLine == 3,
        'Tree-sitter turned a helper capture into a fold')
    api.nvim_buf_delete(buf, {force = true})
end

local function checkProviderCaches(bufnr)
    -- The providers share edit notifications but cache different data for each line.
    ufo.disableFold(bufnr)
    api.nvim_buf_set_lines(bufnr, 0, -1, true, {'root {{{', '  child', 'end }}}'})
    local function checkEnds(indentEnd, markerEnd)
        local indent = assert(ufo.getFolds(bufnr, 'indent'))
        local marker = assert(ufo.getFolds(bufnr, 'marker'))
        assert(#indent == 1 and indent[1].endLine == indentEnd, 'stale indent levels')
        assert(#marker == 1 and marker[1].endLine == markerEnd, 'stale marker tokens')
    end
    checkEnds(1, 2)
    api.nvim_buf_set_lines(bufnr, 1, 1, true, {'  inserted'})
    checkEnds(2, 3)
    api.nvim_buf_set_lines(bufnr, 1, 3, true, {'  updated }}}'})
    checkEnds(1, 1)

    -- Move a cached suffix in both directions, including overlapping
    -- replacements and a deletion that reaches the last line.
    local batch = vim.fn['repeat']({'  middle'}, 1200)
    api.nvim_buf_set_lines(bufnr, 1, 1, true, batch)
    checkEnds(1201, 1201)
    api.nvim_buf_set_lines(bufnr, 1, 1101, true, {'  shorter'})
    checkEnds(102, 102)
    api.nvim_buf_set_lines(bufnr, 2, -1, true, {'  last }}}'})
    checkEnds(2, 2)
    for _, name in ipairs({'indent', 'marker'}) do
        assert(#require('ufo.provider.' .. name):getBuffer(bufnr).lines == 3)
    end

    -- Both providers remove their last buffer and unsubscribe during BufDetach.
    ufo.detach(bufnr)
    assert(not require('ufo.provider.indent'):getBuffer(bufnr))
    assert(not require('ufo.provider.marker'):getBuffer(bufnr))
end

local function run()
    local bufnr = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(bufnr, 0, -1, true, {'one', 'two', 'three', 'four'})
    vim.bo.filetype = 'c'
    vim.wo.foldlevel = 99
    ufo.setup({
        provider_selector = function() return {provider, provider} end,
        close_fold_kinds_for_ft = {default = {'comment'}},
        close_fold_current_line_for_ft = {default = true, c = false},
    })
    local fold = require('ufo.fold')
    local fb = fold.get(bufnr)
    local older = {{startLine = 0, endLine = 3}}
    local newer = {{startLine = 1, endLine = 3, kind = 'comment'}}
    api.nvim_win_set_cursor(0, {3, 0})

    local inspect = require('ufo.main').inspectBuf
    assert(inspect(bufnr), 'inspection failed before provider selection')
    assert(fb:syntax() == '', 'empty syntax option was lost')
    local prompt = api.nvim_create_buf(false, true)
    vim.bo[prompt].buftype = 'prompt'
    ufo.attach(prompt)
    assert(not ufo.hasAttached(prompt), 'attached to prompt buffer')
    api.nvim_buf_delete(prompt, {force = true})

    -- Finish the attach request, then deliver two updates in reverse order.
    assert(vim.wait(2000, function() return #requests == 1 end))
    requests[1](nil)
    assert(vim.wait(2000, function() return fb.selectedProvider == 'external' end))
    assert(vim.tbl_contains(inspect(bufnr), 'Fallback provider: external'))
    checkFallback(bufnr, newer)
    checkRendering()
    checkLineHighlights()
    local previous = fold.update(bufnr)
    local update = fold.update(bufnr)
    requests[#requests](newer)
    settle(update)
    assert(fb.foldRanges == newer, 'latest response was held behind an older request')
    assert(not pcall(ufo.applyFolds, bufnr, {[2] = older[1]}) and fb.foldRanges == newer)
    for _, invalid in ipairs({
        {startLine = 0, endLine = 1, kind = {}},
        {startLine = -1, endLine = 2}, {startLine = 1.5, endLine = 2},
        {startLine = 0, endLine = 4}, {startLine = 2, endLine = 1}, {startLine = 1}
    }) do
        local valid, reason = pcall(ufo.applyFolds, bufnr, {older[1], invalid})
        assert(not valid and tostring(reason):find('index 2') and fb.foldRanges == newer)
    end
    assert(vim.fn.foldlevel(3) == 1 and vim.fn.foldclosed(3) == -1, 'filetype override lost')
    requests[#requests - 1](older)
    settle(previous)
    assert(fb.foldRanges == newer, 'older response replaced newer folds')

    update = fold.update(bufnr)
    assert(ufo.applyFolds(bufnr, newer) ~= -1)
    requests[#requests](older)
    settle(update)
    assert(fb.foldRanges == newer and vim.fn.foldlevel(1) == 0, 'late provider replaced explicit ranges')

    update = fold.update(bufnr)
    local countBeforeEdit = #requests
    api.nvim_buf_set_lines(bufnr, 0, 1, true, {'edited'})
    requests[#requests](older)
    settle(update)
    assert(fb.foldRanges == newer, 'applied ranges from before the edit')
    assert(vim.wait(2000, function() return #requests > countBeforeEdit end), 'edit was never retried')
    requests[#requests](newer)

    update = fold.update(bufnr)
    ufo.disableFold(bufnr)
    requests[#requests](older)
    local stoppedCount = #requests
    settle(update)
    settle(fold.update(bufnr))
    assert(#requests == stoppedCount and fb.status == 'stop' and fb.foldRanges == newer)

    ufo.enableFold(bufnr)
    requests[#requests](nil)
    previous = fold.update(bufnr)
    local detached = requests[#requests]
    ufo.detach(bufnr)
    ufo.attach(bufnr)
    assert(vim.wait(2000, function() return requests[#requests] ~= detached end))
    local replacement = fold.get(bufnr)
    requests[#requests](newer)
    assert(vim.wait(2000, function() return replacement.foldRanges == newer end))
    detached(older)
    settle(previous)
    assert(replacement.foldRanges == newer and fb.foldRanges ~= older)

    -- A successful empty response removes existing open provider folds.
    update = fold.update(bufnr)
    requests[#requests]({})
    settle(update)
    assert(#replacement.foldRanges == 0 and vim.fn.foldlevel(3) == 0)

    vim.wo.foldenable = false
    update = fold.update(bufnr)
    requests[#requests](older)
    settle(update)
    assert(replacement.status == 'pending')
    local count = #requests
    vim.wo.foldenable = true
    settle(fold.update(bufnr))
    assert(replacement.status == 'start' and #requests == count and vim.fn.foldlevel(2) == 1)
    vim.cmd('hide enew')
    assert(vim.tbl_contains(inspect(bufnr), 'Fold Status: start'), 'could not inspect a hidden buffer')
    api.nvim_set_current_buf(bufnr)

    checkProviderCaches(bufnr)
    checkTreesitterRange()
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Folding regression checks passed')
vim.cmd('qa!')
