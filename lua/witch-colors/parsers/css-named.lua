--- CSS named color parser.
---
--- Supported formats:
---   red  rebeccapurple  RebeccaPurple (case-insensitive)
---
--- Exports:
---   parse(parser, line, bufnr, row) -> marks|nil

local str_lower = string.lower
local str_sub = string.sub
local str_find = string.find
local PALETTE = require("witch-colors.palette.css")

---@class witch-colors.parsers.CssNamed : witch-colors.Parser
local M = {}

-- Min-length 3 in pattern; max-length 20 checked before lookup.
local WORD_PAT = "%f[%a]%a%a%a*%f[^%w_%-]"

---Scan a line for CSS named colors.
function M.parse(_parser, line)
	local marks, n
	local init = 1
	local len = #line

	while init <= len do
		local s, e = str_find(line, WORD_PAT, init)
		if not s then break end

		local wlen = e - s + 1
		if wlen <= 20 then
			local color = PALETTE[str_lower(str_sub(line, s, e))]
			if color then
				n = (n or 0) + 1
				marks = marks or {}
				marks[n] = {
					color = color,
					col_start = s - 1,
					col_end = e,
				}
			end
		end

		init = e + 1
	end

	return marks
end

return M
