local M = {}

---@type table<string, false|{ hl_group: string }>
local cache = {}

---@param text string
---@return witch-colors.Color|nil
local function parse_color(text)
	if type(text) ~= "string" or text == "" then return nil end

	local color = require("witch-colors.parsers.hex").parse_color(text)
	if not color then color = require("witch-colors.parsers.rgb").parse_color(text) end
	if not color then color = require("witch-colors.parsers.hsl").parse_color(text) end
	if not color then color = require("witch-colors.parsers.css-named.palette")[text:lower()] end
	return color
end

---@param entry any
---@return string|nil
local function get_doc(entry)
	local doc = entry
	if type(doc) == "table" then
		doc = vim.tbl_get(doc, "completion_item", "documentation")
		if type(doc) == "table" then
			doc = doc.value
		end
	end
	if type(doc) ~= "string" then return nil end
	doc = vim.trim(doc)
	if doc == "" then return nil end
	return doc
end

---@param doc string
---@return { hl_group: string }|false|nil
local function color_item(doc)
	local cached = cache[doc]
	if cached ~= nil then return cached end

	local color = parse_color(doc)
	local hl_group = color and require("witch-colors.renderer").hl_group({ fg = color }) or nil
	cached = hl_group and { hl_group = hl_group } or false
	cache[doc] = cached
	return cached
end

---Format a completion item with a color swatch (nvim-cmp).
---
---nvim-cmp:
---  formatting = { format = require("witch-colors").format }
---@param entry any
---@param item table
---@return table
function M.format(entry, item)
	item = item or {}

	-- nvim-cmp shape: (entry, vim_item)
	if type(entry) == "table" and type(item) == "table" and item.abbr ~= nil and item.kind ~= nil then
		item.menu = item.kind
		item.kind = item.abbr
		item.kind_hl_group = ""
		item.abbr = ""
	end

	if item.menu ~= "Color" and item.kind ~= "Color" then
		return item
	end
	item.menu = "Color"

	local doc = get_doc(entry)
	if not doc then return item end

	local c = color_item(doc)
	if not c then return item end

	item.abbr_hl_group = c.hl_group
	if item.abbr == nil or item.abbr == "" then
		item.abbr = "■"
	end
	return item
end
return M
