-- Put the revision under test and promise-async on runtimepath.
-- nvim --headless -u NONE -i NONE --cmd 'set rtp^=. rtp^=../promise-async' -c 'luafile benchmarks/split-folds.lua'
local api = vim.api
local ufo = require('ufo')

-- Give each split a different half of the folds. Check actual closed
-- endpoints outside the timed section, including after row shifts.
local function closedFolds(wins, ranges, initialize)
    for index, win in ipairs(wins) do
        api.nvim_win_call(win, function()
            for i, r in ipairs(ranges) do
                local closed = (i - index) % 2 == 0
                local line = r.startLine + 1
                if initialize and closed then
                    vim.cmd(line .. 'foldclose')
                end
                assert(vim.fn.foldclosedend(line) == (closed and r.endLine + 1 or -1),
                    'split lost its closed folds')
            end
        end)
    end
end

local function measure(lines, count, windows, closed, shift)
    local buf = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(buf)
    local content = {}
    for i = 1, lines do content[i] = 'fold benchmark' end
    api.nvim_buf_set_lines(buf, 0, -1, true, content)
    ufo.attach(buf)
    ufo.disableFold(buf)
    vim.wo.foldlevel = 99
    local wins = {api.nvim_get_current_win()}
    if windows == 2 then
        vim.cmd('vsplit')
        wins[2] = api.nvim_get_current_win()
    end

    local times = {}
    local function ranges(offset)
        local result = {}
        for i = 0, count - 1 do
            local start = math.floor(i * lines / count) + offset
            result[i + 1] = {startLine = start, endLine = start + 4}
        end
        return result
    end
    local win = api.nvim_get_current_win()
    local initial = ranges(0)
    assert(ufo.applyFolds(buf, initial) == win)
    if closed then closedFolds(wins, initial, true) end
    for i = 1, 121 do
        local offset = shift and i % 2 or 0
        local update = ranges(offset)
        local start
        if shift then
            -- Include on_lines in this workload. It translates the previous
            -- provider ranges before the replacement result is available.
            start = vim.uv.hrtime()
            api.nvim_buf_set_lines(buf, 0, 1 - offset, true, offset == 1 and {'inserted'} or {})
        else
            -- Keep the original apply-only workloads comparable across PRs.
            api.nvim_buf_set_text(buf, 1, 0, 1, 1, {i % 2 == 0 and 'a' or 'b'})
            start = vim.uv.hrtime()
        end
        local applied = ufo.applyFolds(buf, update)
        local elapsed = (vim.uv.hrtime() - start) / 1e6
        assert(applied == win)
        if closed and (i == 120 or i == 121) then closedFolds(wins, update, false) end
        if i > 20 then table.insert(times, elapsed) end
    end
    table.sort(times)
    local workload = shift and 'row shift + apply' or 'apply'
    io.stdout:write(('%d rows, %d folds, %d window(s), %d closed/window, %s: %.3f ms\n')
        :format(lines, count, windows, closed and count / 2 or 0, workload, times[51]))
    io.stdout:flush()
    if windows == 2 then vim.cmd('close') end
    api.nvim_buf_delete(buf, {force = true})
end

local function run()
    ufo.setup({provider_selector = function() return '' end})
    for _, shape in ipairs({{2500, 250}, {20000, 20}}) do
        for windows = 1, 2 do measure(shape[1], shape[2], windows) end
        measure(shape[1], shape[2], 2, true, false)
        measure(shape[1], shape[2], 2, true, true)
    end
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
vim.cmd('qa!')
