---@version JIT

local rgba01_to_marked = require("witch-colors.util.convert.common").rgba01_to_marked
local floor, min, max = math.floor, math.min, math.max

local M = {}

---Convert HWB to marked RGB/ARGB.
---@param h number Hue in degrees
---@param w number Whiteness in percent (0..100)
---@param b number Blackness in percent (0..100)
---@param alpha? number Alpha in 0..1 (nil = opaque)
---@return integer color Marked RGB/ARGB integer
function M.hwb_to_marked(h, w, b, alpha)
	h = ((h % 360) + 360) % 360
	w = max(0, min(100, w)) / 100
	b = max(0, min(100, b)) / 100

	local sum = w + b
	if sum > 1 then
		w = w / sum
		b = b / sum
	end

	local hh = h / 60
	local i = floor(hh) % 6
	local f = hh - floor(hh)
	local v, p, q, t = 1, 0, 1 - f, f
	local r1, g1, b1
	if i == 0 then r1, g1, b1 = v, t, p
	elseif i == 1 then r1, g1, b1 = q, v, p
	elseif i == 2 then r1, g1, b1 = p, v, t
	elseif i == 3 then r1, g1, b1 = p, q, v
	elseif i == 4 then r1, g1, b1 = t, p, v
	else r1, g1, b1 = v, p, q end

	local m = 1 - w - b
	return rgba01_to_marked(r1 * m + w, g1 * m + w, b1 * m + w, alpha)
end

return M
