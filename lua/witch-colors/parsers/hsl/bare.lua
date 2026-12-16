--- Bare HSL/HSLA parser (CSS custom property declaration values).
---
--- Supported formats:
---   --primary: 240 100% 50%;
---   --accent: -120 50% 40%;
---   --overlay: 240 100% 50% / 0.5;
---   --overlay: 240 100% 50% / 50%;
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_byte = string.byte
local str_sub = string.sub
local str_lower = string.lower
local tonumber = tonumber

local util = require("witch-colors.parsers.shared")
local shared = require("witch-colors.parsers.hsl.shared")
local BYTE = util.BYTE
local skip_space = util.skip_space

-- Match custom property declarations whose value starts like a number.
-- Captures: (prefix up to colon+spaces)(value)
local HSL_BARE_PATTERN = "(%-%-[%w_-]+%s*:%s*)([+-]?%.?%d[^;}]*)"

---@class witch-colors.parsers.HslBare : witch-colors.Parser
local M = {}

---Read a signed decimal number.
---@param value string
---@param pos integer
---@return number|nil number
---@return integer next_pos
local function read_number(value, pos)
	local len = #value
	local start = pos
	local b = str_byte(value, pos)
	if b == BYTE.PLUS or b == BYTE.HYPHEN then pos = pos + 1 end

	local digits = 0
	while pos <= len do
		b = str_byte(value, pos)
		if b == nil or b < BYTE.DIGIT_0 or b > BYTE.DIGIT_9 then break end
		digits = digits + 1
		pos = pos + 1
	end

	if str_byte(value, pos) == BYTE.DOT then
		pos = pos + 1
		local fraction_start = pos
		while pos <= len do
			b = str_byte(value, pos)
			if b == nil or b < BYTE.DIGIT_0 or b > BYTE.DIGIT_9 then break end
			pos = pos + 1
		end
		if pos == fraction_start then return nil, start end
		digits = digits + (pos - fraction_start)
	end

	if digits == 0 then return nil, start end
	local n = tonumber(str_sub(value, start, pos - 1))
	if n == nil then return nil, start end
	return n, pos
end

---Read hue value and convert to degrees.
---@param value string
---@param pos integer
---@return number|nil hue
---@return integer next_pos
local function read_hue(value, pos)
	local hue, next_pos = read_number(value, pos)
	if hue == nil then return nil, pos end

	local rest = str_lower(str_sub(value, next_pos, next_pos + 3))
	local c = str_byte(rest, 1)
	local unit = ""
	if c == 100 and str_sub(rest, 1, 3) == "deg" then
		unit = "deg"; next_pos = next_pos + 3
	elseif c == 103 and rest == "grad" then
		unit = "grad"; next_pos = next_pos + 4
	elseif c == 114 and str_sub(rest, 1, 3) == "rad" then
		unit = "rad"; next_pos = next_pos + 3
	elseif c == 116 and rest == "turn" then
		unit = "turn"; next_pos = next_pos + 4
	end

	local deg = shared.hue_to_deg(hue, unit)
	if deg == nil then return nil, pos end
	return deg % 360, next_pos
end

---Read a percentage channel in [0,100].
---@param value string
---@param pos integer
---@return number|nil
---@return integer next_pos
local function read_percentage(value, pos)
	local n, next_pos = read_number(value, pos)
	if n == nil or str_byte(value, next_pos) ~= BYTE.PERCENT then return nil, pos end
	return shared.clamp_percent(n), next_pos + 1
end

---Read alpha value (number or percent) in [0,1].
---@param value string
---@param pos integer
---@return number|nil
---@return integer next_pos
local function read_alpha(value, pos)
	local n, next_pos = read_number(value, pos)
	if n == nil then return nil, pos end
	if str_byte(value, next_pos) == BYTE.PERCENT then
		n = n / 100
		next_pos = next_pos + 1
	end
	return shared.clamp_alpha(n), next_pos
end

---Parse bare HSL channels (`H S% L% / A?`).
---@param value string
---@return number|nil h
---@return number|nil s
---@return number|nil l
---@return number|nil a
local function parse_hsl_bare(value)
	local len = #value
	local pos = skip_space(value, 1)

	local h, next_pos = read_hue(value, pos)
	if h == nil then return nil end
	pos = skip_space(value, next_pos)
	if pos == next_pos then return nil end

	local s
	s, next_pos = read_percentage(value, pos)
	if s == nil then return nil end
	pos = skip_space(value, next_pos)
	if pos == next_pos then return nil end

	local l
	l, next_pos = read_percentage(value, pos)
	if l == nil then return nil end
	pos = skip_space(value, next_pos)

	local a
	if str_byte(value, pos) == BYTE.SLASH then
		pos = skip_space(value, pos + 1)
		a, next_pos = read_alpha(value, pos)
		if a == nil then return nil end
		pos = skip_space(value, next_pos)
	end

	if str_byte(value, pos) == BYTE.SEMICOLON then
		pos = skip_space(value, pos + 1)
	end
	if pos <= len then return nil end

	return h, s, l, a
end

M.pattern = { HSL_BARE_PATTERN }

---Parse a bare HSL/HSLA value (e.g. "240 100% 50% / 0.5").
---@param value string Raw color text/body to parse
---@return witch-colors.Color|nil color Parsed color value, or nil when invalid
function M.parse_color(value)
	local h, s, l, a = parse_hsl_bare(value)
	if h == nil then return nil end
	return shared.to_color(h, s, l, a)
end

---Resolve a bare HSL match inside a custom property declaration.
function M.resolve(_, match)
	local captures = match.captures
	local prefix = captures and captures[1]
	local raw = captures and captures[2]
	if type(prefix) ~= "string" or type(raw) ~= "string" then
		-- Fallback: extract value after colon.
		local colon = match.value:find(":", 1, true)
		if colon == nil then return nil end
		prefix = match.value:sub(1, colon)
		raw = match.value:sub(colon + 1)
	end

	local value = vim.trim(raw)
	if value == "" then return nil end

	local color = M.parse_color(value)
	if color == nil then return nil end

	local lead = #(raw:match("^%s*") or "")
	local col_start = match.col_start + #prefix + lead
	return {
		color = color,
		col_start = col_start,
		col_end = col_start + #value,
	}
end

return M
