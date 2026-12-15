--- Tailwind color class parser.
---
--- Supported formats:
---   bg-red-500  text-sky-300  border-emerald-400  ring-offset-slate-900
---
--- Notes:
--- - Uses builtin Tailwind palette by default.
--- - Auto-discovers project config (cwd): tailwind.config.json / tailwind.config.lua
---   and merges `theme.colors` / `theme.extend.colors` (Tailwind shape).
--- - Config file is loaded asynchronously (mtime-cached, stale-while-revalidate).
--- - JS/TS tailwind.config.* files are not executable in Lua runtime.
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil

local api = vim.api
local file = require("witch-colors.util.file")
local PALETTE = require("witch-colors.palette.tailwind")

---@class witch-colors.Parser.Tailwind : witch-colors.Parser
local M = {}

-- -----------------------------------------------------------------------------
-- Match config
-- -----------------------------------------------------------------------------

local PREFIXES = {
	["ring-offset"] = true,
	placeholder = true, decoration = true, divide = true, outline = true,
	accent = true, caret = true, shadow = true, stroke = true, border = true,
	ring = true, fill = true, from = true, via = true, to = true, bg = true, text = true,
}

-- Captures: (prefix)(rest)
M.pattern = { "%f[%w]([%a]+)%-([%a][%w%-]*)%f[^%w%-]" }

-- -----------------------------------------------------------------------------
-- Config loading (Tailwind colors)
-- -----------------------------------------------------------------------------

local CONFIG_NAMES = { "tailwind.config.json", "tailwind.config.lua" }

---@type { path: string|nil, mtime: number, palette: table<string, witch-colors.Color> }
local config_cache = { path = nil, mtime = 0, palette = PALETTE }

---Invalidate loaded buffers after async config load.
---@return nil
local function invalidate_all()
	vim.schedule(function()
		local wc = require("witch-colors")
		for _, bufnr in ipairs(api.nvim_list_bufs()) do
			if api.nvim_buf_is_loaded(bufnr) then
				wc.invalidate(bufnr)
			end
		end
	end)
end

---Flatten Tailwind nested color objects into "name-shade" keys.
---@param src table
---@param prefix string|nil
---@param out table<string, witch-colors.Color>
---@return nil
local function flatten_colors(src, prefix, out)
	for k, v in pairs(src) do
		local name = tostring(k)
		local key = (name ~= "DEFAULT" and name ~= "default")
			and (prefix and (prefix .. "-" .. name) or name)
			or prefix

		if type(v) == "table" then
			local def = v.DEFAULT or v.default
			if (type(def) == "string" or type(def) == "number") and key then
				out[key] = def
			end
			flatten_colors(v, key, out)
		elseif (type(v) == "string" or type(v) == "number") and key then
			out[key] = v
		end
	end
end

---Normalize a Tailwind config table into a flat color map.
---@param data table
---@return table<string, witch-colors.Color>
local function normalize_palette(data)
	local out = {}
	local theme = type(data.theme) == "table" and data.theme or nil
	local colors = theme and theme.colors or nil
	local extend = theme and type(theme.extend) == "table" and theme.extend.colors or nil

	if type(colors) == "table" then flatten_colors(colors, nil, out) end
	if type(extend) == "table" then flatten_colors(extend, nil, out) end
	if type(colors) ~= "table" and type(extend) ~= "table" then
		flatten_colors(data, nil, out)
	end
	return out
end

---Parse Tailwind config content into flat color map.
---@param path string
---@param text string
---@return table<string, witch-colors.Color>|nil
local function parse_config_colors(path, text)
	local data
	if path:sub(-4) == ".lua" then
		local chunk = load(text, "@" .. path)
		if chunk then
			local ok, res = pcall(chunk)
			if ok and type(res) == "table" then data = res end
		end
	else
		local ok, res = pcall(vim.json.decode, text)
		if ok and type(res) == "table" then data = res end
	end
	return data and normalize_palette(data) or nil
end

---Find first existing parseable Tailwind config in cwd.
---@return string|nil path
---@return number mtime
local function find_config()
	local cwd = (vim.uv or vim.loop).cwd() or "."
	-- fast path: cached config still exists
	if config_cache.path then
		local mt = file.mtime(config_cache.path)
		if mt > 0 then return config_cache.path, mt end
	end
	for i = 1, #CONFIG_NAMES do
		local path = vim.fs.normalize(cwd .. "/" .. CONFIG_NAMES[i])
		local mt = file.mtime(path)
		if mt > 0 then return path, mt end
	end
	return nil, 0
end

---Build merged palette (builtin + extra).
---@param extra table<string, witch-colors.Color>|nil
---@return table<string, witch-colors.Color>
local function merge_palette(extra)
	if not extra then return PALETTE end
	local palette = {}
	for k, v in pairs(PALETTE) do palette[k] = v end
	for k, v in pairs(extra) do palette[k] = v end
	return palette
end

---Load config colors asynchronously and refresh cache.
---@param path string
---@param mt number
---@return nil
local function load_config_async(path, mt)
	file.read_async(path, function(text, actual_mt)
		if not text or text == "" then
			if config_cache.path == path then
				config_cache.path, config_cache.mtime, config_cache.palette = path, actual_mt or mt, PALETTE
				invalidate_all()
			end
			return
		end
		local extra = parse_config_colors(path, text)
		config_cache.path, config_cache.mtime, config_cache.palette = path, actual_mt or mt, merge_palette(extra)
		invalidate_all()
	end, { single = true })
end

---Get active palette (builtin + project config colors, cached).
---@return table<string, witch-colors.Color>
local function get_palette()
	local path, mt = find_config()
	if not path then
		if config_cache.path ~= nil then
			config_cache.path, config_cache.mtime, config_cache.palette = nil, 0, PALETTE
		end
		return PALETTE
	end

	if config_cache.path == path and config_cache.mtime == mt then
		return config_cache.palette
	end

	load_config_async(path, mt)
	if config_cache.path == path then
		return config_cache.palette -- stale-while-revalidate
	end
	return PALETTE
end

-- -----------------------------------------------------------------------------
-- Parser API
-- -----------------------------------------------------------------------------

---Resolve a Tailwind class token to a palette color.
function M.resolve(_, match)
	local captures = match.captures
	local prefix = captures and captures[1]
	local key = captures and captures[2]
	if not prefix or not key then
		prefix, key = (match.value or ""):match("^([%a]+)%-([%a][%w%-]*)$")
		if not prefix or not key then return nil end
	end

	if prefix == "ring" and key:sub(1, 7) == "offset-" then
		prefix = "ring-offset"
		key = key:sub(8)
	end
	if not PREFIXES[prefix] then return nil end

	local color = get_palette()[key]
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
