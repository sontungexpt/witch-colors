---@version JIT

local common = require("witch-colors.util.convert.common")
local rgba01_to_marked = common.rgba01_to_marked
local linear_to_srgb = common.linear_to_srgb
local cos, sin, pi = math.cos, math.sin, math.pi

local M = {}

---Convert OKLab to linear sRGB.
---@param L number Lightness (0..1)
---@param a number OKLab a axis
---@param b number OKLab b axis
---@return number r Linear red channel
---@return number g Linear green channel
---@return number bl Linear blue channel
local function oklab_to_linear_rgb(L, a, b)
	local l_ = L + 0.3963377774 * a + 0.2158037573 * b
	local m_ = L - 0.1055613458 * a - 0.0638541728 * b
	local s_ = L - 0.0894841775 * a - 1.2914855480 * b
	local l = l_ * l_ * l_
	local m = m_ * m_ * m_
	local s = s_ * s_ * s_
	return
		(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
		(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
		(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
end

---Convert OKLab to marked RGB/ARGB.
---@param L number Lightness (0..1)
---@param a number OKLab a axis
---@param b number OKLab b axis
---@param alpha? number Alpha in 0..1 (nil = opaque)
---@return integer color Marked RGB/ARGB integer
function M.oklab_to_marked(L, a, b, alpha)
	local lr, lg, lb = oklab_to_linear_rgb(L, a, b)
	return rgba01_to_marked(linear_to_srgb(lr), linear_to_srgb(lg), linear_to_srgb(lb), alpha)
end

---Convert OKLCH to marked RGB/ARGB.
---@param L number Lightness (0..1)
---@param C number Chroma
---@param h number Hue in degrees
---@param alpha? number Alpha in 0..1 (nil = opaque)
---@return integer color Marked RGB/ARGB integer
function M.oklch_to_marked(L, C, h, alpha)
	local hr = h * pi / 180
	return M.oklab_to_marked(L, C * cos(hr), C * sin(hr), alpha)
end

return M
