local M = {}

local lazy = require("witch-colors.util.lazy")

---@module "witch-colors.parsers.hex"
local hex = lazy.require("witch-colors.parsers.hex")
---@module "witch-colors.parsers.rgb"
local rgb = lazy.require("witch-colors.parsers.rgb")
---@module "witch-colors.parsers.hsl"
local hsl = lazy.require("witch-colors.parsers.hsl")
---@module "witch-colors.parsers.css-named"
local css_named = lazy.require("witch-colors.parsers.css-named")
---@module "witch-colors.renderer"
local renderer = lazy.require("witch-colors.renderer")

local color_parsers = {
	rgb = rgb,
	rgba = rgb,
	hsl = hsl,
	hsla = hsl,
	---@module "witch-colors.parsers.hwb"
	hwb = lazy.require("witch-colors.parsers.hwb"),
	---@module "witch-colors.parsers.lab"
	lab = lazy.require("witch-colors.parsers.lab"),
	---@module "witch-colors.parsers.lch"
	lch = lazy.require("witch-colors.parsers.lch"),
	---@module "witch-colors.parsers.oklab"
	oklab = lazy.require("witch-colors.parsers.oklab"),
	---@module "witch-colors.parsers.oklch"
	oklch = lazy.require("witch-colors.parsers.oklch"),
	---@module "witch-colors.parsers.hsluv"
	hsluv = lazy.require("witch-colors.parsers.hsluv"),
}

---@class witch-colors.cmp.ColorItem
---@field hl_group string

---@class witch-colors.cmp.FormatItem
---@field abbr? string
---@field kind? string
---@field menu? string
---@field kind_hl_group? string
---@field abbr_hl_group? string

---@alias witch-colors.cmp.DocEntry string|{ completion_item?: { documentation?: string|{ value?: string } } }

---@type table<string, false|witch-colors.cmp.ColorItem>
local cache = {}

---@param text string
---@return witch-colors.Color|nil
local function parse_color(text)
	if type(text) ~= "string" or text == "" then return nil end

	local color = hex.parse_color(text)
	if color then return color end

	color = css_named.parse_color(text)
	if color then return color end

	-- Function-style colors (e.g. rgb(...), oklch(...))
	local name, body = text:match("^(%a+)%s*(%b())$")
	if not name or not body then return nil end

	local parser = color_parsers[name:lower()]
	if not parser then return nil end
	return parser.parse_color(body)
end

---@param entry witch-colors.cmp.DocEntry|any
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
---@return witch-colors.cmp.ColorItem|false|nil
local function color_item(doc)
	local cached = cache[doc]
	if cached ~= nil then return cached end

	local color = parse_color(doc)
	local hl_group = color and renderer.hl_group({ fg = color }) or nil
	local item = hl_group and { hl_group = hl_group } or false
	cache[doc] = item
	return item
end

---Format a completion item with a color swatch (nvim-cmp).
---
---nvim-cmp:
---  formatting = { format = require("witch-colors").format }
---@param entry witch-colors.cmp.DocEntry|any
---@param item witch-colors.cmp.FormatItem|table
---@return witch-colors.cmp.FormatItem|table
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
