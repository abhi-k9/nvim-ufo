-- One asynchronous result for the fold provider API. The executor starts
-- immediately so callers can register cancellation before returning. All
-- continuations run on Neovim's main loop, even for an already known value.
---@class UfoPromise
---@field state 'pending'|'fulfilled'|'rejected'
---@field result any
---@field listeners function[]
---@field observed? boolean
---@field following? UfoPromise
---@field seen? table<table, boolean>
local Promise = {}
Promise.__index = Promise

local function settle(self, state, value)
    self.state, self.result = state, value
    self.following, self.seen = nil, nil
    for _, listener in ipairs(self.listeners) do
        vim.schedule(listener)
    end
    self.listeners = {}

    -- Only the last unobserved link in a chain should report an error.
    -- Allow a caller to attach a handler after the executor has returned.
    if state == 'rejected' and not self.observed then
        vim.schedule(function()
            if not self.observed then
                local message = type(value) == 'string' and value or vim.inspect(value)
                vim.notify('nvim-ufo provider failed: ' .. message, vim.log.levels.ERROR)
            end
        end)
    end
end

local adopt

-- Both the initial executor and an adopted result can call back twice,
-- or throw after replying. The first reply wins even while it is pending.
local function execute(self, executor)
    local replied = false
    local function reject(reason)
        if replied then return end
        replied = true
        settle(self, 'rejected', reason)
    end

    local function resolve(value)
        if replied then return end
        replied = true
        local function accept()
            -- A foreign promise can throw even when reading its methods.
            local ok, err = pcall(adopt, self, value)
            if not ok then settle(self, 'rejected', err) end
        end
        if vim.in_fast_event() then vim.schedule(accept) else accept() end
    end

    local ok, err = pcall(executor, resolve, reject)
    if not ok then reject(err) end
end

-- An internal promise can indirectly depend on itself through another
-- pending promise. For foreign results we can only see objects passed back
-- through resolve(), so remember those until this chain settles.
local function checkCycle(self, value)
    if getmetatable(value) == Promise then
        local current = value
        while current do
            if current == self then error('Cycle in provider promise') end
            current = current.following
        end
        self.following = value
    else
        self.seen = self.seen or {}
        if self.seen[value] then error('Cycle in provider result') end
        self.seen[value] = true
    end
end

-- A provider can return plain ranges, a promise with thenCall, or a
-- Neovim 0.13 task. Observe tasks through their public error-first callback.
-- Ownership and cancellation stay with the task's creator.
adopt = function(self, value)
    if type(value) == 'table' then
        local thenCall = value.thenCall
        if type(thenCall) == 'function' then
            checkCycle(self, value)
            return execute(self, function(resolve, reject)
                thenCall(value, resolve, reject)
            end)
        end
        local onComplete = value.on_complete
        if type(onComplete) == 'function' then
            checkCycle(self, value)
            return execute(self, function(resolve, reject)
                onComplete(value, function(err, result)
                    if err ~= nil then reject(err) else resolve(result) end
                end)
            end)
        end
    end
    settle(self, 'fulfilled', value)
end

---@param executor fun(resolve: fun(value?: any), reject: fun(reason: any))
---@return UfoPromise
function Promise.new(executor)
    vim.validate('executor', executor, 'function')
    local self = setmetatable({state = 'pending', listeners = {}}, Promise)
    execute(self, executor)
    return self
end

---@param value? any
---@return UfoPromise
function Promise.resolve(value)
    if getmetatable(value) == Promise then return value end
    return Promise.new(function(resolve) resolve(value) end)
end

---@param reason any
---@return UfoPromise
function Promise.reject(reason)
    return Promise.new(function(_, reject) reject(reason) end)
end

---Each observer owns a separate chain. An omitted handler forwards the
---original result, including false, nil and structured LSP errors.
---@param success? function
---@param failure? function
---@return UfoPromise
function Promise:thenCall(success, failure)
    self.observed = true
    return Promise.new(function(resolve, reject)
        local function listener()
            local handler = success
            local forward = resolve
            if self.state == 'rejected' then
                handler, forward = failure, reject
            end
            if type(handler) ~= 'function' then
                forward(self.result)
                return
            end
            local ok, result = pcall(handler, self.result)
            if ok then resolve(result) else reject(result) end
        end
        if self.state == 'pending' then
            table.insert(self.listeners, listener)
        else
            vim.schedule(listener)
        end
    end)
end

---@param failure function
---@return UfoPromise
function Promise:catch(failure)
    return self:thenCall(nil, failure)
end

---Run synchronous cleanup on either path, preserving the original outcome
---unless cleanup itself raises an error.
---@param cleanup function
---@return UfoPromise
function Promise:finally(cleanup)
    if type(cleanup) ~= 'function' then return self:thenCall() end
    return self:thenCall(function(value)
        cleanup()
        return value
    end, function(reason)
        cleanup()
        return Promise.reject(reason)
    end)
end

return Promise
