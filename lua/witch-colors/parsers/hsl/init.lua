--- HSL/HSLA parser.
---
--- Supported formats:
---   hsl(120 100% 50%)
---   hsla(120, 100%, 50%, 0.5)
---   hsl(0.5turn 80% 50% / 50%)
---   hsl(none 50% 50%)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local str_find = string.find
local str_sub = string.sub
local str_lower = string.lower
local tonumber = tonumber
local HUGE = math.huge

local util = require("witch-colors.parsers.shared")
local shared = require("witch-colors.parsers.hsl.shared")

local match_modern_color_parts = util.match_modern_color_parts
local match_legacy_color_parts = util.match_legacy_color_parts

local HSL_PATTERNS = { "%f[%a][hH][sS][lL][aA]?(%b())" }

---@class witch-colors.parsers.Hsl : witch-colors.Parser
local M = {}

---Parse a CSS number token and return value + unit suffix.
---@param token string
---@return number|nil value
---@return string|nil unit
local function parse_number(token)
	local number = str_match(token, "^[+-]?%d*%.?%d+[eE][+-]?%d+")
		or str_match(token, "^[+-]?%d+%.?%d*[eE][+-]?%d+")
		or str_match(token, "^[+-]?%d*%.?%d+")
		or str_match(token, "^[+-]?%d+%.?%d*")
	if not number then return nil, nil end

	local value = tonumber(number)
	if value == nil or value ~= value or value == HUGE or value == -HUGE then
		return nil, nil
	end
	return value, str_lower(str_sub(token, #number + 1))
end

---Parse hue component (deg/grad/rad/turn/number/none).
---@param token string
---@return number|nil degrees
local function parse_hue(token)
	local lower = str_lower(token)
	if lower == "none" then return 0 end

	local value, unit = parse_number(lower)
	if value == nil or unit == nil then return nil end
	return shared.hue_to_deg(value, unit)
end

---Parse percentage component clamped to [0,100].
---@param token string
---@return number|nil
local function parse_percentage(token)
	local lower = str_lower(token)
	if lower == "none" then return 0 end
	local value, unit = parse_number(lower)
	if value == nil or unit ~= "%" then return nil end
	return shared.clamp_percent(value)
end

---Parse alpha component (number or percent) clamped to [0,1].
---@param token string
---@return number|nil
local function parse_alpha(token)
	local lower = str_lower(token)
	if lower == "none" then return 1 end
	local value, unit = parse_number(lower)
	if value == nil or unit == nil then return nil end
	if unit == "%" then value = value / 100
	elseif unit ~= "" then return nil end
	return shared.clamp_alpha(value)
end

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

	local h = parse_hue(t1)
	local s = parse_percentage(t2)
	local l = parse_percentage(t3)
	if h == nil or s == nil or l == nil then return nil end

	local alpha
	if t4 then
		alpha = parse_alpha(t4)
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
