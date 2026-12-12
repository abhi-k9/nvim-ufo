local event = require('ufo.lib.event')
local utils = require('ufo.utils')

local api = vim.api

---@class UfoPreviewKeymap
---@field ns number
---@field restore fun()
local Keymap = {}

local function setKeymaps(bufnr, mappings)
    local backups = {}
    api.nvim_buf_call(bufnr, function()
        for msg, key in pairs(mappings) do
            -- maparg resolves aliases such as <Tab> and <C-I>. A global
            -- mapping becomes visible again as soon as our local one is gone.
            local saved = vim.fn.maparg(key, 'n', false, true)
            local function dispatch()
                event:emit('OnBufRemap', bufnr, msg)
            end
            vim.keymap.set('n', key, dispatch, {buffer = bufnr, nowait = true})
            table.insert(backups, {key = key, saved = saved, callback = dispatch})
        end
    end)
    return function()
        if not utils.isBufLoaded(bufnr) then
            return
        end
        api.nvim_buf_call(bufnr, function()
            for i = #backups, 1, -1 do
                local entry = backups[i]
                local current = vim.fn.maparg(entry.key, 'n', false, true)
                -- Respect replacements made by the user while peeking.
                if current.callback == entry.callback then
                    vim.keymap.del('n', entry.key, {buffer = bufnr})
                    if entry.saved.buffer == 1 then
                        vim.fn.mapset('n', false, entry.saved)
                    end
                end
            end
        end)
    end
end

function Keymap:attach(bufnr, floatBufnr, namespace, keyMessages, floatKeyMessages)
    self.ns = namespace
    self.restore = setKeymaps(bufnr, keyMessages)
    -- The scratch buffer and all its local mappings die with the session.
    setKeymaps(floatBufnr, floatKeyMessages)
    vim.on_key(function(char)
        local b1, b2, b3 = char:byte(1, -1)
        -- 0x80, 0xfd, 0x4b <ScrollWheelUp>
        -- 0x80, 0xfd, 0x4c <ScrollWheelDown>
        if b1 == 0x80 and b2 == 0xfd then
            if b3 == 0x4b then
                event:emit('OnBufRemap', bufnr, 'wheelUp')
            elseif b3 == 0x4c then
                event:emit('OnBufRemap', bufnr, 'wheelDown')
            end
        end
        event:emit('OnBufRemap', bufnr, 'onKey')
    end, namespace)
    return self
end

function Keymap:dispose()
    vim.on_key(nil, self.ns)
    self.restore()
    self.restore = nil
end

return Keymap
