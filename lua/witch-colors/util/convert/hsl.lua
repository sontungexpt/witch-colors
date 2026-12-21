---@version JIT

local M = {}

local floor = math.floor
local bit = bit or require("bit")
local bor, lshift = bit.bor, bit.lshift

---Clamp a number to [0, 1].
---@param x number Input value to clamp
---@return number clamped Value clamped to [0,1]
local function clamp01(x)
	if x <= 0 then return 0 end
	if x >= 1 then return 1 end
	return x
end

---Clamp/round a number to byte [0,255].
---@param v number Input channel value
---@return integer byte Clamped/rounded byte [0,255]
local function clamp_byte(v)
	v = floor(v + 0.5)
	if v <= 0 then return 0 end
	if v >= 255 then return 255 end
	return v
end

---Pack RGBA bytes into marked RGB/ARGB integer.
---@param r integer Red byte [0,255]
---@param g integer Green byte [0,255]
---@param b integer Blue byte [0,255]
---@param a integer Alpha byte [0,255]
---@return integer color Marked RGB/ARGB integer
local function pack_marked(r, g, b, a)
	local rgb = (bor and lshift) and bor(lshift(r, 16), lshift(g, 8), b) or (r * 0x10000 + g * 0x100 + b)
	if a == 255 then return rgb end
	return 0x100000000 + a * 0x1000000 + rgb
end

---Convert one hue sector to RGB channel value in [0,1].
---@param p number Lower lightness component
---@param q number Upper lightness component
---@param t number Hue sector offset
---@return number channel RGB channel value in [0,1]
local function hue_to_channel(p, q, t)
	if t < 0 then t = t + 1 elseif t > 1 then t = t - 1 end
	if t < 1 / 6 then return p + (q - p) * 6 * t end
	if t < 1 / 2 then return q end
	if t < 2 / 3 then return p + (q - p) * (2 / 3 - t) * 6 end
	return p
end

---Convert HSL(A) to RGBA bytes.
---@param h number Hue in degrees
---@param s number Saturation percent (0..100)
---@param l number Lightness percent (0..100)
---@param alpha? number Alpha in 0..1 (nil = opaque)
---@return integer r Red byte [0,255]
---@return integer g Green byte [0,255]
---@return integer b Blue byte [0,255]
---@return integer a Alpha byte [0,255]
local function hsl_to_bytes(h, s, l, alpha)
	h = (h % 360) / 360
	s = s / 100
	l = l / 100

	local r, g, b
	if s == 0 then
		r, g, b = l, l, l
	else
		local q = l < 0.5 and (l * (1 + s)) or (l + s - l * s)
		local p = 2 * l - q
		r = hue_to_channel(p, q, h + 1 / 3)
		g = hue_to_channel(p, q, h)
		b = hue_to_channel(p, q, h - 1 / 3)
	end

	local a = alpha == nil and 255 or clamp_byte(clamp01(alpha) * 255)
	return clamp_byte(r * 255), clamp_byte(g * 255), clamp_byte(b * 255), a
end

---Convert HSL(A) to marked RGB/ARGB integer.
---@param h number Hue in degrees
---@param s number Saturation percent (0..100)
---@param l number Lightness percent (0..100)
---@param alpha? number Alpha in 0..1 (nil = opaque)
---@return integer color Marked RGB/ARGB integer
function M.hsl_to_marked(h, s, l, alpha)
	return pack_marked(hsl_to_bytes(h, s, l, alpha))
end

return M
