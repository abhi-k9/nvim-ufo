local api = vim.api
local ufo = require('ufo')
local manager = require('ufo.bufmanager')
local fold = require('ufo.fold')
local options = {provider_selector = function() return '' end}

local function drain()
    local done = false
    vim.schedule(function() done = true end)
    assert(vim.wait(1000, function() return done end, 1))
end

local function checkSubscriptions(buf)
    local original = api.nvim_buf_attach
    local registrations, calls = 0, 0
    local function countAttachments(id, send, callbacks)
        local onLines = callbacks.on_lines
        if id == buf and onLines then
            registrations = registrations + 1
            callbacks.on_lines = function(...)
                calls = calls + 1
                return onLines(...)
            end
        end
        return original(id, send, callbacks)
    end
    api.nvim_buf_attach = countAttachments

    local retired = setmetatable({}, {__mode = 'v'})
    ufo.setup(options)
    for i = 1, 12 do
        vim.cmd('redraw!')
        retired[i] = manager:get(buf)
        if i % 3 == 0 then
            ufo.setup(options)
        elseif i % 3 == 1 then
            ufo.detach(buf)
            ufo.attach(buf)
        else
            ufo.disable()
            ufo.enable()
        end
    end
    drain()
    collectgarbage('collect')
    collectgarbage('collect')
    assert(not next(retired), 'a retired model survived without an edit')
    assert(registrations == 1, 'duplicate buffer subscription')
    api.nvim_buf_set_lines(buf, 0, 1, true, {'edited'})
    assert(calls == 1 and manager:get(buf):changedtick() == api.nvim_buf_get_changedtick(buf))

    -- A detached edit retires the subscription. A later attach must install
    -- one fresh callback and pick up the text changed while detached.
    vim.cmd('redraw!')
    retired[1] = manager:get(buf)
    ufo.detach(0)
    drain()
    collectgarbage('collect')
    collectgarbage('collect')
    assert(not next(retired), 'window session retained the detached model')
    api.nvim_buf_set_lines(buf, 0, 1, true, {'detached'})
    api.nvim_buf_set_lines(buf, 1, 2, true, {'  body'})
    assert(calls == 2 and not ufo.hasAttached(buf))
    ufo.attach(0)
    api.nvim_buf_set_lines(buf, 2, 3, true, {'end'})
    assert(registrations == 2 and calls == 3)
    assert(manager:get(buf):changedtick() == api.nvim_buf_get_changedtick(buf))
    api.nvim_buf_attach = original
end

local function checkCurrent(buf)
    assert(ufo.hasAttached(0) and ufo.hasAttached() and not manager:get(0))
    assert(ufo.disableFold(0) == 'start' and fold.get(buf).status == 'stop')
    assert(ufo.enableFold(0) == 'stop' and fold.get(buf).status == 'start')
    local notify = vim.notify
    local message
    vim.notify = function(msg) message = msg end
    ufo.inspect(0)
    vim.notify = notify
    assert(message:find('Buffer: ' .. buf, 1, true))
    local ranges = assert(ufo.getFolds(0, 'indent'))
    assert(ranges[1].startLine == 0 and ranges[1].endLine == 1)
    assert(vim.deep_equal(ranges, ufo.getFolds('indent', 0)))
    assert(ufo.applyFolds(0, ranges) == api.nvim_get_current_win())
    ufo.setFoldVirtTextHandler(0, function() return {{'custom', 'Normal'}} end)
    vim.cmd('1foldclose | redraw!')
    assert(vim.fn.foldtextresult(1) == 'custom')
    ufo.detach(0)
    assert(not ufo.hasAttached(buf) and not manager.bufDetachSet[0])
    ufo.attach()
    assert(ufo.hasAttached(0))
end

local function checkWipes(buf)
    ufo.detach(0)
    api.nvim_buf_set_name(buf, vim.fn.tempname())
    api.nvim_buf_set_name(buf, vim.fn.tempname())
    for _ = 1, 100 do
        local other = api.nvim_create_buf(true, false)
        ufo.attach(other)
        ufo.detach(other)
        api.nvim_buf_delete(other, {force = true})
    end
    drain()
    api.nvim_exec_autocmds('BufWinEnter', {buffer = buf})
    assert(not ufo.hasAttached(buf), 'rename lost explicit detach')
    assert(manager.bufDetachSet[buf] and vim.tbl_count(manager.bufDetachSet) == 1)
    ufo.attach(0)
    assert(not next(manager.bufDetachSet))
end

local function checkSparseHeaders(buf)
    local fb = fold.get(buf)
    local size = fb:lineCount()
    assert(size == 20000 and not next(fb.foldedLines))
    local getLines = api.nvim_buf_get_lines
    local function readHeader(id, first, last, strict)
        assert(id ~= buf or last - first == 1, 'reading a header fetched unrelated lines')
        return getLines(id, first, last, strict)
    end
    api.nvim_buf_get_lines = readHeader
    assert(fb:lines(size)[1] == 'text')
    api.nvim_buf_get_lines = getLines
    local cache = rawget(fb.buf, '_lines')
    assert(not cache or vim.tbl_count(cache) <= 1)
    assert(#fb:lines(size - 2, -1) == 3)

    -- Move two sparse headers together. Their source and destination keys
    -- overlap, so shifting in the wrong order would discard one of them.
    fb:closeFold(size - 7, size - 5)
    fb:closeFold(size - 4, size - 2)
    local first, second = fb:foldedLine(size - 7), fb:foldedLine(size - 4)
    api.nvim_buf_set_lines(buf, 0, 0, true, {'a', 'b', 'c'})
    assert(fb:foldedLine(size - 4) == first and fb:foldedLine(size - 1) == second)
    api.nvim_buf_set_lines(buf, 0, 3, true, {})
    assert(fb:foldedLine(size - 7) == first and fb:foldedLine(size - 4) == second)
    api.nvim_buf_set_lines(buf, size - 8, size - 7, true, {'new header'})
    assert(fb.foldedLineCount == 1 and not fb:foldedLine(size - 7))
    fb:syncFoldedLines(api.nvim_get_current_win())
    assert(not next(fb.foldedLines) and fb.foldedLineCount == 0)
end

local function checkUnloaded()
    local buf = vim.fn.bufadd(vim.fn.tempname())
    ufo.detach(buf)
    ufo.attach(buf)
    assert(not api.nvim_buf_is_loaded(buf) and not ufo.hasAttached(buf))
    api.nvim_set_current_buf(buf)
    assert(ufo.hasAttached(buf), 'explicit attach did not take effect on entry')
    api.nvim_buf_delete(buf, {force = true})
    ufo.detach(buf)
    assert(not manager.bufDetachSet[buf], 'invalid handle retained')
end

local function checkReload()
    local path = vim.fn.tempname()
    vim.fn.writefile({'before', '  body'}, path)
    vim.cmd.edit({args = {path}, bang = true})
    local buf = api.nvim_get_current_buf()
    assert(#ufo.getFolds(buf, 'indent') == 1)
    ufo.disableFold(buf)
    vim.fn.writefile({'after', 'flat', 'text'}, path)
    vim.cmd('edit!')
    drain()
    assert(fold.get(buf).status == 'stop', 'reload resumed an explicit pause')
    assert(fold.get(buf):lineCount() == 3 and #ufo.getFolds(buf, 'indent') == 0)
    ufo.detach(buf)
    vim.cmd('edit!')
    drain()
    assert(not ufo.hasAttached(buf))
    ufo.attach(buf)
    api.nvim_buf_set_lines(buf, 1, 2, true, {'  body'})
    assert(manager:get(buf):changedtick() == api.nvim_buf_get_changedtick(buf))
    assert(#ufo.getFolds(buf, 'indent') == 1)
    api.nvim_buf_delete(buf, {force = true})
    assert(not ufo.hasAttached(buf))
    vim.fn.delete(path)
end

local function run()
    assert(ufo.hasAttached(0) == false)
    local buf = api.nvim_get_current_buf()
    vim.wo.foldlevel = 99
    api.nvim_buf_set_lines(buf, 0, -1, true, vim.fn['repeat']({'text'}, 20000))
    checkSubscriptions(buf)
    checkCurrent(buf)
    checkWipes(buf)
    checkSparseHeaders(buf)
    checkReload()
    checkUnloaded()
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Buffer attachment checks passed')
vim.cmd('qa!')
