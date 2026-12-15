--- xcolor (LaTeX) parser.
---
--- Supported formats:
---   red!50
---   blue!20!black
---   red!75!green!50!blue
---
--- Notes:
--- - Mix syntax follows xcolor: `A!p!B` = p% A + (100-p)% B.
--- - `A!p` is shorthand for `A!p!white`.
--- - Color names use built-in CSS/xcolor-like names.
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil

---@version JIT

local str_match = string.match
local str_gmatch = string.gmatch
local str_lower = string.lower
local floor = math.floor

local PALETTE = require("witch-colors.palette.css")
local rgb_conv = require("witch-colors.util.convert.rgb")
local shared = require("witch-colors.parsers.shared")

---@class witch-colors.Parser.Xcolor : witch-colors.Parser
local M = {}

-- Matches xcolor mix expressions: name!num[!name ...]
M.pattern = { "%f[%a]%a+!%d+[%a%d!]*%f[^%w!]" }

local rgba_out = { 0, 0, 0, 255 }

---Convert a parser color (int/hex) to RGB bytes.
---@param color witch-colors.Color
---@return integer? r
---@return integer? g
---@return integer? b
local function color_to_rgb(color)
	local rgba
	local t = type(color)
	if t == "number" then
		rgba = rgb_conv.marked_to_rgba(color, rgba_out)
	elseif t == "string" then
		rgba = rgb_conv.hex_to_rgba(color, rgba_out)
	end
	if not rgba then return nil end
	return rgba[1], rgba[2], rgba[3]
end

---Resolve a named color to RGB bytes.
---@param name string
---@return integer? r
---@return integer? g
---@return integer? b
local function named_rgb(name)
	local color = PALETTE[str_lower(name)]
	if not color then return nil end
	return color_to_rgb(color)
end

---Linearly mix two RGB colors.
---@param ar integer
---@param ag integer
---@param ab integer
---@param br integer
---@param bg integer
---@param bb integer
---@param p number 0..100 percent of A
---@return integer r
---@return integer g
---@return integer b
local function mix_rgb(ar, ag, ab, br, bg, bb, p)
	if p <= 0 then return br, bg, bb end
	if p >= 100 then return ar, ag, ab end
	local pa = p / 100
	local pb = 1 - pa
	return floor(ar * pa + br * pb + 0.5),
		floor(ag * pa + bg * pb + 0.5),
		floor(ab * pa + bb * pb + 0.5)
end

---Parse xcolor mix expression.
---@param value string
---@return integer? color
local function parse_xcolor(value)
	if type(value) ~= "string" or value == "" then return nil end
	-- Must contain a '!' followed by number
	if not str_match(value, "![0-9]") then return nil end

	local parts = {}
	local n = 0
	for part in str_gmatch(value, "[^!]+") do
		n = n + 1
		parts[n] = part
	end
	if n < 2 then return nil end

	local r, g, b = named_rgb(parts[1])
	if not r then return nil end

	local i = 2
	while i <= n do
		local pct = tonumber(parts[i])
		if not pct then return nil end
		if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end

		local next_name = parts[i + 1]
		local nr, ng, nb
		if next_name and not tonumber(next_name) then
			nr, ng, nb = named_rgb(next_name)
			if not nr then return nil end
			i = i + 2
		else
			-- shorthand: A!p => mix with white
			nr, ng, nb = 255, 255, 255
			i = i + 1
		end

		r, g, b = mix_rgb(r, g, b, nr, ng, nb, pct)
	end

	return rgb_conv.rgb_to_marked(r, g, b)
end

M.parse_color = parse_xcolor

---Resolve an xcolor match.
function M.resolve(_, match)
	local color = parse_xcolor(match.value)
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
