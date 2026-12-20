local fn = vim.fn
local event = require('ufo.lib.event')

local promise = require('ufo.promise')

---@class UfoLspCocClient
---@field initialized boolean
local CocClient = {
    initialized = false
}

---@param action string
---@vararg any
---@return UfoPromise
function CocClient.action(action, ...)
    local args = {...}
    return promise.new(function(resolve, reject)
        table.insert(args, function(err, res)
            if err ~= nil and err ~= vim.NIL then
                if type(err) == 'string' and
                    (err:match('service not started') or err:match('Plugin not ready')) then
                    reject('UfoFallbackException')
                else
                    reject(err)
                end
            else
                if res == vim.NIL then
                    res = nil
                end
                resolve(res)
            end
        end)
        fn.CocActionAsync(action, unpack(args))
    end)
end

---@param name string
---@vararg any
---@return UfoPromise
function CocClient.runCommand(name, ...)
    return CocClient.action('runCommand', name, ...)
end

---
---@param bufnr number
---@param kind? string|'comment'|'imports'|'region'
---@return UfoPromise
function CocClient.requestFoldingRange(bufnr, kind)
    if not CocClient.initialized then
        return promise.reject('UfoFallbackException')
    end
    -- The command is registered by coc-extension/index.js and runs against
    -- the synchronized document in the Coc process.
    return CocClient.runCommand('ufo.foldingRange', bufnr, kind)
end

function CocClient.handleInitNotify()
    CocClient.initialized = true
    event:emit('LspChanged')
end

function CocClient.handleDisposeNotify()
    CocClient.initialized = false
    event:emit('LspChanged')
end

return CocClient
