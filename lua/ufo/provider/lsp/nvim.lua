local util = require('vim.lsp.util')
local promise = require('promise')
local utils = require('ufo.utils')
local async = require('async')
local log = require('ufo.lib.log')
local foldingrange = require('ufo.model.foldingrange')

---@class UfoLspNvimClient
---@field initialized boolean
local NvimClient = {
    initialized = true
}

local errorCodes = {
    -- Defined by JSON RPC
    ParseError = -32700,
    InvalidRequest = -32600,
    MethodNotFound = -32601,
    InvalidParams = -32602,
    InternalError = -32603,
    serverErrorStart = -32099,
    serverErrorEnd = -32000,
    ServerNotInitialized = -32002,
    UnknownErrorCode = -32001,
    -- Defined by the protocol.
    RequestCancelled = -32800,
    RequestFailed = -32803,
    ContentModified = -32801,
}

local function getClients(bufnr)
    if vim.lsp.get_clients then
        return vim.lsp.get_clients({bufnr = bufnr, method = 'textDocument/foldingRange'})
    end
    ---@diagnostic disable-next-line: deprecated -- compatibility with Neovim 0.7–0.9
    local clients = vim.tbl_values(vim.lsp.buf_get_clients(bufnr))
    return vim.tbl_filter(function(client)
        return client.server_capabilities.foldingRangeProvider
    end, clients)
end

function NvimClient.request(client, method, params, bufnr)
    return promise(function(resolve, reject)
        local handler = function(err, res)
            if err then
                log.error('Received error in callback', err)
                log.error('Client:', client)
                log.error('All clients:', getClients(bufnr))
                local code = err.code
                if code == errorCodes.RequestCancelled or code == errorCodes.ContentModified or code == errorCodes.RequestFailed then
                    reject('UfoFallbackException')
                else
                    reject(err)
                end
            else
                resolve(res)
            end
        end

        local sent
        if utils.has11() then
            sent = client:request(method, params, handler, bufnr)
        else
            sent = client.request(method, params, handler, bufnr)
        end
        if not sent then
            reject('UfoFallbackException')
        end
    end)
end

function NvimClient.requestFoldingRange(bufnr, kind)
    return async(function()
        if not utils.isBufLoaded(bufnr) then
            return
        end
        local clients = getClients(bufnr)
        -- Older Neovim releases have no LspAttach event to trigger another request.
        -- Give the server one chance to attach before continuing to the next provider.
        if #clients == 0 and vim.fn.exists('##LspAttach') == 0 then
            await(utils.wait(500))
            clients = getClients(bufnr)
        end
        -- Use the first attached client that supports folding for this buffer.
        local client = clients[1]
        if not client then
            error('UfoFallbackException')
        end
        local params = {textDocument = util.make_text_document_params(bufnr)}
        return NvimClient.request(client, 'textDocument/foldingRange', params, bufnr)
            :thenCall(function(ranges)
                if not ranges then
                    return {}
                end
                ranges = vim.tbl_filter(function(o)
                    return (not kind or kind == o.kind) and o.startLine < o.endLine
                end, ranges)
                foldingrange.sortRanges(ranges)
                return ranges
            end)
    end)
end

return NvimClient
