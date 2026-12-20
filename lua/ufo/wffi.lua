-- Keep the private ABI confined to the fast fold driver. A build without
-- these exports can still use the Ex driver. Resolve every symbol at load
-- time, before an update can clear any window's existing folds.
local ffi = require('ffi')
ffi.cdef([[
    typedef struct window_S win_T;
    typedef struct { int type; char *msg; } UfoError;
    typedef struct { int32_t lnum; int col; int coladd; } UfoPosition;

    win_T *find_window_by_handle(int window, UfoError *err);
    void clearFolding(win_T *win);
    void changed_window_setting(win_T *wp);
    void foldCreate(win_T *wp, UfoPosition start, UfoPosition end);
]])

local position = ffi.typeof('UfoPosition')
local findWindow = ffi.C.find_window_by_handle
local clear = ffi.C.clearFolding
local changed = ffi.C.changed_window_setting
local create = ffi.C.foldCreate
local M = {}

local function findWin(winid)
    -- OptionSet handlers can close a window between the two creation passes.
    assert(vim.api.nvim_win_is_valid(winid), 'Fold window is no longer valid')
    local wp = findWindow(winid, ffi.new('UfoError', -1))
    assert(wp ~= nil, 'Cannot find fold window')
    return wp
end

function M.clearFolds(winid)
    local wp = findWin(winid)
    clear(wp)
    changed(wp)
end

function M.createFolds(winid, ranges)
    local wp = findWin(winid)
    ---@type {lnum: integer}, {lnum: integer}
    local first, last = position(), position()
    for _, pair in ipairs(ranges) do
        first.lnum, last.lnum = pair[1], pair[2]
        create(wp, first, last)
    end
end

jit.off(M.clearFolds, true)
jit.off(M.createFolds, true)
return M
