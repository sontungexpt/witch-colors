--- Sass/Less mix() color parser.
---
--- Supported formats:
---   mix(#fff, #000, 50%)
---   mix(red, blue)
---   mix(rgb(255, 0, 0), #000, 25%)
---
--- Notes:
--- - Sass/Less style blend: weight is % of the first color (default 50%).
--- - Supports nested color functions and named/hex/rgb/hsl/etc. via built-in parsers.
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil
---   parse_color(value) -> color|nil

local str_byte = string.byte
local str_sub = string.sub
local str_match = string.match
local floor = math.floor
local type = type
local trim = vim.trim

local shared = require("witch-colors.parsers.shared")
local rgb_conv = require("witch-colors.util.convert.rgb")

---@class witch-colors.parsers.Mix : witch-colors.Parser
local M = {}

M.pattern = { "%f[%a][mM][iI][xX](%b())" }

local COLOR_PARSERS = {
	require("witch-colors.parsers.hex"),
	require("witch-colors.parsers.rgb"),
	require("witch-colors.parsers.hsl"),
	require("witch-colors.parsers.hwb"),
	require("witch-colors.parsers.lab"),
	require("witch-colors.parsers.lch"),
	require("witch-colors.parsers.oklab"),
	require("witch-colors.parsers.oklch"),
	require("witch-colors.parsers.hsluv"),
	require("witch-colors.parsers.css-named"),
}

local RGBA_OUT = { 0, 0, 0, 255 }

---Split top-level mix() arguments by commas (ignores commas inside nested parens).
---Example: "rgb(255, 0, 0) 30%, #00f 70%" -> { "rgb(255, 0, 0) 30%", "#00f 70%" }
---@param body string
---@return string[]|nil args Nil when parentheses are unbalanced
local function split_args(body)
	local args = {}
	local n = 0
	local depth = 0
	local start = 1

	for i = 1, #body do
		local b = str_byte(body, i)
		if b == 40 then -- (
			depth = depth + 1
		elseif b == 41 then -- )
			depth = depth - 1
			if depth < 0 then
				return nil
			end
		elseif b == 44 and depth == 0 then -- ,
			n = n + 1
			args[n] = trim(str_sub(body, start, i - 1))
			start = i + 1
		end
	end

	if depth ~= 0 then
		return nil
	end

	n = n + 1
	args[n] = trim(str_sub(body, start))
	return args
end

---Parse any supported color value to RGBA.
---@param value string
---@return integer? r
---@return integer? g
---@return integer? b
---@return integer? a
local function parse_color_rgba(value)
	if type(value) ~= "string" then
		return nil
	end

	value = trim(value)
	if value == "" then
		return nil
	end

	-- Function-style parsers expect "(...)"; others (e.g. hex) use the full token.
	local body = str_match(value, "%b()")

	for i = 1, #COLOR_PARSERS do
		local parser = COLOR_PARSERS[i]
		local color

		local parse_color = parser.parse_color
		if parse_color then
			color = parse_color(body or value)
		else
			-- css-named exposes parse(), not parse_color(): accept only a whole-token match.
			local parse = parser.parse
			if parse then
				local marks = parse(parser, value)
				local m = marks and marks[1]
				if m and m.col_start == 0 and m.col_end == #value then
					color = m.color
				end
			end
		end

		if color ~= nil then
			local t = type(color)
			local rgba
			if t == "number" then
				rgba = rgb_conv.marked_to_rgba(color, RGBA_OUT)
			elseif t == "string" then
				rgba = rgb_conv.hex_to_rgba(color, RGBA_OUT)
			end

			if rgba then
				return rgba[1], rgba[2], rgba[3], rgba[4]
			end
		end
	end

	return nil
end

---Parse mix() weight (default 50%). Clamped to [0, 100].
---@param value string|nil
---@return number|nil
local function parse_weight(value)
	if value == nil or value == "" then
		return 50
	end

	local n = shared.parse_number(value)
	if not n then
		return nil
	end

	if n < 0 then
		return 0
	end
	if n > 100 then
		return 100
	end
	return n
end

---Parse mix() color body.
---@param value string "(... )"
---@return integer|nil
function M.parse_color(value)
	local body = str_match(value, "^%((.+)%)$")
	if not body then
		return nil
	end

	local args = split_args(body)
	if not args or #args < 2 or #args > 3 then
		return nil
	end

	local r1, g1, b1, a1 = parse_color_rgba(args[1])
	local r2, g2, b2, a2 = parse_color_rgba(args[2])
	if not r1 or not r2 then
		return nil
	end

	local weight = parse_weight(args[3])
	if not weight then
		return nil
	end

	local p = weight / 100
	local q = 1 - p

	return rgb_conv.rgba_to_marked(
		floor(r1 * p + r2 * q + 0.5),
		floor(g1 * p + g2 * q + 0.5),
		floor(b1 * p + b2 * q + 0.5),
		floor((a1 or 255) * p + (a2 or 255) * q + 0.5)
	)
end

---Resolve a mix() match.
function M.resolve(_, match)
	local body = match.captures[1]
	---@cast body string
	local color = M.parse_color(body)
	if not color then
		return nil
	end
	return {
		color = color,
		col_start = match.col_start,
		col_end = match.col_end,
	}
end

return M
