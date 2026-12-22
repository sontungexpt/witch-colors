--- Parses CSS hsl()/hsla() color functions.
---
--- Supported formats:
---   hsl(H S L), hsla(H, S, L, A)
---   hsl(H S L / A), hue units: deg|grad|rad|turn, "none" (modern syntax)
---
--- API:
---   pattern: string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.hsl'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_match = string.match
local str_find = string.find
local str_lower = string.lower

local util = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

--- @module "witch-colors.parsers.hsl.shared"
local shared = lazy.require("witch-colors.parsers.hsl.shared")

local match_modern_color_parts = util.match_modern_color_parts
local match_legacy_color_parts = util.match_legacy_color_parts

local HSL_PATTERNS = { "%f[%a][hH][sS][lL][aA]?(%b())" }

---@class witch-colors.parsers.Hsl : witch-colors.Parser
local M = {}

M.pattern = HSL_PATTERNS

---Parse an HSL/HSLA color body.
---@param value string Color body captured from `hsl(...)`/`hsla(...)`, including parens
---@return witch-colors.Color|nil color Parsed color value, or nil when the body is invalid
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local legacy = str_find(body, ",", 1, true) ~= nil
	local t1, t2, t3, t4
	if legacy then
		t1, t2, t3, t4 = match_legacy_color_parts(body)
	else
		t1, t2, t3, t4 = match_modern_color_parts(body)
	end
	if not t1 then return nil end

	if legacy then
		-- `none` is not allowed in legacy comma syntax.
		if str_lower(t1) == "none" or str_lower(t2) == "none" or str_lower(t3) == "none" or (t4 and str_lower(t4) == "none") then
			return nil
		end
	end

	local h = shared.parse_hue_token(t1, true)
	local s = shared.parse_percentage_token(t2, true)
	local l = shared.parse_percentage_token(t3, true)
	if h == nil or s == nil or l == nil then return nil end

	local alpha
	if t4 then
		alpha = shared.parse_alpha_token(t4, true)
		if alpha == nil then return nil end
	end

	return shared.to_color(h % 360, s, l, alpha)
end

---Resolve an HSL/HSLA match.
function M.resolve(_, match)
	local body = match.captures[1]
	---@cast body string
	local color = M.parse_color(body)
	if color == nil then return nil end
	return {
		color = color,
		col_start = match.col_start,
		col_end = match.col_end,
	}
end

return M
