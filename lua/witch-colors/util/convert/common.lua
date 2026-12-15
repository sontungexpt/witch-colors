---@version JIT

local floor = math.floor
local bit = bit or (pcall(require, "bit") and require("bit"))
local bor = bit and bit.bor
local lshift = bit and bit.lshift

local M = {}

---Clamp a number to [0, 1].
---@param x number
---@return number
local function clamp01(x)
	if x <= 0 then return 0 end
	if x >= 1 then return 1 end
	return x
end

---Convert a float channel [0,1] to byte [0,255].
---@param v number
---@return integer
local function byte01(v)
	v = floor(v * 255 + 0.5)
	if v <= 0 then return 0 end
	if v >= 255 then return 255 end
	return v
end

---Clamp a number to [0, 1].
---@param x number
---@return number
function M.clamp01(x)
	return clamp01(x)
end

---Convert sRGB channel (0..1) to linear RGB.
---@param c number
---@return number
function M.srgb_to_linear(c)
	if c <= 0.04045 then return c / 12.92 end
	return ((c + 0.055) / 1.055) ^ 2.4
end

---Convert linear RGB channel (0..1) to sRGB.
---@param c number
---@return number
function M.linear_to_srgb(c)
	if c <= 0.0031308 then return 12.92 * c end
	return 1.055 * (c ^ (1 / 2.4)) - 0.055
end

---Pack RGBA float channels (0..1) into marked RGB/ARGB integer.
---@param r number
---@param g number
---@param b number
---@param alpha? number
---@return integer
function M.to_rgb_marked(r, g, b, alpha)
	local R = byte01(r)
	local G = byte01(g)
	local B = byte01(b)
	local a = alpha == nil and 255 or floor(clamp01(alpha) * 255 + 0.5)
	if a < 0 then a = 0 elseif a > 255 then a = 255 end

	local rgb
	if bor and lshift then
		rgb = bor(lshift(R, 16), lshift(G, 8), B)
	else
		rgb = R * 0x10000 + G * 0x100 + B
	end

	if a == 255 then return rgb end
	return 0x100000000 + a * 0x1000000 + rgb
end

return M
