local util = require('vim.lsp.util')
local promise = require('ufo.promise')
local utils = require('ufo.utils')
local log = require('ufo.lib.log')
local foldingrange = require('ufo.model.foldingrange')

---@class UfoLspNvimClient
local NvimClient = {}

local errorCodes = vim.lsp.protocol.ErrorCodes

local function getClients(bufnr)
    return vim.lsp.get_clients({bufnr = bufnr, method = 'textDocument/foldingRange'})
end

function NvimClient.request(client, method, params, bufnr, owner)
    return promise.new(function(resolve, reject)
        local finished = false
        local handler = function(err, res)
            if finished then return end
            finished = true
            if owner then owner.cancel = nil end
            if err then
                local code = err.code
                if code == errorCodes.RequestCancelled or code == errorCodes.ContentModified or code == errorCodes.RequestFailed then
                    reject('UfoFallbackException')
                else
                    log.error('Folding request failed, code:', code)
                    reject(err)
                end
            else
                resolve(res)
            end
        end

        local sent, id = client:request(method, params, handler, bufnr)
        if not sent then
            reject('UfoFallbackException')
        elseif owner and not finished then
            -- A stopped server may never acknowledge cancellation. Settle
            -- locally and ignore a late response, even if transport cleanup fails.
            owner.cancel = function()
                finished = true
                resolve(nil)
                if id then pcall(client.cancel_request, client, id) end
            end
            if owner.cancelled then owner.cancel() end
        end
    end)
end

function NvimClient.requestFoldingRange(bufnr, kind, owner)
    -- The executor runs immediately and adopts the filtered request promise.
    -- Client lookup errors therefore reject the same public promise as before.
    return promise.new(function(resolve)
        if not utils.isBufLoaded(bufnr) then
            return resolve(nil)
        end
        -- Use the first attached client that supports folding for this buffer.
        local client = getClients(bufnr)[1]
        if not client then
            error('UfoFallbackException')
        end
        local lineCount = vim.api.nvim_buf_line_count(bufnr)
        local params = {textDocument = util.make_text_document_params(bufnr)}
        resolve(NvimClient.request(client, 'textDocument/foldingRange', params, bufnr, owner)
            :thenCall(function(ranges)
                if not ranges or ranges == vim.NIL then
                    return {}
                end
                ranges = vim.tbl_filter(function(o)
                    return foldingrange.isValid(o, lineCount) and o.startLine < o.endLine
                        and (not kind or kind == o.kind)
                end, ranges)
                foldingrange.sortRanges(ranges)
                return ranges
            end))
    end)
end

return NvimClient
