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

local shared = require("witch-colors.parsers.shared")
local lazy = require("witch-colors.util.lazy")
local BYTE = shared.BYTE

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

---@class(private) witch-colors.parsers.Tailwind.V4ScanResult
---@field palette witch-colors.parsers.Tailwind.Palette Composed palette (local theme + imported themes).
---@field sources table<string, witch-colors.parsers.Tailwind.V4Source|false> Dependency snapshot (path -> source object/false) used for freshness checks.
---@field uses_v4 boolean True if any walked source indicates v4.
---@field fully_loaded boolean True when all discovered imports were loaded (no missing/pending deps).

---@class(private) witch-colors.parsers.Tailwind.V4Scan
---@field tick integer Buffer changedtick when scanned.
---@field name string Buffer name/path when scanned.
---@field at integer Scan timestamp (uv.hrtime) for periodic recheck.
---@field roots string[] Local .css import roots for this buffer.
---@field theme? witch-colors.parsers.Tailwind.Palette Local @theme palette parsed from the current CSS buffer (if any).
---@field v4 boolean True if current CSS buffer itself is a v4 source.
---@field result? witch-colors.parsers.Tailwind.V4ScanResult Last composed result (reused/invalidated).

---@class(private) witch-colors.parsers.Tailwind.V4Request
---@field scan witch-colors.parsers.Tailwind.V4Scan Latest scan this request is loading/computing for.
---@field scheduled boolean Debounced refresh is queued.
---@field loading boolean Async import-graph load is in progress.
---@field pending integer Number of in-flight file reads (+1 sentinel while roots are queued).
---@field at integer Last refresh/start timestamp (uv.hrtime) for throttling.

---Active per-buffer async load/request state.
---@type table<integer, witch-colors.parsers.Tailwind.V4Request>
local requests = {}

---Global parsed stylesheet cache by normalized path (owned/invalidated via util.file).
---@type table<string, witch-colors.parsers.Tailwind.V4Source>
local source_cache = {}

---@module "witch-colors.util.file"
local file = lazy.require("witch-colors.util.file", function(module)
    module.register_derived(source_cache)
end)

-- Sentinel for missing/unreadable files (resolved to empty result, no imports).
---@type witch-colors.parsers.Tailwind.V4Source
local MISSING_SOURCE = { palette = core.EMPTY_PALETTE, imports = {}, v4 = false }

---Parse @theme color declarations (`--color-*`) and color namespace resets.
---@param body string
---@param palette witch-colors.parsers.Tailwind.Palette
local function parse_theme(body, palette)
    for name, value in (body .. ";"):gmatch("(%-%-[^%s:;{}]+)%s*:%s*([^;]-)%s*;") do
        if name == "--*" or name:sub(1, 8) == "--color-" then
            value = trim(value:gsub("%s*!%a+$", ""))
            local initial = value:lower() == "initial"

            local namespace = name:match("^%-%-color%-(.-)%*$")
            if initial and (namespace or name == "--*") then
                core.reset(palette, namespace or "")
            else
                local key = name:match("^%-%-color%-(.+)$")
                if key and value ~= "" then
                    palette.colors[key] = not initial and value
                end
            end
        end
    end
end

---Find the closing brace for an @theme block, ignoring braces in strings.
---@param text string
---@param open integer Opening brace position.
---@return integer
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

---@param text string
---@return witch-colors.parsers.Tailwind.Palette palette
---@return string[] imports
---@return boolean is_v4
local function parse_css(text)
    local has_import = text:find("@import", 1, true)
    local has_theme = text:find("@theme", 1, true)
    if not has_import and not has_theme then
        return core.EMPTY_PALETTE, {}, false
    end

    if text:find("/*", 1, true) then
        text = text:gsub("/%*.-%*/", " ")
    end

    local imports, is_v4 = {}, false

    if has_import then
        for statement in text:gmatch("@import%f[^%w%-]([^;]-);") do
            local path = statement:match("^%s*url%(%s*['\"]?([^'\")]+)")
                or statement:match("^%s*['\"]([^'\"]+)")
                or statement:match("^%s*([^%s'\"();]+)")
            if path then
                path = trim(path)
                local lowered = path:lower()
                if lowered == "tailwindcss" or startswith(lowered, "tailwindcss/") then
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
            local _, open = text:find("@theme%f[^%w_%-][^{;]*{", pos)
            if not open then break end
            local close = find_block_end(text, open)
            if palette == core.EMPTY_PALETTE then palette = core.new_palette() end
            parse_theme(text:sub(open + 1, close - 1), palette)
            is_v4 = true
            pos = close + 1
        end
    end

    return palette, imports, is_v4
end

---Resolve local stylesheet @import references to normalized absolute .css paths.
---Existence is checked by async file reads (no pre-stat).
---@param raws string[] Raw import paths from CSS (may include query/fragment)
---@param base string Absolute path of the importing CSS file
---@return string[] resolved Normalized local .css paths (deduped, in order)
local function resolve_imports(raws, base)
    local out = {}
    if base == "" then return out end

    local seen = {}
    local dir = fs.dirname(fs.normalize(base))
    for _, raw in ipairs(raws) do
        raw = trim((raw:match("^[^?#]*") or ""))
        if raw ~= "" and raw:match("%.css$") and not raw:find("^//") and not raw:find("^[%a][%w+.-]*:") then
            local path = raw:byte(1) == BYTE.SLASH and fs.normalize(raw) or fs.normalize(dir .. "/" .. raw)
            if not seen[path] then
                seen[path] = true
                out[#out + 1] = path
            end
        end
    end

    return out
end



---Shallow string-list equality (same order).
---@param a string[]
---@param b string[]
---@return boolean
local function same_list(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

---Scan buffer text for local @theme/imported stylesheet candidates.
---Reuses previous composed result when entrypoint roots and local theme are unchanged.
---@param bufnr integer Buffer handle
---@param prev? witch-colors.parsers.Tailwind.V4Scan Previous scan to reuse composed result from
---@return witch-colors.parsers.Tailwind.V4Scan scan New scan snapshot
local function build_scan(bufnr, prev)
    local tick = api.nvim_buf_get_changedtick(bufnr)
    local name = api.nvim_buf_get_name(bufnr)
    local path = name ~= "" and fs.normalize(name) or ""

    local roots = {} ---@type string[]
    local theme ---@type witch-colors.parsers.Tailwind.Palette|nil
    local is_v4 = false

    -- v4 is CSS-first: only parse CSS buffers for @theme/@import.
    if path:match("%.css$") then
        local text = table.concat(api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
        local imports
        theme, imports, is_v4 = parse_css(text)
        roots = resolve_imports(imports, path)
    end

    ---@type witch-colors.parsers.Tailwind.V4Scan
    local scan = {
        tick = tick,
        name = name,
        at = uv.hrtime(),
        roots = roots,
        theme = theme,
        v4 = is_v4,
    }

    if prev and not theme and not prev.theme and same_list(prev.roots, roots) then
        scan.result = prev.result
    end

    return scan
end

---Per-buffer scan cache; reuses scan when tick/name unchanged and TTL not expired.
---@type fun(bufnr: integer, build: fun(bufnr: integer, prev: witch-colors.parsers.Tailwind.V4Scan|nil): witch-colors.parsers.Tailwind.V4Scan): witch-colors.parsers.Tailwind.V4Scan
local buffer_scan = core.create_buffer_scan(RECHECK_NS)

---Parse one stylesheet file into a cached source node (palette/imports/v4 marker).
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

---Request is still the active one for the same buffer snapshot.
---@param bufnr integer Buffer handle
---@param request witch-colors.parsers.Tailwind.V4Request Request to validate
---@return boolean current True if request still matches current buffer state
local function is_current(bufnr, request)
    return requests[bufnr] == request
        and api.nvim_buf_is_valid(bufnr)
        and request.scan.tick == api.nvim_buf_get_changedtick(bufnr)
        and request.scan.name == api.nvim_buf_get_name(bufnr)
end

---Composed result is valid only if every dependency still points to the same source object.
---@param result witch-colors.parsers.Tailwind.V4ScanResult Composed scan result to validate
---@return boolean fresh True when all dependency source objects are unchanged
local function result_is_fresh(result)
    for path, source in pairs(result.sources) do
        if (source_cache[path] or false) ~= source then
            return false
        end
    end
    return true
end

---Invalidate other buffers whose composed dependency snapshot includes a changed path.
---@param path string Changed stylesheet path
---@param origin? witch-colors.parsers.Tailwind.V4Request Request that triggered the change (skipped)
local function invalidate_dependents(path, origin)
    local current = source_cache[path] or false

    for bufnr, request in pairs(requests) do
        if request ~= origin then
            local result = request.scan.result
            local previous = result and result.sources[path]
            if previous ~= nil and previous ~= current then
                if is_current(bufnr, request) then
                    require("witch-colors.lifecycle").invalidate(bufnr)
                else
                    requests[bufnr] = nil
                end
            end
        end
    end
end

---Finish one async load pass; invalidate when the composed result is stale/incomplete.
---@param bufnr integer Buffer handle
---@param request witch-colors.parsers.Tailwind.V4Request Active request being completed
local function finish_load(bufnr, request)
    request.pending = request.pending - 1
    if request.pending ~= 0 then
        return
    end

    request.loading = false
    if is_current(bufnr, request) then
        local result = request.scan.result
        if not result or not result.fully_loaded or not result_is_fresh(result) then
            require("witch-colors.lifecycle").invalidate(bufnr)
        end
    end
end

---Walk the import graph (DFS) and merge reachable palettes in import order.
---`sources` records the exact dependency snapshot used for freshness checks.
---@param path string Stylesheet path to visit
---@param stack table<string, boolean> Current recursion stack (cycle guard)
---@param into witch-colors.parsers.Tailwind.Palette Destination palette to merge into
---@param sources table<string, witch-colors.parsers.Tailwind.V4Source|false> Dependency snapshot map to fill
---@return boolean loaded True when all visited dependencies were available
---@return boolean is_v4 True when any visited source indicates v4
local function walk_imports(path, stack, into, sources)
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
    for _, child in ipairs(source.imports) do
        local child_loaded, child_v4 = walk_imports(child, stack, into, sources)
        loaded, is_v4 = loaded and child_loaded, is_v4 or child_v4
    end
    core.merge(into, source.palette)
    stack[path] = nil

    return loaded, is_v4
end

---Async-load a stylesheet and recursively queue its imports for the active request.
---@param bufnr integer Buffer handle
---@param path string Stylesheet path to load
---@param seen table<string, boolean> Visited paths for this request pass
---@param opts { single: string } file.read_async options (dedupe key)
---@param request witch-colors.parsers.Tailwind.V4Request Active request
local function load_tree(bufnr, path, seen, opts, request)
    if seen[path] or not is_current(bufnr, request) then
        return
    end
    seen[path] = true
    request.pending = request.pending + 1

    file.read_async(path, function(_, text)
        local source = source_cache[path]
        local missing = text == nil

        -- The file module owns positive/negative filesystem caching and clears
        -- source_cache when a file changes or a previously missing file appears.
        if missing then
            if source ~= MISSING_SOURCE then
                source_cache[path] = MISSING_SOURCE
                invalidate_dependents(path, request)
            end
            source = MISSING_SOURCE
        elseif not source or source == MISSING_SOURCE then
            source = parse_source(path, text)
            source_cache[path] = source
            invalidate_dependents(path, request)
        end

        -- The result remains useful globally, but a stale request must not
        -- continue following imports from an obsolete entrypoint.
        if is_current(bufnr, request) then
            local src = source or MISSING_SOURCE
            for _, child in ipairs(src.imports) do
                load_tree(bufnr, child, seen, opts, request)
            end
        end

        finish_load(bufnr, request)
    end, opts)
end

---Debounced per-buffer refresh: load entrypoint trees, then invalidate on completion.
---@type fun(bufnr: integer, request: witch-colors.parsers.Tailwind.V4Request)
local refresh_sources = require("witch-colors.util.debounce").keyed(function(bufnr, request)
    if requests[bufnr] ~= request then
        return
    end
    request.scheduled = false
    if not is_current(bufnr, request) or request.loading then
        return
    end

    request.loading, request.pending = true, 1 -- Hold a sentinel while roots are queued.
    local seen = {}
    local opts = { single = TAG .. ":" .. tostring(request) }

    for _, path in ipairs(request.scan.roots) do
        load_tree(bufnr, path, seen, opts, request)
    end

    finish_load(bufnr, request)
end, FETCH_DEBOUNCE_MS, { buffer = true })

---Get/create the active request for a buffer; reset when entrypoint roots change.
---@param bufnr integer Buffer handle
---@param scan witch-colors.parsers.Tailwind.V4Scan Current scan snapshot
---@return witch-colors.parsers.Tailwind.V4Request request Active request for the buffer
local function get_request(bufnr, scan)
    local request = requests[bufnr]
    if not request or not same_list(request.scan.roots, scan.roots) then
        request = { scan = scan, scheduled = false, loading = false, pending = 0, at = 0 }
        requests[bufnr] = request
    else
        request.scan = scan
    end
    return request
end

---Return composed v4 palette for buffer. State is "pending" while deps load, "none" when no v4 root applies.
---@param bufnr integer Buffer handle
---@return witch-colors.parsers.Tailwind.Palette palette Composed palette for this buffer
---@return "v4"|"pending"|"none" state Resolution state
function M.get_palette(bufnr)
    local scan = buffer_scan(bufnr, build_scan)

    -- Fast path: no v4 markers and no local import graph.
    if not scan.v4 and next(scan.roots) == nil then
        requests[bufnr] = nil
        return core.EMPTY_PALETTE, "none"
    end

    local request
    if next(scan.roots) ~= nil then
        request = get_request(bufnr, scan)
    else
        -- Replacing the root set invalidates any callbacks from an older scan.
        requests[bufnr] = nil
    end

    local result = scan.result
    if not result or not result_is_fresh(result) then
        local composed = core.new_palette()
        local sources = {} ---@type table<string, witch-colors.parsers.Tailwind.V4Source|false>
        local fully_loaded, has_v4 = true, scan.v4

        for _, path in ipairs(scan.roots) do
            local loaded, is_v4 = walk_imports(path, {}, composed, sources)
            fully_loaded, has_v4 = fully_loaded and loaded, has_v4 or is_v4
        end

        if scan.theme then
            core.merge(composed, scan.theme)
        end

        result = { palette = composed, sources = sources, uses_v4 = has_v4, fully_loaded = fully_loaded }
        scan.result = result
    end

    if request then
        local now = uv.hrtime()
        if not request.loading and not request.scheduled
            and (not result.fully_loaded or request.at == 0 or now - request.at >= RECHECK_NS)
        then
            request.at = now
            request.scheduled = true
            refresh_sources(bufnr, request)
        end
    end

    if result.uses_v4 then
        return result.palette, "v4"
    end
    if not result.fully_loaded then
        return result.palette, "pending"
    end
    return result.palette, "none"
end

---Resolve a Tailwind v4 `--color-*` variable for the CSS var parser (raw value).
---@param bufnr integer Buffer handle
---@param name string CSS variable name (e.g. "--color-brand")
---@return string|nil value Raw color value, or nil when not resolved
function M.get_var(bufnr, name)
    local key = name:match("^%-%-color%-(.+)$")
    if not key then
        return nil
    end

    local palette, state = M.get_palette(bufnr)
    if state ~= "v4" then
        return nil
    end

    local value = palette.colors[key]
    if value == nil and not core.is_reset(palette, key) then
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

api.nvim_create_autocmd("BufWipeout", {
    group = api.nvim_create_augroup(TAG .. ".requests", { clear = true }),
    callback = function(args)
        requests[args.buf] = nil
    end,
})

return M
