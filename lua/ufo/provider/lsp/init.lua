local promise = require('promise')
local utils = require('ufo.utils')
local log = require('ufo.lib.log')
local bufmanager = require('ufo.bufmanager')

---@class UfoLSPProvider
---@field provider table
local LSP = {}

function LSP:hasInitialized()
    return self.provider and self.provider.initialized
end

function LSP:initialize()
    -- The first fold request can precede client startup. Give Coc and the
    -- native client a chance to initialize before selecting the adapter.
    return utils.wait(1500):thenCall(function()
        local cocInitlized = vim.g.coc_service_initialized
        local module
        if _G.package.loaded['vim.lsp'] and (not cocInitlized or cocInitlized ~= 1) then
            module = 'nvim'
        elseif cocInitlized and cocInitlized == 1 then
            module = 'coc'
        else
            module = 'fastfailure'
        end
        log.debug(('using %s as a lsp provider'):format(module))
        self.provider = require('ufo.provider.lsp.' .. module)
    end)
end

function LSP:request(bufnr)
    local buf = bufmanager:get(bufnr)
    if not buf then
        return promise.resolve()
    end
    local bt = buf:buftype()
    if bt ~= '' and bt ~= 'acwrite' then
        return bt == 'nofile' and promise.reject('UfoFallbackException') or promise.resolve()
    end
    return self.provider.requestFoldingRange(bufnr)
end

function LSP.getFolds(bufnr)
    local self = LSP
    if not self:hasInitialized() then
        return self:initialize():thenCall(function()
            return self:request(bufnr)
        end)
    end
    return self:request(bufnr)
end

function LSP:dispose()
    self.provider = nil
end

return LSP
