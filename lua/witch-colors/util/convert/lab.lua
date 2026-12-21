---@version JIT

local common = require("witch-colors.util.convert.common")
local rgba01_to_marked = common.rgba01_to_marked
local linear_to_srgb = common.linear_to_srgb
local cos, sin, pi = math.cos, math.sin, math.pi

local M = {}

---CIE Lab inverse transfer function.
---@param t number Normalized Lab component
---@return number value Linearized component value
local function finv(t)
	local t3 = t * t * t
	if t3 > 0.008856451679035631 then return t3 end
	return (116 * t - 16) / 903.2962962962963
end

local D50_X = 0.3457 / 0.3585
local D50_Z = (1 - 0.3457 - 0.3585) / 0.3585

---Convert CIE Lab (D50) to XYZ (D50).
---@param L number Lightness (0..100)
---@param a number Lab a axis
---@param b number Lab b axis
---@return number x X channel (D50)
---@return number y Y channel (D50)
---@return number z Z channel (D50)
local function lab_to_xyz(L, a, b)
	local fy = (L + 16) / 116
	local fx = fy + a / 500
	local fz = fy - b / 200
	return D50_X * finv(fx), finv(fy), D50_Z * finv(fz)
end

---Adapt XYZ from D50 to D65.
---@param x number X channel (D50)
---@param y number Y channel (D50)
---@param z number Z channel (D50)
---@return number x X channel (D65)
---@return number y Y channel (D65)
---@return number z Z channel (D65)
local function d50_to_d65(x, y, z)
	return
		0.9554734527042182 * x - 0.023098536874261423 * y + 0.06325930866102173 * z,
		-0.028369706963208136 * x + 1.0099954580058226 * y + 0.021041398966943008 * z,
		0.012314001688319899 * x - 0.020507696433477912 * y + 1.3303659366080753 * z
end

---Convert XYZ (D65) to linear sRGB.
---@param x number X channel (D65)
---@param y number Y channel (D65)
---@param z number Z channel (D65)
---@return number r Linear red channel
---@return number g Linear green channel
---@return number b Linear blue channel
local function xyz_d65_to_linear_rgb(x, y, z)
	return
		3.2404542 * x - 1.5371385 * y - 0.4985314 * z,
		-0.9692660 * x + 1.8760108 * y + 0.0415560 * z,
		0.0556434 * x - 0.2040259 * y + 1.0572252 * z
end

---Convert CIE Lab to marked RGB/ARGB.
---@param L number Lightness (0..100)
---@param a number Lab a axis
---@param b number Lab b axis
---@param alpha? number Alpha in 0..1 (nil = opaque)
---@return integer color Marked RGB/ARGB integer
function M.lab_to_marked(L, a, b, alpha)
	local x, y, z = lab_to_xyz(L, a, b)
	x, y, z = d50_to_d65(x, y, z)
	local r, g, bl = xyz_d65_to_linear_rgb(x, y, z)
	return rgba01_to_marked(linear_to_srgb(r), linear_to_srgb(g), linear_to_srgb(bl), alpha)
end

---Convert CIE LCH to marked RGB/ARGB.
---@param L number Lightness (0..100)
---@param C number Chroma
---@param h number Hue in degrees
---@param alpha? number Alpha in 0..1 (nil = opaque)
---@return integer color Marked RGB/ARGB integer
function M.lch_to_marked(L, C, h, alpha)
	local hr = h * pi / 180
	return M.lab_to_marked(L, C * cos(hr), C * sin(hr), alpha)
end

return M
