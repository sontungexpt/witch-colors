--- Parses CIE Lab color functions.
---
--- Supported formats:
---   lab(L a b)
---   lab(L a b / A)  (a/b may be percentages)
---
--- API:
---   pattern: string
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.lab'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_match = string.match

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

local match_modern_color_parts = shared.match_modern_color_parts
local parse_number = shared.parse_number
local parse_alpha = shared.parse_alpha

--- @module "witch-colors.util.convert.lab"
local lab_converter = lazy.require("witch-colors.util.convert.lab")

---@class witch-colors.parsers.Lab : witch-colors.Parser
local M = {
    pattern = "%f[%a][lL][aA][bB](%(%s*[%+%-%d%.][^()]*%))",
}

---Parse a CIE Lab color body.
---@param value string Body including parens: "(L a b / A)"
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local t1, t2, t3, t4 = match_modern_color_parts(body)
	if not t1 then return nil end

	local L = parse_number(t1)
	local a, a_pct = parse_number(t2)
	local b, b_pct = parse_number(t3)
	if not L or not a or not b then return nil end

	local alpha, ok = parse_alpha(t4)
	if not ok then return nil end

	local aa = a_pct and (a * 125 / 100) or a
	local bb = b_pct and (b * 125 / 100) or b
	return lab_converter.lab_to_marked(L, aa, bb, alpha)
end

---Resolve a match.
function M.resolve(_, match)
	local color = M.parse_color(match.captures[1])
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
