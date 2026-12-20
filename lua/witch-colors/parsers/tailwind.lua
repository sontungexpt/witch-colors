--- Tailwind color class parser.
---
--- Supported formats:
---   bg-red-500
---   text-sky-300
---   border-emerald-400
---   ring-offset-slate-900
---
--- Notes:
--- - Uses builtin Tailwind palette as fallback.
--- - Discovers tailwind.config.json from the buffer directory (nearest project root).
--- - Reads theme.colors and theme.extend.colors.
--- - JS/TS tailwind config files are not supported (not executable in Lua runtime).

local api = vim.api
local uv = vim.uv
local fs = vim.fs

local str_sub = string.sub
local tbl_type = type
local tbl_pairs = pairs

local lifecycle = require("witch-colors.lifecycle")

local shared = require("witch-colors.parsers.shared")
local lazy_require = shared.lazy_require

--- @module "witch-colors.palette.tailwind"
local PALETTE = lazy_require("witch-colors.palette.tailwind")

---@class witch-colors.parsers.Tailwind : witch-colors.Parser
local M = {}
local PARSER_TAG = "witch-colors.parsers.tailwind"

local SUPPORTED_PREFIXES = {
    ["ring-offset"] = true,
    placeholder = true,
    decoration = true,
    divide = true,
    outline = true,
    accent = true,
    caret = true,
    shadow = true,
    stroke = true,
    border = true,
    ring = true,
    fill = true,
    from = true,
    via = true,
    to = true,
    bg = true,
    text = true,
}

M.pattern = {
    "%f[%w]([%a]+)%-([%a][%w%-]*)%f[^%w%-]",
}

local CONFIG_FILENAME = "tailwind.config.json"

local ROOT_MARKERS = {
    ".git",
    CONFIG_FILENAME,
    "package.json",
    "package-lock.json",
    "pnpm-lock.yaml",
    "yarn.lock",
    "bun.lockb",
    "bun.lock",
    "pnpm-workspace.yaml",
    "postcss.config.js",
    "postcss.config.cjs",
    "postcss.config.mjs",
    "postcss.config.ts",
}

---@type table<string, table<string, string>>
local config_palette_cache = {}

-- `on_load` runs once, right after the module is first required.
--- @module "witch-colors.util.file"
local file = lazy_require("witch-colors.util.file", function(m)
    m.register_derived(config_palette_cache)
end)


---@type table<integer, { dir: string, path: string|false }>
local buffer_config_cache = {}
api.nvim_create_autocmd("BufWipeout", {
    group = api.nvim_create_augroup("witch-colors.parsers.tailwind", { clear = true }),
    callback = function(args)
        buffer_config_cache[args.buf] = nil
    end,
})

---Find the nearest tailwind.config.json, stopping at the nearest project root.
---@param dir string
---@return string|nil
local function find_config_path(dir)
    local root = fs.root(dir, ROOT_MARKERS) or dir

    local paths = fs.find(CONFIG_FILENAME, {
        path = dir,
        upward = true,
        type = "file",
        limit = 1,
        stop = root,
    })

    return paths[1]
end

---Get the config path associated with a buffer.
---@param bufnr integer
---@return string|nil
local function get_config_path(bufnr)
    local name = api.nvim_buf_get_name(bufnr)
    local dir = name ~= "" and fs.dirname(name) or uv.cwd() or "."

    local cached = buffer_config_cache[bufnr]
    if cached and cached.dir == dir then
        return cached.path or nil
    end

    local path = find_config_path(dir)

    buffer_config_cache[bufnr] = {
        dir = dir,
        path = path or false,
    }

    return path
end

---Flatten nested Tailwind color definitions.
---
---Example:
---   { slate = { 500 = "#64748b" } }
---becomes:
---   { ["slate-500"] = "#64748b" }
---
---A DEFAULT/default entry maps to its parent key.
---@param source table
---@param prefix string?
---@param result table<string, string>
local function flatten_colors(source, prefix, result)
    for name, value in tbl_pairs(source) do
        local key = prefix and (prefix .. "-" .. tostring(name)) or tostring(name)

        if tbl_type(value) == "table" then
            flatten_colors(value, key, result)
        elseif tbl_type(value) == "string" or tbl_type(value) == "number" then
            if name == "DEFAULT" or name == "default" then
                result[prefix or ""] = tostring(value)
            else
                result[key] = tostring(value)
            end
        end
    end
end

---Normalize the colors section of a Tailwind config.
---@param config table
---@return table<string, string>
local function normalize_palette(config)
    local theme = config.theme
    if tbl_type(theme) ~= "table" then
        theme = nil
    end

    local colors = theme and theme.colors
    local extend = theme and theme.extend
    local extend_colors = tbl_type(extend) == "table" and extend.colors or nil

    local result = {}

    if tbl_type(colors) == "table" then
        flatten_colors(colors, nil, result)
    end

    if tbl_type(extend_colors) == "table" then
        flatten_colors(extend_colors, nil, result)
    end

    if colors == nil and extend_colors == nil then
        flatten_colors(config, nil, result)
    end

    return result
end

---Parse color definitions from a tailwind.config.json file.
---@param content string
---@return table<string, string>|nil
local function parse_config_colors(content)
    local ok, config = pcall(vim.json.decode, content)
    if not ok or tbl_type(config) ~= "table" then
        return nil
    end
    return normalize_palette(config)
end

local refresh_config
--- Refresh the config palette for a buffer.
--- @param bufnr integer
refresh_config = function(bufnr)
    refresh_config = require("witch-colors.util.debounce").keyed(function(bufnr)
        if not api.nvim_buf_is_valid(bufnr) then return end

        local path = get_config_path(bufnr)
        if not path then return end

        file.read_async(path, function(err, content)
            if err or tbl_type(content) ~= "string" then
                return
            end

            -- util.file invalidates derived cache on content/identity change.
            if config_palette_cache[path] ~= nil then
                return
            end

            config_palette_cache[path] = parse_config_colors(content) or {}
            lifecycle.invalidate(bufnr)
        end, { single = PARSER_TAG })
    end, 150, { buffer = true })
    refresh_config(bufnr)
end

---Get the parsed custom palette associated with a buffer.
---@param bufnr integer
---@return table<string, string>|nil
local function get_config_palette(bufnr)
    local path = get_config_path(bufnr)
    if not path then
        return nil
    end

    refresh_config(bufnr)
    return config_palette_cache[path]
end

function M.resolve(_, match, _, bufnr)
    local captures = match.captures
    local utility = captures[1] -- e.g. "bg", "text", "border"
    local key = captures[2]     -- e.g. "red-500"

    --- @cast key string
    if utility == "ring" and str_sub(key, 1, 7) == "offset-" then
        utility = "ring-offset"
        key = str_sub(key, 8)
    end

    if not SUPPORTED_PREFIXES[utility] then
        return nil
    end

    local palette = get_config_palette(bufnr)
    local color = (palette and palette[key]) or PALETTE[key]

    if not color then
        return nil
    end

    return {
        color = color,
        col_start = match.col_start,
        col_end = match.col_end,
    }
end

return M
