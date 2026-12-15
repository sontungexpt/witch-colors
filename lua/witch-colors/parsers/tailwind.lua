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
--- - Discovers tailwind.config.json / tailwind.config.lua from the buffer directory.
--- - Reads theme.colors and theme.extend.colors.
--- - Does not execute JavaScript or TypeScript configs.
--- - Lua configs are executed and should only be used when trusted.

local api = vim.api
local uv = vim.uv
local fs = vim.fs

local str_sub = string.sub
local tbl_type = type
local tbl_pairs = pairs

local file = require("witch-colors.util.file")
local shared = require("witch-colors.parsers.shared")
local PALETTE = require("witch-colors.palette.tailwind")

local M = {}

local PREFIXES = {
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

local CONFIG_NAMES = {
    "tailwind.config.json",
    "tailwind.config.lua",
}

local ROOT_MARKERS = {
    ".git",
    "tailwind.config.json",
    "tailwind.config.lua",
}

local PARSER_TAG = "witch-colors.parsers.tailwind"

---@type table<string, table<string, string>>
local config_palette_cache = file.register_derived({})

---@type table<integer, { dir: string, path: string|false }>
local buffer_config_cache = {}

local group = api.nvim_create_augroup("witch-colors.parsers.tailwind", {
    clear = true,
})

api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args)
        buffer_config_cache[args.buf] = nil
    end,
})

---Find the nearest Tailwind config, stopping at the nearest project root.
---@param dir string
---@return string|nil
local function find_config_path(dir)
    local root = fs.root(dir, ROOT_MARKERS) or dir

    local paths = fs.find(CONFIG_NAMES, {
        path = dir,
        upward = true,
        type = "file",
        limit = 2,
        stop = root,
    })

    local first = paths[1]
    if not first then
        return nil
    end

    local second = paths[2]
    if second and fs.dirname(first) == fs.dirname(second) then
        local json_path = fs.joinpath(fs.dirname(first), CONFIG_NAMES[1])

        if second == json_path then
            return second
        end
    end

    return first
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

---Parse color definitions from a Tailwind config file.
---@param path string
---@param content string
---@return table<string, string>|nil
local function parse_config_colors(path, content)
    local config

    if str_sub(path, -5) == ".json" then
        config = vim.json.decode(content)
    elseif str_sub(path, -4) == ".lua" then
        local chunk = load(content, "@" .. path, "t", {})
        if not chunk then
            return nil
        end

        local ok
        ok, config = pcall(chunk)

        if not ok then
            return nil
        end
    end

    if tbl_type(config) ~= "table" then
        return nil
    end

    return normalize_palette(config)
end

---Get the parsed custom palette associated with a buffer.
---@param bufnr integer
---@return table<string, string>|nil
local function get_config_palette(bufnr)
    local path = get_config_path(bufnr)
    if not path then
        return nil
    end

    local cached = config_palette_cache[path]
    if cached ~= nil then
        return cached
    end

    file.read_async(path, function(err, content)
        if err or tbl_type(content) ~= "string" then return end
        if config_palette_cache[path] ~= nil then return end
        config_palette_cache[path] = parse_config_colors(path, content) or {}
        shared.invalidate_loaded_buffers()
    end, { single = PARSER_TAG })

    -- read_async may invoke the callback immediately on a cache hit.
    return config_palette_cache[path]
end

---Resolve a Tailwind color class.
---@param _ witch-colors.ParserSpec
---@param match witch-colors.PatternMatch
---@param _line string
---@param bufnr integer
---@return witch-colors.SemanticColorMark|nil
function M.resolve(_, match, _, bufnr)
    local captures = match.captures
    local prefix = captures[1]
    local key = captures[2]

    --- @cast key string
    if prefix == "ring" and str_sub(key, 1, 7) == "offset-" then
        prefix = "ring-offset"
        key = str_sub(key, 8)
    end

    if not PREFIXES[prefix] then
        return nil
    end

    local palette = get_config_palette(bufnr)
    local color = palette and palette[key]

    if not color then
        local builtin = PALETTE[prefix]
        color = builtin and builtin[key]
    end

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
