--- Parses CIE LCH color functions.
---
--- Supported formats:
---   lch(L C H)
---   lch(L C H / A)  (C may be percentage)
---
--- API:
---   pattern: string
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.lch'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_match = string.match

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

local match_modern_color_parts = shared.match_modern_color_parts
local parse_number = shared.parse_number
local parse_alpha = shared.parse_alpha

--- @module "witch-colors.util.convert.lab"
local lch_converter = lazy.require("witch-colors.util.convert.lab")

---@class witch-colors.parsers.Lch : witch-colors.Parser
local M = {
    pattern = "%f[%a][lL][cC][hH](%(%s*[%+%-%d%.][^()]*%))",
}


---Parse a CIE LCH color body.
---@param value string Body including parens: "(L C H / A)"
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local t1, t2, t3, t4 = match_modern_color_parts(body)
	if not t1 then return nil end

	local L = parse_number(t1)
	local C, c_pct = parse_number(t2)
	local H = parse_number(t3)
	if not L or not C or not H then return nil end

	local alpha, ok = parse_alpha(t4)
	if not ok then return nil end

	local cc = c_pct and (C * 150 / 100) or C
	return lch_converter.lch_to_marked(L, cc, H, alpha)
end

---Resolve a match.
function M.resolve(_, match)
	local color = M.parse_color(match.captures[1])
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
