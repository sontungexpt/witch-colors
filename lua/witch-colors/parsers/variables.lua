--- CSS/Sass variable usage parser.
---
--- Supported:
---   var(--name)
---   var(--name, fallback)  (fallback not resolved; declaration value is used)
---   $name                  (Sass/SCSS variable usage)
---
--- Resolution scope:
---   current buffer + explicit @import/@use/@forward chain only.
---
--- Caching:
---   - buffer text/result: shared buffer_scan (tick-keyed, BufWipeout-safe)
---   - file content: util.file (stat+size cache, derived invalidation)
---   - URL content: util.net (content cache, derived invalidation)
---
--- Exports:
---   pattern -> string[]
---   resolve(parser, match, line, bufnr, row) -> mark|nil

local api = vim.api
local trim = vim.trim

local str_byte, str_sub, str_lower = string.byte, string.sub, string.lower
local str_find, str_match = string.find, string.match

local util = require("witch-colors.parsers.shared")
local file = require("witch-colors.util.file")
local net = require("witch-colors.util.net")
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

local PARSER_TAG = "witch-colors.parsers.variables"

local CSS_VAR_PATTERN = "[vV][aA][rR]%(%s*(%-%-[%w_-]+)%s*[,)]"
local SASS_VAR_PATTERN = "(%$[%a_][%w_-]*)"

-- A declaration head: boundary (`;`, `{` or newline), optional space, name, `:`,
-- optional space. Captures the name and the position where the value starts.
-- Candidates start with `-` or `$`; `-vendor-prop:` heads are filtered out later.
local DECL_PATTERN = "[;{\n]%s*([%-$][%w_-]*)%s*:%s*()"

-- Targets accepted after @import / @use / @forward. Each returns (path, next_pos).
local IMPORT_TARGETS = {
    '^%s*"([^"\n]+)"()',                        -- "path"
    "^%s*'([^'\n]+)'()",                        -- 'path'
    '^%s*[uU][rR][lL]%(%s*"([^"\n]+)"%s*%)()',  -- url("path")
    "^%s*[uU][rR][lL]%(%s*'([^'\n]+)'%s*%)()",  -- url('path')
    "^%s*[uU][rR][lL]%(%s*([^%s'\")]+)%s*%)()", -- url(path)
}
local IMPORT_KEYWORDS = { import = true, use = true, forward = true }

---@alias(private) witch-colors.parsers.variables.VarMap table<string, witch-colors.Color|string|nil>

---@class(private) witch-colors.parsers.variables.Scan
---@field vars witch-colors.parsers.variables.VarMap
---@field imports string[]

-- Source-derived caches, invalidated by the corresponding file/net modules.
-- Reserved for resolving the import chain (`scan.imports`).
---@type table<string, witch-colors.parsers.variables.Scan>
local file_cache = file.register_derived({})

---@type table<string, witch-colors.parsers.variables.Scan>
local url_cache = net.register_derived({})
local source_caches = { file_cache, url_cache }

local buffer_scan = util.create_buffer_scan()

-- -----------------------------------------------------------------------------
-- Declaration values
-- -----------------------------------------------------------------------------

---Find the end of a declaration value.
---Stops at top-level `;`, `}`, newline, or unmatched `)`.
---Respects nested parentheses, quoted strings, and escapes.
---@param text string
---@param pos integer
---@return integer
local function value_end(text, pos)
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

---Trim a declaration value and cut trailing flags (`!default`, `!important`).
---@param value string
---@return string
local function clean_value(value)
    local cleaned = str_match(value, "^(.-)%s*![%a]+%s*$")
    return trim(cleaned or value)
end

---Parse a declaration value as a color or a Sass variable reference.
---@param value string
---@return witch-colors.Color|nil color
---@return string|nil color
---@return string|nil sass_ref
local function resolve_color_value(value)
    if value == "" then
        return nil, nil
    end

    local lower = str_lower(value)

    if str_byte(lower, 1) == BYTE.HASH or str_sub(lower, 1, 2) == "0x" then
        return color_parsers.hex.parse_color(lower), nil
    end

    local named = PALETTE[lower]

    if named ~= nil then
        return named, nil
    end

    local fn = str_match(lower, "^(%a+)%(")
    local parser = fn and color_parsers[fn]

    if parser then
        return parser.parse_color(lower), nil
    end

    if str_find(value, "^%$[%a_][%w_-]*$") then
        return nil, value
    end

    return nil, nil
end

-- -----------------------------------------------------------------------------
-- Import scanning
-- -----------------------------------------------------------------------------

---Read one import target at `pos` (leading whitespace allowed).
---@param text string
---@param pos integer
---@return string|nil path
---@return integer|nil next_pos
local function read_import_target(text, pos)
    for i = 1, #IMPORT_TARGETS do
        local path, next_pos = str_match(text, IMPORT_TARGETS[i], pos)

        if path then
            return path, next_pos
        end
    end
end

---Collect every import target in source order.
---Handles `@import "a", 'b';`, `url(...)`, `@use "x" as y`, `@forward "x" show ...`
---and `@import"a"` (no space).
---@param text string
---@param imports string[]
local function scan_imports(text, imports)
    local pos = 1

    while true do
        local keyword, after = str_match(text, "@([iIuUfF]%a+)()", pos)

        if not keyword then
            return
        end

        pos = after

        if IMPORT_KEYWORDS[str_lower(keyword)] then
            local path, next_pos = read_import_target(text, after)

            while path do
                imports[#imports + 1] = path
                --- @cast next_pos integer
                pos = next_pos

                -- `@import "a", "b"` : another target follows a comma.
                local comma = str_match(text, "^%s*,()", next_pos)

                if not comma then
                    break
                end

                path, next_pos = read_import_target(text, comma)
            end
        end
    end
end

-- -----------------------------------------------------------------------------
-- Source scanning
-- -----------------------------------------------------------------------------

---Scan source text for variable declarations and import targets.
---@param text string
---@param vars witch-colors.parsers.variables.VarMap
---@param imports string[]
local function scan_text(text, vars, imports)
    -- Leading newline so the first declaration also has a boundary.
    text = "\n" .. text

    local pos = 1

    while true do
        local _, _, name, value_start = str_find(text, DECL_PATTERN, pos)

        if not name then
            break
        end

        -- Always skip over the value, even for ignored declarations.
        pos = value_end(text, value_start)

        if vars[name] == nil
            and (str_find(name, "^%-%-.") or str_find(name, "^%$[%a_]"))
        then
            local color, ref = resolve_color_value(clean_value(str_sub(text, value_start, pos - 1)))

            vars[name] = color or ref
        end
    end

    if str_find(text, "@", 1, true) then
        scan_imports(text, imports)
    end
end

---Scan buffer lines or complete file text.
---@param source string|string[]
---@return witch-colors.parsers.variables.VarMap vars
---@return string[] imports
local function parse_source(source)
    local vars, imports = {}, {}
    if type(source) == "table" then
        source = table.concat(source, "\n")
    end
    scan_text(source, vars, imports)
    return vars, imports
end

-- -----------------------------------------------------------------------------
-- Buffer scanning
-- -----------------------------------------------------------------------------

---@param bufnr integer
---@return witch-colors.parsers.variables.Scan
local function build_buffer_scan(bufnr)
    local vars, imports = parse_source(api.nvim_buf_get_lines(bufnr, 0, -1, false))
    return { vars = vars, imports = imports }
end

---Resolve an import relative to a local directory or remote URL.
---@param raw string
---@param base string|nil
---@return string|nil target
---@return boolean is_url
local function resolve_import(raw, base)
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

---@param imports string[]
---@param base string|nil
---@param seen table<string, boolean>
local function prefetch_imports(imports, base, seen)
    for i = 1, #imports do
        local target, is_url = resolve_import(imports[i], base)
        if target then
            seen[target] = true
            if is_url then
                net.read_async(target, function(body)
                    if type(body) ~= "string" then return end
                    --- Already caculated, skip parse.
                    if url_cache[target] then return end
                    local vars, nested_imports = parse_source(body)
                    url_cache[target] = {
                        vars = vars,
                        imports = nested_imports,
                    }
                    prefetch_imports(nested_imports, target, seen)
                    util.invalidate_loaded_buffers()
                end, { single = PARSER_TAG })
            else
                file.read_async(target, function(err, text)
                    if err or type(text) ~= "string" then return end
                    if file_cache[target] then return end
                    local vars, nested_imports = parse_source(text)
                    file_cache[target] = {
                        vars = vars,
                        imports = nested_imports,
                    }
                    prefetch_imports(nested_imports, vim.fs.dirname(target), seen)
                    util.invalidate_loaded_buffers()
                end, { single = PARSER_TAG })
            end
        end
    end
end

---@param vars witch-colors.parsers.variables.VarMap
---@param var_name string
---@return witch-colors.Color|string|nil
local function get_var_value(vars, var_name)
    local value = vars[var_name]

    if value ~= nil then
        return value
    end

    -- Allow CSS var(--name) to fall back to Sass $name.
    local first, second = str_byte(var_name, 1), str_byte(var_name, 2)
    if first == BYTE.HYPHEN and second == BYTE.HYPHEN then
        return vars["$" .. str_sub(var_name, 3)]
    end
end

---Resolve a variable name in buffer scope, following Sass aliases.
---@param var_name string
---@param bufnr integer
---@return witch-colors.Color|string|nil
local function resolve_var_declaration(var_name, bufnr)
    local scan = buffer_scan(bufnr, build_buffer_scan)
    local vars = scan.vars

    local name = api.nvim_buf_get_name(bufnr)
    local base = name ~= "" and vim.fs.dirname(name) or nil

    -- Start asynchronous loading of missing imports.
    local import_seen = {}

    if name ~= "" then
        import_seen[name] = true
    end

    prefetch_imports(scan.imports, base, import_seen)

    local seen

    while true do
        local value = get_var_value(vars, var_name)

        -- Search file and URL caches when missing from the buffer.
        if value == nil then
            for i = 1, #source_caches do
                for _, entry in pairs(source_caches[i]) do
                    value = get_var_value(entry.vars, var_name)

                    if value ~= nil then
                        break
                    end
                end

                if value ~= nil then
                    break
                end
            end
        end

        -- Return any resolved value that is not a Sass reference.
        if type(value) ~= "string" or str_byte(value, 1) ~= BYTE.DOLLAR then
            return value
        end

        -- Detect circular Sass references.
        seen = seen or { [var_name] = true }

        if seen[value] then
            return nil
        end

        seen[value] = true
        var_name = value
    end
end

-- -----------------------------------------------------------------------------
-- Parser API
-- -----------------------------------------------------------------------------

M.pattern = {
    CSS_VAR_PATTERN,
    SASS_VAR_PATTERN,
}

function M.resolve(_, match, _, bufnr)
    local var_name = match.captures[1]
    if type(var_name) ~= "string" then return nil end

    local color = resolve_var_declaration(var_name, bufnr)
    if not color then return nil end

    return {
        color = color,
        col_start = match.col_start,
        col_end = match.col_end,
    }
end

return M
