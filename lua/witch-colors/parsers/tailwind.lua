--- Tailwind color class parser.
---
--- Supports utility prefix + palette color token:
---   bg-red-500
---   text-sky-300
---   border-emerald-400
---   ring-offset-slate-900
---
--- Prefixes: bg, text, border, ring, ring-offset, fill, stroke, from, via, to,
---   divide, outline, accent, caret, shadow, placeholder, decoration.

local PALETTE = require("witch-colors.palette.tailwind")

---@type witch-colors.Parser
local M = {}

local prefix_set = {
	["ring-offset"] = true,
	placeholder = true,
	decoration = true,
	divide = true,
	outline = true,
	accent = true,
	caret = true,
	shadow = true,
	stroke = true,
	border = true,
	ring = true,
	fill = true,
	from = true,
	via = true,
	to = true,
	bg = true,
	text = true,
}

-- Captures: (prefix)(color-key-or-rest)
M.pattern = { "%f[%w]([%a]+)%-([%a][%w%-]*)%f[^%w%-]" }

---Resolve a Tailwind class token to a palette color.
function M.resolve(_, match)
	local captures = match.captures
	local prefix = captures and captures[1]
	local key = captures and captures[2]
	if type(prefix) ~= "string" or type(key) ~= "string" then
		return nil
	end

	-- Handle multi-part prefix: ring-offset-*
	if prefix == "ring" and key:sub(1, 7) == "offset-" then
		prefix = "ring-offset"
		key = key:sub(8)
	end

	if not prefix_set[prefix] then return nil end

	local color = PALETTE[key]
	if not color then return nil end

	return {
		color = color,
		col_start = match.col_start,
		col_end = match.col_end,
	}
end

return M
