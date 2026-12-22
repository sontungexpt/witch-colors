--- Tailwind v3 JSON config backend.
---
--- Supported formats:
---   Reads tailwind.config.json (theme colors; JS/TS config not supported)
---
--- API:
---   get_palette(bufnr) -> palette
---
--- @module 'witch-colors.parsers.tailwind.v3'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local api, uv, fs = vim.api, vim.uv or vim.loop, vim.fs
local lazy = require("witch-colors.util.lazy")
local core = require("witch-colors.parsers.tailwind.core")

local M = {}

local TAG = "witch-colors.parsers.tailwind.v3"
local CONFIG_FILENAME = "tailwind.config.json"
local RECHECK_NS = 2 * 1e9

---@class(private) witch-colors.parsers.Tailwind.V3Scan
---@field tick integer Buffer changedtick when scanned.
---@field name string Buffer name/path when scanned.
---@field at integer Scan timestamp (uv.hrtime) for periodic recheck.
---@field config string|false Resolved tailwind.config.json path, or false when none found.

---@class(private) witch-colors.parsers.Tailwind.V3Request
---@field name string Buffer name/path this request was created for.
---@field path string Config file path being loaded.
---@field scheduled boolean Async read is currently scheduled/in flight.
---@field at integer Last load attempt timestamp (uv.hrtime) for retry throttling.

---Parsed v3 config palette cache by config path.
---@type table<string, witch-colors.parsers.Tailwind.Palette>
local config_cache = {}
---Config-path lookup cache by directory (includes misses).
---@type table<string, { path: string|false, at: integer }>
local path_cache = {}
---Active per-buffer config request state.
---@type table<integer, witch-colors.parsers.Tailwind.V3Request>
local requests = {}

---@module "witch-colors.util.file"
local file = lazy.require("witch-colors.util.file", function(module)
    module.register_derived(config_cache)
end)



---Find nearest v3 JSON config for a directory (cached briefly, including misses).
---@param dir string Directory to search upward from
---@return string|false path Absolute config path, or false when no config exists
local function find_config(dir)
    dir = fs.normalize(dir)
    local now = uv.hrtime()
    local hit = path_cache[dir]
    if hit and now - hit.at < RECHECK_NS then
        return hit.path
    end

    local found = fs.find(CONFIG_FILENAME, {
        path = dir,
        upward = true,
        type = "file",
        limit = 1,
        stop = core.project_root(dir),
    })[1]
    found = found and fs.normalize(found) or false
    path_cache[dir] = { path = found, at = now }
    return found
end

---Flatten nested v3 colors: red.DEFAULT -> red; red.500 -> red-500.
---@param source table Nested color table from config
---@param prefix string|nil Current key prefix during recursion
---@param out table<string, string> Output map to fill (mutated)
local function flatten_colors(source, prefix, out)
    for name, value in pairs(source) do
        if type(name) == "string" then
            local key = prefix and (name == "DEFAULT" and prefix or prefix .. "-" .. name) or name
            if type(value) == "table" then
                flatten_colors(value, key, out)
            elseif type(value) == "string" then
                out[key] = value
            end
        end
    end
end

---Parse Tailwind v3 JSON config into a flat palette (theme.colors / theme.extend.colors).
---@param text string JSON config file contents
---@return witch-colors.parsers.Tailwind.Palette palette Parsed palette (empty palette on invalid input)
local function parse_config(text)
    local palette = core.new_palette()
    local ok, config = pcall(vim.json.decode, text)
    if not ok or type(config) ~= "table" or type(config.theme) ~= "table" then
        return palette
    end

    local theme = config.theme
    local extend = type(theme.extend) == "table" and theme.extend or {}

    if type(theme.colors) == "table" then
        core.reset(palette, "")
        flatten_colors(theme.colors, nil, palette.colors)
    end
    if type(extend.colors) == "table" then
        flatten_colors(extend.colors, nil, palette.colors)
    end

    for utility, theme_key in pairs(core.utility_keys) do
        local direct, extended = theme[theme_key], extend[theme_key]
        if type(direct) == "table" or type(extended) == "table" then
            local colors = {}
            if type(direct) == "table" then
                flatten_colors(direct, nil, colors)
                palette.replaced_utilities[utility] = true
            end
            if type(extended) == "table" then
                flatten_colors(extended, nil, colors)
            end
            palette.utilities[utility] = colors
        end
    end

    return palette
end



---Resolve which v3 config applies to this buffer (by buffer path/project root).
---@param bufnr integer Buffer handle
---@param _prev? witch-colors.parsers.Tailwind.V3Scan Previous scan (unused; required by scan API)
---@return witch-colors.parsers.Tailwind.V3Scan scan Scan snapshot for the buffer
local function build_scan(bufnr, _prev)
    local name = api.nvim_buf_get_name(bufnr)
    local directory = name ~= "" and fs.dirname(fs.normalize(name)) or (uv.cwd() or ".")
    local config = find_config(directory)

    ---@type witch-colors.parsers.Tailwind.V3Scan
    return {
        tick = api.nvim_buf_get_changedtick(bufnr),
        name = name,
        at = uv.hrtime(),
        config = config,
    }
end

---@type fun(bufnr: integer, build: fun(bufnr: integer, prev: witch-colors.parsers.Tailwind.V3Scan|nil): witch-colors.parsers.Tailwind.V3Scan): witch-colors.parsers.Tailwind.V3Scan
local buffer_scan = core.create_buffer_scan(RECHECK_NS)

---Request is still active for the same buffer and resolved config path.
---@param bufnr integer Buffer handle
---@param request witch-colors.parsers.Tailwind.V3Request Request to validate
---@return boolean current True if request is still current
local function is_current(bufnr, request)
    return requests[bufnr] == request
        and api.nvim_buf_is_valid(bufnr)
        and api.nvim_buf_get_name(bufnr) == request.name
end

---Invalidate buffers using a config path after its cached palette changes.
---@param path string Config file path whose parsed palette changed
local function invalidate_users(path)
    for bufnr, request in pairs(requests) do
        if request.path == path then
            if is_current(bufnr, request) then
                require("witch-colors.lifecycle").invalidate(bufnr)
            else
                requests[bufnr] = nil
            end
        end
    end
end

---Return v3 palette for buffer; async-loads config on miss/stale cache.
---@param bufnr integer Buffer handle
---@return witch-colors.parsers.Tailwind.Palette palette Resolved v3 palette (or empty palette)
function M.get_palette(bufnr)
    local scan = buffer_scan(bufnr, build_scan)
    local path = scan.config
    if not path then
        requests[bufnr] = nil
        return core.EMPTY_PALETTE
    end

    local request = requests[bufnr]
    if not request or request.path ~= path or request.name ~= scan.name then
        request = { name = scan.name, path = path, scheduled = false, at = 0 }
        requests[bufnr] = request
    end

    local cached = config_cache[path]
    local now = uv.hrtime()
    -- Read only when cache is missing; file module invalidates derived cache on changes.
    -- Throttle retries for missing/error cases.
    if cached == nil and not request.scheduled and (request.at == 0 or now - request.at >= RECHECK_NS) then
        request.scheduled = true
        request.at = now
        file.read_async(path, function(_, text)
            if requests[bufnr] == request then
                request.scheduled = false
            end

            -- Keep an empty palette for missing/unreadable config to avoid tight retry loops.
            -- util.file invalidates derived caches when the file appears/changes.
            if config_cache[path] == nil then
                config_cache[path] = text and parse_config(text) or core.EMPTY_PALETTE
                invalidate_users(path)
            end
        end, { single = TAG .. ":" .. tostring(request) })
    end

    return config_cache[path] or core.EMPTY_PALETTE
end

api.nvim_create_autocmd("BufWipeout", {
    group = api.nvim_create_augroup(TAG .. ".requests", { clear = true }),
    callback = function(args)
        requests[args.buf] = nil
    end,
})

return M
