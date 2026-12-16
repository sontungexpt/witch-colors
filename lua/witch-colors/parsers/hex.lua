--- Hex color parser.
---
--- Supported formats:
---   #RRGGBB    #ff5733
---   #RRGGBBAA  #ff573380
---   0xRRGGBB   0xFF5733
---   #RGB       #f53   (config.short = true)
---   #RGBA      #f538  (config.short = true)
---
--- Exports:
---   pattern(parser) -> string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil

local str_byte = string.byte
local str_sub = string.sub
local tonumber = tonumber

---@class witch-colors.parsers.Hex.Config
---@field short? boolean Also match short #RGB/#RGBA forms (default: false)

---@class witch-colors.parsers.Hex : witch-colors.Parser
local M = {}

local HEX_0X = "%f[%w]0[xX]%x%x%x%x%x%x%f[^%w_-]"
local HEX_HASH_LONG = "%f[#]#%x%x%x%x%x%x%x?%x?%f[^%w_-]" -- #RRGGBB / #RRGGBBAA (7 rejected)
local HEX_HASH_ANY = "%f[#]#%x+%f[^%w_-]" -- #RGB/#RGBA/#RRGGBB/#RRGGBBAA (validated)

---Parse a hex color value.
---@param value string
---@return witch-colors.Color|nil
function M.parse_color(value)
	if type(value) ~= "string" then return nil end
	local len = #value
	local b = str_byte(value, 1)

	if b == 35 then -- '#'
		if (len == 4 or len == 5 or len == 7 or len == 9) then
			local n = tonumber(str_sub(value, 2), 16)
			if n and n >= 0 then return value end
		end
		return nil
	end

	if b == 48 and len == 8 then -- '0'
		local b2 = str_byte(value, 2)
		if b2 == 120 or b2 == 88 then -- x / X
			local n = tonumber(str_sub(value, 3), 16)
			if n and n >= 0 then return n end
		end
	end

	return nil
end

---Return hex patterns (optionally including short #RGB/#RGBA).
---@param parser witch-colors.ParserSpec
---@return string[]
function M.pattern(parser)
	local config = parser.config
	local hash = (type(config) == "table" and config.short == true) and HEX_HASH_ANY or HEX_HASH_LONG
	return { HEX_0X, hash }
end

---Resolve a hex color match.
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
