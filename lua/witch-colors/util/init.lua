local getmetatable, setmetatable = getmetatable, setmetatable

local M = {}
-- ============================================================================
-- Lazy loading
-- ============================================================================

---Proxy `__call` after load: forward calls to the real module table.
---@param proxy table
---@param ... any
---@return any
local function call_loaded(proxy, ...)
    return getmetatable(proxy).mod(...)
end

---Load the real module once, then "upgrade" the proxy:
--- - cache module in metatable (`mt.mod`)
--- - run `on_load` once (if provided)
--- - point `__index`/`__call` to loaded fast paths
---@param proxy table
---@return table mod
local function load(proxy)
    local mt = getmetatable(proxy)
    local mod = require(mt.name)

    if mt.on_load then
        mt.on_load(mod)
        mt.on_load = nil
    end

    mt.mod = mod
    mt.__index = mod
    mt.__call = call_loaded

    return mod
end

---Proxy `__index` before load: require module on first field access.
local function index_unloaded(proxy, key)
    return load(proxy)[key]
end

---Proxy `__call` before load: require module on first function call.
local function call_unloaded(proxy, ...)
    return load(proxy)(...)
end

---Create a lazy module proxy. The real module is required on first use
---(field access or call). Optional `on_load` runs once after require.
---@generic T
---@param name string
---@param on_load? fun(mod: T)
---@return T
function M.lazy_require(name, on_load)
    return setmetatable({}, {
        name = name,
        on_load = on_load,
        __index = index_unloaded,
        __call = call_unloaded,
    })
end

return M
