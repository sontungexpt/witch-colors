--- CIE LCH parser.
---
--- Supported formats:
---   lch(L C H / A)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local tonumber = tonumber
local shared = require("witch-colors.parsers.shared")
local lch_to_marked = require("witch-colors.util.convert.lab").lch_to_marked

---@class witch-colors.Parser.Lch : witch-colors.Parser
local M = {}
M.pattern = { "[lL][cC][hH]%b()" }

---Parse a CIE LCH color string.
---@param value string
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^[lL][cC][hH]%((.+)%)$")
	if not body then return nil end

	local t = shared.split_params(body)
	if #t < 3 then return nil end

	local L = shared.parse_number_token(t[1])
	local C, Cp = shared.parse_number_token(t[2])
	local H = tonumber((t[3]:match("^([%+%-]?%d*%.?%d+)")))
	if not L or not C or not H then return nil end

	local alpha, ok = shared.parse_alpha(t[4])
	if not ok then return nil end

	local cc = Cp and (C * 150 / 100) or C
	return lch_to_marked(L, cc, H, alpha)
end

---Resolve an LCH match.
function M.resolve(_, match)
	return shared.color_mark(M.parse_color(match.value), match)
end

return M
