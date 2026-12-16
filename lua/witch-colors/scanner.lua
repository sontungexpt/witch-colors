local type, pairs, ipairs = type, pairs, ipairs
local getmetatable, setmetatable = getmetatable, setmetatable
local str_find, str_sub, str_byte = string.find, string.sub, string.byte
local tbl_pack = table.pack or vim.F.pack_len
local api = vim.api

local Config = require("witch-colors.config")
local config = Config.current

local M = {}

-- ============================================================================
-- Lazy module specs
-- ============================================================================

--- Metatable `__index`: resolve a missing field from the spec's module.
---
--- @param spec witch-colors.ParserSpec|witch-colors.ProviderSpec
--- @param key any
--- @return any
local function lazy_index(spec, key)
    local path = spec.path
    if not path then return nil end

    local module = require(path)

    local mt = getmetatable(spec)
    mt.__index = module
    -- Lock the metatable after the module is loaded.
    mt.__metatable = path

    return module[key]
end

--- Enable lazy loading for implementation fields.
---
--- @generic T : witch-colors.ParserSpec|witch-colors.ProviderSpec
--- @param spec T
--- @return T
local function lazy(spec)
    if spec.path and not getmetatable(spec) then
        return setmetatable(spec, { __index = lazy_index })
    end
    return spec
end

-- ============================================================================
-- Enabled specs
-- ============================================================================


--- Check whether a parser/provider is enabled for a buffer.
---
--- Supported values:
--- - `true`: always enabled
--- - function(bufnr, filetype): custom predicate
--- - string[] / table<string, true>: enabled when buffer filetype matches
---
--- @param setting witch-colors.Parser.Enabled|witch-colors.Provider.Enabled
--- @param bufnr integer
--- @param filetype string
--- @return boolean
local function is_enabled(setting, bufnr, filetype)
    if setting == true then return true end

    local kind = type(setting)
    if kind == "function" then
        return setting(bufnr, filetype) == true
    elseif kind == "table" then
        -- Support both set-style (string keys) and list-style (string values)
        if setting[filetype] then return true end
        for _, ft in ipairs(setting) do
            if ft == filetype then return true end
        end
        return false
    end

    return false
end


--- Resolve a numeric priority (supports function priorities).
---@param spec witch-colors.ParserSpec|witch-colors.ProviderSpec
---@param bufnr integer
---@return integer
local function priority_of(spec, bufnr)
    local p = spec.priority
    if type(p) == "function" then
        p = p(bufnr)
    end
    if type(p) == "number" then
        return p
    end
    return 999
end

--- Insert a spec into a priority-sorted list (ascending; stable on ties).
---@param result (witch-colors.ParserSpec|witch-colors.ProviderSpec)[]
---@param count integer
---@param spec witch-colors.ParserSpec|witch-colors.ProviderSpec
---@param bufnr integer
---@return integer
local function insert_by_priority(result, count, spec, bufnr)
    local priority = priority_of(spec, bufnr)

    local pos = count + 1
    while pos > 1 and priority_of(result[pos - 1], bufnr) > priority do
        result[pos] = result[pos - 1]
        pos = pos - 1
    end

    result[pos] = spec
    return count + 1
end

-- ============================================================================
-- Providers
-- ============================================================================

--- Attached provider specs.
--- @type table<witch-colors.ProviderSpec, boolean>
local attached_providers = setmetatable({}, { __mode = "k" })

--- Attach a provider once when it resolves as enabled.
--- @param provider witch-colors.ProviderSpec
local function attach_provider(provider)
    if attached_providers[provider] then return end

    local attach = provider.attach
    if type(attach) == "function" then
        attach(provider)
    end

    attached_providers[provider] = true
end

--- Detach a previously attached provider when it resolves as disabled.
--- @param provider witch-colors.ProviderSpec
local function detach_provider(provider)
    if not attached_providers[provider] then return end

    attached_providers[provider] = nil

    local detach = provider.detach
    if type(detach) == "function" then
        detach(provider)
    end
end

--- Get enabled providers sorted by ascending priority.
---
--- Disabled providers that were previously attached are detached.
---
--- @param bufnr integer
--- @return witch-colors.ProviderSpec[] providers
--- @return integer count
function M.enabled_providers(bufnr)
    local providers = config.providers
    -- Allow disabling all providers with `providers = false`.
    if type(providers) ~= "table" then
        for provider in pairs(attached_providers) do
            detach_provider(provider)
        end
        return {}, 0
    end

    local filetype = api.nvim_get_option_value("filetype", { buf = bufnr })

    local result = {}
    local count = 0
    local seen = {}

    for _, provider in pairs(providers) do
        if type(provider) == "table" then
            ---@cast provider witch-colors.ProviderSpec
            seen[provider] = true

            if is_enabled(provider.enabled, bufnr, filetype) then
                provider = lazy(provider)
                attach_provider(provider)
                count = insert_by_priority(result, count, provider, bufnr)
            else
                detach_provider(provider)
            end
        end
    end

    for provider in pairs(attached_providers) do
        if not seen[provider] then
            detach_provider(provider)
        end
    end

    return result, count
end

-- ============================================================================
-- Parsers
-- ============================================================================

--- Get enabled parsers sorted by ascending priority.
---
--- @param bufnr integer
--- @return witch-colors.ParserSpec[] parsers
--- @return integer count
function M.enabled_parsers(bufnr)
    local parsers = config.parsers
    -- Allow disabling all parsers with `parsers = false`.
    if type(parsers) ~= "table" then
        return {}, 0
    end

    local result, count = {}, 0
    local filetype = api.nvim_get_option_value("filetype", { buf = bufnr })
    for _, parser in pairs(parsers) do
        if type(parser) == "table" and is_enabled(parser.enabled, bufnr, filetype) then
            parser = lazy(parser)
            count = insert_by_priority(result, count, parser, bufnr)
        end
    end
    return result, count
end

-- ============================================================================
-- Matching
-- ============================================================================

--- Build one match record with captured values.
--- @param str string
--- @param pattern string
--- @param start_pos integer|nil
--- @param end_pos integer|nil
--- @return witch-colors.PatternMatch|nil
local function make_match(str, pattern, start_pos, end_pos, ...)
    if not start_pos then return nil end
    --- @cast end_pos integer

    return {
        col_start = start_pos - 1,
        col_end = end_pos,
        value = str_sub(str, start_pos, end_pos),
        pattern = pattern,
        captures = tbl_pack(...),
    }
end

--- Find all non-empty matches of the given Lua patterns in `str`.
--- `string.find()` returns 1-based columns. The stored start column is
--- converted to 0-based, while its end becomes the exclusive end column.
--- @param str string
--- @param patterns string|string[]
--- @return witch-colors.PatternMatch[]|nil matches
--- @return integer count
local function find_matches(str, patterns)
    local str_len = #str
    if str_len == 0 then
        return nil, 0
    end

    local is_list_pattern = type(patterns) == "table"
    local pattern_count = is_list_pattern and #patterns or 1

    local matches = nil
    local match_count = 0

    for i = 1, pattern_count do
        local pattern = is_list_pattern and patterns[i] or patterns
        --- @cast pattern string

        -- `^` is anchored to `init`; matching once is enough.
        local anchored = str_byte(pattern, 1) == 94 -- "^"
        local init = 1

        while init <= str_len + 1 do
            local match = make_match(str, pattern, str_find(str, pattern, init))
            if not match then
                break
            end

            if match.col_end > match.col_start then
                match_count = match_count + 1
                matches = matches or {}
                matches[match_count] = match
                init = match.col_end + 1
            else
                -- Avoid infinite loops for empty matches.
                init = match.col_start + 2
            end

            if anchored then break end
        end
    end

    return matches, match_count
end

-- ============================================================================
-- Color marks
-- ============================================================================

--- Normalize a color mark in place.
---
--- Semantic `color` is translated into the configured highlight attribute:
---   style = "fg" -> fg
---   style = "bg" -> bg
---   style = "swatch" -> fg + swatch (no bg)
---
--- Explicit fg/bg values are ignored when semantic `color` is provided.
---
--- @param mark witch-colors.ColorMark|witch-colors.SemanticColorMark|witch-colors.RowColorMark
--- @param row integer 0-based buffer row
--- @return witch-colors.RowColorMark
local function normalize_mark(mark, row)
    ---@cast mark witch-colors.RowColorMark|witch-colors.SemanticColorMark
    mark.row = row

    local style = config.style
    local color = mark.color
    local swatch = config.swatch

    --- If the parser is not define accurate fg/bg values and use semantic color then normalize.
    if color ~= nil then
        mark.color = nil
        if style == "swatch" then
            mark.fg = color
            mark.bg = nil
            mark.swatch = mark.swatch or swatch.text or "■"
            mark.swatch_side = mark.swatch_side or swatch.side or "left"
        elseif style == "bg" then
            mark.bg = color
            mark.fg = nil
            mark.swatch = nil
        else
            mark.fg = color
            mark.bg = nil
            mark.swatch = nil
        end
        return mark --[[@as witch-colors.RowColorMark]]
    end

    -- The parser defines its own so keep it as is. The style in the config is doesn't matter.
    -- The hl attributes from parser is prioritized over the style in the config.
    -- Because some color have both fg/bg values so if we just support global color it can not describe the color accurately.
    -- For example sgr color has both fg/bg values so if we just support global color it can not describe it accurately.
    -- Exp: \x1b[38;2;255;0;0;48;2;0;0;0m (Red text on black background)\x1b[0m

    return mark --[[@as witch-colors.RowColorMark]]
end

---@class (private) witch-colors.scanner.MarkEntry
---@field mark witch-colors.RowColorMark
---@field len integer

--- Overlap rule for collect: longer span wins.
---@param entries witch-colors.scanner.MarkEntry[]
---@param n integer
---@param s integer
---@param e integer
---@param len integer
---@return boolean accept
---@return boolean has_overlap
local function can_replace(entries, n, s, e, len)
    local has_overlap = false
    for i = 1, n do
        local cur = entries[i]
        local m = cur.mark
        if s < m.col_end and e > m.col_start then
            if cur.len >= len then
                return false, false
            end
            has_overlap = true
        end
    end
    return true, has_overlap
end

---@param entries witch-colors.scanner.MarkEntry[]
---@param n integer
---@param s integer
---@param e integer
---@return integer
local function remove_overlaps(entries, n, s, e)
    local i = 1
    while i <= n do
        local m = entries[i].mark
        if s < m.col_end and e > m.col_start then
            entries[i] = entries[n]
            entries[n] = nil
            n = n - 1
        else
            i = i + 1
        end
    end
    return n
end

--- Collect color marks from providers for a visible range.
---
--- Providers are cache/event-driven: `provide()` must read cached data only.
--- Overlaps: longer span wins.
---
--- @param bufnr integer
--- @param first_row integer
--- @param last_row integer
--- @param providers witch-colors.ProviderSpec[]
--- @param provider_count integer
--- @return witch-colors.RowColorMark[] marks
--- @return integer count
function M.collect_provider_marks(bufnr, first_row, last_row, providers, provider_count)
    ---@type witch-colors.RowColorMark[], integer
    local marks, mark_count = {}, 0

    ---@type table<integer, witch-colors.scanner.MarkEntry[]>
    local by_row = {}

    for i = 1, provider_count do
        local provider = providers[i]
        local provide = provider.provide
        if provide then
            local provided = provide(provider, bufnr, first_row, last_row)
            if provided then
                for j = 1, #provided do
                    local mark = provided[j]
                    local row = mark.row
                    if type(row) == "number" and row >= first_row and row < last_row then
                        local s, e = mark.col_start, mark.col_end
                        local len = e - s
                        local bucket = by_row[row]
                        local n = bucket and #bucket or 0
                        local accept, has_overlap = true, false
                        if bucket then
                            accept, has_overlap = can_replace(bucket, n, s, e, len)
                        end
                        if accept then
                            if not bucket then
                                bucket = {}
                                by_row[row] = bucket
                            elseif has_overlap then
                                n = remove_overlaps(bucket, n, s, e)
                            end
                            bucket[n + 1] = { mark = normalize_mark(mark, row), len = len }
                        end
                    end
                end
            end
        end
    end

    for row = first_row, last_row - 1 do
        local bucket = by_row[row]
        if bucket then
            for i = 1, #bucket do
                mark_count = mark_count + 1
                marks[mark_count] = bucket[i].mark
            end
        end
    end
    return marks, mark_count
end

--- Collect normalized color marks for a line range.
---
--- Overlaps: longer span wins.
---
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param lines string[]
--- @param parsers witch-colors.ParserSpec[]
--- @param parser_count integer
--- @return witch-colors.RowColorMark[] marks
--- @return integer count
function M.collect_parser_marks(bufnr, first_row, lines, parsers, parser_count)
    if parser_count == 0 then return {}, 0 end

    ---@type witch-colors.RowColorMark[], integer
    local marks, mark_count = {}, 0

    ---@type witch-colors.scanner.MarkEntry[], integer
    local line_marks, line_count = {}, 0

    ---@type integer
    local row = 0
    ---@param mark witch-colors.ColorMark|nil
    local function push_mark(mark)
        if not mark then return end
        local s, e = mark.col_start, mark.col_end
        local len = e - s
        local accept, has_overlap = can_replace(line_marks, line_count, s, e, len)
        if not accept then return end
        if has_overlap then
            line_count = remove_overlaps(line_marks, line_count, s, e)
        end
        line_count = line_count + 1
        line_marks[line_count] = { mark = normalize_mark(mark, row), len = len }
    end

    for line_index = 1, #lines do
        local line = lines[line_index]
        row = first_row + line_index - 1
        line_count = 0

        for parser_index = 1, parser_count do
            local parser = parsers[parser_index]
            ---@cast parser witch-colors.ParserSpec
            local parse = parser.parse
            local patterns = parser.pattern
            local resolve = parser.resolve
            local dynamic_patterns = type(patterns) == "function"

            if parse then
                local parsed = parse(parser, line, bufnr, row)
                if parsed then
                    for i = 1, #parsed do
                        push_mark(parsed[i])
                    end
                end
            end

            if dynamic_patterns then
                --- @cast patterns function
                patterns = patterns(parser, line, bufnr, row)
            end
            if patterns then
                --- @cast patterns witch-colors.Parser.Pattern
                local matches, mcount = find_matches(line, patterns)
                if matches then
                    for i = 1, mcount do
                        local match = matches[i]
                        local mark
                        if resolve then
                            mark = resolve(parser, match, line, bufnr, row)
                        else
                            mark = {
                                color = match.value,
                                col_start = match.col_start,
                                col_end = match.col_end,
                            }
                        end

                        if mark then
                            push_mark(mark)
                        end
                    end
                end
            end
        end

        for i = 1, line_count do
            mark_count = mark_count + 1
            marks[mark_count] = line_marks[i].mark
            line_marks[i] = nil
        end
    end

    return marks, mark_count
end

return M
