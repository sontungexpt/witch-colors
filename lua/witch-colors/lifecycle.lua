local pairs, ipairs = pairs, ipairs
local math_max, math_min, math_huge = math.max, math.min, math.huge
local table_sort = table.sort

local vim = vim
local api, fn = vim.api, vim.fn
local defer_fn = vim.defer_fn

local M = {}

-- ============================================================================
-- Dependencies
-- ============================================================================

local Renderer = {}
setmetatable(Renderer, {
    __index = function(_, key)
        Renderer = require("witch-colors.renderer")
        return Renderer[key]
    end,
})

local Scanner = require("witch-colors.scanner")

local Config = require("witch-colors.config")
local is_excluded = Config.is_excluded

-- ============================================================================
-- Constants
-- ============================================================================

-- The first invalidation starts the timer. Later invalidations are merged
-- into the same batch; they do not restart the timer.
local DEBOUNCE_MS = 100
local AUGROUP_NAME = "witch-colors"

-- ============================================================================
-- State
-- ============================================================================

--- A half-open interval of buffer rows that need to be rendered.
--- `first` is included; `last` is the first row after the interval.
--- For example, [10, 15) represents rows 10, 11, 12, 13, and 14.
--- @class witch-colors.DirtyInterval
--- @field first integer 0-based inclusive
--- @field last number 0-based exclusive

--- Pending row intervals for one buffer.
--- Separate intervals stay separate so rendering does not fill the gaps
--- between distant windows or separately exposed viewport strips.
--- @class witch-colors.DirtyRange
--- @field ranges witch-colors.DirtyInterval[] Disjoint or adjacent ranges awaiting rendering.

--- @class witch-colors.State
--- Whether automatic rendering is active.
--- @field enabled boolean
---
--- Attached buffers: bufnr -> attachment token.
--- Attachments are retained across enable/disable cycles to avoid creating
--- duplicate callbacks. A disabled attachment detaches on its next line change.
--- @field attached table<integer, table>
---
--- Rows to re-render: bufnr -> pending dirty ranges.
--- An entry also means a render is already scheduled for that buffer.
--- @field dirty table<integer, witch-colors.DirtyRange>
---
--- Buffers manually disabled by `M.disable(bufnr)`.
--- @field disabled table<integer, boolean>
local state = {
    enabled = false,
    attached = {},
    dirty = {},
    disabled = {},
}

-- ============================================================================
-- Rendering
-- ============================================================================

--- Render color marks within a buffer range.
---
--- The caller decides which rows need work. This function only processes
--- the range it receives; it does not inspect windows or calculate viewports.
--- The requested range must already be clipped to the visible viewport.
---
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param last_row integer 0-based exclusive
--- @param parsers witch-colors.ParserSpec[]
--- @param parser_count integer
--- @param providers witch-colors.ProviderSpec[]
--- @param provider_count integer
local function render_rows(bufnr, first_row, last_row, parsers, parser_count, providers, provider_count)
    -- Clear old marks only in this interval before applying the
    -- newly calculated marks. This also removes stale marks.
    Renderer.clear(bufnr, first_row, last_row)

    local marks, mark_count

    if parser_count > 0 then
        local lines = api.nvim_buf_get_lines(bufnr, first_row, last_row, false)
        marks, mark_count = Scanner.collect_parser_marks(bufnr, first_row, lines, parsers, parser_count)
    end

    if provider_count > 0 then
        local pmarks, pcount = Scanner.collect_provider_marks(bufnr, first_row, last_row, providers, provider_count)
        if pmarks then
            if not marks then
                marks, mark_count = pmarks, pcount
            else
                for i = 1, pcount do
                    mark_count = mark_count + 1
                    marks[mark_count] = pmarks[i]
                end
            end
        end
    end

    if marks then
        Renderer.render_many(bufnr, marks)
    end
end

--- Get the visible buffer rows of a window.
--- Neovim reports `topline` using 1-based line numbers. Convert it to
--- the plugin's 0-based rows; `botline` is used as the exclusive end.
--- @param win integer
--- @param line_count integer
--- @return integer|nil first_row
--- @return integer|nil last_row
local function visible_rows(win, line_count)
    local info = fn.getwininfo(win)[1]
    if not info then
        return nil
    end

    local first_row = info.topline - 1
    local last_row = math_min(info.botline, line_count)

    if first_row >= last_row then
        return nil
    end

    return first_row, last_row
end

--- Drop pending work and rendered marks for a buffer.
--- @param bufnr integer
--- @param clear_marks boolean
local function reset_buffer(bufnr, clear_marks)
    state.dirty[bufnr] = nil

    if clear_marks and api.nvim_buf_is_valid(bufnr) then
        Renderer.clear(bufnr)
    end
end

--- @param bufnr integer
--- @return boolean
local function is_disabled(bufnr)
    return is_excluded(bufnr) or state.disabled[bufnr] == true
end

--- @param bufnr? integer
--- @return integer|nil
local function resolve_bufnr(bufnr)
    if bufnr == nil then return nil end
    if bufnr == 0 then return api.nvim_get_current_buf() end
    return bufnr
end

-- ============================================================================
-- Deferred rendering
-- ============================================================================

--- Whether a row range starts before another range.
--- @param a number[]
--- @param b number[]
--- @return boolean
local function range_less(a, b)
    return a[1] < b[1]
end

--- Render dirty intervals of a buffer, clipped to currently visible windows.
--- A dirty interval may be outside the viewport by the time this timer runs.
--- Intersecting it with visible rows prevents parsing invisible buffer content.
--- @param bufnr integer
--- @param expected witch-colors.DirtyRange
local function flush_dirty(bufnr, expected)
    -- Ignore callbacks belonging to replaced or cancelled dirty ranges.
    -- This matters when the plugin is disabled or the buffer is excluded
    -- before the deferred callback gets a chance to run.
    if state.dirty[bufnr] ~= expected then
        return
    end

    -- Consume this batch before rendering. If rendering causes another
    -- invalidation, mark_dirty() can now create a fresh batch.
    state.dirty[bufnr] = nil

    if not state.enabled or not api.nvim_buf_is_valid(bufnr) or not api.nvim_buf_is_loaded(bufnr) then
        reset_buffer(bufnr, false)
        return
    end

    if is_disabled(bufnr) then
        reset_buffer(bufnr, true)
        return
    end

    local line_count = api.nvim_buf_line_count(bufnr)
    local ranges = {}
    local range_count = 0
    local dirty_ranges = expected.ranges

    -- A buffer can appear in more than one window. Collect the parts of
    -- the dirty intervals that are visible in any window in this tab.
    -- Inactive tabs are handled when their TabEnter event schedules them.
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if api.nvim_win_get_buf(win) == bufnr then
            local first_row, last_row = visible_rows(win, line_count)

            if first_row then
                --- @cast last_row integer

                -- Keep only the intersection: dirty rows that are also visible.
                for dirty_index = 1, #dirty_ranges do
                    local dirty = dirty_ranges[dirty_index]
                    local range_first = math_max(first_row, dirty.first)
                    local range_last = math_min(last_row, dirty.last)

                    if range_first < range_last then
                        range_count = range_count + 1
                        ranges[range_count] = { range_first, range_last }
                    end
                end
            end
        end
    end

    -- Nothing from this dirty batch is visible in the current tab.
    if range_count == 0 then return end

    if range_count > 1 then
        table_sort(ranges, range_less)
    end

    -- Sort the visible intersections, then merge overlaps so the same row
    -- is never parsed twice when multiple windows show overlapping rows.
    -- Enabled parsers/providers are shared by every range in this flush.
    local parsers, parser_count = Scanner.enabled_parsers(bufnr)
    local providers, provider_count = Scanner.enabled_providers(bufnr)

    local first_row = ranges[1][1]
    local last_row = ranges[1][2]

    for i = 2, range_count do
        local range = ranges[i]

        if range[1] <= last_row then
            -- Merge overlapping or adjacent ranges.
            if range[2] > last_row then
                last_row = range[2]
            end
        else
            render_rows(bufnr, first_row, last_row, parsers, parser_count, providers, provider_count)

            first_row = range[1]
            last_row = range[2]
        end
    end

    render_rows(bufnr, first_row, last_row, parsers, parser_count, providers, provider_count)
end

--- Add rows to a buffer's pending render batch.
---
--- The first call starts one delayed flush. Further calls before that flush
--- only add or merge intervals; they do not create more timers.
--- This is useful for both text edits and newly exposed viewport rows.
--- Separate intervals stay separate so scrolling one window does not render
--- the invisible gap between distant visible windows.
---
--- The caller must ensure automatic rendering is enabled.
---
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param last_row number 0-based exclusive (may be math.huge)
local function mark_dirty(bufnr, first_row, last_row)
    if first_row >= last_row then return end

    local dirty = state.dirty[bufnr]

    if not dirty then
        dirty = { ranges = {} }
        state.dirty[bufnr] = dirty

        defer_fn(function()
            flush_dirty(bufnr, dirty)
        end, DEBOUNCE_MS)
    end

    -- Merge only overlapping or touching intervals. For example, [10, 15)
    -- and [15, 18) become [10, 18), but [10, 15) and [20, 25) stay apart.
    local ranges = dirty.ranges
    local i = #ranges

    while i > 0 do
        local range = ranges[i]

        if first_row <= range.last and last_row >= range.first then
            if range.first < first_row then
                first_row = range.first
            end

            if range.last > last_row then
                last_row = range.last
            end

            -- Remove this interval without shifting the rest of the array.
            -- Re-check the replacement at this index: the enlarged range
            -- may also overlap another interval.
            ranges[i] = ranges[#ranges]
            ranges[#ranges] = nil
            i = #ranges
        else
            i = i - 1
        end
    end

    ranges[#ranges + 1] = {
        first = first_row,
        last = last_row,
    }
end

-- ============================================================================
-- Text change tracking (nvim_buf_attach)
-- ============================================================================

--- Attach to a buffer once during the module lifetime.
---
--- Attachments are retained across enable/disable cycles to avoid duplicate
--- callbacks. If a line change happens while disabled, the callback detaches
--- itself. If re-enabled before that happens, the existing callback is reused.
---
--- The caller must ensure the buffer is loaded and not excluded.
---
--- @param bufnr integer
local function attach_buffer(bufnr)
    if state.attached[bufnr] then return end

    -- Identifies this attachment. Replacing `attached[bufnr]` makes an
    -- older callback detach itself without affecting a newer attachment.
    local token = {}

    local ok = api.nvim_buf_attach(bufnr, false, {
        on_lines = function(_, buf, _, first_row, last_row, new_last_row)
            -- Neovim reports the changed rows as a half-open interval.
            -- Returning true detaches (plugin disabled or attachment invalidated).
            if state.attached[buf] ~= token then
                return true
            end

            -- Detach lazily when the plugin is disabled.
            if not state.enabled then
                state.attached[buf] = nil
                reset_buffer(buf, false)
                return true
            end

            if is_disabled(buf) then
                state.attached[buf] = nil
                reset_buffer(buf, true)
                return true
            end

            if last_row ~= new_last_row then
                -- Line count changed: inserting or deleting lines shifts
                -- later rows (including rows that are already dirty), so
                -- invalidate from the first changed row through the end.
                mark_dirty(buf, first_row, math_huge)
            else
                -- The line count stayed the same. Invalidate only the
                -- replaced rows, while keeping at least one row included.
                mark_dirty(buf, first_row, math_max(new_last_row, first_row + 1))
            end
        end,

        -- :edit!, reload from disk, etc.
        on_reload = function(_, buf)
            if state.attached[buf] ~= token or not state.enabled then
                return
            end

            if is_disabled(buf) then
                reset_buffer(buf, true)
                return
            end

            mark_dirty(buf, 0, math_huge)
        end,

        on_detach = function(_, buf)
            if state.attached[buf] == token then
                state.attached[buf] = nil
                reset_buffer(buf, false)
            end
        end,
    })

    if ok then
        state.attached[bufnr] = token
    end
end

--- Schedule rows that need rendering after a window changes its viewport.
---
--- With a `WinScrolled` delta, only strips that were not visible before are
--- queued. Without a delta (buffer/window display, tab entry), the whole
--- visible range is queued.
---
--- @param win integer
--- @param change? { topline?: integer, botline?: integer }
local function schedule_window(win, change)
    if not state.enabled or not api.nvim_win_is_valid(win) then
        return
    end

    local bufnr = api.nvim_win_get_buf(win)

    if not api.nvim_buf_is_valid(bufnr) or not api.nvim_buf_is_loaded(bufnr) then
        return
    end

    if is_disabled(bufnr) then
        reset_buffer(bufnr, true)
        return
    end

    local line_count = api.nvim_buf_line_count(bufnr)
    local first_row, last_row = visible_rows(win, line_count)
    if not first_row then
        return
    end
    --- @cast last_row integer

    attach_buffer(bufnr)

    local delta_top = change and change.topline
    local delta_bottom = change and change.botline
    if not (delta_top and delta_bottom) then
        mark_dirty(bufnr, first_row, last_row)
        return
    end

    local old_first = first_row - delta_top
    local old_last = last_row - delta_bottom

    if first_row < old_first then
        mark_dirty(bufnr, first_row, math_min(last_row, old_first))
    end

    if last_row > old_last then
        mark_dirty(bufnr, math_max(first_row, old_last), last_row)
    end
end

--- Queue a full visible-range render for every window in the current tab.
local function schedule_tab_windows()
    if not state.enabled then return end

    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        schedule_window(win)
    end
end

--- Queue newly exposed rows for windows reported by WinScrolled.
--- `vim.v.event` contains one key per affected window plus an `all` summary.
local function schedule_scrolled_windows()
    for key, change in pairs(vim.v.event) do
        if key ~= "all" then
            local win = tonumber(key)
            if win then
                schedule_window(win, change)
            end
        end
    end
end

-- ============================================================================
-- Public API
-- ============================================================================

--- Notify that provider data changed for a buffer range.
--- Providers should call this after updating their cache.
---
--- @param bufnr? integer 0 or nil for current buffer
--- @param first_row? integer 0-based inclusive
--- @param last_row? number 0-based exclusive
function M.invalidate(bufnr, first_row, last_row)
    if not state.enabled then return end

    bufnr = resolve_bufnr(bufnr)
    if not bufnr or not api.nvim_buf_is_valid(bufnr) or is_disabled(bufnr) then
        return
    end

    mark_dirty(bufnr, first_row or 0, last_row or math_huge)
end

--- Enable automatic rendering.
---
--- No argument: enables globally and schedules visible windows.
--- With `bufnr` (0 = current): re-enables that buffer only.
---
--- @param bufnr? integer
function M.enable(bufnr)
    bufnr = resolve_bufnr(bufnr)

    if bufnr then
        if not api.nvim_buf_is_valid(bufnr) then return end
        state.disabled[bufnr] = nil

        if state.enabled then
            for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
                if api.nvim_win_get_buf(win) == bufnr then
                    schedule_window(win)
                end
            end
        end
        return
    end

    -- Global enable clears per-buffer manual disables.
    state.disabled = {}

    if state.enabled then
        schedule_tab_windows()
        return
    end

    state.enabled = true

    local group = api.nvim_create_augroup(AUGROUP_NAME, { clear = true })

    -- A newly displayed buffer needs a full visible render. Scrolling or
    -- resizing an existing window only needs its newly exposed rows.
    api.nvim_create_autocmd({
        "BufWinEnter",
        "WinScrolled",
        "TabEnter",
        "InsertLeave",
    }, {
        group = group,
        callback = function(args)
            local event = args.event

            if event == "WinScrolled" then
                schedule_scrolled_windows()
            elseif event == "TabEnter" then
                schedule_tab_windows()
            else
                -- BufWinEnter: the current window has just displayed a buffer.
                -- InsertLeave: the current window has just left insert mode.
                schedule_window(api.nvim_get_current_win())
            end
        end,
    })

    -- Buffers that are already displayed in the current tabpage.
    schedule_tab_windows()
end

--- Disable automatic rendering.
---
--- No argument: disables globally and clears all highlights.
--- With `bufnr` (0 = current): disables only that buffer.
---
--- @param bufnr? integer
function M.disable(bufnr)
    bufnr = resolve_bufnr(bufnr)

    if bufnr then
        if not api.nvim_buf_is_valid(bufnr) then return end
        state.disabled[bufnr] = true
        reset_buffer(bufnr, true)
        return
    end

    if not state.enabled then return end
    state.enabled = false

    -- Pending defer_fn callbacks may still run, but their identity check
    -- will fail because the dirty table is replaced here.
    state.dirty = {}

    api.nvim_del_augroup_by_name(AUGROUP_NAME)

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_valid(buf) then
            Renderer.clear(buf)
        end
    end
end

--- Re-render a window immediately.
---
--- @param win? integer
function M.refresh(win)
    if not state.enabled then return end

    if not win or win == 0 then
        win = api.nvim_get_current_win()
    end

    if not api.nvim_win_is_valid(win) then
        return
    end

    local bufnr = api.nvim_win_get_buf(win)

    if not api.nvim_buf_is_valid(bufnr) or not api.nvim_buf_is_loaded(bufnr) then
        return
    end

    if is_disabled(bufnr) then
        reset_buffer(bufnr, true)
        return
    end

    local line_count = api.nvim_buf_line_count(bufnr)
    local first_row, last_row = visible_rows(win, line_count)
    if not first_row then
        return
    end
    --- @cast last_row integer

    attach_buffer(bufnr)

    local parsers, parser_count = Scanner.enabled_parsers(bufnr)
    local providers, provider_count = Scanner.enabled_providers(bufnr)
    render_rows(bufnr, first_row, last_row, parsers, parser_count, providers, provider_count)
end

return M
