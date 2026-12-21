--- Tailwind color class parser.
--- The v3 JSON and v4 CSS backends are isolated under parsers.tailwind.*.

local shared = require("witch-colors.parsers.shared")
local lazy_require = shared.lazy_require

---@module "witch-colors.parsers.tailwind.core"
local core = lazy_require("witch-colors.parsers.tailwind.core")
---@module "witch-colors.parsers.tailwind.v3"
local v3 = lazy_require("witch-colors.parsers.tailwind.v3")

local v4 = require("witch-colors.parsers.tailwind.v4")

---@class witch-colors.parsers.Tailwind : witch-colors.Parser
local M = {
    -- The left frontier excludes identifier characters as well as `$` so the
    -- `bg-red-500` suffix of SCSS variables and CSS custom properties is not a match.
    pattern = "%f[%w_$%-]([%a]+)%-([%a][%w%-]*)%f[^%w%-]",
    resolve = function(_parser, match, line, bufnr)
        local palette, version = v4.get_palette(bufnr)
        if version == "pending" then
            return nil
        end

        if version == "v4" then
            return core.resolve(palette, match, line)
        end

        return core.resolve(v3.get_palette(bufnr), match, line)
    end,

}

---Expose Tailwind v4 --color-* variables to the CSS variable parser.
---@param bufnr integer Buffer handle
---@param name string CSS variable name (e.g. "--color-brand")
---@return string|nil value Raw color value, or nil when not resolved
function M.get_var(bufnr, name)
    return v4.get_var(bufnr, name)
end

return M
