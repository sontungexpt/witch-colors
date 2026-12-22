--- Tailwind v4 CSS-first theme/import backend.
---
--- Supported formats:
---   Local .css @theme --color-* tokens and local @import graph
---
--- API:
---   get_palette(bufnr) -> palette, version
---   get_var(bufnr, name) -> string|nil
---
--- @module 'witch-colors.parsers.tailwind.v4'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local api, uv, fs = vim.api, vim.uv or vim.loop, vim.fs
local trim, startswith = vim.trim, vim.startswith
local str_byte = string.byte
local str_find, str_match, str_gmatch = string.find, string.match, string.gmatch
local str_sub, str_lower, str_gsub = string.sub, string.lower, string.gsub

local shared = require("witch-colors.parsers.shared")
local BYTE = shared.BYTE

local lazy = require("witch-colors.util.lazy")

---@module "witch-colors.parsers.tailwind.core"
local core = lazy.require("witch-colors.parsers.tailwind.core")

local M = {}

local TAG = "witch-colors.parsers.tailwind.v4"

local FETCH_DEBOUNCE_MS = 150
local RECHECK_NS = 2 * 1e9

local PALETTE = lazy.require("witch-colors.parsers.tailwind.palette")

---@class(private) witch-colors.parsers.Tailwind.V4Source
---@field palette witch-colors.parsers.Tailwind.Palette Parsed local @theme color tokens from this file.
---@field imports string[] Resolved local .css import paths discovered in this file.
---@field v4 boolean True if this file marks/uses Tailwind v4 syntax (@theme or tailwindcss import).

---@class(private) witch-colors.parsers.Tailwind.V4Graph
---@field palette witch-colors.parsers.Tailwind.Palette
---@field sources table<string, witch-colors.parsers.Tailwind.V4Source|false>
---@field uses_v4 boolean
---@field fully_loaded boolean

---@class(private) witch-colors.parsers.Tailwind.V4Scan
---@field tick integer Buffer changedtick when scanned.
---@field name string Buffer name when scanned.
---@field at integer Scan timestamp (uv.hrtime) for periodic recheck.
---@field roots string[] Local .css import roots for this buffer.
---@field theme? witch-colors.parsers.Tailwind.Palette Local @theme palette parsed from the current CSS buffer (if any).
---@field v4 boolean True if current CSS buffer itself is a v4 source.

---@class(private) witch-colors.parsers.Tailwind.V4Load
---@field scheduled boolean
---@field loading boolean
---@field pending integer
---@field at integer

---Global parsed stylesheet cache by normalized path (owned/invalidated via util.file).
---@type table<string, witch-colors.parsers.Tailwind.V4Source>
local source_cache = {}

---Composed import-graph cache by entrypoint path.
---@type table<string, witch-colors.parsers.Tailwind.V4Graph>
local graph_cache = {}

---Async load state by entrypoint path.
---@type table<string, witch-colors.parsers.Tailwind.V4Load>
local path_loads = {}

---Minimal per-buffer dependency index (for invalidation): bufnr -> dep paths.
---@type table<integer, table<string, true>>
local buf_state = core.create_buffer_state()

---@module "witch-colors.util.file"
local file = lazy.require("witch-colors.util.file", function(module)
	module.register_derived(source_cache)
end)

-- Sentinel for missing/unreadable files (resolved to empty result, no imports).
---@type witch-colors.parsers.Tailwind.V4Source
local MISSING_SOURCE = { palette = core.EMPTY_PALETTE, imports = {}, v4 = false }

-- -----------------------------------------------------------------------------
-- CSS parsing
-- -----------------------------------------------------------------------------

---Parse @theme color declarations (`--color-*`) and color namespace resets.
---@param body string Raw @theme block body (without braces)
---@param palette witch-colors.parsers.Tailwind.Palette Palette to mutate in place
local function parse_theme(body, palette)
	for name, value in str_gmatch(body .. ";", "(%-%-[^%s:;{}]+)%s*:%s*([^;]-)%s*;") do
		if name == "--*" or str_sub(name, 1, 8) == "--color-" then
			value = trim(str_gsub(value, "%s*!%a+$", ""))
			local initial = str_lower(value) == "initial"

			local namespace = str_match(name, "^%-%-color%-(.-)%*$")
			if initial and (namespace or name == "--*") then
				core.reset(palette, namespace or "")
			else
				local key = str_match(name, "^%-%-color%-(.+)$")
				if key and value ~= "" then
					palette.colors[key] = not initial and value
				end
			end
		end
	end
end

---Find the closing brace for an @theme block, ignoring braces in strings.
---@param text string Full CSS text
---@param open integer Byte index of the opening `{`
---@return integer close_index Byte index of matching `}` (or `#text + 1` when unterminated)
local function find_block_end(text, open)
	local depth, pos, quote = 1, open + 1, nil
	local len = #text

	while pos <= len do
		local char = str_byte(text, pos)
		if quote then
			if char == BYTE.BACKSLASH then
				pos = pos + 2
			else
				if char == quote then
					quote = nil
				end
				pos = pos + 1
			end
		elseif char == BYTE.SINGLE_QUOTE or char == BYTE.DOUBLE_QUOTE then
			quote, pos = char, pos + 1
		elseif char == BYTE.OPEN_BRACE then
			depth, pos = depth + 1, pos + 1
		elseif char == BYTE.CLOSE_BRACE then
			depth, pos = depth - 1, pos + 1
		else
			pos = pos + 1
		end

		if depth == 0 then
			return pos - 1
		end
	end

	return len + 1
end

---Parse a CSS stylesheet for Tailwind v4 signals (@import / @theme).
---@param text string CSS source text
---@return witch-colors.parsers.Tailwind.Palette palette Local @theme color palette (or EMPTY_PALETTE)
---@return string[] imports Raw @import specifiers (non-tailwindcss only)
---@return boolean is_v4 True when v4 syntax is detected
local function parse_css(text)
	local has_import = str_find(text, "@import", 1, true)
	local has_theme = str_find(text, "@theme", 1, true)
	if not has_import and not has_theme then
		return core.EMPTY_PALETTE, {}, false
	end

	if str_find(text, "/*", 1, true) then
		text = str_gsub(text, "/%*.-%*/", " ")
	end

	local imports, is_v4 = {}, false

	if has_import then
		for statement in str_gmatch(text, "@import%f[^%w%-]([^;]-);") do
			local path = str_match(statement, "^%s*url%(%s*['\"]?([^'\")]+)")
				or str_match(statement, "^%s*['\"]([^'\"]+)")
				or str_match(statement, "^%s*([^%s'\"();]+)")
			if path then
				path = vim.trim(path)
				local lowered = str_lower(path)
				if lowered == "tailwindcss" or vim.startswith(lowered, "tailwindcss/") then
					is_v4 = true
				else
					imports[#imports + 1] = path
				end
			end
		end
	end

	local palette = core.EMPTY_PALETTE
	if has_theme then
		local pos = 1
		while true do
			local _, open = str_find(text, "@theme%f[^%w_%-][^{;]*{", pos)
			if not open then break end
			local close = find_block_end(text, open)
			if palette == core.EMPTY_PALETTE then palette = core.create_palette() end
			parse_theme(str_sub(text, open + 1, close - 1), palette)
			is_v4 = true
			pos = close + 1
		end
	end

	return palette, imports, is_v4
end

---Resolve local stylesheet @import references to normalized absolute .css paths.
---@param raws string[] Raw import paths from CSS (may include query/fragment)
---@param base string Absolute path of the importing CSS file
---@return string[] resolved Normalized local .css paths (deduped, in order)
local function resolve_imports(raws, base)
	local out = {}
	if base == "" then return out end

	local seen = {}
	local dir = fs.dirname(fs.normalize(base))
	for i = 1, #raws do
		local raw = trim(((str_match(raws[i], "^[^?#]*")) or ""))
		if raw ~= "" and str_match(raw, "%.css$") and not str_find(raw, "^//") and not str_find(raw, "^[%a][%w+.-]*:") then
			local path = str_byte(raw, 1) == BYTE.SLASH and fs.normalize(raw) or fs.normalize(dir .. "/" .. raw)
			if not seen[path] then
				seen[path] = true
				out[#out + 1] = path
			end
		end
	end

	return out
end

-- -----------------------------------------------------------------------------
-- Buffer scan (live overlay)
-- -----------------------------------------------------------------------------

---Scan buffer text for local @theme/imported stylesheet candidates.
---@param bufnr integer Buffer handle
---@return witch-colors.parsers.Tailwind.V4Scan scan Snapshot of buffer roots/theme/v4 markers
local function build_scan(bufnr)
	local name = api.nvim_buf_get_name(bufnr)
	local path = name ~= "" and fs.normalize(name) or ""

	local roots = {} ---@type string[]
	local theme ---@type witch-colors.parsers.Tailwind.Palette|nil
	local is_v4 = false

	-- v4 is CSS-first: only parse CSS buffers for @theme/@import.
	if str_match(path, "%.css$") then
		local text = table.concat(api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
		local imports
		theme, imports, is_v4 = parse_css(text)
		roots = resolve_imports(imports, path)
	end

	---@type witch-colors.parsers.Tailwind.V4Scan
	return {
		tick = api.nvim_buf_get_changedtick(bufnr),
		name = name,
		at = uv.hrtime(),
		roots = roots,
		theme = theme,
		v4 = is_v4,
	}
end

---Per-buffer scan cache; reuses scan when tick/name unchanged and TTL not expired.
---@type fun(bufnr: integer, build: fun(bufnr: integer, prev: witch-colors.parsers.Tailwind.V4Scan|nil): witch-colors.parsers.Tailwind.V4Scan): witch-colors.parsers.Tailwind.V4Scan
local buffer_scan = core.create_buffer_scan(RECHECK_NS)

-- -----------------------------------------------------------------------------
-- Source/graph cache
-- -----------------------------------------------------------------------------

---Parse one stylesheet file into a cached source node.
---@param path string Absolute stylesheet path
---@param text string|nil File contents, or nil when missing/unreadable
---@return witch-colors.parsers.Tailwind.V4Source source Parsed source node (or MISSING_SOURCE)
local function parse_source(path, text)
	if text == nil then
		return MISSING_SOURCE
	end

	local palette, imports, is_v4 = parse_css(text)
	return {
		palette = palette,
		imports = resolve_imports(imports, path),
		v4 = is_v4,
	}
end

---Check whether a composed graph still matches current `source_cache` objects.
---@param graph witch-colors.parsers.Tailwind.V4Graph Composed graph snapshot
---@return boolean fresh True when all dependency source objects are unchanged
local function is_graph_fresh(graph)
	for path, source in pairs(graph.sources) do
		if (source_cache[path] or false) ~= source then
			return false
		end
	end
	return true
end

---Collect and merge an import graph (DFS) into a palette.
---@param path string Stylesheet path to visit
---@param stack table<string, boolean> Current recursion stack (cycle guard)
---@param into witch-colors.parsers.Tailwind.Palette Destination palette to merge into
---@param sources table<string, witch-colors.parsers.Tailwind.V4Source|false> Dependency snapshot map to fill
---@return boolean loaded True when all visited dependencies were available
---@return boolean is_v4 True when any visited source indicates v4
local function collect_graph(path, stack, into, sources)
	local source = source_cache[path]
	sources[path] = source or false

	if stack[path] then
		return true, false
	end
	if not source then
		return false, false
	end

	stack[path] = true
	local loaded, is_v4 = true, source.v4
	local imports = source.imports
	for i = 1, #imports do
		local child_loaded, child_v4 = collect_graph(imports[i], stack, into, sources)
		loaded, is_v4 = loaded and child_loaded, is_v4 or child_v4
	end
	core.merge(into, source.palette)
	stack[path] = nil

	return loaded, is_v4
end

---Compose an entrypoint import graph from cached file sources.
---@param path string Entrypoint stylesheet path
---@return witch-colors.parsers.Tailwind.V4Graph graph Composed graph snapshot
local function compose_graph(path)
	local composed = core.create_palette()
	local sources = {} ---@type table<string, witch-colors.parsers.Tailwind.V4Source|false>
	local fully_loaded, is_v4 = collect_graph(path, {}, composed, sources)
	return { palette = composed, sources = sources, uses_v4 = is_v4, fully_loaded = fully_loaded }
end

-- -----------------------------------------------------------------------------
-- Async graph loading
-- -----------------------------------------------------------------------------

---Invalidate buffers whose dependency snapshot includes a changed path.
---@param changed_path string Source path that changed/missing state changed
local function invalidate_dependent_buffers(changed_path)
	local lifecycle = require("witch-colors.lifecycle")
	for bufnr, deps in pairs(buf_state) do
		if not api.nvim_buf_is_valid(bufnr) then
			buf_state[bufnr] = nil
		elseif deps[changed_path] then
			lifecycle.invalidate(bufnr)
		end
	end
end

---Finish one async load pass for an entrypoint graph.
---@param root string Entrypoint stylesheet path
---@param load witch-colors.parsers.Tailwind.V4Load Mutable load state for the entrypoint
local function finish_graph_load(root, load)
	load.pending = load.pending - 1
	if load.pending ~= 0 then
		return
	end

	load.loading = false
	local graph = graph_cache[root]
	if not graph or not graph.fully_loaded or not is_graph_fresh(graph) then
		graph_cache[root] = compose_graph(root)
		invalidate_dependent_buffers(root)
	end
end

---Async-load a stylesheet and recursively queue its imports.
---@param root string Entrypoint stylesheet path (graph owner)
---@param path string Current stylesheet path to read
---@param seen table<string, boolean> Visited paths for this load pass
---@param opts { single: string } util.file.read_async options
---@param load witch-colors.parsers.Tailwind.V4Load Mutable load state for the entrypoint
local function load_source_graph(root, path, seen, opts, load)
	if seen[path] then
		return
	end
	seen[path] = true
	load.pending = load.pending + 1

	file.read_async(path, function(_, text)
		local source = source_cache[path]
		local missing = text == nil

		-- The file module owns positive/negative filesystem caching and clears
		-- source_cache when a file changes or a previously missing file appears.
		if missing then
			if source ~= MISSING_SOURCE then
				source_cache[path] = MISSING_SOURCE
				graph_cache[root] = nil
				invalidate_dependent_buffers(path)
			end
			source = MISSING_SOURCE
		elseif not source or source == MISSING_SOURCE then
			source = parse_source(path, text)
			source_cache[path] = source
			graph_cache[root] = nil
			invalidate_dependent_buffers(path)
		end

		local src = source or MISSING_SOURCE
		local imports = src.imports
		for i = 1, #imports do
			load_source_graph(root, imports[i], seen, opts, load)
		end

		finish_graph_load(root, load)
	end, opts)
end

---Debounced async refresh for an entrypoint graph (loads missing/stale sources).
---@param root string Entrypoint stylesheet path
local refresh_graph = require("witch-colors.util.debounce").keyed(function(root)
	local load = path_loads[root]
	if not load then return end
	load.scheduled = false
	if load.loading then return end

	load.loading, load.pending = true, 1 -- sentinel while roots are queued
	local seen = {}
	local opts = { single = TAG .. ":" .. root }
	load_source_graph(root, root, seen, opts, load)
	finish_graph_load(root, load)
end, FETCH_DEBOUNCE_MS)

---Get a fresh composed graph for an entrypoint, scheduling async refresh when needed.
---@param root string Entrypoint stylesheet path
---@return witch-colors.parsers.Tailwind.V4Graph graph Composed graph snapshot (may be partially loaded)
local function ensure_graph(root)
	local graph = graph_cache[root]
	if not graph or not is_graph_fresh(graph) then
		graph = compose_graph(root)
		graph_cache[root] = graph
	end

	local load = path_loads[root]
	local now = uv.hrtime()
	local needs_refresh = not graph.fully_loaded
		or not load
		or load.at == 0
		or (now - load.at >= RECHECK_NS)

	if needs_refresh and (not load or (not load.loading and not load.scheduled)) then
		if not load then
			load = { scheduled = false, loading = false, pending = 0, at = 0 }
			path_loads[root] = load
		end
		load.at = now
		load.scheduled = true
		refresh_graph(root)
	end

	return graph
end

-- -----------------------------------------------------------------------------
-- Public API
-- -----------------------------------------------------------------------------

---Return composed v4 palette for buffer. State is "pending" while deps load, "none" when no v4 root applies.
---@param bufnr integer Buffer handle
---@return witch-colors.parsers.Tailwind.Palette palette
---@return "v4"|"pending"|"none" state
function M.get_palette(bufnr)
	local scan = buffer_scan(bufnr, build_scan)

	-- Fast path: no v4 markers and no local import graph.
	if not scan.v4 and next(scan.roots) == nil then
		buf_state[bufnr] = nil
		return core.EMPTY_PALETTE, "none"
	end

	local roots = scan.roots

	-- Fast path: single root and no live buffer @theme overlay.
	if not scan.theme and #roots == 1 then
		local graph = ensure_graph(roots[1])
		local deps = {} ---@type table<string, true>
		for dep in pairs(graph.sources) do
			deps[dep] = true
		end
		buf_state[bufnr] = deps

		local uses_v4 = scan.v4 or graph.uses_v4
		if uses_v4 then
			return graph.palette, "v4"
		end
		if not graph.fully_loaded then
			return graph.palette, "pending"
		end
		return graph.palette, "none"
	end

	local composed = core.create_palette()
	local deps = {} ---@type table<string, true>
	local fully_loaded, uses_v4 = true, scan.v4

	for i = 1, #roots do
		local root = roots[i]
		local graph = ensure_graph(root)
		for dep in pairs(graph.sources) do
			deps[dep] = true
		end
		core.merge(composed, graph.palette)
		fully_loaded = fully_loaded and graph.fully_loaded
		uses_v4 = uses_v4 or graph.uses_v4
	end

	if scan.theme then
		core.merge(composed, scan.theme)
	end

	buf_state[bufnr] = next(roots) ~= nil and deps or nil

	if uses_v4 then
		return composed, "v4"
	end
	if not fully_loaded then
		return composed, "pending"
	end
	return composed, "none"
end

---Resolve a Tailwind v4 `--color-*` variable for the CSS var parser (raw value).
---@param bufnr integer Buffer handle
---@param name string CSS variable name (e.g. "--color-brand")
---@return string|nil value Raw color value, or nil when not resolved
function M.get_var(bufnr, name)
	local key = str_match(name, "^%-%-color%-(.+)$")
	if not key then
		return nil
	end

	local palette, state = M.get_palette(bufnr)
	if state ~= "v4" then
		return nil
	end

	local value = palette.colors[key]
	if value == nil and not core.is_color_reset(palette, key) then
		value = PALETTE[key]
	end

	if type(value) == "number" then
		return ("#%06x"):format(value)
	end
	if type(value) == "string" then
		return value
	end
	return nil
end

return M
