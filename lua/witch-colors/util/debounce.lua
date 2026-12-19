--- Trailing debounce that returns a plain closure.
---
--- Every call stops the running countdown and starts a new one, so `fn` runs
--- once, with the latest arguments, after `delay` ms with no further calls.
--- `fn` runs on the main loop, so it is safe to call `nvim_*` APIs.
---
---   local debounce = require("witch-colors.util.debounce")
---
---   -- One shared countdown:
---   local refresh = debounce(function(a, b) end, 100)
---   refresh(1, 2)
---   debounce.cancel(refresh)
---
---   -- One countdown per key (first argument is the key):
---   local prefetch = debounce.keyed(function(bufnr, scan) end, 150, {
---       buffer = true, -- keys are bufnrs; cancelled on BufWipeout
---   })
---   prefetch(bufnr, scan)
---   debounce.cancel(prefetch, bufnr)

local uv = vim.uv or vim.loop
local api = vim.api
local pack, unpack = vim.F.pack_len, vim.F.unpack_len

local M = {}

---@class witch-colors.debounce.Slot
---@field timer uv.uv_timer_t
---@field args table Packed arguments of the latest call (`n` = count).

-- -----------------------------------------------------------------------------
-- Buffer cleanup (one shared autocmd for all keyed debouncers)
-- -----------------------------------------------------------------------------

---Cancel functions of debouncers created with `buffer = true`.
---@type (fun(key: any))[]
local buffer_cancels = {}

local wipeout_registered = false

local function register_wipeout()
    if wipeout_registered then
        return
    end

    wipeout_registered = true

    api.nvim_create_autocmd("BufWipeout", {
        -- clear = true keeps this idempotent if the module is reloaded.
        group = api.nvim_create_augroup("witch-colors.debounce", { clear = true }),
        callback = function(ev)
            for i = 1, #buffer_cancels do
                buffer_cancels[i](ev.buf)
            end
        end,
    })
end

-- -----------------------------------------------------------------------------
-- Core
-- -----------------------------------------------------------------------------

---Create the timer bookkeeping shared by both public variants.
---@param delay integer
---@param run fun(key: any, args: table)
---@param buffer? boolean
---@return fun(key: any, args: table) schedule
---@return fun(key: any) cancel
local function create(delay, run, buffer)
    assert(type(delay) == "number" and delay >= 0, "debounce: delay must be >= 0")

    ---@type table<any, witch-colors.debounce.Slot>
    local slots = {}

    ---@param key any
    local function cancel(key)
        local slot = slots[key]

        if not slot then
            return
        end

        slots[key] = nil
        slot.timer:stop()
        slot.timer:close()
    end

    ---@param key any
    ---@param args table
    local function schedule(key, args)
        local slot = slots[key]

        if not slot then
            local timer = assert(uv.new_timer(), "debounce: failed to create timer")
            slot = { timer = timer, args = args }
            slots[key] = slot
        end

        slot.args = args

        -- Debounce: every call cancels the running countdown and starts a new one.
        slot.timer:stop()
        slot.timer:start(
            delay,
            0,
            vim.schedule_wrap(function()
                -- Cancelled (slot removed/replaced) or restarted after this timer
                -- fired. Check identity first: a cancelled slot's timer is closed.
                if slots[key] ~= slot or slot.timer:is_active() then
                    return
                end

                -- Free the one-shot timer before running so `run` may schedule
                -- the same key again.
                slots[key] = nil
                slot.timer:close()

                run(key, slot.args)
            end)
        )
    end

    if buffer then
        buffer_cancels[#buffer_cancels + 1] = cancel
        register_wipeout()
    end

    return schedule, cancel
end

-- -----------------------------------------------------------------------------
-- Public API
-- -----------------------------------------------------------------------------

---Cancel functions of debounced closures, looked up by `M.cancel`.
---Weak keys: a closure that is no longer used can be collected.
---@type table<function, fun(key: any)>
local cancellers = setmetatable({}, { __mode = "k" })

---Debounce a function with a single shared countdown.
---@generic F: function
---@param fn F
---@param delay integer Delay in milliseconds.
---@return F debounced
function M.single(fn, delay)
    local KEY = true

    local schedule, cancel = create(delay, function(_, args)
        fn(unpack(args))
    end)

    local function debounced(...)
        schedule(KEY, pack(...))
    end

    cancellers[debounced] = function()
        cancel(KEY)
    end

    return debounced
end

---Debounce a function with one countdown per key.
---The first argument of every call is the key; `fn` receives all arguments.
---@generic F: function
---@param fn F
---@param delay integer Delay in milliseconds.
---@param opts? { buffer?: boolean } `buffer`: keys are bufnrs, cancelled on BufWipeout.
---@return F debounced
function M.keyed(fn, delay, opts)
    -- The packed args already start with the key, so they unpack as (key, ...).
    local schedule, cancel = create(delay, function(_, args)
        fn(unpack(args))
    end, opts and opts.buffer)

    local function debounced(key, ...)
        schedule(key, pack(key, ...))
    end

    cancellers[debounced] = cancel

    return debounced
end

---Cancel pending work of a debounced function.
---For `keyed` functions pass the key; for `single` functions it is ignored.
---@param debounced function A closure returned by `single` or `keyed`.
---@param key? any
function M.cancel(debounced, key)
    local cancel = cancellers[debounced]

    if cancel then
        cancel(key)
    end
end

-- `debounce(fn, delay)` is shorthand for `debounce.single(fn, delay)`.
return setmetatable(M, {
    __call = function(_, fn, delay)
        return M.single(fn, delay)
    end,
})
