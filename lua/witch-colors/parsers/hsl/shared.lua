--- Shared helpers for HSL parsers (hue/unit conversion, clamping, color build).

local min, max = math.min, math.max
local hsl_to_marked = require("witch-colors.util.convert.hsl").hsl_to_marked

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
	return hsl_to_marked(h % 360, s, l, alpha)
end

return M
