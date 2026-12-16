--- HSLuv parser.
---
--- Supported formats:
---   hsluv(H S% L% / A)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local shared = require("witch-colors.parsers.shared")
local hsluv_to_marked = require("witch-colors.util.convert.hsluv").hsluv_to_marked

---@class witch-colors.parsers.Hsluv : witch-colors.Parser
local M = {}
M.pattern = { "[hH][sS][lL][uU][vV]%b()" }

---Parse an HSLuv color string.
---@param value string
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^[hH][sS][lL][uU][vV]%((.+)%)$")
	if not body then return nil end

	local t = vim.split(body, "[%s/(),]+", { trimempty = true })
	if #t < 3 then return nil end

	local h = shared.parse_number(t[1])
	local s = shared.parse_number(t[2])
	local l = shared.parse_number(t[3])
	if not h or not s or not l then return nil end

	local alpha, ok = shared.parse_alpha(t[4])
	if not ok then return nil end

	return hsluv_to_marked(h, s, l, alpha)
end

---Resolve an HSLuv match.
function M.resolve(_, match)
	local color = M.parse_color(match.value)
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
