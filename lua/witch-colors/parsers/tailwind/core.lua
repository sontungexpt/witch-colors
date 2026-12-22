--- Shared Tailwind class resolution and palette utilities.
---
--- Supported formats:
---   Utility classes: <utility>-<color>[-shade][/<alpha>] (e.g. bg-red-500, text-sky-300/80)
---
--- API:
---   project_root(dir)
---   create_buffer_scan(recheck_ns)
---   new_palette(), reset(palette,prefix), merge(dst,src)
---   resolve(palette, match, line) -> mark|nil
---
--- @module 'witch-colors.parsers.tailwind.core'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local vim = vim
local api, uv, fs = vim.api, vim.uv or vim.loop, vim.fs

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")
local BYTE = shared.BYTE

---@module "witch-colors.parsers.tailwind.palette"
local PALETTE = lazy.require("witch-colors.parsers.tailwind.palette")

local M = {}

local ROOT_MARKERS = {
    "pnpm-workspace.yaml", "pnpm-workspace.yml", "lerna.json", "nx.json", "turbo.json", ".git",
}

---Find project root for a directory (workspace markers, then package.json).
---@param dir string Starting directory path
---@return string|nil root Project root directory, or nil if not found
function M.project_root(dir)
    dir = fs.normalize(dir)
    return fs.root(dir, ROOT_MARKERS) or fs.root(dir, "package.json")
end

---@class witch-colors.parsers.Tailwind.BufferScanState
---@field tick integer Buffer changedtick at scan time.
---@field name string Buffer name at scan time.
---@field at integer Scan timestamp (uv.hrtime) for TTL recheck.

---Create a per-buffer scan cache: valid when tick+name unchanged and TTL not expired.
---@generic T : witch-colors.parsers.Tailwind.BufferScanState
---@param recheck_ns integer Minimum nanoseconds before a cached scan is revalidated
---@return fun(bufnr: integer, build: fun(bufnr: integer, prev: T|nil): T, force?: boolean): T scan Cached per-buffer scan function
function M.create_buffer_scan(recheck_ns)
    return shared.create_buffer_scan(function(scan, bufnr)
        return scan.tick == api.nvim_buf_get_changedtick(bufnr)
            and scan.name == api.nvim_buf_get_name(bufnr)
            and uv.hrtime() - scan.at < recheck_ns
    end)
end


---@type table<string, string>
local utility_keys = {
    bg = "backgroundColor",
    text = "textColor",
    border = "borderColor",
    divide = "divideColor",
    placeholder = "placeholderColor",
    decoration = "textDecorationColor",
    outline = "outlineColor",
    accent = "accentColor",
    caret = "caretColor",
    shadow = "boxShadowColor",
    ring = "ringColor",
    ["ring-offset"] = "ringOffsetColor",
    fill = "fill",
    stroke = "stroke",
    from = "gradientColorStops",
    via = "gradientColorStops",
    to = "gradientColorStops",
}
M.utility_keys = utility_keys

---@alias witch-colors.parsers.Tailwind.Color string|integer

---@class(private) witch-colors.parsers.Tailwind.Palette
---@field colors table<string, string|integer|false> Flat color tokens (key -> color). `false` means explicitly removed/reset.
---@field utilities table<string, table<string, string|integer>> Per-utility overrides (e.g. text/bg) keyed by color key.
---@field reset_prefixes table<string, true> Prefixes whose builtin/local keys are reset.
---@field replaced_utilities table<string, true> Utilities whose builtin map is fully replaced by local values.

---@return witch-colors.parsers.Tailwind.Palette palette New empty mutable palette
function M.new_palette()
    return { colors = {}, utilities = {}, reset_prefixes = {}, replaced_utilities = {} }
end

---Shared empty palette (read-only; never mutate).
M.EMPTY_PALETTE = M.new_palette()

---Reset local colors under a prefix and mark builtin fallbacks as suppressed.
---@param palette witch-colors.parsers.Tailwind.Palette Palette to mutate
---@param prefix string Color key prefix to reset (empty string resets the whole palette)
function M.reset(palette, prefix)
    palette.reset_prefixes[prefix] = true
    for key in pairs(palette.colors) do
        if vim.startswith(key, prefix) then palette.colors[key] = nil end
    end
end

---Check whether a color key is shadowed by any reset prefix.
---@param palette witch-colors.parsers.Tailwind.Palette Palette to check
---@param key string Full color key (e.g. "red-500")
---@return boolean shadowed True if key is covered by a reset prefix
local function is_reset(palette, key)
    local resets = palette.reset_prefixes
    for prefix in pairs(resets) do
        if vim.startswith(key, prefix) then
            return true
        end
    end
    return false
end
M.is_reset = is_reset

---Merge src over dst (resets first, then colors/utilities). Later sources win.
---@param dst witch-colors.parsers.Tailwind.Palette Destination palette (mutated)
---@param src witch-colors.parsers.Tailwind.Palette Source palette to merge in
function M.merge(dst, src)
    for prefix in pairs(src.reset_prefixes) do M.reset(dst, prefix) end
    for utility in pairs(src.replaced_utilities) do
        dst.replaced_utilities[utility] = true
        dst.utilities[utility] = {}
    end
    for key, value in pairs(src.colors) do dst.colors[key] = value end
    for utility, colors in pairs(src.utilities) do
        local target = dst.utilities[utility]
        if not target then target = {}; dst.utilities[utility] = target end
        for key, value in pairs(colors) do target[key] = value end
    end
end

---Lookup utility color with precedence: local utility > replaced builtin > local color > builtin.
---@param palette witch-colors.parsers.Tailwind.Palette Composed palette to query
---@param utility string Utility name (e.g. "bg", "text")
---@param key string Color key (e.g. "red-500")
---@return witch-colors.parsers.Tailwind.Color|false|nil color Resolved color, false/nil when unavailable
local function lookup(palette, utility, key)
    local own = palette.utilities[utility]
    local color = own and own[key]
    if color ~= nil then return color end

    if palette.replaced_utilities[utility] then return nil end

    color = palette.colors[key]
    if color ~= nil then return color end

    if not is_reset(palette, key) then
        return PALETTE[key]
    end
end

---Resolve a parsed utility match to a color mark (nil when not a valid Tailwind color token).
---@param palette witch-colors.parsers.Tailwind.Palette Composed palette to resolve against
---@param match witch-colors.PatternMatch Pattern match containing utility/color captures
---@param line string Full source line (used for defensive prefix checks)
---@return witch-colors.SemanticColorMark|nil mark Color mark with range, or nil if unresolved
function M.resolve(palette, match, line)
    -- Keep this guard as a defensive check for callers using custom patterns.
    -- match.col_start is zero-based, so this reads the byte immediately before it.
    local previous = line and match.col_start and line:byte(match.col_start)
    if previous == BYTE.DOLLAR or previous == BYTE.HYPHEN or previous == BYTE.UNDERSCORE then
        return nil
    end

    local captures = match.captures
    local utility, key = captures[1], captures[2]
    if not utility or not key then
        return nil
    end

    if utility == "ring" and key:sub(1, 7) == "offset-" then
        utility, key = "ring-offset", key:sub(8)
    end
    if not utility_keys[utility] then
        return nil
    end

    local color = lookup(palette, utility, key)
    if color == nil and utility == "border" then
        color = lookup(palette, utility, key:gsub("^[xyselrtb]%-", ""))
    end
    if not color then
        return nil
    end

    return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
