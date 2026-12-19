--- CSS custom property and Sass/SCSS variable usage parser.
---
--- Supported cases:
---   var(--name)                     -- CSS custom property
---   var(--name, #fff)               -- literal color fallback
---   var(--name, red)                -- named color fallback
---   var(--name, rgb(255 0 0))       -- function color fallback
---   var(--name, $brand)             -- Sass variable fallback
---   var(--name, #{$brand})          -- Sass interpolation fallback
---   var(--name, var(--other))       -- nested var() fallback
---   $name                           -- Sass/SCSS variable usage
---
--- Resolution behavior:
---   - Resolves `--name` / `$name` independently (prefixes are not mixed).
---   - `var(--name, fallback)` uses fallback only when `--name` is missing.
---   - Declared but unsupported values are NOT treated as missing (fallback not used).
---   - Sass direct references are followed (`$a: $b; $b: #abc;`).
---   - Sass interpolation in declarations is supported (`#{$name}`).
---   - Circular Sass references return nil.
---
--- Fallback supports:
---   - Named colors, hex, and supported color functions.
---   - Direct Sass references (`$name`) in var() arguments.
---   - Nested `var()` fallbacks.
---   - Sass interpolation fallbacks (`#{$name}`).
---   - Arbitrary CSS expressions are NOT evaluated.
---
--- Resolution:
---   1. Current buffer.
---   2. Parsed file cache.
---   3. Parsed URL cache.
---
---   Imported sources are loaded asynchronously.
---   File and URL caches are shared across buffers. Lookup is therefore
---   not strictly restricted to the current buffer's import chain.
---
--- Caching:
---   - Buffer scan: shared buffer_scan (changedtick-keyed, BufWipeout-safe).
---   - File content: util.file (stat+size cache, derived invalidation).
---   - URL content: util.net (content cache, derived invalidation).
---   - Import fetch: debounced per buffer, once per buffer scan.
---
--- Notes:
---   - Lightweight static resolution, not a complete CSS cascade or
---     Sass module resolution implementation.
---   - @use namespaces and @forward visibility rules are not evaluated.
---   - CSS inheritance and computed-value-time variable resolution
---     are not implemented.
---   - Import discovery is pattern-based and does not validate filetypes.
---   - CSS comments and strings are not fully parsed by the source scanner.
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil

local require = require
local api = vim.api
local trim = vim.trim

local str_byte, str_sub, str_lower = string.byte, string.sub, string.lower
local str_find, str_match = string.find, string.match

local lifecycle = require("witch-colors.lifecycle")

local util = require("witch-colors.parsers.shared")
local BYTE = util.BYTE
local lazy_require = util.lazy_require
local is_alpha, skip_space = util.is_alpha, util.skip_space


local rgb = require("witch-colors.parsers.rgb")
local hsl = require("witch-colors.parsers.hsl")
local hex = require("witch-colors.parsers.hex")
local css_named = require("witch-colors.parsers.css-named")
local color_parsers = {
    rgb = rgb,
    rgba = rgb,
    hsl = hsl,
    hsla = hsl,
    hwb = require("witch-colors.parsers.hwb"),
    lab = require("witch-colors.parsers.lab"),
    lch = require("witch-colors.parsers.lch"),
    oklab = require("witch-colors.parsers.oklab"),
    oklch = require("witch-colors.parsers.oklch"),
    hsluv = require("witch-colors.parsers.hsluv"),
}

---@class witch-colors.parsers.Var : witch-colors.Parser
local M = {}

local PARSER_TAG = "witch-colors.parsers.var"

-- Wait this long after the last edit before loading imported sources.
local FETCH_DEBOUNCE_MS = 150

local CSS_VAR_PATTERN = "[vV][aA][rR]%(%s*(%-%-[%w_-]+)%s*[,)]"
local SASS_VAR_PATTERN = "(%$[%a_][%w_-]*)"

-- Declaration boundary, variable name and value start position.
-- Only names beginning with `--` or `$` are accepted.
local DECL_PATTERN = "[;{\n]%s*([%-$][%w_-]*)%s*:%s*()"

-- Supported import target formats.
local IMPORT_TARGETS = {
    '^%s*"([^"\n]+)"()',
    "^%s*'([^'\n]+)'()",
    '^%s*[uU][rR][lL]%(%s*"([^"\n]+)"%s*%)()',
    "^%s*[uU][rR][lL]%(%s*'([^'\n]+)'%s*%)()",
    "^%s*[uU][rR][lL]%(%s*([^%s'\")]+)%s*%)()",
}

local IMPORT_KEYWORDS = {
    import = true,
    use = true,
    forward = true,
}

local UNRESOLVED = vim.NIL

---@alias(private) witch-colors.parsers.Var.VarMap table<string, witch-colors.Color|string|vim.NIL>

---@class(private) witch-colors.parsers.Var.Scan
---@field vars witch-colors.parsers.Var.VarMap
---@field imports string[]

---@type table<string, witch-colors.parsers.Var.Scan>
local file_cache = {}

---@type table<string, witch-colors.parsers.Var.Scan>
local url_cache = {}

local source_caches = { file_cache, url_cache }

-- `on_load` runs once, right after the module is first required.
--- @module "witch-colors.util.file"
local file = lazy_require("witch-colors.util.file", function(m)
    m.register_derived(file_cache)
end)

--- @module "witch-colors.util.net"
local net = lazy_require("witch-colors.util.net", function(m)
    m.register_derived(url_cache)
end)

--- @module "witch-colors.util.debounce"
local debounce = lazy_require("witch-colors.util.debounce")

local buffer_scan = util.create_buffer_scan()

-- -----------------------------------------------------------------------------
-- Declaration values
-- -----------------------------------------------------------------------------

---Find the end of a declaration value.
---
---Stops at top-level `;`, `}`, newline or unmatched `)`.
---Respects nested parentheses, quoted strings and escapes.
---@param text string
---@param pos integer
---@return integer end_pos
local function find_value_end(text, pos)
    local len = #text
    local depth = 0
    local quote
    local escaped = false

    while pos <= len do
        local b = str_byte(text, pos)

        if escaped then
            escaped = false
        elseif b == BYTE.BACKSLASH then
            escaped = true
        elseif quote then
            if b == quote then
                quote = nil
            end
        elseif b == BYTE.SINGLE_QUOTE or b == BYTE.DOUBLE_QUOTE then
            quote = b
        elseif b == BYTE.OPEN_ROUND then
            depth = depth + 1
        elseif b == BYTE.CLOSE_ROUND then
            if depth == 0 then
                return pos
            end

            depth = depth - 1
        elseif depth == 0
            and (b == BYTE.SEMICOLON or b == BYTE.CLOSE_BRACE or b == BYTE.LF)
        then
            return pos
        end

        pos = pos + 1
    end

    return len + 1
end

---Trim a declaration value and remove trailing flags.
---
---Examples:
---   #fff !important -> #fff
---   #fff !default   -> #fff
---@param value string
---@return string stripped
local function strip_value_flags(value)
    local stripped = str_match(value, "^(.-)%s*![%a]+%s*$")
    return trim(stripped or value)
end

---Parse a declaration value as a color or a Sass variable reference.
---
---Custom property values only accept Sass references through interpolation:
---   --brand: #{$primary}
---
---Normal Sass expressions and var() fallbacks may use direct references:
---   $brand: $primary
---   color: var(--brand, $primary)
---@param value string
---@param allow_sass_ref boolean
---@return witch-colors.Color|nil color
---@return string|nil sass_ref
local function parse_color_or_sass_ref(value, allow_sass_ref)
    if value == "" then
        return nil, nil
    end

    -- Recognize direct Sass variable interpolation.
    -- This is valid inside both Sass and custom property declarations.
    local interpolation = str_match(value, "^#%{%s*(%$[%a_][%w_-]*)%s*%}$")

    if interpolation then
        return nil, interpolation
    end

    local lower = str_lower(value)
    local b1, b2 = str_byte(lower, 1, 2)

    if b1 == BYTE.HASH or (b1 == BYTE.DIGIT_0 and b2 == BYTE.LOWER_X) then
        return hex.parse_color(lower), nil
    end

    local named = css_named.parse_color(lower)
    if named ~= nil then
        return named, nil
    end

    local fn, body = str_match(lower, "^(%a+)%s*(%b())$")
    local parser = fn and color_parsers[fn]
    if parser and body then
        return parser.parse_color(body), nil
    end

    -- Only evaluate direct Sass references in Sass expressions.
    if allow_sass_ref and str_byte(lower, 1) == BYTE.DOLLAR and str_find(value, "^%$[%a_][%w_-]*$") then
        return nil, value
    end

    return nil, nil
end

-- -----------------------------------------------------------------------------
-- CSS var() parsing
-- -----------------------------------------------------------------------------

---Check whether a byte belongs to a CSS custom property name.
---@param b integer|nil
---@return boolean
local function is_custom_property_name_byte(b)
    return b ~= nil and (
        (b >= BYTE.DIGIT_0 and b <= BYTE.DIGIT_9)
        or is_alpha(b)
        or b == BYTE.HYPHEN
        or b == BYTE.UNDERSCORE
    )
end

---Check whether text contains a var( function at the given byte position.
---@param text string
---@param pos integer
---@return boolean
local function is_var_call_at(text, pos)
    if pos < 1 then
        return false
    end

    local a, b, c, d = str_byte(text, pos, pos + 3)

    return (a == BYTE.LOWER_V or a == BYTE.UPPER_V)
        and (b == BYTE.LOWER_A or b == BYTE.UPPER_A)
        and (c == BYTE.LOWER_R or c == BYTE.UPPER_R)
        and d == BYTE.OPEN_ROUND
end

---Parse one CSS var() expression.
---
---Supports nested parentheses, quoted strings and escaped characters
---inside fallback expressions.
---
---Examples:
---   var(--brand)
---   var(--brand, #ff6600)
---   var(--brand, rgb(255, 102, 0))
---   var(--brand, var(--fallback, blue))
---   var(--brand, $primary)
---
---An incomplete fallback is tolerated while editing.
---@param text string
---@param start integer
---@return string|nil name
---@return string|nil fallback
---@return integer|nil close_pos
---@return integer|nil comma_pos
---@return integer|nil name_start
local function parse_var_call(text, start)
    if not is_var_call_at(text, start) then
        return nil, nil, nil, nil, nil
    end

    local pos = skip_space(text, start + 4)
    local name_start = pos

    -- A CSS custom property must begin with `--`.
    if str_byte(text, pos) ~= BYTE.HYPHEN
        or str_byte(text, pos + 1) ~= BYTE.HYPHEN
    then
        return nil, nil, nil, nil, nil
    end

    pos = pos + 2

    while is_custom_property_name_byte(str_byte(text, pos)) do
        pos = pos + 1
    end

    if pos == name_start + 2 then
        return nil, nil, nil, nil, nil
    end

    local name = str_sub(text, name_start, pos - 1)

    pos = skip_space(text, pos)

    local b = str_byte(text, pos)

    -- var(--name)
    if b == BYTE.CLOSE_ROUND then
        return name, nil, pos, nil, name_start
    end

    -- var(--name, fallback)
    if b ~= BYTE.COMMA then
        return nil, nil, nil, nil, nil
    end

    local comma_pos = pos
    local fallback_start = pos + 1

    pos = fallback_start

    local len = #text
    local depth = 0
    local quote
    local escaped = false

    while pos <= len do
        b = str_byte(text, pos)

        if escaped then
            escaped = false
        elseif b == BYTE.BACKSLASH then
            escaped = true
        elseif quote then
            if b == quote then
                quote = nil
            end
        elseif b == BYTE.SINGLE_QUOTE or b == BYTE.DOUBLE_QUOTE then
            quote = b
        elseif b == BYTE.OPEN_ROUND then
            depth = depth + 1
        elseif b == BYTE.CLOSE_ROUND then
            if depth == 0 then
                return name, trim(str_sub(text, fallback_start, pos - 1)), pos, comma_pos, name_start
            end

            depth = depth - 1
        end

        pos = pos + 1
    end

    -- Incomplete var() expression.
    return name, trim(str_sub(text, fallback_start)), nil, comma_pos, name_start
end

---Read the fallback of the var() call that corresponds to a parser match.
---
---Normally col_start identifies the beginning of var().
---The captured-name position is also checked to accommodate matchers
---that report the captured region instead of the entire match.
---@param line string
---@param match table
---@param expected_name string
---@return string|nil fallback
---@return integer|nil close_pos
---@return integer|nil comma_pos
local function read_fallback_for_match(line, match, expected_name)
    if type(line) ~= "string" or type(match.col_start) ~= "number" then
        return nil, nil, nil
    end

    local col_start = match.col_start

    -- Fast path: match starts at var().
    for offset = 0, 1 do
        local name, fallback, close_pos, comma_pos =
            parse_var_call(line, col_start + offset)

        if name == expected_name then
            return fallback, close_pos, comma_pos
        end
    end

    -- Fallback path: locate the call containing the captured name.
    -- Also handles whitespace between `(` and `--name`.
    local pos = 1

    while true do
        local start = str_find(line, "[vV][aA][rR]%(", pos)

        if not start then
            return nil, nil, nil
        end

        local name, fallback, close_pos, comma_pos, name_start =
            parse_var_call(line, start)

        if name == expected_name
            and (name_start == col_start or name_start == col_start + 1)
        then
            return fallback, close_pos, comma_pos
        end

        pos = start + 1
    end
end

-- -----------------------------------------------------------------------------
-- Import scanning
-- -----------------------------------------------------------------------------

---Read one supported import path at pos.
---
---Patterns are applied to the remaining substring because Lua's `^`
---anchors to the beginning of the complete subject, not the init position.
---@param text string
---@param pos integer
---@return string|nil path
---@return integer|nil next_pos
local function read_import_path(text, pos)
    local remaining = str_sub(text, pos)

    for i = 1, #IMPORT_TARGETS do
        local path, next_pos = str_match(remaining, IMPORT_TARGETS[i])

        if path then
            return path, pos + next_pos - 1
        end
    end

    return nil, nil
end

---Check whether a byte position lies inside a block or line comment.
---@param text string
---@param pos integer
---@return boolean
local function is_in_comment(text, pos)
    -- Block comment: /* ... */
    local from = 1
    while true do
        local s = str_find(text, "/*", from, true)
        if not s or s >= pos then break end
        local _, e = str_find(text, "*/", s + 2, true)
        if not e or pos <= e then return true end
        from = e + 1
    end

    -- Line comment: // ... (SCSS/Less), ignore URL scheme "://".
    local line_start = pos
    while line_start > 1 and str_byte(text, line_start - 1) ~= BYTE.LF do
        line_start = line_start - 1
    end

    local sl = str_find(text, "//", line_start, true)
    if sl and sl < pos and str_byte(text, sl - 1) ~= BYTE.COLON then
        return true
    end

    return false
end

---Collect import paths in source order.
---
---Handles:
---   @import "a", "b";
---   @import url("a");
---   @use "x" as y;
---   @forward "x" show ...;
---   @import"a";
---
---Only paths are collected. Sass namespaces and visibility clauses
---are not interpreted.
---
---Recognition is pattern-based and does not validate filetypes.
---@param text string Source text to scan
---@param imports string[] Output list (append import paths in source order)
---@param pos? integer Start position (defaults to 1)
---@return nil
local function collect_imports(text, imports, pos)
    pos = pos or 1

    while true do
        local keyword, after = str_match(text, "@([iIuUfF]%a+)()", pos)

        if not keyword then
            return
        end

        -- `after` is the byte after keyword; step back over "@<keyword>" to get "@".
        local at_pos = after - #keyword - 1
        pos = after

        if IMPORT_KEYWORDS[str_lower(keyword)] and not is_in_comment(text, at_pos) then
            local path, next_pos = read_import_path(text, after)

            while path do
                imports[#imports + 1] = path
                --- @cast next_pos integer

                pos = next_pos

                -- Another target may follow a comma.
                local comma = str_match(str_sub(text, next_pos), "^%s*,()")

                if not comma then
                    break
                end

                path, next_pos = read_import_path(text, next_pos + comma - 1)
            end
        end
    end
end

-- -----------------------------------------------------------------------------
-- Source scanning
-- -----------------------------------------------------------------------------

---Scan source text for variable declarations and import paths.
---
---Only declarations beginning with `--` or `$` are stored.
---Original prefixes are preserved.
---
---Unsupported values are stored as UNRESOLVED so fallback resolution
---can distinguish them from missing declarations.
---
---Direct Sass references are accepted in Sass variable declarations.
---CSS custom properties accept Sass references only through interpolation.
---@param text string
---@param vars witch-colors.parsers.Var.VarMap
---@param imports string[]
---@return nil
local function scan_declarations_and_imports(text, vars, imports)
    -- Leading newline allows declarations at the start of the source.
    text = "\n" .. text

    local pos = 1

    while true do
        local _, _, name, value_start = str_find(text, DECL_PATTERN, pos)

        if not name then
            break
        end

        -- Always skip the value, including ignored declarations.
        pos = find_value_end(text, value_start)

        if vars[name] == nil
            and (str_find(name, "^%-%-.") or str_find(name, "^%$[%a_]"))
        then
            local is_sass = str_byte(name, 1) == BYTE.DOLLAR

            local color, ref = parse_color_or_sass_ref(
                strip_value_flags(str_sub(text, value_start, pos - 1)),
                is_sass
            )

            vars[name] = color or ref or UNRESOLVED
        end
    end

    local at = str_find(text, "@", 1, true)
    if at then
        collect_imports(text, imports, at)
    end
end

---Parse source text into variable declarations and import paths.
---@param source string|string[]
---@return witch-colors.parsers.Var.VarMap vars
---@return string[] imports
local function parse_source(source)
    local vars, imports = {}, {}

    if type(source) == "table" then
        source = table.concat(source, "\n")
    end

    scan_declarations_and_imports(source, vars, imports)

    return vars, imports
end

-- -----------------------------------------------------------------------------
-- Buffer scanning
-- -----------------------------------------------------------------------------

---Build the cached scan for a buffer.
---@param bufnr integer
---@return witch-colors.parsers.Var.Scan scan
local function build_buffer_scan(bufnr)
    local vars, imports = parse_source(api.nvim_buf_get_lines(bufnr, 0, -1, false))
    return {
        vars = vars,
        imports = imports,
    }
end

-- -----------------------------------------------------------------------------
-- Import resolution
-- -----------------------------------------------------------------------------

---Resolve an import path to a local file path or remote URL.
---
---Supports:
---   - Absolute HTTP(S) URLs.
---   - Protocol-relative URLs.
---   - Absolute local paths.
---   - Relative paths.
---
---Data URLs are ignored.
---@param raw string
---@param base string|nil Directory or URL the import is relative to.
---@return string|nil target
---@return boolean is_url
local function resolve_import_target(raw, base)
    if raw == "" or str_match(raw, "^data:") then
        return nil, false
    end

    if str_match(raw, "^https?://") then
        return raw, true
    end

    local first = str_byte(raw, 1)
    local scheme = base and str_match(base, "^(https?:)")

    -- Protocol-relative URL.
    if first == BYTE.SLASH and str_byte(raw, 2) == BYTE.SLASH then
        return (scheme or "https:") .. raw, true
    end

    if scheme then
        --- @cast base string

        local clean_base = str_match(base, "^([^?#]*)") or base
        local origin = str_match(clean_base, "^(https?://[^/]+)")

        if not origin then
            return nil, false
        end

        -- Absolute URL path.
        if first == BYTE.SLASH then
            return origin .. raw, true
        end

        -- Relative URL path.
        local slash = str_find(clean_base, "/[^/]*$", #origin + 1)
        local dir_end = slash and slash - 1 or #origin

        return str_sub(clean_base, 1, dir_end) .. "/" .. raw, true
    end

    -- Absolute local path.
    if first == BYTE.SLASH then
        return vim.fs.normalize(raw), false
    end

    -- Relative local path.
    if not base or base == "" then
        return nil, false
    end

    return vim.fs.normalize(base .. "/" .. raw), false
end

---Load imports and their nested dependencies asynchronously.
---
---The seen table prevents repeated traversal and import cycles.
---Cached sources are also traversed so their nested imports are not skipped.
---@param bufnr integer Buffer to re-render when a source finishes loading.
---@param imports string[]
---@param base string|nil
---@param seen table<string, boolean>
---@return nil
local function fetch_import_tree(bufnr, imports, base, seen)
    for i = 1, #imports do
        local target, is_url = resolve_import_target(imports[i], base)

        if target and not seen[target] then
            seen[target] = true

            local cache = is_url and url_cache or file_cache
            local cached = cache[target]
            local nested_base = is_url and target or vim.fs.dirname(target)

            if cached then
                -- A cached source may still have imports that have not
                -- been traversed in the current dependency traversal.
                fetch_import_tree(bufnr, cached.imports, nested_base, seen)
            elseif is_url then
                net.read_async(target, function(body)
                    if type(body) ~= "string" then
                        return
                    end

                    -- Another request may have populated the cache first.
                    local entry = url_cache[target]

                    if not entry then
                        local vars, nested_imports = parse_source(body)

                        entry = {
                            vars = vars,
                            imports = nested_imports,
                        }

                        url_cache[target] = entry
                        lifecycle.invalidate(bufnr)
                    end

                    fetch_import_tree(bufnr, entry.imports, target, seen)
                end, { single = PARSER_TAG })
            else
                file.read_async(target, function(err, text)
                    if err or type(text) ~= "string" then
                        return
                    end

                    local entry = file_cache[target]

                    if not entry then
                        local vars, nested_imports = parse_source(text)

                        entry = {
                            vars = vars,
                            imports = nested_imports,
                        }

                        file_cache[target] = entry
                        lifecycle.invalidate(bufnr)
                    end

                    fetch_import_tree(bufnr, entry.imports, vim.fs.dirname(target), seen)
                end, { single = PARSER_TAG })
            end
        end
    end
end

-- -----------------------------------------------------------------------------
-- Import fetch scheduling
-- -----------------------------------------------------------------------------

---Debounced per buffer: runs once, with the latest scan, after edits settle.
---Pending work is cancelled automatically when the buffer is wiped.
---@type fun(bufnr: integer, scan: witch-colors.parsers.Var.Scan)
local fetch_imports_for_buffer = debounce.keyed(function(bufnr, scan)
    if not api.nvim_buf_is_valid(bufnr) then
        return
    end

    local name = api.nvim_buf_get_name(bufnr)
    local base = name ~= "" and vim.fs.dirname(name) or nil
    local seen = name ~= "" and { [name] = true } or {}

    fetch_import_tree(bufnr, scan.imports, base, seen)
end, FETCH_DEBOUNCE_MS, { buffer = true })

-- Scans that already requested an import fetch. Weak keys: freed with the scan.
---@type table<witch-colors.parsers.Var.Scan, true>
local imports_fetch_requested = setmetatable({}, { __mode = "k" })

---Request an import fetch, at most once per buffer scan.
---
---Many matches in one render share the same scan, so only the first call
---schedules work.
---@param bufnr integer
---@param scan witch-colors.parsers.Var.Scan
local function request_imports_fetch(bufnr, scan)
    if imports_fetch_requested[scan] or next(scan.imports) == nil then
        return
    end

    imports_fetch_requested[scan] = true
    fetch_imports_for_buffer(bufnr, scan)
end

-- -----------------------------------------------------------------------------
-- Variable resolution
-- -----------------------------------------------------------------------------

---Look up a variable and follow direct Sass references.
---
---Lookup order:
---   1. Current buffer.
---   2. Parsed file cache.
---   3. Parsed URL cache.
---
---The second return value indicates whether the original variable was
---declared, including declarations with unresolved values or broken aliases.
---
---This distinguishes a missing variable from an existing variable whose
---value cannot be resolved to a color.
---@param bufnr integer
---@param var_name string
---@return witch-colors.Color|nil color
---@return boolean found
local function lookup_variable(bufnr, var_name)
    local scan = buffer_scan(bufnr, build_buffer_scan)
    local vars = scan.vars

    -- Load imported sources in the background (debounced, once per scan).
    request_imports_fetch(bufnr, scan)

    local seen
    local found = false

    while true do
        local value = vars[var_name]

        -- Search file and URL caches when absent from the buffer.
        if value == nil then
            for i = 1, #source_caches do
                for _, entry in pairs(source_caches[i]) do
                    value = entry.vars[var_name]

                    if value ~= nil then
                        break
                    end
                end

                if value ~= nil then
                    break
                end
            end
        end

        -- The original variable or one of its aliases was found.
        if value == nil then
            return nil, found
        end

        found = true

        -- The declaration exists but its value is unsupported.
        if value == UNRESOLVED then
            return nil, true
        end

        -- Return colors and other non-reference values.
        if type(value) ~= "string" or str_byte(value, 1) ~= BYTE.DOLLAR then
            return value, true
        end

        -- Detect circular Sass references.
        seen = seen or { [var_name] = true }

        if seen[value] then
            return nil, true
        end

        seen[value] = true
        var_name = value
    end
end

---Resolve a CSS fallback expression to a color.
---
---Supports:
---   - Named and hex colors.
---   - Supported CSS color functions.
---   - Direct Sass variable references.
---   - Sass interpolation.
---   - Nested var() expressions and nested fallbacks.
---
---Only a complete supported color expression is resolved.
---@param value string
---@param bufnr integer
---@param depth integer
---@return witch-colors.Color|nil color
local function resolve_fallback_color(value, bufnr, depth)
    if depth >= 16 then
        return nil
    end

    value = trim(value)

    if value == "" then
        return nil
    end

    -- Nested CSS var() expression.
    local name, fallback, close_pos = parse_var_call(value, 1)

    if name then
        -- Reject trailing tokens after a complete var() expression.
        if close_pos and trim(str_sub(value, close_pos + 1)) ~= "" then
            return nil
        end

        local color, found = lookup_variable(bufnr, name)

        -- An existing declaration takes precedence, even if unsupported.
        if found then
            return color
        end

        if fallback ~= nil then
            return resolve_fallback_color(fallback, bufnr, depth + 1)
        end

        return nil
    end

    -- Direct color, Sass reference or interpolation.
    local color, ref = parse_color_or_sass_ref(value, true)

    if color then
        return color
    end

    if ref then
        -- Return only the color, not the found status.
        local resolved = lookup_variable(bufnr, ref)
        return resolved
    end

    return nil
end

-- -----------------------------------------------------------------------------
-- Parser API
-- -----------------------------------------------------------------------------

M.pattern = {
    CSS_VAR_PATTERN,
    SASS_VAR_PATTERN,
}

function M.resolve(_, match, line, bufnr)
    local var_name = match.captures[1]
    if type(var_name) ~= "string" then
        return nil
    end

    local color
    local col_end = match.col_end

    if str_byte(var_name, 1) == BYTE.HYPHEN then
        -- CSS custom property: read its optional fallback.
        local fallback, close_pos, comma_pos =
            read_fallback_for_match(line, match, var_name)

        local found
        color, found = lookup_variable(bufnr, var_name)

        -- Only a missing declaration triggers fallback resolution.
        if not found and fallback ~= nil then
            color = resolve_fallback_color(fallback, bufnr, 0)
        end

        -- Extend the matched range through the fallback's closing parenthesis.
        if comma_pos and close_pos and type(col_end) == "number" then
            col_end = col_end + close_pos - comma_pos
        end
    else
        -- Sass variable usage has no CSS fallback semantics.
        color = lookup_variable(bufnr, var_name)
    end

    if not color then
        return nil
    end

    return {
        color = color,
        col_start = match.col_start,
        col_end = col_end,
    }
end

return M
