--- HSL/HSLA parser.
---
--- Supported formats:
---   hsl(120 100% 50%)
---   hsla(120, 100%, 50%, 0.5)
---   hsl(0.5turn 80% 50% / 50%)
---   hsl(none 50% 50%)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_match = string.match
local str_sub = string.sub
local str_lower = string.lower
local str_byte = string.byte
local tonumber = tonumber
local HUGE = math.huge

local util = require("witch-colors.parsers.shared")
local shared = require("witch-colors.parsers.hsl.shared")
local BYTE = util.BYTE

local HSL_PATTERNS = { "[hH][sS][lL][aA]?%b()" }

---@class witch-colors.parsers.Hsl : witch-colors.Parser
local M = {}

---Parse a CSS number token and return value + unit suffix.
---@param token string
---@return number|nil value
---@return string|nil unit
local function parse_number(token)
	local number = str_match(token, "^[+-]?%d*%.?%d+[eE][+-]?%d+")
		or str_match(token, "^[+-]?%d+%.?%d*[eE][+-]?%d+")
		or str_match(token, "^[+-]?%d*%.?%d+")
		or str_match(token, "^[+-]?%d+%.?%d*")
	if not number then return nil, nil end

	local value = tonumber(number)
	if value == nil or value ~= value or value == HUGE or value == -HUGE then
		return nil, nil
	end
	return value, str_lower(str_sub(token, #number + 1))
end

---Parse hue component (deg/grad/rad/turn/number/none).
---@param token string
---@return number|nil degrees
local function parse_hue(token)
	local lower = str_lower(token)
	if lower == "none" then return 0 end

	local value, unit = parse_number(lower)
	if value == nil or unit == nil then return nil end
	return shared.hue_to_deg(value, unit)
end

---Parse percentage component clamped to [0,100].
---@param token string
---@return number|nil
local function parse_percentage(token)
	local lower = str_lower(token)
	if lower == "none" then return 0 end
	local value, unit = parse_number(lower)
	if value == nil or unit ~= "%" then return nil end
	return shared.clamp_percent(value)
end

---Parse alpha component (number or percent) clamped to [0,1].
---@param token string
---@return number|nil
local function parse_alpha(token)
	local lower = str_lower(token)
	if lower == "none" then return 1 end
	local value, unit = parse_number(lower)
	if value == nil or unit == nil then return nil end
	if unit == "%" then value = value / 100
	elseif unit ~= "" then return nil end
	return shared.clamp_alpha(value)
end

---Tokenize an HSL function body and capture separators.
---@param body string
---@return string[]|nil tokens
---@return string[]|nil separators
local function tokenize(body)
	local tokens, seps = {}, {}
	local len, pos = #body, 1

	while pos <= len do
		while pos <= len and util.is_space(str_byte(body, pos)) do pos = pos + 1 end
		if pos > len then break end

		local start = pos
		while pos <= len do
			local b = str_byte(body, pos)
			if util.is_space(b) or b == BYTE.COMMA or b == BYTE.SLASH then break end
			pos = pos + 1
		end
		if start == pos then return nil, nil end
		tokens[#tokens + 1] = str_sub(body, start, pos - 1)
		if pos > len then break end

		local had_space = false
		while pos <= len and util.is_space(str_byte(body, pos)) do
			had_space = true
			pos = pos + 1
		end
		if pos > len then break end

		local b = str_byte(body, pos)
		local sep
		if b == BYTE.COMMA then sep = ","; pos = pos + 1
		elseif b == BYTE.SLASH then sep = "/"; pos = pos + 1
		elseif had_space then sep = " "
		else return nil, nil end

		if sep ~= " " then
			while pos <= len and util.is_space(str_byte(body, pos)) do pos = pos + 1 end
		end
		if pos > len then return nil, nil end

		local next_b = str_byte(body, pos)
		if next_b == BYTE.COMMA or next_b == BYTE.SLASH then return nil, nil end
		seps[#seps + 1] = sep
	end

	if #tokens < 3 then return nil, nil end
	return tokens, seps
end

---Parse an HSL/HSLA function string.
---@param value string
---@return number|nil h
---@return number|nil s
---@return number|nil l
---@return number|nil alpha
local function parse_hsl(value)
	local name, body = str_match(value, "^%s*([%a]+)%(([^()]*)%)%s*$")
	if not name or not body then return nil end

	name = str_lower(name)
	if name ~= "hsl" and name ~= "hsla" then return nil end

	local tokens, seps = tokenize(body)
	if not tokens or not seps then return nil end

	local n = #tokens
	local sep_n = #seps
	if (n ~= 3 and n ~= 4) or sep_n ~= n - 1 then return nil end

	local has_alpha = n == 4
	local legacy = seps[1] == ","
	if legacy then
		if seps[2] ~= "," or (has_alpha and seps[3] ~= ",") then return nil end
		for i = 1, n do
			if str_lower(tokens[i]) == "none" then return nil end -- none not allowed in legacy
		end
	else
		if seps[1] ~= " " or seps[2] ~= " " then return nil end
		if has_alpha then
			if seps[3] ~= "/" then return nil end
		elseif sep_n ~= 2 then
			return nil
		end
	end

	local h = parse_hue(tokens[1])
	local s = parse_percentage(tokens[2])
	local l = parse_percentage(tokens[3])
	if h == nil or s == nil or l == nil then return nil end

	local alpha
	if has_alpha then
		alpha = parse_alpha(tokens[4])
		if alpha == nil then return nil end
	end

	return h % 360, s, l, alpha
end

M.pattern = HSL_PATTERNS

---Parse an HSL/HSLA color value.
---@param value string
---@return witch-colors.Color|nil
function M.parse_color(value)
	local h, s, l, alpha = parse_hsl(value)
	if h == nil then return nil end
	return shared.to_color(h, s, l, alpha)
end

---Resolve an HSL/HSLA match.
function M.resolve(_, match)
	local color = M.parse_color(match.value)
	if color == nil then return nil end
	return {
		color = color,
		col_start = match.col_start,
		col_end = match.col_end,
	}
end

return M
