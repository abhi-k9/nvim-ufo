local promise = require('ufo.promise')

-- Capture either outcome without relying on truthiness. Providers can return
-- nil and the LSP client can reject with a structured error.
local function observe(result)
    local finished, success, value
    result:thenCall(function(v)
        finished, success, value = true, true, v
    end, function(err)
        finished, success, value = true, false, err
    end)
    assert(not finished, 'handler ran synchronously')
    assert(vim.wait(1000, function() return finished end), 'result never settled')
    return success, value
end

local function expect(result, success, value)
    local ok, actual = observe(result)
    assert(success == ok and value == actual, vim.inspect({ok = ok, value = actual}))
end

local function checkChains()
    local order = {}
    local p = promise.new(function(resolve, reject)
        table.insert(order, 'start')
        resolve(false)
        reject('too late')
        error('also too late')
    end)
    assert(order[1] == 'start')
    p:thenCall(function() table.insert(order, 'first') end)
    p:thenCall(function() table.insert(order, 'second') end)
    expect(p:catch(function() error('unexpected rejection') end), true, false)
    assert(vim.deep_equal(order, {'start', 'first', 'second'}))
    expect(promise.resolve(), true, nil)

    local failure = {code = -32600}
    expect(promise.new(function() error(failure) end), false, failure)
    expect(promise.reject(failure):finally(function() end), false, failure)
    expect(p:finally(function() error(failure) end), false, failure)
    expect(p:thenCall(function() error(failure) end):catch(function(err)
        assert(err == failure)
        return promise.resolve(42)
    end), true, 42)

    local child
    child = p:thenCall(function() return child end)
    local ok, reason = observe(child)
    assert(not ok and reason:find('Cycle'))
end

local function checkForeignResults()
    local complete
    local foreign = {
        thenCall = function(_, resolve) complete = resolve end
    }
    local adopted = promise.new(function(resolve, reject)
        resolve(foreign)
        reject('already following the first result')
    end)
    complete(promise.resolve('first'))
    complete('second')
    expect(adopted, true, 'first')

    local err = {message = 'failed lookup'}
    local broken = setmetatable({}, {__index = function() error(err) end})
    expect(promise.resolve(broken), false, err)
    local cycle = {thenCall = function(self, resolve) resolve(self) end}
    local ok, reason = observe(promise.resolve(cycle))
    assert(not ok and reason:find('Cycle'))
end

local function checkTasks()
    if vim.fn.has('nvim-0.13') == 0 then return end
    local ranges = {{startLine = 0, endLine = 1}}
    local function unavailable()
        return vim.async.run(function() error('UfoFallbackException') end)
    end
    local function available()
        return vim.async.run(function()
            vim.async.sleep(1)
            return ranges
        end)
    end
    local providers = require('ufo.provider')
    local ok, result = observe(providers:requestFoldingRange({unavailable, available}, 1))
    assert(ok and result[1] == available and result[2] == ranges, 'task fallback lost its result')
end

local function checkRejections()
    local messages = {}
    local notify = vim.notify
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.notify = function(message)
        table.insert(messages, message)
    end
    promise.reject('handled'):catch(function() end)
    promise.reject('unobserved'):thenCall()
    local reported = vim.wait(1000, function() return #messages > 0 end)
    vim.notify = notify
    assert(reported and #messages == 1 and messages[1]:find('unobserved', 1, true))
end

local function run()
    checkChains()
    checkForeignResults()
    checkTasks()
    checkRejections()
    assert(not package.loaded.promise and not package.loaded.async)
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err, '\n')
    vim.cmd('cquit 1')
end
print('Provider promise checks passed')
vim.cmd('qa!')
