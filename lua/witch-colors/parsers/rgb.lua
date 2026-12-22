--- Parses CSS rgb()/rgba() color functions.
---
--- Supported formats:
---   rgb(R, G, B), rgba(R, G, B, A)  (legacy comma syntax)
---   rgb(R G B / A), rgb(R% G% B% / A%) (modern space syntax)
---
--- API:
---   pattern: string
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.rgb'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_find = string.find
local str_match = string.match

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

local match_modern_color_parts = shared.match_modern_color_parts
local match_legacy_color_parts = shared.match_legacy_color_parts
local parse_number = shared.parse_number
local parse_alpha = shared.parse_alpha

--- @module "witch-colors.util.convert.rgb"
local rgb_converter = lazy.require("witch-colors.util.convert.rgb")

---@class witch-colors.parsers.Rgb : witch-colors.Parser
local M = {
    pattern = "%f[%a][rR][gG][bB][aA]?(%b())",
}

---Parse an RGB/RGBA color body.
---@param value string Body including parens
---@return witch-colors.Color|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.*)%)$")
	if not body then return nil end

	local legacy = str_find(body, ",", 1, true) ~= nil
	local match_components = legacy and match_legacy_color_parts or match_modern_color_parts
	local t1, t2, t3, t4 = match_components(body)
	if not t1 then return nil end

	local r, r_pct = parse_number(t1)
	local g, g_pct = parse_number(t2)
	local b, b_pct = parse_number(t3)
	if not r or not g or not b then return nil end
	if legacy and (g_pct ~= r_pct or b_pct ~= r_pct) then return nil end

	if r_pct then r = r * 255 / 100 end
	if g_pct then g = g * 255 / 100 end
	if b_pct then b = b * 255 / 100 end

	if not t4 then
		return rgb_converter.rgb_to_marked(r, g, b)
	end

	local a, ok = parse_alpha(t4) -- 0..1
	if not ok then return nil end
	return rgb_converter.rgba_to_marked(r, g, b, a * 255)
end

---Resolve an RGB/RGBA match.
function M.resolve(_, match)
	local color = M.parse_color(match.captures[1])
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
