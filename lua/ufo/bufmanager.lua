local api = vim.api

local buffer = require('ufo.model.buffer')
local event = require('ufo.lib.event')
local disposable = require('ufo.lib.disposable')
local utils = require('ufo.utils')

---@class UfoBufferManager
---@field initialized boolean
---@field buffers UfoBuffer[]
---@field disposables UfoDisposable[]
local BufferManager = {buffers = {}}

local function attach(self, bufnr)
    -- An explicit detach survives BufWinEnter until the user attaches the buffer again.
    if not self.buffers[bufnr] and not self.bufDetachSet[bufnr] then
        local buf = buffer:new(bufnr)
        self.buffers[bufnr] = buf
        if not buf:attach() then
            self.buffers[bufnr] = nil
        end
    end
end

function BufferManager:initialize()
    if self.initialized then
        return self
    end
    self.initialized = true
    self.buffers = {}
    self.bufDetachSet = {}
    self.disposables = {}
    table.insert(self.disposables, disposable:create(function()
        for _, b in pairs(self.buffers) do
            b:dispose()
        end
        self.initialized = false
        self.buffers = {}
        self.bufDetachSet = {}
    end))
    ---@diagnostic disable-next-line: unused-local
    event:on('BufWinEnter', function(bufnr, winid)
        attach(self, bufnr or api.nvim_get_current_buf())
    end, self.disposables)
    event:on('BufDetach', function(bufnr)
        local b = self.buffers[bufnr]
        if b then
            b:dispose()
            self.buffers[bufnr] = nil
        end
    end, self.disposables)
    event:on('BufTypeChanged', function(bufnr, new, old)
        local b = self.buffers[bufnr]
        if b and old ~= new then
            if new == 'terminal' or new == 'prompt' then
                event:emit('BufDetach', bufnr)
            else
                b.bt = new
            end
        end
    end, self.disposables)
    event:on('FileTypeChanged', function(bufnr, new, old)
        local b = self.buffers[bufnr]
        if b and old ~= new then
            b.ft = new
        end
    end, self.disposables)
    event:on('SyntaxChanged', function(bufnr, new, old)
        local b = self.buffers[bufnr]
        if b and old ~= new then
            b._syntax = new
        end
    end, self.disposables)

    for _, tp in ipairs(api.nvim_list_tabpages()) do
        for _, winid in ipairs(api.nvim_tabpage_list_wins(tp)) do
            local bufnr = api.nvim_win_get_buf(winid)
            if utils.isBufLoaded(bufnr) then
                attach(self, bufnr)
            else
                -- Startup can enter an unloaded buffer. Only the original
                -- manager session may finish attaching it on the next turn.
                local buffers = self.buffers
                vim.schedule(function()
                    if self.buffers == buffers and utils.isBufLoaded(bufnr) then
                        attach(self, bufnr)
                    end
                end)
            end
        end
    end
    return self
end

---
---@param bufnr number
---@return UfoBuffer
function BufferManager:get(bufnr)
    return self.buffers[bufnr]
end

function BufferManager:dispose()
    disposable.disposeAll(self.disposables)
    self.disposables = {}
end

function BufferManager:attach(bufnr)
    if not self.initialized then return end
    -- An unloaded buffer can resume on its next BufWinEnter without forcing I/O.
    self.bufDetachSet[bufnr] = nil
    if utils.isBufLoaded(bufnr) then attach(self, bufnr) end
end

function BufferManager:detach(bufnr)
    if not self.initialized or not api.nvim_buf_is_valid(bufnr) then
        return
    end
    self.bufDetachSet[bufnr] = true
    event:emit('BufDetach', bufnr)
end

function BufferManager:onWipeout(bufnr)
    local detached = self.bufDetachSet
    if detached[bufnr] then
        -- :file also fires BufWipeout. Only a real wipe invalidates the
        -- handle, and that happens after the autocmd returns.
        vim.schedule(function()
            if not api.nvim_buf_is_valid(bufnr) then
                detached[bufnr] = nil
            end
        end)
    end
end

return BufferManager
