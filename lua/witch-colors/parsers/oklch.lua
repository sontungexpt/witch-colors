--- OKLCH parser.
---
--- Supported formats:
---   oklch(L C H / A)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local tonumber = tonumber
local shared = require("witch-colors.parsers.shared")
local oklch_to_marked = require("witch-colors.util.convert.oklab").oklch_to_marked

---@class witch-colors.Parser.Oklch : witch-colors.Parser
local M = {}
M.pattern = { "[oO][kK][lL][cC][hH]%b()" }

---Parse an OKLCH color string.
---@param value string
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^[oO][kK][lL][cC][hH]%((.+)%)$")
	if not body then return nil end

	local t = shared.split_params(body)
	if #t < 3 then return nil end

	local L, Lp = shared.parse_number_token(t[1])
	local C, Cp = shared.parse_number_token(t[2])
	local H = tonumber((t[3]:match("^([%+%-]?%d*%.?%d+)")))
	if not L or not C or not H then return nil end

	local l = Lp and (L / 100) or L
	if l > 1 then l = l / 100 end
	local c = Cp and (C * 0.4 / 100) or C

	local alpha, ok = shared.parse_alpha(t[4])
	if not ok then return nil end

	return oklch_to_marked(l, c, H, alpha)
end

---Resolve an OKLCH match.
function M.resolve(_, match)
	return shared.color_mark(M.parse_color(match.value), match)
end

return M
