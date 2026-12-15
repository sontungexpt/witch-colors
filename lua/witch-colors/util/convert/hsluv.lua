local common = require("witch-colors.util.convert.common")
local to_rgb_marked = common.to_rgb_marked
local linear_to_srgb = common.linear_to_srgb
local pi, cos, sin = math.pi, math.cos, math.sin

local M = {}

local m = {
	{ 3.240969941904521, -1.537383177570093, -0.498610760293 },
	{ -0.96924363628087, 1.87596750150772, 0.041555057407175 },
	{ 0.055630079696993, -0.20397695888897, 1.056971514242878 },
}
local kappa = 903.2962962
local epsilon = 0.0088564516

---Get RGB gamut bounds for lightness L.
---@param L number
---@return table[]
local function get_bounds(L)
	local result = {}
	local sub1 = ((L + 16) ^ 3) / 1560896
	local sub2 = sub1 > epsilon and sub1 or (L / kappa)
	for i = 1, 3 do
		local m1, m2, m3 = m[i][1], m[i][2], m[i][3]
		for t = 0, 1 do
			local top1 = (284517 * m1 - 94839 * m3) * sub2
			local top2 = (838422 * m3 + 769860 * m2 + 731718 * m1) * L * sub2 - 769860 * t * L
			local bottom = (632260 * m3 - 126452 * m2) * sub2 + 126452 * t
			result[#result + 1] = { slope = top1 / bottom, intercept = top2 / bottom }
		end
	end
	return result
end

---Maximum chroma for lightness/hue.
---@param L number
---@param h number
---@return number
local function max_chroma_for_lh(L, h)
	local hrad = h / 360 * pi * 2
	local min_len = 1e9
	local bounds = get_bounds(L)
	local sin_h = sin(hrad)
	local cos_h = cos(hrad)
	for i = 1, #bounds do
		local line = bounds[i]
		local len = line.intercept / (sin_h - line.slope * cos_h)
		if len >= 0 and len < min_len then min_len = len end
	end
	return min_len
end

---Convert HSLuv to LCHuv.
---@param L number
---@param S number
---@param H number
---@return number L
---@return number C
---@return number H
local function hsluv_to_lch(L, S, H)
	if L > 99.9999999 then return 100, 0, H end
	if L < 0.00000001 then return 0, 0, H end
	local max_c = max_chroma_for_lh(L, H)
	return L, max_c / 100 * S, H
end

---Convert LCHuv to Luv.
---@param L number
---@param C number
---@param H number
---@return number L
---@return number U
---@return number V
local function lch_to_luv(L, C, H)
	local hrad = H / 360 * 2 * pi
	return L, cos(hrad) * C, sin(hrad) * C
end

---Convert Luv to XYZ.
---@param L number
---@param U number
---@param V number
---@return number x
---@return number y
---@return number z
local function luv_to_xyz(L, U, V)
	if L == 0 then return 0, 0, 0 end
	local varU = U / (13 * L) + 0.19783000664283
	local varV = V / (13 * L) + 0.46831999493879
	local Y = (L + 16) / 116
	Y = (Y ^ 3 > epsilon) and (Y ^ 3) or (L / kappa)
	local X = -(9 * Y * varU) / ((varU - 4) * varV - varU * varV)
	local Z = (9 * Y - (15 * varV * Y) - (varV * X)) / (3 * varV)
	return X, Y, Z
end

---Convert XYZ to linear sRGB and apply gamma.
---@param x number
---@param y number
---@param z number
---@return number r
---@return number g
---@return number b
local function xyz_to_srgb(x, y, z)
	local r = x * m[1][1] + y * m[1][2] + z * m[1][3]
	local g = x * m[2][1] + y * m[2][2] + z * m[2][3]
	local b = x * m[3][1] + y * m[3][2] + z * m[3][3]
	return linear_to_srgb(r), linear_to_srgb(g), linear_to_srgb(b)
end

---Convert HSLuv to marked RGB.
---@param h number Hue (0..360)
---@param s number Saturation (0..100)
---@param l number Lightness (0..100)
---@param alpha? number Alpha in 0..1
---@return integer
function M.hsluv_to_marked(h, s, l, alpha)
	local L, C, H = hsluv_to_lch(l, s, h)
	local L2, U, V = lch_to_luv(L, C, H)
	local x, y, z = luv_to_xyz(L2, U, V)
	local r, g, b = xyz_to_srgb(x, y, z)
	return to_rgb_marked(r, g, b, alpha)
end

return M
