---@class UfoLog
---@field trace fun(...)
---@field debug fun(...)
---@field info fun(...)
---@field warn fun(...)
---@field error fun(...)
---@field path string
local Log = {path = vim.fs.joinpath(vim.fn.stdpath('cache'), 'ufo.log')}

local levels = {TRACE = 0, DEBUG = 1, INFO = 2, WARN = 3, ERROR = 4}
local threshold

local function levelNumber(level)
    if type(level) == 'number' then return level end
    return type(level) == 'string' and levels[level:upper()] or levels.WARN
end

function Log.setLevel(level)
    threshold = levelNumber(level)
end

function Log.isEnabled(level)
    return levelNumber(level) >= threshold
end

local function write(level, ...)
    local parts = {}
    for i = 1, select('#', ...) do
        local value = select(i, ...)
        parts[i] = type(value) == 'string' and value or vim.inspect(value)
    end
    -- Provider messages can contain newlines. Keep each entry on one line.
    local message = table.concat(parts, ' '):gsub('\r', '\\r'):gsub('\n', '\\n')
    local line = ('[%s] [%s] %s\n'):format(os.date('%Y-%m-%d %H:%M:%S'), level, message)
    local uv = vim.uv
    local fd = uv.fs_open(Log.path, 'a', 384) -- 0600 for new files
    if fd then
        uv.fs_write(fd, line, -1)
        uv.fs_close(fd)
    end
end

-- A missing cache directory, read-only profile or unprintable argument
-- must not interrupt a buffer callback or change a provider's outcome.
pcall(vim.fn.mkdir, vim.fs.dirname(Log.path), 'p')
Log.setLevel(vim.env.UFO_LOG)
for level, number in pairs(levels) do
    Log[level:lower()] = function(...)
        if number >= threshold and select('#', ...) > 0 then
            pcall(write, level, ...)
        end
    end
end

return Log
