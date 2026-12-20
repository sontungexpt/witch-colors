local uv = vim.uv or vim.loop
local api = vim.api
local pack, unpack = vim.F.pack_len, vim.F.unpack_len

local M = {}

local SINGLE_KEY = {}

---@type table<function, { timers: table, keyed: boolean }>
local debouncers = setmetatable({}, { __mode = "k" })

---@type table<table, boolean>
local buffer_timers = setmetatable({}, { __mode = "k" })

local wipeout_registered = false

-- -----------------------------------------------------------------------------
-- Creation
-- -----------------------------------------------------------------------------

---@generic F: function
---@param fn F
---@param delay integer
---@param keyed boolean
---@param buffer? boolean
---@return F
local function create(fn, delay, keyed, buffer)
    assert(type(fn) == "function", "debounce: fn must be a function")
    assert(
        type(delay) == "number" and delay >= 0 and delay % 1 == 0,
        "debounce: delay must be a non-negative integer"
    )

    local timers = {}

    local function debounced(...)
        local args = pack(...)
        local key = SINGLE_KEY

        if keyed then
            key = args[1]
            assert(key ~= nil, "debounce: key must not be nil")
        end

        -- Replace the previous timer.
        local previous = timers[key]
        if previous then
            timers[key] = nil
            previous:stop()
            previous:close()
        end

        local timer = assert(uv.new_timer(), "debounce: failed to create timer")
        timers[key] = timer

        timer:start(delay, 0, vim.schedule_wrap(function()
            if timers[key] ~= timer then
                return
            end

            timers[key] = nil
            timer:close()

            fn(unpack(args))
        end))
    end

    debouncers[debounced] = {
        timers = timers,
        keyed = keyed,
    }

    if buffer then
        buffer_timers[timers] = true

        if not wipeout_registered then
            wipeout_registered = true

            api.nvim_create_autocmd("BufWipeout", {
                group = api.nvim_create_augroup("witch-colors.util.debounce.bufwipeout", { clear = true }),
                callback = function(ev)
                    for active in pairs(buffer_timers) do
                        local timer = active[ev.buf]

                        if timer then
                            active[ev.buf] = nil
                            timer:stop()
                            timer:close()
                        end
                    end
                end,
            })
        end
    end

    return debounced
end

-- -----------------------------------------------------------------------------
-- Public API
-- -----------------------------------------------------------------------------

---@generic F: function
---@param fn F
---@param delay integer
---@return F
function M.single(fn, delay)
    return create(fn, delay, false)
end

---@generic F: function
---@param fn F
---@param delay integer
---@param opts? { buffer?: boolean }
---@return F
function M.keyed(fn, delay, opts)
    assert(opts == nil or type(opts) == "table", "debounce: opts must be a table")
    assert(
        opts == nil or opts.buffer == nil or type(opts.buffer) == "boolean",
        "debounce: opts.buffer must be a boolean"
    )

    return create(fn, delay, true, opts and opts.buffer)
end

---@param debounced function
---@param key? any
function M.cancel(debounced, key)
    assert(type(debounced) == "function", "debounce: debounced must be a function")

    local state = debouncers[debounced]
    if not state then
        return
    end

    if state.keyed then
        assert(key ~= nil, "debounce: key is required")
    else
        key = SINGLE_KEY
    end

    local timer = state.timers[key]
    if timer then
        state.timers[key] = nil
        timer:stop()
        timer:close()
    end
end

return setmetatable(M, {
    __call = function(_, fn, delay)
        return M.single(fn, delay)
    end,
})
