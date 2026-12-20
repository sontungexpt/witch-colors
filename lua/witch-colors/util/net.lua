local uv = vim.uv or vim.loop

local M = {}

local CACHE_TTL_NS = 5 * 60 * 1e9

---@alias witch-colors.util.net.Callback fun(err: string|nil, body: string|nil, response: vim.net.request.Response|nil)

---@class witch-colors.util.net.ReadOptions
---@field force? boolean Bypass cached content; an in-flight request may still be reused.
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

-- Successfully fetched response bodies, keyed by URL.
--
-- Expired entries are retained until replaced by a successful response.
-- They are never returned as cache hits after expiration, but preserving them
-- allows a failed refresh to leave the previous result intact.
---@type table<string, witch-colors.util.net.CacheEntry>
local cache = {}

-- Network requests currently in progress, keyed by URL.
--
-- Multiple callers requesting the same URL share one network operation.
-- Their callbacks are collected and notified when the request completes.
---@type table<string, witch-colors.util.net.Waiters>
local pending = {}

-- Caches derived from network response bodies.
--
-- Consumers own these tables. This module only invalidates their entries
-- when the corresponding URL returns different content.
---@type table<integer, table<string, any>>
local derived_stores = {}

-- -----------------------------------------------------------------------------
-- Derived caches
-- -----------------------------------------------------------------------------

---Register a URL-keyed cache derived from network response content.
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

---Add a callback unless its caller key is already registered.
---
---Callbacks without a key are always appended.
---Callbacks sharing the same key are deduplicated within one pending request.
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
---
---Callbacks are invoked directly. A callback that throws will interrupt
---notification of subsequent waiters, so consumers should handle their own
---callback errors.
---@param waiters witch-colors.util.net.Waiters
---@param err string|nil
---@param body string|nil
---@param response vim.net.request.Response|nil
local function notify_waiters(waiters, err, body, response)
    local callbacks = waiters.callbacks

    for i = 1, #callbacks do
        callbacks[i](err, body, response)
    end
end

-- -----------------------------------------------------------------------------
-- Request completion
-- -----------------------------------------------------------------------------

---Finish a shared request and notify its waiters.
---
---Successful responses replace the cached body and expiration deadline.
---Derived caches are invalidated only when the response body changes.
---
---Failed requests preserve previously cached content and do not extend its
---expiration. An expired entry therefore remains unavailable until a later
---successful refresh.
---
---The pending slot is released before callbacks are invoked. This allows a
---callback to request the same URL again without joining a completed request.
---@param url string
---@param waiters witch-colors.util.net.Waiters
---@param err string|nil
---@param body string|nil
---@param response vim.net.request.Response|nil
---@param expires_at integer|nil
local function finish_request(url, waiters, err, body, response, expires_at)
    -- Only clear the pending entry belonging to this request.
    if pending[url] == waiters then
        pending[url] = nil
    end

    if not err and body ~= nil then
        local previous = cache[url]

        cache[url] = {
            body = body,
            expires_at = expires_at or (uv.hrtime() + CACHE_TTL_NS),
        }

        -- Preserve parsed data when the response body has not changed.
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
---Completed cache:
--- - Returns unexpired cached content unless force=true.
--- - Expired entries trigger a new network request.
--- - expires_at overrides the default expiration deadline.
--- - Without expires_at, the default TTL is five minutes from completion.
---
---Pending requests:
--- - Concurrent requests for the same URL share one network operation.
--- - force=true bypasses completed cache but reuses an existing request.
--- - single deduplicates callbacks by caller key.
--- - Callbacks without a key are always appended.
---
---Expiration:
--- - expires_at is an absolute uv.hrtime() deadline in nanoseconds.
--- - The first caller determines the expiration deadline for a shared request.
--- - Failed requests do not extend the previous cache entry's expiration.
---
---Derived caches:
--- - Successful HTTP 200 responses update the content cache.
--- - Derived caches are invalidated only when response content changes.
--- - Failed requests preserve previous cached content and derived data.
---
---Callbacks:
--- - Receive (err, body, response).
--- - Cached responses provide nil as the response object.
--- - Failed requests provide the response when one is available.
---
---Returns:
--- - true when a new network request is initiated.
--- - false when cached content, an existing request, or an unavailable
---   request implementation prevents a new request from being started.
---@param url string
---@param cb witch-colors.util.net.Callback
---@param opts? witch-colors.util.net.ReadOptions
---@return boolean started_new_request
function M.read_async(url, cb, opts)
    assert(type(url) == "string" and url ~= "", "net: url must be a non-empty string")
    assert(type(cb) == "function", "net: callback must be a function")
    assert(opts == nil or type(opts) == "table", "net: opts must be a table")

    local force = opts and opts.force
    local single = opts and opts.single
    local expires_at = opts and opts.expires_at

    -- Validate options before accessing the caches.
    assert(
        force == nil or type(force) == "boolean",
        "net: force must be a boolean"
    )

    assert(
        single == nil or type(single) == "string",
        "net: single must be a string"
    )

    assert(
        expires_at == nil
            or (
                type(expires_at) == "number"
                and expires_at >= 0
                and expires_at % 1 == 0
                and expires_at < math.huge
            ),
        "net: expires_at must be a non-negative finite integer"
    )

    -- Reuse an unexpired response without performing network I/O.
    if not force then
        local cached = cache[url]

        if cached and uv.hrtime() < cached.expires_at then
            cb(nil, cached.body, nil)
            return false
        end
    end

    -- Join an existing request instead of starting another network operation.
    -- Forced requests also join an existing request because force only bypasses
    -- completed cache entries.
    local waiters = pending[url]

    if waiters then
        add_waiter(waiters, cb, single)
        return false
    end

    local request = vim.net and vim.net.request

    if type(request) ~= "function" then
        cb("vim.net.request is unavailable", nil, nil)
        return false
    end

    -- Prepare the waiter group before starting the request.
    -- It becomes visible in pending only after request initialization succeeds.
    waiters = {
        callbacks = {},
        single = {},
    }

    add_waiter(waiters, cb, single)

    -- vim.net.request invokes its response callback asynchronously.
    --
    -- Starting the request before assigning pending[url] has two benefits:
    -- - A synchronous initialization error propagates without leaving a
    --   permanently occupied pending entry.
    -- - The callback cannot complete before the pending entry is installed.
    request(url, {}, function(err, response)
        if err then
            finish_request(url, waiters, tostring(err), nil, response, expires_at)
            return
        end

        if not response then
            finish_request(url, waiters, "Empty response", nil, nil, expires_at)
            return
        end

        -- Only successful HTTP 200 responses are cached.
        -- Other statuses preserve the previous successful cache entry.
        if response.status ~= 200 then
            finish_request(
                url,
                waiters,
                ("HTTP request failed with status %s"):format(
                    response.status or "unknown"
                ),
                nil,
                response,
                expires_at
            )
            return
        end

        if type(response.body) ~= "string" then
            finish_request(
                url,
                waiters,
                "Invalid response body",
                nil,
                response,
                expires_at
            )
            return
        end

        finish_request(url, waiters, nil, response.body, response, expires_at)
    end)

    -- Publish the pending request after successful initialization.
    pending[url] = waiters

    return true
end

return M
