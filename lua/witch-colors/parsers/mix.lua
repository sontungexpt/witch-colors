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

---@class witch-colors.parsers.Mix : witch-colors.Parser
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

---Split top-level mix() arguments by commas (ignores commas inside nested parens).
---Example: "rgb(255, 0, 0) 30%, #00f 70%" -> { "rgb(255, 0, 0) 30%", "#00f 70%" }
---@param body string
---@return string[]|nil args Nil when parentheses are unbalanced
local function split_args(body)
	local groups = {}
	local safe = body:gsub("%b()", function(g)
		groups[#groups + 1] = g
		return "\0" .. #groups .. "\0"
	end)
	if safe:find("[()]") then return nil end

	return vim.tbl_map(function(part)
		return vim.trim((part:gsub("%z(%d+)%z", function(k)
			return groups[tonumber(k)]
		end)))
	end, vim.split(safe, ",", { plain = true }))
end

---Parse any supported color value to RGBA.
---@param value string
---@return integer? r, integer? g, integer? b, integer? a
local function parse_color_rgba(value)
	if type(value) ~= "string" or value == "" then return nil end
	value = vim.trim(value)
	if value == "" then return nil end

	for i = 1, #color_parsers do
		local parser = color_parsers[i]
		local color

		if parser.parse_color then
			color = parser.parse_color(value)
		elseif parser.parse then
			-- css-named exposes parse(), not parse_color(): accept only a whole-token match.
			local marks = parser.parse(parser, value)
			local m = marks and marks[1]
			if m and m.col_start == 0 and m.col_end == #value then
				color = m.color
			end
		end

		if color ~= nil then
			local rgba
			if type(color) == "number" then
				rgba = rgb_conv.marked_to_rgba(color, rgba_out)
			elseif type(color) == "string" then
				rgba = rgb_conv.hex_to_rgba(color, rgba_out)
			end
			if rgba then
				return rgba[1], rgba[2], rgba[3], rgba[4]
			end
		end
	end
end

---Parse weight percent (default 50).
---@param value string|nil
---@return number|nil
local function parse_weight(value)
	if value == nil or value == "" then return 50 end
	local n = shared.parse_number(value)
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
	local color = M.parse_color(match.value)
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
