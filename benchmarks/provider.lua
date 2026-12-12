-- Run in a fresh headless process, without a language server. Measure the
-- default provider chain through the first rendered header, including waits.
local api = vim.api
local ufo = require('ufo')

local function run()
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(buf, 0, -1, true, {'header', '  nested', 'end'})
    vim.bo.filetype = 'lua'
    vim.wo.foldlevel = 99
    local function render(start)
        if vim.fn.foldclosed(1) == -1 then vim.cmd('1foldclose') end
        vim.cmd('redraw!')
        assert(vim.fn.foldtextresult(1):find('header', 1, true))
        return (vim.uv.hrtime() - start) / 1e6
    end

    local start = vim.uv.hrtime()
    ufo.setup()
    local fold = require('ufo.fold')
    assert(vim.wait(5000, function() return fold.get(buf).selectedProvider == 'indent' end, 1))
    local first = render(start)
    local times = {}
    for i = 1, 3 do
        api.nvim_buf_set_lines(buf, 1, 2, true, {'  edit ' .. i})
        -- Request the update directly to exclude TextChanged's debounce.
        local done
        start = vim.uv.hrtime()
        fold.update(buf):thenCall(function() done = true end)
        assert(vim.wait(5000, function() return done end, 1))
        assert(fold.get(buf).selectedProvider == 'indent')
        times[i] = render(start)
    end
    table.sort(times)
    io.stdout:write(('No LSP, setup to header: %.3f ms, update to header: %.3f ms\n'):format(first, times[2]))
    io.stdout:flush()
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
vim.cmd('qa!')
