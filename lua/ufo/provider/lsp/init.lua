local promise = require('ufo.promise')
local bufmanager = require('ufo.bufmanager')

local LSP = {}

function LSP.getFolds(bufnr, owner)
    local buf = bufmanager:get(bufnr)
    if not buf then
        return promise.resolve()
    end
    local bt = buf:buftype()
    if bt ~= '' and bt ~= 'acwrite' then
        return bt == 'nofile' and promise.reject('UfoFallbackException') or promise.resolve()
    end
    -- A client can start or stop between edits. Probe cheap readiness flags
    -- per request and let attach notifications refresh the current folds.
    local coc = package.loaded['ufo.provider.lsp.coc']
    if coc and coc.initialized then
        return coc.requestFoldingRange(bufnr)
    end
    if package.loaded['vim.lsp'] then
        return require('ufo.provider.lsp.nvim').requestFoldingRange(bufnr, nil, owner)
    end
    return promise.reject('UfoFallbackException')
end

return LSP
