--- Sass/Less mix() color parser.
---
--- Supported formats:
---   mix(#fff, #000, 50%)
---   mix(red, blue)
---   mix(rgb(255, 0, 0), #000, 25%)
---
--- Notes:
--- - Weight is % of the first color (default 50%), given as the third argument.
--- - Color functions are dispatched by name; nested mix() is supported.
--- - Alpha is blended linearly (Sass also adjusts RGB weights by alpha).
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_byte = string.byte
local str_sub = string.sub
local str_match = string.match
local str_lower = string.lower
local floor = math.floor
local type = type
local trim = vim.trim

local shared = require("witch-colors.parsers.shared")

--- @module "witch-colors.util.convert.rgb"
local rgb_converter = shared.lazy_require("witch-colors.util.convert.rgb")

local hex = require("witch-colors.parsers.hex")
local named = require("witch-colors.parsers.css-named")
local rgb = require("witch-colors.parsers.rgb")
local hsl = require("witch-colors.parsers.hsl")

---@class witch-colors.parsers.Mix : witch-colors.Parser
local M = {}

M.pattern = { "%f[%a][mM][iI][xX](%b())" }

-- Function name (lowercase) -> parser that understands its "(...)" body.
local BY_NAME = {
	rgb = rgb,
	rgba = rgb,
	hsl = hsl,
	hsla = hsl,
	hwb = require("witch-colors.parsers.hwb"),
	lab = require("witch-colors.parsers.lab"),
	lch = require("witch-colors.parsers.lch"),
	oklab = require("witch-colors.parsers.oklab"),
	oklch = require("witch-colors.parsers.oklch"),
	hsluv = require("witch-colors.parsers.hsluv"),
	mix = M,
}

local RGBA_OUT = { 0, 0, 0, 255 }

---Split arguments on top-level commas.
---@param body string Text inside `mix(...)`, without the outer parens
---@return string[]|nil args Trimmed arguments, or nil when parens are unbalanced
local function split_args(body)
	local args, n, depth, start = {}, 0, 0, 1

	for i = 1, #body do
		local b = str_byte(body, i)
		if b == 40 then -- (
			depth = depth + 1
		elseif b == 41 then -- )
			depth = depth - 1
			if depth < 0 then return nil end
		elseif b == 44 and depth == 0 then -- ,
			n = n + 1
			args[n] = trim(str_sub(body, start, i - 1))
			start = i + 1
		end
	end

	if depth ~= 0 then return nil end

	args[n + 1] = trim(str_sub(body, start))
	return args
end

---Parse one trimmed color argument to RGBA.
---@param value string Hex, named, or function form like `rgb(...)`
---@return integer? r, integer? g, integer? b, integer? a
local function parse_color_rgba(value)
	local color
	local name, body = str_match(value, "^(%a+)%s*(%b())$")

	if name then
		local parser = BY_NAME[str_lower(name)]
		color = parser and parser.parse_color(body)
	elseif value ~= "" then
		color = hex.parse_color(value) or named.parse_color(value)
	end

	local t = type(color)
	local rgba
	if t == "number" then
		rgba = rgb_converter.marked_to_rgba(color, RGBA_OUT)
	elseif t == "string" then
		rgba = rgb_converter.hex_to_rgba(color, RGBA_OUT)
	end

	if rgba then
		return rgba[1], rgba[2], rgba[3], rgba[4]
	end
end

---Parse the weight argument (default 50), clamped to [0, 100].
---@param value string|nil
---@return number|nil
local function parse_weight(value)
	if value == nil or value == "" then return 50 end

	local n = shared.parse_number(value)
	if not n then return nil end

	return n < 0 and 0 or n > 100 and 100 or n
end

---Parse a mix() body.
---@param value string Body including parens: "(color1, color2, weight?)"
---@return integer|nil color
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then return nil end

	local args = split_args(body)
	if not args or #args < 2 or #args > 3 then return nil end

	local r1, g1, b1, a1 = parse_color_rgba(args[1])
	if not r1 then return nil end
	-- r1..a1 are copied out before RGBA_OUT is reused here.
	local r2, g2, b2, a2 = parse_color_rgba(args[2])
	if not r2 then return nil end

	local weight = parse_weight(args[3])
	if not weight then return nil end

	local p = weight / 100
	local q = 1 - p

	return rgb_converter.rgba_to_marked(
		floor(r1 * p + r2 * q + 0.5),
		floor(g1 * p + g2 * q + 0.5),
		floor(b1 * p + b2 * q + 0.5),
		floor((a1 or 255) * p + (a2 or 255) * q + 0.5)
	)
end

---Resolve a match.
function M.resolve(_, match)
	local color = M.parse_color(match.captures[1])
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
