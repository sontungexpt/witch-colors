local type, pairs = type, pairs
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
--- - function(bufnr, bufname): custom predicate
--- - string: Lua pattern matched against buffer name
--- - string[]: any pattern matched against buffer name
---
--- @param setting any
--- @param bufnr integer
--- @param bufname string
--- @return boolean
local function is_enabled(setting, bufnr, bufname)
    if setting == true then return true end

    local kind = type(setting)
    if kind == "function" then
        return setting(bufnr, bufname) == true
    elseif kind == "string" then
        return str_find(bufname, setting) ~= nil
    elseif kind == "table" then
        for i = 1, #setting do
            local pattern = setting[i]
            if type(pattern) == "string" and str_find(bufname, pattern) ~= nil then
                return true
            end
        end
    end

    return false
end

--- Insert a spec into a priority-sorted list (ascending; stable on ties).
--- @param result table
--- @param count integer
--- @param spec table
--- @return integer count
local function insert_by_priority(result, count, spec)
    local priority = spec.priority
    if type(priority) ~= "number" then priority = 999 end

    local pos = count + 1
    while pos > 1 and (result[pos - 1].priority or 999) > priority do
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
    if type(providers) ~= "table" then
        for provider in pairs(attached_providers) do
            detach_provider(provider)
        end
        return {}, 0
    end

    local result = {}
    local count = 0
    local bufname = api.nvim_buf_get_name(bufnr)
    local seen = {}

    for _, provider in pairs(providers) do
        if type(provider) == "table" then
            ---@cast provider witch-colors.ProviderSpec
            seen[provider] = true

            if is_enabled(provider.enabled, bufnr, bufname) then
                provider = lazy(provider)
                attach_provider(provider)
                count = insert_by_priority(result, count, provider)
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
    local result = {}
    local count = 0
    local bufname = api.nvim_buf_get_name(bufnr)

    for _, parser in pairs(config.parsers) do
        if type(parser) == "table" and is_enabled(parser.enabled, bufnr, bufname) then
            parser = lazy(parser)
            count = insert_by_priority(result, count, parser)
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
---
--- Explicit fg/bg values are ignored when semantic `color` is provided.
---
--- @param mark witch-colors.ColorMark
--- @param row integer 0-based buffer row
--- @return witch-colors.RowColorMark
local function normalize_mark(mark, row)
    --- @cast mark witch-colors.RowColorMark
    if row ~= nil then
        mark.row = row
    end

    local style = config.style

    --- @cast mark witch-colors.SemanticColorMark
    local color = mark.color

    if color ~= nil then
        if style == "bg" then
            mark.bg = color
            mark.fg = nil
        else
            mark.fg = color
            mark.bg = nil
        end

        mark.color = nil
    end

    if style == "swatch" then
        local swatch = config.swatch or {}
        mark.swatch = mark.swatch or swatch.text or "■"
        mark.swatch_side = mark.swatch_side or swatch.side or "left"
    end

    --- @cast mark witch-colors.RowColorMark
    return mark
end

--- Collect color marks from providers for a visible range.
---
--- Providers are cache/event-driven: `provide()` must read cached data only.
---
--- @param bufnr integer
--- @param first_row integer
--- @param last_row integer
--- @param providers witch-colors.ProviderSpec[]
--- @param provider_count integer
--- @return witch-colors.RowColorMark[]|nil marks
--- @return integer count
function M.collect_provider_marks(bufnr, first_row, last_row, providers, provider_count)
    local marks
    local mark_count = 0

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
                        normalize_mark(mark, row)

                        mark_count = mark_count + 1
                        marks = marks or {}
                        marks[mark_count] = mark
                    end
                end
            end
        end
    end

    return marks, mark_count
end

--- Collect normalized color marks for a line range.
---
--- Parsers are pre-sorted by ascending priority (lower number = higher
--- priority). For each line, parsers run in that order and their color marks
--- are emitted in order. This keeps priority handling simple (no overlap
--- conflict resolution like url-open).
---
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param lines string[]
--- @param parsers witch-colors.ParserSpec[]
--- @param parser_count integer
--- @return witch-colors.RowColorMark[]|nil marks
--- @return integer count
function M.collect_parser_marks(bufnr, first_row, lines, parsers, parser_count)
    local marks
    local mark_count = 0

    for line_index = 1, #lines do
        local line = lines[line_index]
        local row = first_row + line_index - 1

        for parser_index = 1, parser_count do
            local parser = parsers[parser_index]
            ---@cast parser witch-colors.ParserSpec
            local parse = parser.parse

            if parse then
                local parsed = parse(parser, line, bufnr, row)
                if parsed then
                    for i = 1, #parsed do
                        local mark = parsed[i]
                        normalize_mark(mark, row)

                        mark_count = mark_count + 1
                        marks = marks or {}
                        marks[mark_count] = mark
                    end
                end
            else
                local patterns = parser.pattern
                if type(patterns) == "function" then
                    patterns = patterns(parser, line, bufnr, row)
                end

                if patterns then
                    local matches, match_count = find_matches(line, patterns)
                    if matches then
                        local resolve = parser.resolve

                        for i = 1, match_count do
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
                                normalize_mark(mark, row)

                                mark_count = mark_count + 1
                                marks = marks or {}
                                marks[mark_count] = mark
                            end
                        end
                    end
                end
            end
        end
    end

    return marks, mark_count
end

return M
