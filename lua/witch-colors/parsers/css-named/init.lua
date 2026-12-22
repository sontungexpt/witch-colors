--- Parses CSS named color identifiers (case-insensitive).
---
--- Supported formats:
---   red, rebeccapurple, RebeccaPurple (whole-word matches only)
---
--- API:
---   parse(parser, line) -> marks|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.css-named'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local bit = bit or require("bit")
local bor = bit.bor

local str_byte, str_sub, str_lower = string.byte, string.sub, string.lower

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

---@module "witch-colors.parsers.css-named.palette"
local PALETTE = lazy.require("witch-colors.parsers.css-named.palette")

---@class witch-colors.parsers.CssNamed : witch-colors.Parser
local M = {}

local MIN_LEN, MAX_LEN = 3, 20 -- "red" .. "lightgoldenrodyellow"

-- Word byte classes.
local LETTER, OTHER = 1, 2

---@param b integer|nil
---@return integer|nil class LETTER, OTHER (digit, "_", "-"), or nil for non-word bytes
local function classify(b)
	if not b then return nil end
	local lower = bor(b, 32) -- A-Z -> a-z
	if lower >= 97 and lower <= 122 then return LETTER end
	if (b >= 48 and b <= 57) or b == 45 or b == 95 then return OTHER end
end

---Parse a CSS named color token.
---@param value string Color name (e.g. "red", "RebeccaPurple")
---@return witch-colors.Color|nil color Parsed color value, or nil when unknown
function M.parse_color(value)
	if type(value) ~= "string" or #value < MIN_LEN or #value > MAX_LEN then return nil end
	return PALETTE[str_lower(value)]
end

---Scan a line for CSS named colors.
---@param _parser witch-colors.ParserSpec
---@param line string
---@return witch-colors.SemanticColorMark[]|nil
function M.parse(_parser, line)
	local marks ---@type witch-colors.SemanticColorMark[]?
	local start ---@type integer? first byte of the current word
	local letters = true -- whether the current word is letters only

	-- One extra step past the end flushes the last word.
	for i = 1, #line + 1 do
		local class = classify(str_byte(line, i))
		if class then
			start = start or i
			if class ~= LETTER then letters = false end
		elseif start then
			local len = i - start
			if letters and len >= MIN_LEN and len <= MAX_LEN then
				local color = PALETTE[str_lower(str_sub(line, start, i - 1))]
				if color then
					marks = marks or {}
					marks[#marks + 1] = { color = color, col_start = start - 1, col_end = i - 1 }
				end
			end
			start, letters = nil, true
		end
	end

	return marks
end

return M
