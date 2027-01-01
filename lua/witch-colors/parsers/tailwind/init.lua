--- Parses Tailwind CSS color utility classes.
---
--- Supported formats:
---   bg|text|border|...-<token>[-shade][/<alpha>] (e.g. bg-red-500, text-brand/50)
---
--- API:
---   pattern: string
---   resolve(parser, match, ctx) -> mark|nil
---   get_var(bufnr, name) -> string|nil
---
--- @module 'witch-colors.parsers.tailwind'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local lazy = require("witch-colors.util.lazy")

---@module "witch-colors.parsers.tailwind.core"
local core = lazy.require("witch-colors.parsers.tailwind.core")
---@module "witch-colors.parsers.tailwind.v3"
local v3 = lazy.require("witch-colors.parsers.tailwind.v3")
local v4 = require("witch-colors.parsers.tailwind.v4")

---@class witch-colors.parsers.Tailwind : witch-colors.Parser
local M = {
    -- The left frontier excludes identifier characters as well as `$` so the
    -- `bg-red-500` suffix of SCSS variables and CSS custom properties is not a match.
    pattern = "%f[%w_$%-]([%a]+)%-([%a][%w%-]*)%f[^%w%-]",
    resolve = function(_parser, match, ctx)
        local bufnr = ctx.bufnr
        local palette, version = v4.get_palette(bufnr)
        if version == "pending" then
            return nil
        end

        if version == "v4" then
            return core.resolve(palette, match, ctx)
        end

        return core.resolve(v3.get_palette(bufnr), match, ctx)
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
