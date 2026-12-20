local uv = vim.uv or vim.loop

local M = {}

local CACHE_TTL_NS = 5 * 60 * 1e9

---@alias witch-colors.util.net.Callback fun(err: string|nil, body: string|nil, response: vim.net.request.Response|nil)

---@class witch-colors.util.net.ReadOptions
---@field force? boolean Bypass cached content and refetch.
---@field single? string Deduplicate pending callbacks by caller key.
---@field expires_at? integer Absolute expiration deadline in uv.hrtime() nanoseconds.

---@class witch-colors.util.net.CacheEntry
---@field body string
---@field expires_at integer

---@class witch-colors.util.net.Waiters
---@field callbacks witch-colors.util.net.Callback[]
---@field single table<string, boolean>

-- -----------------------------------------------------------------------------
-- State
-- -----------------------------------------------------------------------------

---@type table<string, witch-colors.util.net.CacheEntry>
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
    if key ~= nil then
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
---@param err string|nil
---@param body string|nil
---@param response vim.net.request.Response|nil
local function notify_waiters(waiters, err, body, response)
    for i = 1, #waiters.callbacks do
        pcall(waiters.callbacks[i], err, body, response)
    end
end

-- -----------------------------------------------------------------------------
-- Request completion
-- -----------------------------------------------------------------------------

---Finish a shared request and notify its waiters.
---@param url string
---@param waiters witch-colors.util.net.Waiters
---@param err string|nil
---@param body string|nil
---@param response vim.net.request.Response|nil
---@param expires_at integer|nil
local function finish_request(url, waiters, err, body, response, expires_at)
    pending[url] = nil

    if not err and body ~= nil then
        local previous = cache[url]

        cache[url] = {
            body = body,
            expires_at = expires_at or (uv.hrtime() + CACHE_TTL_NS),
        }

        if not previous or previous.body ~= body then
            invalidate_derived(url)
        end
    end

    notify_waiters(waiters, err, body, response)
end

-- -----------------------------------------------------------------------------
-- Public API
-- -----------------------------------------------------------------------------

---Fetch URL content asynchronously with request deduplication and caching.
---
---Behavior:
--- - Returns unexpired cached content unless `force=true`.
--- - Expired entries trigger a new request.
--- - `expires_at` overrides the default expiration deadline.
--- - Concurrent requests for the same URL share one network request.
--- - `single` deduplicates callbacks by caller key.
--- - Callbacks without a key are always appended.
--- - Successful HTTP 200 responses update the content cache.
--- - Derived caches are invalidated only when response content changes.
--- - Failed requests preserve previously cached content.
--- - Callbacks receive `(err, body, response)`.
--- - Cached responses provide nil as the response object.
---@param url string
---@param cb witch-colors.util.net.Callback
---@param opts? witch-colors.util.net.ReadOptions
---@return boolean started_new_request
function M.read_async(url, cb, opts)
    local expires_at = opts and opts.expires_at

    assert(
        expires_at == nil
            or (type(expires_at) == "number" and expires_at >= 0 and expires_at < math.huge),
        "net: expires_at must be a non-negative finite number"
    )

    if not (opts and opts.force) then
        local cached = cache[url]

        if cached and uv.hrtime() < cached.expires_at then
            cb(nil, cached.body, nil)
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
        finish_request(
            url,
            waiters,
            "vim.net.request is unavailable",
            nil,
            nil,
            expires_at
        )
        return false
    end

    request(url, {}, function(err, res)
        if err then
            finish_request(url, waiters, tostring(err), nil, res, expires_at)
            return
        end

        if not res then
            finish_request(url, waiters, "Empty response", nil, nil, expires_at)
            return
        end

        if res.status ~= 200 then
            finish_request(
                url,
                waiters,
                ("HTTP request failed with status %s"):format(res.status or "unknown"),
                nil,
                res,
                expires_at
            )
            return
        end

        if type(res.body) ~= "string" then
            finish_request(url, waiters, "Invalid response body", nil, res, expires_at)
            return
        end

        finish_request(url, waiters, nil, res.body, res, expires_at)
    end)

    return true
end

return M
