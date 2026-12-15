--- CSS var() usage parser.
---
--- Supported formats:
---   var(--name)
---   var(--name, fallback)  (fallback not resolved; declaration value is used)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil

local api = vim.api
local uv = vim.uv or vim.loop
local str_match = string.match
local str_sub = string.sub
local str_lower = string.lower
local str_byte = string.byte
local str_find = string.find
local str_gsub = string.gsub
local str_gmatch = string.gmatch
local concat = table.concat

local util = require("witch-colors.parsers.shared")
local PALETTE = require("witch-colors.palette.css")
local hex = require("witch-colors.parsers.hex")
local rgb = require("witch-colors.parsers.rgb")
local hsl = require("witch-colors.parsers.hsl")
local BYTE = util.BYTE

---@type witch-colors.Parser
local M = {}

local VAR_USAGE_PATTERN = "var%(%s*%-%-[%w_-]+%s*%)"

---Check whether a byte is a valid CSS custom-property identifier char.
---@param b integer|nil
---@return boolean
local function is_ident(b)
	return (b ~= nil and b >= BYTE.DIGIT_0 and b <= BYTE.DIGIT_9)
		or (b ~= nil and b >= 65 and b <= 90)
		or (b ~= nil and b >= 97 and b <= 122)
		or b == BYTE.HYPHEN
		or b == BYTE.UNDERSCORE
end

---Read a declaration value until a top-level terminator (`;`, `}`, or EOF).
---@param text string
---@param pos integer
---@return string value
---@return integer next_pos
---@return integer|nil terminator
local function read_declaration_value(text, pos)
	local start = pos
	local depth = 0
	local quote = nil
	local escaped = false
	local len = #text
	while pos <= len do
		local b = str_byte(text, pos)
		if quote then
			if escaped then escaped = false
			elseif b == BYTE.BACKSLASH then escaped = true
			elseif b == quote then quote = nil end
		elseif b == BYTE.SINGLE_QUOTE or b == BYTE.DOUBLE_QUOTE then
			quote = b
		elseif b == BYTE.OPEN_ROUND then
			depth = depth + 1
		elseif b == BYTE.CLOSE_ROUND then
			if depth == 0 then break end
			depth = depth - 1
		elseif depth == 0 and (b == BYTE.SEMICOLON or b == BYTE.CLOSE_BRACE) then
			break
		end
		pos = pos + 1
	end
	return vim.trim(str_sub(text, start, pos - 1)), pos, str_byte(text, pos)
end

---Resolve a raw CSS color value string to a color.
---@param value string
---@return witch-colors.Color|nil
local function resolve_color_value(value)
	value = vim.trim(value)
	if value == "" then return nil end

	local lower = str_lower(value)
	local b = str_byte(lower, 1)

	if b == BYTE.HASH or (b == BYTE.DIGIT_0 and (str_byte(lower, 2) == 120)) then
		return hex.parse_color(lower)
	end

	local named = PALETTE[lower]
	if named ~= nil then return named end

	local name = str_match(lower, "^([%a]+)%(")
	if name == "rgb" or name == "rgba" then
		return rgb.parse_color(lower)
	end
	if name == "hsl" or name == "hsla" then
		return hsl.parse_color(lower)
	end

	return nil
end

---Resolve an @import path relative to a base directory.
---@param raw string
---@param base_dir string|nil
---@return string|nil
local function resolve_import_path(raw, base_dir)
	if not raw or raw == "" then return nil end
	-- ignore remote/data imports
	if raw:match("^https?://") or raw:match("^data:") then return nil end
	if raw:sub(1, 1) == "/" then return raw end
	if not base_dir or base_dir == "" then return nil end
	return vim.fs.normalize(base_dir .. "/" .. raw)
end

---Collect @import file paths from CSS text.
---@param text string
---@return string[]
local function collect_imports(text)
	local imports = {}
	local n = 0
	-- @import "file.css";  @import url("file.css");
	for path in str_gmatch(text, "@import%s+url%(%s*[\"']([^\"']+)[\"']%s*%)") do
		n = n + 1; imports[n] = path
	end
	for path in str_gmatch(text, "@import%s+[\"']([^\"']+)[\"']") do
		n = n + 1; imports[n] = path
	end
	for path in str_gmatch(text, "@import%s+url%(%s*([^%s\"'()]+)%s*%)") do
		n = n + 1; imports[n] = path
	end
	return imports
end

---@type table<string, { mtime: number, vars: table<string, witch-colors.Color|nil> }>
local file_cache = {}

---Read file text (small helper).
---@param path string
---@return string|nil
local function read_file(path)
	local fd = uv.fs_open(path, "r", 438)
	if not fd then return nil end
	local stat = uv.fs_fstat(fd)
	if not stat or stat.size == nil then
		uv.fs_close(fd)
		return nil
	end
	local data = ""
	if stat.size > 0 then
		data = uv.fs_read(fd, stat.size, 0) or ""
	end
	uv.fs_close(fd)
	return (type(data) == "string") and data or nil
end

---Get mtime seconds for a path.
---@param path string
---@return number
local function mtime_sec(path)
	local stat = uv.fs_stat(path)
	return (stat and stat.mtime and stat.mtime.sec) or 0
end

local collect_vars_from_text -- forward decl

---Load and scan a CSS file for vars/imports (cached by mtime).
---@param path string
---@param vars table<string, witch-colors.Color|nil>
---@param seen table<string, boolean>
local function collect_vars_from_file(path, vars, seen)
	path = vim.fs.normalize(path)
	if seen[path] then return end
	seen[path] = true

	local mtime = mtime_sec(path)
	local cached = file_cache[path]
	if cached and cached.mtime == mtime then
		for k, v in pairs(cached.vars) do
			if vars[k] == nil then vars[k] = v end
		end
		return
	end

	local text = read_file(path)
	if not text then return end

	local local_vars = {}
	collect_vars_from_text(text, local_vars, seen, vim.fs.dirname(path))
	file_cache[path] = { mtime = mtime, vars = local_vars }

	for k, v in pairs(local_vars) do
		if vars[k] == nil then vars[k] = v end
	end
end

---Scan CSS text for custom property declarations and @imports.
---@param text string
---@param vars table<string, witch-colors.Color|nil>
---@param seen table<string, boolean>
---@param base_dir string|nil
collect_vars_from_text = function(text, vars, seen, base_dir)
	text = str_gsub(text, "/%*.-%*/", " ")
	local search_pos = 1
	local len = #text

	while search_pos <= len do
		local pos = str_find(text, "%-%-", search_pos)
		if not pos then break end

		local name_end = pos + 2
		while name_end <= len and is_ident(str_byte(text, name_end)) do
			name_end = name_end + 1
		end

		local name = str_sub(text, pos, name_end - 1)
		local colon_pos = util.skip_space(text, name_end)
		if str_byte(text, colon_pos) == BYTE.COLON then
			local decl_value, terminator_pos, terminator = read_declaration_value(text, colon_pos + 1)
			local color = resolve_color_value(decl_value)
			if color ~= nil and vars[name] == nil then vars[name] = color end
			search_pos = (terminator == BYTE.CLOSE_BRACE) and terminator_pos or (terminator_pos + 1)
		else
			search_pos = name_end
		end
	end

	-- Follow @import files (simple local imports).
	for _, raw in ipairs(collect_imports(text)) do
		local path = resolve_import_path(raw, base_dir)
		if path then
			collect_vars_from_file(path, vars, seen)
		end
	end
end

local scan_buffer = util.create_buffer_scan()

---Scan a buffer and build a map of custom property names to resolved colors.
---@param bufnr integer
---@return table<string, witch-colors.Color|nil>
local function build_var_map(bufnr)
	local lines = api.nvim_buf_get_lines(bufnr, 0, -1, false)
	local text = concat(lines, "\n")
	local vars = {}
	local seen = {}

	local name = api.nvim_buf_get_name(bufnr)
	local base_dir = (name ~= "" and vim.fs.dirname(name)) or nil
	collect_vars_from_text(text, vars, seen, base_dir)
	return vars
end

---Resolve a custom property name from loaded buffers.
---@param var_name string
---@return witch-colors.Color|nil
local function resolve_var_declaration(var_name)
	for _, bufnr in ipairs(api.nvim_list_bufs()) do
		if api.nvim_buf_is_loaded(bufnr) then
			local vars = scan_buffer(bufnr, build_var_map)
			local color = vars[var_name]
			if color ~= nil then return color end
		end
	end
	return nil
end

M.pattern = { VAR_USAGE_PATTERN }

---Resolve a `var(--name)` usage match.
function M.resolve(_, match)
	local captures = match.captures
	local var_name = captures and captures[1] or str_match(match.value or "", "var%(%s*(%-%-[%w_-]+)%s*%)")
	if type(var_name) ~= "string" or var_name == "" then return nil end

	local color = resolve_var_declaration(var_name)
	if color == nil then return nil end

	return {
		color = color,
		col_start = match.col_start,
		col_end = match.col_end,
	}
end

return M
