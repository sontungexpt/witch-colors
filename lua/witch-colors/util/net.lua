local M = {}

---@alias witch-colors.util.net.Callback fun(body: string|nil)

---@class witch-colors.util.net.ReadOptions
---@field force? boolean Bypass cached content and refetch.
---@field single? string Deduplicate pending callbacks by caller key.

---@class witch-colors.util.net.Waiters
---@field callbacks witch-colors.util.net.Callback[]
---@field single table<string, boolean>

-- -----------------------------------------------------------------------------
-- State
-- -----------------------------------------------------------------------------

---@type table<string, string>
local cache = {}

---@type table<string, witch-colors.util.net.Waiters>
local pending = {}

---@type table<integer, table<string, any>>
local derived_stores = {}

-- -----------------------------------------------------------------------------
-- Derived caches
-- -----------------------------------------------------------------------------

---Register a URL-keyed derived cache for automatic invalidation.
---@generic T
---@param store table<string, T>
---@return table<string, T>
function M.register_derived(store)
    derived_stores[#derived_stores + 1] = store
    return store
end

---Invalidate all registered derived caches for a URL.
---@param url string
local function invalidate_derived(url)
    for i = 1, #derived_stores do
        derived_stores[i][url] = nil
    end
end

-- -----------------------------------------------------------------------------
-- Waiters
-- -----------------------------------------------------------------------------

---Add a callback unless its source key is already registered.
---@param waiters witch-colors.util.net.Waiters
---@param cb witch-colors.util.net.Callback
---@param key string|nil
---@return boolean added
local function add_waiter(waiters, cb, key)
    if key then
        if waiters.single[key] then
            return false
        end

        waiters.single[key] = true
    end

    local callbacks = waiters.callbacks
    callbacks[#callbacks + 1] = cb

    return true
end

---Notify all callbacks waiting for a completed request.
---@param waiters witch-colors.util.net.Waiters
---@param body string|nil
local function notify_waiters(waiters, body)
    local callbacks = waiters.callbacks

    for i = 1, #callbacks do
        pcall(callbacks[i], body)
    end
end

-- -----------------------------------------------------------------------------
-- Request completion
-- -----------------------------------------------------------------------------

---Finish a shared request and notify its waiters.
---@param url string
---@param waiters witch-colors.util.net.Waiters
---@param body string|nil
local function finish_request(url, waiters, body)
    pending[url] = nil

    if type(body) == "string" then
        local previous = cache[url]
        cache[url] = body

        if previous ~= body then
            invalidate_derived(url)
        end
    end

    notify_waiters(waiters, body)
end

-- -----------------------------------------------------------------------------
-- Public API
-- -----------------------------------------------------------------------------

local GET_METHOD = { method = "GET" }

---Fetch URL content asynchronously with request deduplication and caching.
---
---Behavior:
--- - Returns cached content immediately unless `force=true`.
--- - Concurrent requests for the same URL share one network request.
--- - `single` deduplicates callbacks by caller key.
--- - Callbacks without a key are always appended.
--- - Successful HTTP 200 responses update the content cache.
--- - Derived caches are invalidated only when response content changes.
--- - Failed requests preserve previously cached content.
---@param url string
---@param cb witch-colors.util.net.Callback
---@param opts? witch-colors.util.net.ReadOptions
---@return boolean started_new_request
function M.read_async(url, cb, opts)
    if not (opts and opts.force) then
        local cached = cache[url]

        if cached ~= nil then
            cb(cached)
            return false
        end
    end

    local waiters = pending[url]
    local key = opts and opts.single

    if waiters then
        add_waiter(waiters, cb, key)
        return false
    end

    waiters = {
        callbacks = {},
        single = {},
    }

    add_waiter(waiters, cb, key)
    pending[url] = waiters

    local request = vim.net and vim.net.request

    if not request then
        finish_request(url, waiters, nil)
        return false
    end

    request(url, GET_METHOD, function(err, res)
        if err or not res or res.status ~= 200 or type(res.body) ~= "string" then
            finish_request(url, waiters, nil)
            return
        end

        finish_request(url, waiters, res.body)
    end)

    return true
end

return M
