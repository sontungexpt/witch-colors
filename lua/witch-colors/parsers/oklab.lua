--- Parses OKLab color functions.
---
--- Supported formats:
---   oklab(L a b)
---   oklab(L a b / A)  (L/a/b may be percentages)
---
--- API:
---   pattern: string
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.oklab'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_match = string.match

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

local match_modern_color_parts = shared.match_modern_color_parts
local parse_number = shared.parse_number
local parse_alpha = shared.parse_alpha

--- @module "witch-colors.util.convert.oklab"
local oklab_converter = lazy.require("witch-colors.util.convert.oklab")

---@class witch-colors.parsers.Oklab : witch-colors.Parser
local M = {
    pattern = "%f[%a][oO][kK][lL][aA][bB](%(%s*[%+%-%d%.][^()]*%))",
}

---Parse an OKLab color body.
---@param value string Body including parens: "(L a b / A)"
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local t1, t2, t3, t4 = match_modern_color_parts(body)
	if not t1 then return nil end

	local L, L_pct = parse_number(t1)
	local a, a_pct = parse_number(t2)
	local b, b_pct = parse_number(t3)
	if not L or not a or not b then return nil end

	local alpha, ok = parse_alpha(t4)
	if not ok then return nil end

	if L_pct then L = L / 100 end
	if L > 1 then L = L / 100 end -- treats e.g. 62 as 62%
	if a_pct then a = a * 0.4 / 100 end -- 100% = 0.4
	if b_pct then b = b * 0.4 / 100 end

	return oklab_converter.oklab_to_marked(L, a, b, alpha)
end

---Resolve a match.
function M.resolve(_, match)
	local color = M.parse_color(match.captures[1])
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
