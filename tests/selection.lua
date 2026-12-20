local api = vim.api
local ufo = require('ufo')
local fold = require('ufo.fold')
local buf = api.nvim_get_current_buf()

local function selected(name)
    assert(vim.wait(1500, function()
        return fold.get(buf).selectedProvider == name
    end), 'provider did not change to ' .. name)
end

local function run()
    vim.bo.filetype = 'python'
    vim.wo.foldlevel = 99
    api.nvim_buf_set_lines(buf, 0, -1, true, {'do', '    print(1)', 'end'})
    local calls = 0
    ufo.setup({provider_selector = function(id, ft)
        calls = calls + 1
        if vim.b[id].big_file then return '' end
        if ft == 'python' then return 'indent' end
        if vim.treesitter.get_parser(id) and vim.treesitter.query.get('lua', 'folds') then
            return 'treesitter'
        end
        return 'marker'
    end})
    selected('indent')
    vim.bo.filetype = 'ufo_late_parser'
    selected('marker')
    -- A host may choose the chain itself based on which parsers have finished
    -- installing. The next real update must reconsider that decision.
    vim.treesitter.language.register('lua', 'ufo_late_parser')
    vim.treesitter.query.set('lua', 'folds', '(do_statement) @fold')
    fold.update(buf)
    selected('treesitter')
    assert(vim.fn.foldlevel(3) == 1)
    vim.b.big_file = true
    fold.update(buf)
    assert(fold.get(buf).providers[1] == '')
    vim.b.big_file = nil
    fold.update(buf)
    assert(fold.get(buf).providers[1] == 'treesitter')
    -- An explicit application in the same turn wins over the queued refresh.
    vim.bo.filetype = 'python'
    local before = calls
    ufo.applyFolds(buf, {{startLine = 0, endLine = 2}})
    local drained
    vim.schedule(function() drained = true end)
    assert(vim.wait(1000, function() return drained end))
    assert(calls == before, 'stale FileType refresh after explicit apply')
    ufo.disable()

    -- Selectors can opt out synchronously while an update is starting.
    local ran = false
    ufo.setup({provider_selector = function(id)
        ufo.disableFold(id)
        return {function() ran = true end}
    end})
    fold.update(buf)
    assert(not ran and fold.get(buf).status == 'stop')
    ufo.disable()

    -- The bundled vimdoc parser ships without a folds.scm file. A query
    -- registered later in memory must be visible without reattaching.
    vim.bo.filetype = 'vimdoc'
    api.nvim_buf_set_lines(buf, 0, -1, true, {'example', 'second line', 'third line'})
    ufo.setup({provider_selector = {'treesitter', 'indent'}})
    selected('indent')
    vim.treesitter.query.set('vimdoc', 'folds', '(help_file) @fold')
    fold.update(buf)
    selected('treesitter')
    assert(vim.fn.foldlevel(3) == 1)
    ufo.disable()
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Provider reselection checks passed')
vim.cmd('qa!')
