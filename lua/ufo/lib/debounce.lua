local uv = vim.uv

---@class UfoDebounce
---@field timer? uv.uv_timer_t
---@field fn function
---@field args table
---@field wait number
---@overload fun(fn: function, wait: number): UfoDebounce
local Debounce = {}

---
---@param fn function
---@param wait number
---@return UfoDebounce
function Debounce:new(fn, wait)
    vim.validate('fn', fn, 'function')
    vim.validate('wait', wait, 'number')

    local o = setmetatable({}, self)
    o.timer = nil
    -- A libuv timer fires outside the editor loop. Schedule the callback so
    -- it can safely read buffers and update folds.
    o.fn = vim.schedule_wrap(fn)
    o.args = nil
    o.wait = wait
    return o
end

function Debounce:call(...)
    local timer = self.timer
    self.args = {...}
    if not timer then
        timer = assert(uv.new_timer())
        self.timer = timer
        local wait = self.wait
        timer:start(wait, wait, function()
            self:flush()
        end)
    else
        timer:again()
    end
end

function Debounce:cancel()
    local timer = self.timer
    self.args = nil
    if timer then
        if timer:has_ref() then
            timer:stop()
            if not timer:is_closing() then
                timer:close()
            end
        end
        self.timer = nil
    end
end

function Debounce:flush()
    if self.timer then
        local args = self.args
        self:cancel()
        self.fn(unpack(args))
    end
end

Debounce.__index = Debounce
Debounce.__call = Debounce.call

return setmetatable(Debounce, {
    __call = Debounce.new
})
