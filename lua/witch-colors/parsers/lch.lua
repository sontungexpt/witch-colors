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
local shared = require("witch-colors.parsers.shared")
local lch_to_marked = require("witch-colors.util.convert.lab").lch_to_marked

---@class witch-colors.parsers.Lch : witch-colors.Parser
local M = {}
M.pattern = { "%f[%a][lL][cC][hH](%(%s*[%+%-%d%.][^()]*%))" }

---Parse a CIE LCH color body.
---@param value string "(L C H / A)"
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local t = vim.split(body, "[%s/(),]+", { trimempty = true })
	if #t < 3 then return nil end

	local L = shared.parse_number(t[1])
	local C, Cp = shared.parse_number(t[2])
	local H = shared.parse_number(t[3])
	if not L or not C or not H then return nil end

	local alpha, ok = shared.parse_alpha(t[4])
	if not ok then return nil end

	local cc = Cp and (C * 150 / 100) or C
	return lch_to_marked(L, cc, H, alpha)
end

---Resolve an LCH match.
function M.resolve(_, match)
	local body = match.captures[1]
	---@cast body string
	local color = M.parse_color(body)
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
