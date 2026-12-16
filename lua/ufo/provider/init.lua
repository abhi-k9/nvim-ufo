local uv = vim.uv

local promise = require('ufo.promise')
local log = require('ufo.lib.log')

---@class Provider UfoProvider
---@field modulePathPrefix string
---@field innerProviders string[]
---@field modules table
local Provider = {
    modulePathPrefix = 'ufo.provider.',
    innerProviders = {'lsp', 'treesitter', 'indent', 'marker'}
}

local function needFallback(reason)
    return type(reason) == 'string' and reason:match('UfoFallbackException')
end

function Provider:getFunction(m)
    return type(m) == 'string' and self.modules[m].getFolds or m
end

---
---@param providers table
---@param bufnr number
---@param owner? table Request token for automatic updates. Public queries are caller-owned.
---@return UfoPromise
function Provider:requestFoldingRange(providers, bufnr, owner)

    local s
    if log.isEnabled('debug') then
        s = uv.hrtime()
    end
    -- A resolved empty range list clears existing provider folds. Only a
    -- fallback rejection advances the chain to the next provider.
    local function request(index)
        local selected = providers[index]
        return promise.new(function(resolve)
            local getFolds = self:getFunction(selected)
            if selected == 'lsp' then
                resolve(getFolds(bufnr, owner))
            else
                resolve(getFolds(bufnr))
            end
        end):thenCall(function(ranges)
            return {selected, ranges}
        end, function(reason)
            if not needFallback(reason) then
                return promise.reject(reason)
            end
            if providers[index + 1] and not (owner and owner.cancelled) then
                return request(index + 1)
            end
            return {}
        end)
    end
    local p = request(1)
    if log.isEnabled('debug') then
        p = p:finally(function()
            log.debug(('requestFoldingRange(%s, %d) has elapsed: %dms')
                :format(vim.inspect(providers, {indent = '', newline = ' '}),
                    bufnr, (uv.hrtime() - s) / 1e6))
        end)
    end
    return p
end

function Provider:initialize()
    -- Resolve built-in provider names on first use so an indentation-only
    -- configuration never needs to load the LSP or Tree-sitter providers.
    self.modules = setmetatable({}, {
        __index = function(t, k)
            local ok, res = pcall(require, self.modulePathPrefix .. k)
            assert(ok, ([[Can't find a module in `%s%s`]]):format(self.modulePathPrefix, k))
            rawset(t, k, res)
            return res
        end
    })
    return self
end

function Provider:dispose()
    for _, name in ipairs(self.innerProviders) do
        local module = _G.package.loaded[self.modulePathPrefix .. name]
        if module and module.dispose then
            module:dispose()
        end
    end
end

return Provider
