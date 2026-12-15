--- Sass/Less mix() color parser.
---
--- Supported formats:
---   mix(#fff, #000, 50%)
---   mix(red, blue)
---   mix(rgb(255, 0, 0), #000, 25%)
---
--- Notes:
--- - Sass/Less style blend: weight is % of first color (default 50%).
--- - Supports nested color functions and named/hex/rgb/hsl/etc. via built-in parsers.
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local floor = math.floor

local shared = require("witch-colors.parsers.shared")
local rgb_conv = require("witch-colors.util.convert.rgb")

---@class witch-colors.Parser.Mix : witch-colors.Parser
local M = {}

M.pattern = { "[mM][iI][xX]%b()" }

local color_parsers = {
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

local rgba_out = { 0, 0, 0, 255 }

---Split top-level function args by commas.
---@param body string
---@return string[]|nil
local function split_args(body)
	local args = {}
	local n = 0
	local depth = 0
	local start = 1
	local len = #body

	for i = 1, len do
		local b = body:byte(i)
		if b == 40 then -- (
			depth = depth + 1
		elseif b == 41 then -- )
			depth = depth - 1
			if depth < 0 then return nil end
		elseif b == 44 and depth == 0 then -- ,
			n = n + 1
			args[n] = vim.trim(body:sub(start, i - 1))
			start = i + 1
		end
	end

	if depth ~= 0 then return nil end
	n = n + 1
	args[n] = vim.trim(body:sub(start))
	return args
end

---Parse any supported color value to RGBA.
---@param value string
---@return integer? r
---@return integer? g
---@return integer? b
---@return integer? a
local function parse_color_rgba(value)
	if type(value) ~= "string" or value == "" then return nil end
	value = vim.trim(value)

	for i = 1, #color_parsers do
		local parser = color_parsers[i]
		local parse_color = parser.parse_color
		local color
		if parse_color then
			color = parse_color(value)
		elseif parser.parse then
			-- css-named exposes parse() (line scan), not parse_color(); handle simple whole-token case.
			local marks = parser.parse(parser, value)
			if marks and marks[1] and marks[1].col_start == 0 and marks[1].col_end == #value then
				color = marks[1].color
			end
		end

		if color ~= nil then
			local t = type(color)
			local rgba
			if t == "number" then
				rgba = rgb_conv.marked_to_rgba(color, rgba_out)
			elseif t == "string" then
				local hex = color:gsub("^#", "")
				if #hex == 3 or #hex == 4 then
					local r = tonumber(hex:sub(1,1),16)
					local g = tonumber(hex:sub(2,2),16)
					local b = tonumber(hex:sub(3,3),16)
					local a = #hex == 4 and tonumber(hex:sub(4,4),16) or 15
					if r and g and b and a then
						rgba_out[1], rgba_out[2], rgba_out[3], rgba_out[4] = r*17, g*17, b*17, a*17
						rgba = rgba_out
					end
				else
					rgba = rgb_conv.hex_to_rgba(color, rgba_out)
				end
			end
			if rgba then
				return rgba[1], rgba[2], rgba[3], rgba[4]
			end
		end
	end

	return nil
end

---Parse weight percent (default 50).
---@param value string|nil
---@return number|nil
local function parse_weight(value)
	if value == nil or value == "" then return 50 end
	local n = shared.parse_number_token(value)
	if not n then return nil end
	if n < 0 then n = 0 elseif n > 100 then n = 100 end
	return n
end

---Parse mix() color.
---@param value string
---@return integer|nil
function M.parse_color(value)
	local body = str_match(value, "^[mM][iI][xX]%((.+)%)$")
	if not body then return nil end

	local args = split_args(body)
	if not args or #args < 2 or #args > 3 then return nil end

	local r1, g1, b1, a1 = parse_color_rgba(args[1])
	local r2, g2, b2, a2 = parse_color_rgba(args[2])
	if not r1 or not r2 then return nil end

	local w = parse_weight(args[3])
	if not w then return nil end

	local p = w / 100
	local q = 1 - p
	local r = floor(r1 * p + r2 * q + 0.5)
	local g = floor(g1 * p + g2 * q + 0.5)
	local b = floor(b1 * p + b2 * q + 0.5)
	local a = floor((a1 or 255) * p + (a2 or 255) * q + 0.5)

	return rgb_conv.rgba_to_marked(r, g, b, a)
end

---Resolve a mix() match.
function M.resolve(_, match)
	return shared.color_mark(M.parse_color(match.value), match)
end

return M
