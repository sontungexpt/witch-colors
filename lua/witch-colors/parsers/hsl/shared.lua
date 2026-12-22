--- Shared helpers for HSL parsers.
---
--- Supported formats:
---   HSL tokens: hue (deg/grad/rad/turn|none), percentage, alpha (number/%)
---
--- API:
---   hue_to_deg(value, unit)
---   parse_hue_token(token, allow_none)
---   parse_percentage_token(token, allow_none)
---   parse_alpha_token(token, allow_none)
---   clamp_percent(value), clamp_alpha(value), to_color(h,s,l,a)
---
--- @module 'witch-colors.parsers.hsl.shared'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local min, max = math.min, math.max
local str_match = string.match
local str_sub = string.sub
local str_lower = string.lower
local tonumber = tonumber
local HUGE = math.huge

local lazy = require("witch-colors.util.lazy")

--- @module "witch-colors.util.convert.hsl"
local hsl_convert = lazy.require("witch-colors.util.convert.hsl")

local M = {}

---Convert a hue value+unit to degrees.
---@param value number
---@param unit string lowercase unit (""/"deg"/"grad"/"rad"/"turn")
---@return number|nil degrees
function M.hue_to_deg(value, unit)
	if unit == "" or unit == "deg" then return value end
	if unit == "grad" then return value * 0.9 end
	if unit == "rad" then return value * (180 / math.pi) end
	if unit == "turn" then return value * 360 end
	return nil
end

---Clamp percentage to [0,100].
---@param value number
---@return number
function M.clamp_percent(value)
	return min(100, max(0, value))
end

---Clamp alpha to [0,1].
---@param value number
---@return number
function M.clamp_alpha(value)
	return min(1, max(0, value))
end

---Build marked HSL(A) color.
---@param h number
---@param s number
---@param l number
---@param alpha number|nil
---@return integer
function M.to_color(h, s, l, alpha)
	return hsl_convert.hsl_to_marked(h % 360, s, l, alpha)
end

---Parse a CSS number token and return value + unit suffix.
---Supports exponent notation (e.g. 1e2, 1.2e-3).
---@param token string
---@return number|nil value
---@return string|nil unit Lowercased unit suffix ("" when none)
function M.parse_number(token)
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

---Parse a hue token (deg/grad/rad/turn/number, optionally "none").
---@param token string
---@param allow_none boolean
---@return number|nil degrees
function M.parse_hue_token(token, allow_none)
	local lower = str_lower(token)
	if allow_none and lower == "none" then return 0 end

	local value, unit = M.parse_number(lower)
	if value == nil or unit == nil then return nil end
	return M.hue_to_deg(value, unit)
end

---Parse a percentage token (e.g. "50%"), optionally "none".
---@param token string
---@param allow_none boolean
---@return number|nil
function M.parse_percentage_token(token, allow_none)
	local lower = str_lower(token)
	if allow_none and lower == "none" then return 0 end

	local value, unit = M.parse_number(lower)
	if value == nil or unit ~= "%" then return nil end
	return M.clamp_percent(value)
end

---Parse an alpha token (number or percent), optionally "none".
---@param token string
---@param allow_none boolean
---@return number|nil
function M.parse_alpha_token(token, allow_none)
	local lower = str_lower(token)
	if allow_none and lower == "none" then return 1 end

	local value, unit = M.parse_number(lower)
	if value == nil or unit == nil then return nil end
	if unit == "%" then
		value = value / 100
	elseif unit ~= "" then
		return nil
	end
	return M.clamp_alpha(value)
end

return M
