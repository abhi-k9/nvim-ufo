-- With no LSP adapter available, let the provider chain continue. Keeping
-- initialized false makes the next request check for a newly started client.
local promise = require('promise')

---@class UfoLspFastFailure
---@field initialized boolean
local FastFailure = {
    initialized = false
}

---
---@param bufnr number
---@param kind? string|'comment'|'imports'|'region'
---@return Promise
---@diagnostic disable-next-line: unused-local
function FastFailure.requestFoldingRange(bufnr, kind)
    return promise.reject('UfoFallbackException')
end

return FastFailure
