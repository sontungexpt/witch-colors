--- CIE Lab parser.
---
--- Supported formats:
---   lab(L a b / A)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local shared = require("witch-colors.parsers.shared")
local lab_to_marked = require("witch-colors.util.convert.lab").lab_to_marked

---@class witch-colors.Parser.Lab : witch-colors.Parser
local M = {}
M.pattern = { "[lL][aA][bB]%b()" }

---Parse a CIE Lab color string.
---@param value string
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^[lL][aA][bB]%((.+)%)$")
	if not body then return nil end

	local t = shared.split_params(body)
	if #t < 3 then return nil end

	local L, Lp = shared.parse_number_token(t[1])
	local a, ap = shared.parse_number_token(t[2])
	local b, bp = shared.parse_number_token(t[3])
	if not L or not a or not b then return nil end

	local alpha, ok = shared.parse_alpha(t[4])
	if not ok then return nil end

	local aa = ap and (a * 125 / 100) or a
	local bb = bp and (b * 125 / 100) or b
	return lab_to_marked(Lp and L or L, aa, bb, alpha)
end

---Resolve a Lab match.
function M.resolve(_, match)
	return shared.color_mark(M.parse_color(match.value), match)
end

return M
