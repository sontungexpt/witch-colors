--- CSS/Sass variable usage parser.
---
--- Supported formats:
---   var(--name)
---   var(--name, fallback)      (fallback not resolved; declaration value is used)
---   $name                      (Sass/SCSS variable usage)
---
--- Resolution (follows real source flow):
--- - Current buffer scope only: same file + explicit @import/@use/@forward chain.
--- - No unrelated loaded-buffer leakage.
---
--- Performance/async:
--- - Local imported files are read asynchronously (mtime-cached).
--- - HTTP(S) imports are fetched asynchronously (cached, pending-guarded).
--- - On async load completion, buffers are invalidated for refresh.
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil

local api = vim.api
local str_match, str_sub, str_lower, str_byte = string.match, string.sub, string.lower, string.byte
local str_find, str_gsub, str_gmatch = string.find, string.gsub, string.gmatch
local concat = table.concat

local util = require("witch-colors.parsers.shared")
local file = require("witch-colors.util.file")
local PALETTE = require("witch-colors.palette.css")
local BYTE = util.BYTE

local color_parsers = {
	hex = require("witch-colors.parsers.hex"),
	rgb = require("witch-colors.parsers.rgb"),
	rgba = require("witch-colors.parsers.rgb"),
	hsl = require("witch-colors.parsers.hsl"),
	hsla = require("witch-colors.parsers.hsl"),
	hwb = require("witch-colors.parsers.hwb"),
	lab = require("witch-colors.parsers.lab"),
	lch = require("witch-colors.parsers.lch"),
	oklab = require("witch-colors.parsers.oklab"),
	oklch = require("witch-colors.parsers.oklch"),
	hsluv = require("witch-colors.parsers.hsluv"),
}

---@class witch-colors.Parser.Variables : witch-colors.Parser
local M = {}

local CSS_VAR_PATTERN = "var%(%s*(%-%-[%w_-]+)%s*%)"
local SASS_VAR_PATTERN = "%$([%a_][%w_-]*)"

local IMPORT_PATTERNS = {
	"@import%s+url%(%s*[\"']([^\"']+)[\"']%s*%)",
	"@import%s+[\"']([^\"']+)[\"']",
	"@import%s+url%(%s*([^%s\"'()]+)%s*%)",
	"@use%s+[\"']([^\"']+)[\"']",
	"@forward%s+[\"']([^\"']+)[\"']",
}

-- -----------------------------------------------------------------------------
-- Cache
-- -----------------------------------------------------------------------------

---@alias witch-colors.vars.Map table<string, witch-colors.Color|string|nil>

---@type table<string, { mtime: number, vars: witch-colors.vars.Map }>
local file_cache = {}
---@type table<string, witch-colors.vars.Map>
local url_cache = {}
---@type table<string, boolean>
local url_pending = {}

local vars_version = 0

---@param n? integer
---@return nil
local function bump_version(n)
	vars_version = vars_version + (n or 1)
end

---Invalidate loaded buffers after async data updates.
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

---Merge missing keys from src into dst.
---@param dst witch-colors.vars.Map
---@param src witch-colors.vars.Map
---@return nil
local function merge_vars(dst, src)
	for k, v in pairs(src) do
		if dst[k] == nil then dst[k] = v end
	end
end

-- -----------------------------------------------------------------------------
-- Parsing helpers
-- -----------------------------------------------------------------------------

---Check whether a byte is a valid identifier char.
---@param b integer|nil
---@return boolean
local function is_ident(b)
	return (b ~= nil and b >= BYTE.DIGIT_0 and b <= BYTE.DIGIT_9)
		or (b ~= nil and b >= 65 and b <= 90)
		or (b ~= nil and b >= 97 and b <= 122)
		or b == BYTE.HYPHEN
		or b == BYTE.UNDERSCORE
end

---Read a declaration value until a top-level terminator (`;`, `}`, EOF).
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

---Resolve a raw value to color or Sass reference.
---@param value string
---@return witch-colors.Color|nil color
---@return string|nil sass_ref
local function resolve_color_value(value)
	value = vim.trim(value)
	if value == "" then return nil, nil end

	local lower = str_lower(value)
	local b = str_byte(lower, 1)
	if b == BYTE.HASH or (b == BYTE.DIGIT_0 and str_byte(lower, 2) == 120) then
		return color_parsers.hex.parse_color(lower), nil
	end

	local named = PALETTE[lower]
	if named ~= nil then return named, nil end

	local name = str_match(lower, "^([%a]+)%(")
	local parser = name and color_parsers[name]
	if parser then return parser.parse_color(lower), nil end

	local sass_name = str_match(value, "^%$([%a_][%w_-]*)$")
	if sass_name then return nil, "$" .. sass_name end
	return nil, nil
end

---Resolve an import target.
---@param raw string
---@param base_dir string|nil
---@return string|nil path_or_url
---@return boolean is_url
local function resolve_import(raw, base_dir)
	if raw == "" then return nil, false end
	if raw:match("^https?://") then return raw, true end
	if raw:match("^data:") then return nil, false end
	if raw:sub(1, 1) == "/" then return raw, false end
	if not base_dir or base_dir == "" then return nil, false end
	return vim.fs.normalize(base_dir .. "/" .. raw), false
end

---Collect import targets from text.
---@param text string
---@return string[]
local function collect_imports(text)
	local imports = {}
	local n = 0
	for i = 1, #IMPORT_PATTERNS do
		for path in str_gmatch(text, IMPORT_PATTERNS[i]) do
			n = n + 1
			imports[n] = path
		end
	end
	return imports
end

-- -----------------------------------------------------------------------------
-- Variable index
-- -----------------------------------------------------------------------------

local collect_vars_from_text
local fetch_url_vars
local load_file_vars

---Scan text for variable declarations and queue imports.
---@param text string
---@param vars witch-colors.vars.Map
---@param seen table<string, boolean>
---@param base_dir string|nil
---@return nil
collect_vars_from_text = function(text, vars, seen, base_dir)
	text = str_gsub(text, "/%*.-%*/", " ")
	local len = #text

	-- CSS custom properties: --name: value;
	local pos = 1
	while pos <= len do
		local s = str_find(text, "%-%-", pos)
		if not s then break end

		local e = s + 2
		while e <= len and is_ident(str_byte(text, e)) do e = e + 1 end
		local name = str_sub(text, s, e - 1)
		local colon = util.skip_space(text, e)
		if str_byte(text, colon) == BYTE.COLON then
			local decl, next_pos, term = read_declaration_value(text, colon + 1)
			if vars[name] == nil then
				local color, ref = resolve_color_value(decl)
				if color ~= nil then vars[name] = color
				elseif ref then vars[name] = ref end
			end
			pos = (term == BYTE.CLOSE_BRACE) and next_pos or (next_pos + 1)
		else
			pos = e
		end
	end

	-- Sass variables: $name: value;
	for name, value in str_gmatch(text, "%$([%a_][%w_-]*)%s*:%s*([^;{}\n]+)") do
		local key = "$" .. name
		if vars[key] == nil then
			local color, ref = resolve_color_value(value)
			if color ~= nil then vars[key] = color
			elseif ref then vars[key] = ref end
		end
	end

	for _, raw in ipairs(collect_imports(text)) do
		local path, is_url = resolve_import(raw, base_dir)
		if not path then
		elseif is_url then
			local cached = url_cache[path]
			if cached then
				merge_vars(vars, cached)
			else
				fetch_url_vars(path)
			end
		else
			load_file_vars(path, vars, seen)
		end
	end
end

---Fetch remote CSS/SCSS vars asynchronously.
---@param url string
---@return nil
fetch_url_vars = function(url)
	if url_cache[url] or url_pending[url] then return end
	url_pending[url] = true

	local request = vim.net and vim.net.request
	if not request then
		url_pending[url] = nil
		return
	end

	request(url, { method = "GET" }, function(err, res)
		url_pending[url] = nil
		if err or not res or res.status ~= 200 or type(res.body) ~= "string" then return end
		local vars = {}
		collect_vars_from_text(res.body, vars, {}, nil)
		url_cache[url] = vars
		bump_version()
		invalidate_all()
	end)
end

---@type table<string, number>|nil
local current_deps = nil

---Record a file dependency mtime for current build.
---@param path string
---@param mtime number
---@return nil
local function track_dep(path, mtime)
	if current_deps then current_deps[path] = mtime end
end

---Load local file vars (async read, mtime-cached).
---@param path string
---@param vars witch-colors.vars.Map
---@param seen table<string, boolean>
---@return nil
load_file_vars = function(path, vars, seen)
	path = vim.fs.normalize(path)
	if seen[path] then return end
	seen[path] = true

	local mtime = file.mtime(path)
	track_dep(path, mtime)
	local cached = file_cache[path]
	if cached and cached.mtime == mtime then
		merge_vars(vars, cached.vars)
		return
	end
	file.read_async(path, function(text, mt)
		if not text then
			if file_cache[path] then
				file_cache[path] = nil
				bump_version()
				invalidate_all()
			end
			return
		end

		local local_vars = {}
		collect_vars_from_text(text, local_vars, { [path] = true }, vim.fs.dirname(path))
		local old = file_cache[path]
		file_cache[path] = { mtime = mt or mtime, vars = local_vars }
		if not (old and old.mtime == (mt or mtime)) then
			bump_version()
		end
		invalidate_all()
	end, { single = true })
end

---@type table<integer, { tick: integer, version: integer, deps: table<string, number>, vars: witch-colors.vars.Map }>
local buf_cache = {}

do
	local group = api.nvim_create_augroup("witch-colors.parsers.variables.bufwipeout", { clear = true })
	api.nvim_create_autocmd("BufWipeout", {
		group = group,
		callback = function(args)
			buf_cache[args.buf] = nil
		end,
	})
end

---Check whether cached deps are still fresh.
---@param deps table<string, number>
---@return boolean
local function deps_fresh(deps)
	for path, mtime in pairs(deps) do
		if file.mtime(path) ~= mtime then return false end
	end
	return true
end

---Build variable map for a buffer.
---@param bufnr integer
---@return witch-colors.vars.Map
---@return table<string, number> deps
local function build_var_map(bufnr)
	local lines = api.nvim_buf_get_lines(bufnr, 0, -1, false)
	local text = concat(lines, "\n")
	local vars = {}
	local seen = {}
	local deps = {}
	local name = api.nvim_buf_get_name(bufnr)
	local base_dir = (name ~= "" and vim.fs.dirname(name)) or nil

	local prev_deps = current_deps
	current_deps = deps
	collect_vars_from_text(text, vars, seen, base_dir)
	current_deps = prev_deps

	return vars, deps
end

---Get cached/built variable map for buffer.
---@param bufnr integer
---@return witch-colors.vars.Map
local function get_var_map(bufnr)
	local tick = api.nvim_buf_get_changedtick(bufnr)
	local cached = buf_cache[bufnr]
	if cached and cached.tick == tick and cached.version == vars_version and deps_fresh(cached.deps) then
		return cached.vars
	end

	local vars, deps = build_var_map(bufnr)
	buf_cache[bufnr] = { tick = tick, version = vars_version, deps = deps, vars = vars }
	return vars
end

---Resolve a variable name from buffer scope (current file + imports).
---@param var_name string
---@param bufnr? integer
---@return witch-colors.Color|nil
local function resolve_var_declaration(var_name, bufnr)
	if type(bufnr) ~= "number" or not api.nvim_buf_is_loaded(bufnr) then
		return nil
	end

	local vars = get_var_map(bufnr)
	local value = vars[var_name]
	if type(value) == "string" and str_byte(value, 1) == 36 then -- '$ref'
		value = vars[value]
	end
	if type(value) == "number" then return value end
	if type(value) == "string" and str_byte(value, 1) ~= 36 then return value end
	return nil
end

-- -----------------------------------------------------------------------------
-- Parser API
-- -----------------------------------------------------------------------------

M.pattern = { CSS_VAR_PATTERN, SASS_VAR_PATTERN }

---Resolve a variable usage match.
function M.resolve(_, match, _line, bufnr)
	local captures = match.captures
	local var_name = captures and captures[1]
	if type(var_name) ~= "string" or var_name == "" then
		local v = match.value or ""
		var_name = str_match(v, "var%(%s*(%-%-[%w_-]+)%s*%)") or str_match(v, "%$([%a_][%w_-]*)")
		if var_name and str_sub(v, 1, 1) == "$" then var_name = "$" .. var_name end
	end
	if type(var_name) ~= "string" or var_name == "" then return nil end
	if str_sub(var_name, 1, 2) ~= "--" and str_sub(var_name, 1, 1) ~= "$" then
		var_name = "$" .. var_name
	end

	local color = resolve_var_declaration(var_name, bufnr)
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
end

return M
