--- Parses OKLCH color functions.
---
--- Supported formats:
---   oklch(L C H)
---   oklch(L C H / A)  (L/C may be percentages)
---
--- API:
---   pattern: string
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.oklch'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_match = string.match

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

local match_modern_color_parts = shared.match_modern_color_parts
local parse_number = shared.parse_number
local parse_alpha = shared.parse_alpha

--- @module "witch-colors.util.convert.oklab"
local oklch_converter = lazy.require("witch-colors.util.convert.oklab")

---@class witch-colors.parsers.Oklch : witch-colors.Parser
local M = {
    pattern = "%f[%a][oO][kK][lL][cC][hH](%(%s*[%+%-%d%.][^()]*%))",
}

---Parse an OKLCH color body.
---@param value string Body including parens: "(L C H / A)"
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local t1, t2, t3, t4 = match_modern_color_parts(body)
	if not t1 then return nil end

	local L, L_pct = parse_number(t1)
	local C, C_pct = parse_number(t2)
	local H = parse_number(t3)
	if not L or not C or not H then return nil end

	local alpha, ok = parse_alpha(t4)
	if not ok then return nil end

	local l = L_pct and (L / 100) or L
	if l > 1 then l = l / 100 end
	local c = C_pct and (C * 0.4 / 100) or C

	return oklch_converter.oklch_to_marked(l, c, H, alpha)
end

---Resolve a match.
function M.resolve(_, match)
	local color = M.parse_color(match.captures[1])
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
