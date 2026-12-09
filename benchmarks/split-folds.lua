-- Neovim 0.12.6. Put the revision under test and promise-async on runtimepath.
-- nvim --headless -u NONE -i NONE --cmd 'set rtp^=. rtp^=../promise-async' -c 'luafile benchmarks/split-folds.lua'
local api = vim.api
local ufo = require('ufo')

local function measure(lines, count, windows)
    local buf = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(buf)
    local content = {}
    for i = 1, lines do content[i] = 'fold benchmark' end
    api.nvim_buf_set_lines(buf, 0, -1, true, content)
    ufo.attach(buf)
    ufo.disableFold(buf)
    vim.wo.foldlevel = 99
    if windows == 2 then vim.cmd('vsplit') end

    local times = {}
    local function ranges()
        local result = {}
        for i = 0, count - 1 do
            local start = math.floor(i * lines / count)
            result[i + 1] = {startLine = start, endLine = start + 4}
        end
        return result
    end
    local win = api.nvim_get_current_win()
    assert(ufo.applyFolds(buf, ranges()) == win)
    for i = 1, 121 do
        api.nvim_buf_set_text(buf, 1, 0, 1, 1, {i % 2 == 0 and 'a' or 'b'})
        -- Build the provider result before timing. The public apply call includes
        -- finding eligible windows and recovering the folds closed in each.
        local update = ranges()
        local start = vim.uv.hrtime()
        local applied = ufo.applyFolds(buf, update)
        local elapsed = (vim.uv.hrtime() - start) / 1e6
        assert(applied == win)
        if i > 20 then table.insert(times, elapsed) end
    end
    table.sort(times)
    io.stdout:write(('%d rows, %d folds, %d window(s): %.3f ms\n'):format(lines, count, windows, times[51]))
    io.stdout:flush()
    if windows == 2 then vim.cmd('close') end
    api.nvim_buf_delete(buf, {force = true})
end

local function run()
    ufo.setup({provider_selector = function() return '' end})
    for _, shape in ipairs({{2500, 250}, {20000, 20}}) do
        for windows = 1, 2 do measure(shape[1], shape[2], windows) end
    end
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
vim.cmd('qa!')
