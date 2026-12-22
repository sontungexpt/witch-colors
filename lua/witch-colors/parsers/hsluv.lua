--- Parses HSLuv color functions.
---
--- Supported formats:
---   hsluv(H S L)
---   hsluv(H S L / A)
---
--- API:
---   pattern: string
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.hsluv'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_match = string.match

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

local match_modern_color_parts = shared.match_modern_color_parts
local parse_number = shared.parse_number
local parse_alpha = shared.parse_alpha

--- @module "witch-colors.util.convert.hsluv"
local hsluv_converter = lazy.require("witch-colors.util.convert.hsluv")

---@class witch-colors.parsers.Hsluv : witch-colors.Parser
local M = {
    pattern = "%f[%a][hH][sS][lL][uU][vV](%(%s*[%+%-%d%.][^()]*%))",
}


---Parse an HSLuv color body.
---@param value string Body including parens: "(H S L / A)"
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local t1, t2, t3, t4 = match_modern_color_parts(body)
	if not t1 then return nil end

	local h = parse_number(t1)
	local s = parse_number(t2)
	local l = parse_number(t3)
	if not h or not s or not l then return nil end

	local alpha, ok = parse_alpha(t4)
	if not ok then return nil end

	return hsluv_converter.hsluv_to_marked(h, s, l, alpha)
end

---Resolve a match.
function M.resolve(_, match)
	local color = M.parse_color(match.captures[1])
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
