local type, pairs, ipairs, select = type, pairs, ipairs, select
local getmetatable, setmetatable = getmetatable, setmetatable
local str_find, str_lower, str_sub, str_byte = string.find, string.lower, string.sub, string.byte
local tbl_pack, tbl_sort, tbl_move = table.pack or vim.F.pack_len, table.sort, table.move
local api = vim.api
local HUGE = math.huge

local Config = require("witch-colors.config")
local config = Config.current

---@class (private) witch-colors.scanner.ResolvedMark.SOURCE_KEY
local SOURCE_KEY = {}

---@class (private) witch-colors.scanner.ResolvedMark : witch-colors.RowColorMark
---@field [witch-colors.scanner.ResolvedMark.SOURCE_KEY] witch-colors.SourceSpec Internal source stored under SOURCE_KEY.

local M = {}

-- ============================================================================
-- Lazy module specs
-- ============================================================================

--- Private key: marks a parser whose `cond` lazy-load gate has already passed.
local COND_PASSED = {}

--- Metatable `__index`: resolve a missing field from the spec's module.
---
--- Merges spec.config into module.config on first load, then removes spec.config.
--- @param spec witch-colors.SourceSpec
--- @param key any
--- @return any
local function lazy_index(spec, key)
    local path = spec.path
    if not path then return nil end

    local module = require(path)
    local spec_config = rawget(spec, "config")
    local module_config = module.config
    if type(spec_config) == "table" and type(module_config) == "table" then
        module.config = Config.merge(module_config, spec_config)
        --- Let it get merged config from module and skip spec config
        spec.config = nil
    end

    local mt = getmetatable(spec)
    mt.__index = module
    -- Lock the metatable after the module is loaded.
    mt.__metatable = path

    return module[key]
end

--- Enable lazy loading for implementation fields.
---
--- @generic T : witch-colors.SourceSpec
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
--- @param setting witch-colors.SourceSpec.Enabled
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
--- @param source witch-colors.Source
--- @param row integer 0-based buffer row
--- @return witch-colors.scanner.ResolvedMark
local function normalize_mark(mark, source, row)
    ---@cast mark witch-colors.RowColorMark|witch-colors.SemanticColorMark
    mark.row = mark.row or row
    mark.extmark_priority = mark.extmark_priority or source.extmark_priority or config.extmark_priority
    mark[SOURCE_KEY] = source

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
    end

    local hl_bool_attrs = config.hl_bool_attrs
    if hl_bool_attrs and next(hl_bool_attrs) ~= nil then
        local is_valid_hl_attr = require("witch-colors.renderer").is_valid_bool_hl_attr
        for k, v in pairs(hl_bool_attrs) do
            if is_valid_hl_attr(k) then
                mark[k] = mark[k] or v
            end
        end
    end

    -- The parser defines its own so keep it as is. The style in the config is doesn't matter.
    -- The hl attributes from parser is prioritized over the style in the config.
    -- Because some color have both fg/bg values so if we just support global color it can not describe the color accurately.
    -- For example sgr color has both fg/bg values so if we just support global color it can not describe it accurately.
    -- Exp: \x1b[38;2;255;0;0;48;2;0;0;0m (Red text on black background)\x1b[0m

    return mark --[[@as witch-colors.scanner.ResolvedMark]]
end

--- Resolve mark priority lazily (only when conflict resolution needs it).
--- @param bufnr integer
--- @param mark witch-colors.scanner.ResolvedMark
--- @return number
local function mark_priority(bufnr, mark)
    local p = mark.priority
    if p ~= nil then return p end

    local source = mark[SOURCE_KEY]
    local sp = source and source.priority
    if type(sp) == "function" then
        p = sp(source, bufnr)
    else
        p = sp
    end

    if p == nil then p = HUGE end
    mark.priority = p
    return p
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

--- Sort by position; longer span first when starts match.
--- @param a witch-colors.RowColorMark
--- @param b witch-colors.RowColorMark
--- @return boolean
local function by_position(a, b)
    if a.row ~= b.row then return a.row < b.row end
    if a.col_start ~= b.col_start then return a.col_start < b.col_start end
    return (a.col_end - a.col_start) > (b.col_end - b.col_start)
end

--- Stronger conflicting mark first.
--- @param bufnr integer
--- @param a witch-colors.scanner.ResolvedMark
--- @param b witch-colors.scanner.ResolvedMark
--- @return boolean
local function wins_over(bufnr, a, b)
    local pa, pb = mark_priority(bufnr, a), mark_priority(bufnr, b)
    if pa ~= pb then return pa < pb end

    local la, lb = a.col_end - a.col_start, b.col_end - b.col_start
    if la ~= lb then return la > lb end

    return a.col_start < b.col_start
end

--- Resolve overlaps across multiple mark lists.
---
--- Non-conflicting marks are accepted without priority calls.
--- Conflicting marks are resolved lazily: lower priority wins, then longer
--- span, then leftmost start. A blocked mark is dropped.
---
--- @param bufnr integer
--- @param ... witch-colors.RowColorMark[]|nil Mark lists to merge and resolve.
--- @return witch-colors.RowColorMark[] marks Sorted by row.
--- @return integer count Number of marks in `marks`.
function M.resolve_overlaps(bufnr, ...)
    local items = {}
    local total = 0
    local clean = true
    local prev_row, prev_end = -1, 0

    for list_index = 1, select("#", ...) do
        local list = select(list_index, ...)
        if list then
            for i = 1, #list do
                local mark = list[i]
                local col_start, col_end = mark.col_start, mark.col_end
                if col_end > col_start then
                    total = total + 1
                    items[total] = mark

                    if clean then
                        local row = mark.row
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

    if clean or total < 2 then return items, total end
    tbl_sort(items, by_position)

    local marks, count = {}, 0
    local i = 1
    while i <= total do
        local head = items[i]
        local row, cluster_end = head.row, head.col_end
        local stop = i

        while stop < total do
            local next_mark = items[stop + 1]
            if next_mark.row ~= row or next_mark.col_start >= cluster_end then break end
            if next_mark.col_end > cluster_end then cluster_end = next_mark.col_end end
            stop = stop + 1
        end

        if stop == i then
            count = count + 1
            marks[count] = head
        else
            local accepted, accepted_count = {}, 0
            for _ = i, stop do
                local best, best_i
                for k = i, stop do
                    local candidate = items[k]
                    if candidate and (not best or wins_over(bufnr, candidate, best)) then
                        best, best_i = candidate, k
                    end
                end
                if not best then break end
                items[best_i] = nil

                local blocked = false
                for k = 1, accepted_count do
                    local kept = accepted[k]
                    if not (best.col_start >= kept.col_end or best.col_end <= kept.col_start) then
                        blocked = true
                        break
                    end
                end

                if not blocked then
                    accepted_count = accepted_count + 1
                    accepted[accepted_count] = best
                end
            end

            if accepted_count > 1 then tbl_sort(accepted, by_position) end
            if tbl_move then
                tbl_move(accepted, 1, accepted_count, count + 1, marks)
                count = count + accepted_count
            else
                for k = 1, accepted_count do
                    count = count + 1
                    marks[count] = accepted[k]
                end
            end
        end

        i = stop + 1
    end

    return marks, count
end

--- Collect resolved color marks for a row range.
---
--- The result is non-overlapping and every mark has `row` set.
---
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param last_row integer 0-based exclusive
--- @param parsers? witch-colors.ParserSpec[]
--- @param providers? witch-colors.ProviderSpec[]
--- @return witch-colors.RowColorMark[] marks
--- @return integer count
function M.collect_marks(bufnr, first_row, last_row, parsers, providers)
    if first_row >= last_row then return {}, 0 end

    local marks, count = {}, 0
    if parsers and next(parsers) then
        local lines = api.nvim_buf_get_lines(bufnr, first_row, last_row, false)
        if #lines > 0 then
            marks, count = M.collect_parser_marks(bufnr, first_row, lines, parsers, marks, count)
        end
    end

    marks, count = M.collect_provider_marks(bufnr, first_row, last_row, providers, marks, count)
    if count == 0 then return marks, 0 end

    return M.resolve_overlaps(bufnr, marks)
end

--- Collect color marks from providers for a visible range.
---
--- Providers are cache/event-driven: `provide()` must read cached data only.
---
--- @param bufnr integer
--- @param first_row integer
--- @param last_row integer
--- @param providers? witch-colors.ProviderSpec[]
--- @param marks? witch-colors.RowColorMark[]
--- @param count? integer
--- @return witch-colors.RowColorMark[] marks
--- @return integer count
function M.collect_provider_marks(bufnr, first_row, last_row, providers, marks, count)
    marks = marks or {}
    count = count or #marks
    if not providers then return marks, count end

    for _, provider in ipairs(providers) do
        local provide = provider.provide
        if provide then
            local provided = provide(provider, bufnr, first_row, last_row)
            if provided then
                for j = 1, #provided do
                    local mark = provided[j]
                    local row = mark.row
                    --- No need to check type of row here to avoid silent error
                    if row >= first_row and row < last_row then
                        count = count + 1
                        marks[count] = normalize_mark(mark, provider, row)
                    end
                end
            end
        end
    end

    return marks, count
end

--- Collect normalized color marks for a line range.
---
--- @param bufnr integer Buffer handle
--- @param first_row integer 0-based inclusive start row
--- @param lines string[] Buffer lines for the range
--- @param parsers? witch-colors.ParserSpec[] Enabled parser specs
--- @param marks? witch-colors.RowColorMark[] Existing marks to append to
--- @param count? integer Existing mark count
--- @return witch-colors.RowColorMark[] marks
--- @return integer count
function M.collect_parser_marks(bufnr, first_row, lines, parsers, marks, count)
    marks = marks or {}
    count = count or #marks

    local line_count = #lines
    if not parsers or line_count == 0 then
        return marks, count
    end

    local lowered_lines = setmetatable({}, {
        __index = function(t, i)
            local v = str_lower(lines[i])
            t[i] = v
            return v
        end,
    })

    -- Upvalues for ctx/__index and loop state (no per-line allocations).
    local row, line

    local lazy_ctx = setmetatable({ bufnr = bufnr }, {
        __index = function(_t, k)
            if k == "line" then return line end
            if k == "row" then return row end
            if k == "line_lowered" then return lowered_lines[row - first_row + 1] end
        end,
    })

    for _, parser in ipairs(parsers) do
        -- rawget: cond must be in setup spec (do not lazy-load module for it).
        local cond = rawget(parser, "cond")
        local cond_passed = cond == nil or parser[COND_PASSED] == true

        local cond_type, cond_count, cond_lowered, cond_plain = nil, 0, false, false
        if not cond_passed then
            cond_type = type(cond)
            if cond_type == "table" then
                cond_count, cond_lowered, cond_plain = #cond, cond.lowered, cond.plain ~= false
            end
        end

        local parse, patterns, resolve, patterns_callable
        if cond_passed then
            parse = parser.parse
            patterns = parser.pattern
            resolve = parser.resolve
            patterns_callable = type(patterns) == "function"
        end

        for i = 1, line_count do
            row = first_row + i - 1 -- 0-based buffer row (i is 1-based lines[] index)
            line = lines[i]

            local should_run = cond_passed
            if not should_run then
                if cond_count > 0 then
                    local subject = cond_lowered and lowered_lines[i] or line
                    for j = 1, cond_count do
                        if str_find(subject, cond[j], 1, cond_plain) then
                            should_run = true
                            break
                        end
                    end
                elseif cond_type == "function" then
                    should_run = cond(parser, line, lazy_ctx) == true
                elseif cond_type == "string" then
                    should_run = str_find(line, cond, 1, cond_plain) ~= nil
                end

                if should_run then
                    parser[COND_PASSED] = true
                    cond_passed = true
                    parse = parser.parse
                    patterns = parser.pattern
                    resolve = parser.resolve
                    patterns_callable = type(patterns) == "function"
                end
            end

            if should_run then
                if parse then
                    local parsed = parse(parser, line, lazy_ctx)
                    if parsed then
                        for pi = 1, #parsed do
                            local mark = parsed[pi]
                            if mark then
                                count = count + 1
                                marks[count] = normalize_mark(mark, parser, row)
                            end
                        end
                    end
                end

                local line_patterns, is_final = patterns, false
                if patterns_callable then
                    --- @cast patterns function
                    line_patterns, is_final = patterns(parser, line, lazy_ctx)
                    if is_final then
                        patterns = line_patterns
                        patterns_callable = false
                    end
                end
                if line_patterns then
                    --- @cast line_patterns witch-colors.Parser.Pattern
                    local matches, mcount = find_matches(line, line_patterns)
                    if matches then
                        for mi = 1, mcount do
                            local match = matches[mi]
                            local mark
                            if resolve then
                                mark = resolve(parser, match, lazy_ctx)
                            else
                                mark = {
                                    color = match.value,
                                    col_start = match.col_start,
                                    col_end = match.col_end,
                                }
                            end

                            if mark then
                                count = count + 1
                                marks[count] = normalize_mark(mark, parser, row)
                            end
                        end
                    end
                end
            end
        end
    end

    return marks, count
end

return M
