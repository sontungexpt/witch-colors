local uv = vim.uv or vim.loop

local M = {}

local DEFAULT_STAT_INTERVAL_MS = 200
local NS_PER_MS = 1e6
local FILE_MODE = 438 -- 0o666

---@class witch-colors.file.CacheEntry
---@field dev integer
---@field ino integer
---@field mtime_sec integer
---@field mtime_nsec integer
---@field ctime_sec integer
---@field ctime_nsec integer
---@field size integer
---@field stat_checked_at integer
---@field text string

---@alias witch-colors.file.ReadCallback fun(err: string|nil, text: string|nil)
---@alias witch-colors.file.RawReadCallback fun(err: string|nil, text: string|nil, stat: table|nil)

---@class witch-colors.file.ReadOptions
---@field force? boolean Bypass cached content and force a fresh read.
---@field single? string Deduplicate pending callbacks by caller key.
---@field stat_interval? integer Minimum interval between filesystem stat checks, in milliseconds.

---@class witch-colors.file.Waiters
---@field callbacks witch-colors.file.ReadCallback[]
---@field single table<string, boolean>

-- -----------------------------------------------------------------------------
-- State
-- -----------------------------------------------------------------------------

---@type table<string, witch-colors.file.CacheEntry>
local cache = {}

---@type table<string, witch-colors.file.Waiters>
local pending = {}

---@type table<integer, table<string, any>>
local derived_stores = {}

-- -----------------------------------------------------------------------------
-- Stat identity
-- -----------------------------------------------------------------------------

---Check whether the cached identity matches a stat result.
---@param entry witch-colors.file.CacheEntry
---@param stat table
---@return boolean
local function same_identity(entry, stat)
    local mtime = stat.mtime
    local ctime = stat.ctime

    return entry.dev == (stat.dev or 0)
        and entry.ino == (stat.ino or 0)
        and entry.size == stat.size
        and entry.mtime_sec == (mtime and mtime.sec or 0)
        and entry.mtime_nsec == (mtime and mtime.nsec or 0)
        and entry.ctime_sec == (ctime and ctime.sec or 0)
        and entry.ctime_nsec == (ctime and ctime.nsec or 0)
end

---Create a cache entry from file content and stat identity.
---@param text string
---@param stat table
---@return witch-colors.file.CacheEntry
local function make_entry(text, stat)
    local mtime = stat.mtime
    local ctime = stat.ctime

    return {
        dev = stat.dev or 0,
        ino = stat.ino or 0,
        size = stat.size,
        mtime_sec = mtime and mtime.sec or 0,
        mtime_nsec = mtime and mtime.nsec or 0,
        ctime_sec = ctime and ctime.sec or 0,
        ctime_nsec = ctime and ctime.nsec or 0,
        stat_checked_at = uv.hrtime(),
        text = text,
    }
end

---Get file stat information.
---@param path string
---@return table|nil stat
---@return string|nil err
function M.stat(path)
    return uv.fs_stat(path)
end

-- -----------------------------------------------------------------------------
-- Derived caches
-- -----------------------------------------------------------------------------

---Register a path-keyed derived cache.
---@generic T
---@param store table<string, T>
---@return table<string, T>
function M.register_derived(store)
    derived_stores[#derived_stores + 1] = store
    return store
end

---Invalidate all registered derived caches for a path.
---@param path string
local function invalidate_derived(path)
    for i = 1, #derived_stores do
        derived_stores[i][path] = nil
    end
end

-- -----------------------------------------------------------------------------
-- Cache operations
-- -----------------------------------------------------------------------------

---Update or remove a cached entry.
---Identity comparison never reads or compares file content.
---@param path string
---@param text string|nil
---@param stat table|nil
local function settle(path, text, stat)
    local previous = cache[path]
    local changed = previous ~= nil and (not stat or not same_identity(previous, stat))

    if text == nil or not stat then
        cache[path] = nil
    else
        cache[path] = make_entry(text, stat)
    end

    if text == nil or changed then
        invalidate_derived(path)
    end
end

---Return cached content when its stat identity is trusted.
---@param path string
---@param stat_interval integer Interval in nanoseconds.
---@return witch-colors.file.CacheEntry|nil
local function lookup(path, stat_interval)
    local entry = cache[path]
    if not entry then
        return
    end

    local now = uv.hrtime()

    -- Trust cached identity until the next stat check is due.
    if now - entry.stat_checked_at < stat_interval then
        return entry
    end

    local stat = uv.fs_stat(path)

    if stat and same_identity(entry, stat) then
        entry.stat_checked_at = now
        return entry
    end

    settle(path, nil, stat)
end

-- -----------------------------------------------------------------------------
-- Raw reads
-- -----------------------------------------------------------------------------

---Read a file synchronously using its opened file descriptor.
---@param path string
---@return string|nil text
---@return string|nil err
---@return table|nil stat
local function read_sync(path)
    local fd, err = uv.fs_open(path, "r", FILE_MODE)

    if not fd then
        return nil, err, nil
    end

    local stat
    stat, err = uv.fs_fstat(fd)

    if not stat then
        local _, close_err = uv.fs_close(fd)
        return nil, err or close_err, nil
    end

    local text

    if stat.size == 0 then
        text = ""
    elseif stat.size > 0 then
        text, err = uv.fs_read(fd, stat.size, 0)
    else
        err = "Invalid file size"
    end

    local _, close_err = uv.fs_close(fd)
    err = err or close_err

    if err or type(text) ~= "string" then
        return nil, err or "Unable to read file", stat
    end

    return text, nil, stat
end

---Read a file asynchronously using open -> fstat -> read -> close.
---@param path string
---@param done witch-colors.file.RawReadCallback
local function read_async_raw(path, done)
    uv.fs_open(path, "r", FILE_MODE, function(err, fd)
        if err or not fd then
            return done(err or "Unable to open file", nil, nil)
        end

        uv.fs_fstat(fd, function(stat_err, stat)
            ---Close the descriptor before reporting completion.
            ---@param read_err string|nil
            ---@param text string|nil
            local function finish(read_err, text)
                uv.fs_close(fd, function(close_err)
                    local final_err = read_err or close_err
                    done(final_err, final_err and nil or text, stat)
                end)
            end

            if stat_err or not stat then
                return finish(stat_err or "Unable to stat file", nil)
            end

            if stat.size < 0 then
                return finish("Invalid file size", nil)
            end

            if stat.size == 0 then
                return finish(nil, "")
            end

            uv.fs_read(fd, stat.size, 0, function(read_err, text)
                if read_err or type(text) ~= "string" then
                    return finish(read_err or "Unable to read file", nil)
                end

                finish(nil, text)
            end)
        end)
    end)
end

-- -----------------------------------------------------------------------------
-- Waiters
-- -----------------------------------------------------------------------------

---Add a callback unless its source key is already registered.
---@param waiters witch-colors.file.Waiters
---@param cb witch-colors.file.ReadCallback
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

---Notify all callbacks waiting for a completed read.
---@param waiters witch-colors.file.Waiters
---@param err string|nil
---@param text string|nil
local function notify_waiters(waiters, err, text)
    local callbacks = waiters.callbacks

    for i = 1, #callbacks do
        pcall(callbacks[i], err, text)
    end
end

-- -----------------------------------------------------------------------------
-- Options
-- -----------------------------------------------------------------------------

---Validate options and convert the stat interval to nanoseconds.
---@param opts? witch-colors.file.ReadOptions
---@return integer
local function get_stat_interval(opts)
    assert(opts == nil or type(opts) == "table", "file: opts must be a table")

    local interval = opts and opts.stat_interval

    if interval == nil then
        interval = DEFAULT_STAT_INTERVAL_MS
    end

    assert(
        type(interval) == "number"
            and interval >= 0
            and interval % 1 == 0
            and interval < math.huge,
        "file: stat_interval must be a non-negative integer"
    )

    return interval * NS_PER_MS
end

-- -----------------------------------------------------------------------------
-- Public reads
-- -----------------------------------------------------------------------------

---Read a file synchronously.
---
---Behavior:
--- - Returns cached content when its stat identity is trusted.
--- - `stat_interval` controls how often filesystem metadata is checked.
--- - Defaults to 0, checking filesystem metadata on every cache lookup.
--- - `force=true` bypasses the cache and performs a fresh read.
---@param path string
---@param opts? witch-colors.file.ReadOptions
---@return string|nil text
---@return string|nil err
function M.read(path, opts)
    local stat_interval = get_stat_interval(opts)

    if not (opts and opts.force) then
        local hit = lookup(path, stat_interval)

        if hit then
            return hit.text
        end
    end

    local text, err, stat = read_sync(path)

    settle(path, text, stat)

    return text, err
end

---Read a file asynchronously with request deduplication and content caching.
---
---Behavior:
--- - Returns cached content immediately unless `force=true`.
--- - `stat_interval` controls the minimum interval between filesystem stat checks.
--- - Defaults to 0, checking filesystem metadata on every cache lookup.
--- - Concurrent reads of the same path share one filesystem read.
--- - `single` deduplicates callbacks by caller key.
--- - Callbacks without a key are always appended.
--- - Derived caches are invalidated when identity changes or reading fails.
---@param path string
---@param cb witch-colors.file.ReadCallback
---@param opts? witch-colors.file.ReadOptions
---@return boolean started_new_read
function M.read_async(path, cb, opts)
    local stat_interval = get_stat_interval(opts)

    if not (opts and opts.force) then
        local hit = lookup(path, stat_interval)

        if hit then
            cb(nil, hit.text)
            return false
        end
    end

    local waiters = pending[path]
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
    pending[path] = waiters

    read_async_raw(path, function(err, text, stat)
        pending[path] = nil

        settle(path, text, stat)
        notify_waiters(waiters, err, text)
    end)

    return true
end

return M
