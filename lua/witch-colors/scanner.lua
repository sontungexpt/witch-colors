local type, pairs, ipairs, select = type, pairs, ipairs, select
local getmetatable, setmetatable = getmetatable, setmetatable
local str_find, str_sub, str_byte = string.find, string.sub, string.byte
local tbl_pack, tbl_sort = table.pack or vim.F.pack_len, table.sort
local api = vim.api
local HUGE = math.huge

local config = require("witch-colors.config").current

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
--- @param setting witch-colors.Source.Enabled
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

---@param spec witch-colors.ParserSpec|witch-colors.ProviderSpec
---@param bufnr integer
---@return integer
local function priority_of(spec, bufnr)
    local priority = spec.priority
    if type(priority) == "function" then
        priority = priority(spec, bufnr)
    end
    if type(priority) == "number" then
        return priority
    end
    return HUGE
end

-- ============================================================================
-- Providers
-- ============================================================================

--- Attached provider specs.
--- @type table<witch-colors.ProviderSpec, boolean>
local attached_providers = {}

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


--- Get enabled providers.
---
--- Disabled providers that were previously attached are detached.
---
--- @param bufnr integer
--- @return table<witch-colors.RenderScope, witch-colors.ProviderSpec[]>
function M.enabled_providers(bufnr)
    local groups = {}
    local providers = config.providers

    -- Allow disabling all providers with `providers = false`.
    if type(providers) ~= "table" then
        for provider in pairs(attached_providers) do
            detach_provider(provider)
        end
        return groups
    end

    local filetype = api.nvim_get_option_value("filetype", { buf = bufnr })
    local seen = {}

    for name, provider in pairs(providers) do
        if type(provider) == "table" then
            seen[provider] = true
            ---@cast provider witch-colors.ProviderSpec
            provider.name = provider.name or name
            provider = lazy(provider)

            if is_enabled(provider.enabled, bufnr, filetype) then
                attach_provider(provider)
                local scope = provider.render_scope or "changed"
                local list = groups[scope]
                if not list then
                    list = {}
                    groups[scope] = list
                end
                list[#list + 1] = provider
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

    return groups
end

-- ============================================================================
-- Parsers
-- ============================================================================

--- Get enabled parsers.
---
--- @param bufnr integer
--- @return table<witch-colors.RenderScope, witch-colors.ParserSpec[]>
function M.enabled_parsers(bufnr)
    local groups = {}

    local parsers = config.parsers
    if type(parsers) ~= "table" then
        return groups
    end

    local filetype = api.nvim_get_option_value("filetype", { buf = bufnr })
    for name, parser in pairs(parsers) do
        if type(parser) == "table" and is_enabled(parser.enabled, bufnr, filetype) then
            parser.name = parser.name or name
            parser = lazy(parser)

            local scope = parser.render_scope or "changed"
            local list = groups[scope]
            if not list then
                list = {}
                groups[scope] = list
            end
            list[#list + 1] = parser
        end
    end

    return groups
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
--- @param priority? integer
--- @param extmark_priority? integer
--- @return witch-colors.RowColorMark
local function normalize_mark(mark, row, priority, extmark_priority)
    ---@cast mark witch-colors.RowColorMark|witch-colors.SemanticColorMark
    mark.row = mark.row or row
    mark.priority = mark.priority or priority or HUGE
    mark.extmark_priority = mark.extmark_priority or extmark_priority or config.extmark_priority

    local color = mark.color

    --- If the parser is not define accurate fg/bg values and use semantic color then normalize.
    if color ~= nil then
        mark.color = nil
        local style = config.style
        if style == "swatch" then
            local swatch = config.swatch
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

-- ============================================================================
-- THE PICTURE
--
-- A "mark" is a range to highlight on one line:
--   { row = 0, col_start = 2, col_end = 9, priority = 1 }
--   col_start is included, col_end is not: the range is [col_start, col_end).
--
-- Two marks on the same row "overlap" when they share at least one column.
-- For example, [0,5) and [4,8) overlap; [0,5) and [5,8) do not.
--
-- When marks overlap, the winner is chosen by:
--   1. lower priority
--   2. longer range
--   3. further to the left
-- If all three are equal, either mark may win.
-- ============================================================================

--- Compare two marks: upper rows first, then the stronger mark first.
--- Returning `true` means `a` must come before `b`.
---
--- @param a witch-colors.RowColorMark
--- @param b witch-colors.RowColorMark
--- @return boolean
local function compare_marks(a, b)
    -- Keep marks of the same row next to each other.
    if a.row ~= b.row then return a.row < b.row end

    -- Rule 1: the lower priority wins.
    local pa, pb = a.priority or HUGE, b.priority or HUGE
    if pa ~= pb then return pa < pb end

    -- Rule 2: the longer range wins.
    local la, lb = a.col_end - a.col_start, b.col_end - b.col_start
    if la ~= lb then return la > lb end

    -- Rule 3: the leftmost mark wins.
    return a.col_start < b.col_start
end

--- Resolve overlaps across multiple mark lists.
---
--- A mark is dropped only if it overlaps a mark that is actually kept.
---
--- @param ... witch-colors.RowColorMark[]|nil Mark lists to merge and resolve.
--- @return witch-colors.RowColorMark[] marks Sorted by row.
--- @return integer count Number of marks in `marks`.
function M.resolve_overlaps(...)
    -- ------------------------------------------------------------------------
    -- STEP 1: merge all input lists into one array, `marks`.
    -- ------------------------------------------------------------------------
    --- @type witch-colors.RowColorMark[]
    local marks = {}
    local mark_count = 0

    -- `clean` = "so far the input is in order and nothing overlaps".
    local clean = true
    -- Row and end column of the previous mark.
    local prev_row, prev_end = -1, 0

    -- `...` holds any number of lists; select("#", ...) counts them, nils too.
    for list_index = 1, select("#", ...) do
        -- Get the list at position `list_index`.
        local list = select(list_index, ...)
        if list then
            for i = 1, #list do
                local mark = list[i]
                local col_start, col_end = mark.col_start, mark.col_end
                -- Skip empty ranges: there is nothing to highlight.
                if col_end > col_start then
                    mark_count = mark_count + 1
                    marks[mark_count] = mark

                    if clean then
                        local row = mark.row
                        -- On an earlier row, or starting before the previous
                        -- mark ends => out of order or overlapping.
                        if row < prev_row or (row == prev_row and col_start < prev_end) then
                            clean = false
                        else
                            prev_row, prev_end = row, col_end
                        end
                    end
                end
            end
        end
    end

    -- FAST PATH: nothing to sort or drop, return right away.
    if clean then
        return marks, mark_count
    end

    -- ------------------------------------------------------------------------
    -- STEP 2: sort by row, strongest marks first.
    -- ------------------------------------------------------------------------
    tbl_sort(marks, compare_marks)

    -- ------------------------------------------------------------------------
    -- STEP 3: keep a mark only if it overlaps no mark already kept.
    -- Results overwrite the front of `marks`, so no new array is needed.
    -- `count` = marks kept, `i` = current mark (always count < i).
    -- ------------------------------------------------------------------------
    local count = 0
    -- Position of the first kept mark on the current row.
    local row_first = 1
    local row --- @type integer?

    for i = 1, mark_count do
        local mark = marks[i]
        -- Clear the slot, so no leftovers remain at the end of the array.
        marks[i] = nil

        -- A new row starts: earlier rows can no longer overlap.
        if mark.row ~= row then
            row, row_first = mark.row, count + 1
        end

        local col_start, col_end = mark.col_start, mark.col_end

        -- Walk past every kept mark on this row that does NOT overlap.
        local k = row_first
        while k <= count and (col_start >= marks[k].col_end or col_end <= marks[k].col_start) do
            k = k + 1
        end

        -- The loop reached the end => no overlap, keep this mark.
        if k > count then
            count = count + 1
            marks[count] = mark
        end
    end

    return marks, count
end

--- Collect color marks from providers for a visible range.
---
--- Providers are cache/event-driven: `provide()` must read cached data only.
---
--- @param bufnr integer
--- @param first_row integer
--- @param last_row integer
--- @param providers witch-colors.ProviderSpec[]
--- @return witch-colors.RowColorMark[] marks
--- @return integer count
function M.collect_provider_marks(bufnr, first_row, last_row, providers)
    ---@type witch-colors.RowColorMark[]
    local marks = {}
    local mark_count = 0

    for _, provider in ipairs(providers) do
        local provide = provider.provide
        if provide then
            local extmark_priority = provider.extmark_priority
            local priority = priority_of(provider, bufnr)
            local provided = provide(provider, bufnr, first_row, last_row)
            if provided then
                for j = 1, #provided do
                    local mark = provided[j]
                    local row = mark.row
                    --- No need to check type of row here to avoid silent error
                    if row >= first_row and row < last_row then
                        mark_count = mark_count + 1
                        marks[mark_count] = normalize_mark(mark, row, priority, extmark_priority)
                    end
                end
            end
        end
    end

    return marks, mark_count
end

--- Collect normalized color marks for a line range.
---
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param lines string[]
--- @param parsers witch-colors.ParserSpec[]
--- @return witch-colors.RowColorMark[] marks
--- @return integer count
function M.collect_parser_marks(bufnr, first_row, lines, parsers)
    ---@type witch-colors.RowColorMark[]
    local marks = {}
    local mark_count = 0

    for _, parser in ipairs(parsers) do
        local parse = parser.parse
        local patterns = parser.pattern
        local resolve = parser.resolve
        local extmark_priority = parser.extmark_priority

        local patterns_callable = type(patterns) == "function"
        local priority = priority_of(parser, bufnr)

        for line_index = 1, #lines do
            local line = lines[line_index]
            local row = first_row + line_index - 1

            if parse then
                local parsed = parse(parser, line, bufnr, row)
                if parsed then
                    for i = 1, #parsed do
                        local mark = parsed[i]
                        if mark then
                            mark_count = mark_count + 1
                            marks[mark_count] = normalize_mark(mark, row, priority, extmark_priority)
                        end
                    end
                end
            end

            local line_patterns, is_final = patterns, false
            if patterns_callable then
                --- @cast patterns function
                line_patterns, is_final = patterns(parser, line, bufnr, row)
                if is_final then
                    patterns = line_patterns
                    patterns_callable = false
                end
            end
            if line_patterns then
                --- @cast line_patterns witch-colors.Parser.Pattern
                local matches, mcount = find_matches(line, line_patterns)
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
                            mark_count = mark_count + 1
                            marks[mark_count] = normalize_mark(mark, row, priority, extmark_priority)
                        end
                    end
                end
            end
        end
    end

    return marks, mark_count
end

return M
