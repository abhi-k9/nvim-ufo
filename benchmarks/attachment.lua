-- Compare revisions by changing runtimepath in a fresh Neovim process.
local api = vim.api
local ufo = require('ufo')
local clock = vim.uv.hrtime
local opts = {provider_selector = function() return '' end}
local attach = api.nvim_buf_attach
local registrations, deliveries

-- Only count the measured buffer's Lua callbacks, including retired owners
-- which still have to run once before Neovim can remove them.
local function instrument(buf)
    registrations, deliveries = 0, 0
    local function countAttachments(id, send, callbacks)
        local onLines = callbacks.on_lines
        if id == buf and onLines then
            registrations = registrations + 1
            callbacks.on_lines = function(...)
                deliveries = deliveries + 1
                return onLines(...)
            end
        end
        return attach(id, send, callbacks)
    end
    api.nvim_buf_attach = countAttachments
end

local function snapshot()
    -- Drain scheduled refreshes before attributing retained memory to callbacks.
    local done = false
    vim.schedule(function() done = true end)
    assert(vim.wait(2000, function() return done end, 1))
    collectgarbage('collect')
    collectgarbage('collect')
    local heap = collectgarbage('count')
    local rss = vim.uv.resident_set_memory()
    return {heap_kib = math.floor(heap), rss_kib = rss and math.floor(rss / 1024)}
end

local function measure(mode, rows)
    local buf = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(buf)
    api.nvim_buf_set_lines(buf, 0, -1, true, vim.fn['repeat']({'0123456789'}, rows))
    instrument(buf)
    local result = {mode = mode, rows = rows, before = snapshot()}
    local start = clock()
    ufo.setup(opts)
    result.setup_us = (clock() - start) / 1000
    result.initial = snapshot()
    local elapsed = 0
    if mode ~= 'large' then
        for i = 1, 36 do
            start = clock()
            if mode == 'attach' then
                ufo.detach(buf)
                ufo.attach(buf)
            elseif mode == 'enable' then
                ufo.disable()
                ufo.enable()
            else
                ufo.setup(opts)
            end
            elapsed = elapsed + clock() - start
            if i % 12 == 0 then result['cycle' .. i] = snapshot() end
        end
        result.cycle_us = elapsed / 36000
    end
    start = clock()
    api.nvim_buf_set_lines(buf, 0, 1, true, {'edited'})
    result.edit_us = (clock() - start) / 1000
    result.edited = snapshot()
    result.registrations, result.deliveries = registrations, deliveries
    api.nvim_buf_attach = attach
    ufo.detach(buf)
    result.detached = snapshot()
    ufo.disable()
    api.nvim_buf_delete(buf, {force = true})
    io.stdout:write(vim.json.encode(result), '\n')
end

local function run()
    -- Warm the module cache outside the first measurement.
    ufo.setup(opts)
    ufo.disable()
    for _, mode in ipairs({'attach', 'enable', 'setup'}) do measure(mode, 20000) end
    measure('large', 300000)
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
vim.cmd('qa!')
