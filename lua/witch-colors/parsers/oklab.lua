--- OKLab parser.
---
--- Supported formats:
---   oklab(L a b / A)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local shared = require("witch-colors.parsers.shared")
local oklab_to_marked = require("witch-colors.util.convert.oklab").oklab_to_marked

---@class witch-colors.parsers.Oklab : witch-colors.Parser
local M = {}
M.pattern = { "%f[%a][oO][kK][lL][aA][bB](%(%s*[%+%-%d%.][^()]*%))" }

---Parse an OKLab color body.
---@param value string "(L a b / A)"
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local t = vim.split(body, "[%s/(),]+", { trimempty = true })
	if #t < 3 then return nil end

	local L, Lp = shared.parse_number(t[1])
	local a, ap = shared.parse_number(t[2])
	local b, bp = shared.parse_number(t[3])
	if not L or not a or not b then return nil end

	local l = Lp and (L / 100) or L
	if l > 1 then l = l / 100 end
	local aa = ap and (a * 0.4 / 100) or a
	local bb = bp and (b * 0.4 / 100) or b

	local alpha, ok = shared.parse_alpha(t[4])
	if not ok then return nil end

	return oklab_to_marked(l, aa, bb, alpha)
end

---Resolve an OKLab match.
function M.resolve(_, match)
	local body = match.captures[1]
	---@cast body string
	local color = M.parse_color(body)
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
