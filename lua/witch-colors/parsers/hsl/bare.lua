--- Parses bare HSL values in CSS custom property declarations.
---
--- Supported formats:
---   --name: H S L;
---   --name: H S L / A; (A as number or %)
---
--- API:
---   pattern: string[]
---   resolve(parser, match) -> mark|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.hsl.bare'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local str_match = string.match

local util = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")

--- @module "witch-colors.parsers.hsl.shared"
local shared = lazy.require("witch-colors.parsers.hsl.shared")
local match_modern_color_parts = util.match_modern_color_parts

-- Match custom property declarations whose value starts like a number.
-- Captures: (prefix up to colon+spaces)(value)
local HSL_BARE_PATTERN = "(%-%-[%w_-]+%s*:%s*)([+-]?%.?%d[^;}]*)"

---@class witch-colors.parsers.HslBare : witch-colors.Parser
local M = {}

M.pattern = { HSL_BARE_PATTERN }

---Parse a bare HSL/HSLA value (e.g. "240 100% 50% / 0.5").
---@param value string Raw color text/body to parse
---@return witch-colors.Color|nil color Parsed color value, or nil when invalid
function M.parse_color(value)
	-- Strip optional trailing semicolon; match_modern_color_parts handles spaces.
	local body = str_match(value, "^%s*(.-)%s*;?%s*$") or value
	local t1, t2, t3, t4 = match_modern_color_parts(body)
	if not t1 then return nil end

	local h = shared.parse_hue_token(t1, false)
	local s = shared.parse_percentage_token(t2, false)
	local l = shared.parse_percentage_token(t3, false)
	if h == nil or s == nil or l == nil then return nil end

	local a
	if t4 then
		a = shared.parse_alpha_token(t4, false)
		if a == nil then return nil end
	end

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
