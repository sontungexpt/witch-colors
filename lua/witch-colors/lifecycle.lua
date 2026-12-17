local pairs, ipairs = pairs, ipairs
local math_max, math_min, math_huge = math.max, math.min, math.huge
local tbl_insert, tbl_sort, tbl_move = table.insert, table.sort, table.move

local vim = vim
local api, fn = vim.api, vim.fn
local defer_fn = vim.defer_fn

local M = {}

-- Renderer and Scanner are loaded lazily: the empty table below calls
-- `require` the first time one of its fields is accessed.

---@module "witch-colors.renderer"
local Renderer = {}
setmetatable(Renderer, {
    __index = function(_, key)
        Renderer = require("witch-colors.renderer")
        return Renderer[key]
    end,
})

---@module "witch-colors.scanner"
local Scanner = {}
setmetatable(Scanner, {
    __index = function(_, key)
        Scanner = require("witch-colors.scanner")
        return Scanner[key]
    end,
})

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

--- A half-open row range that needs to be rendered.
--- `[1]` is the 0-based inclusive start; `[2]` is the 0-based exclusive end.
--- For example, {10, 15} represents rows 10, 11, 12, 13, and 14.
--- @class (private) witch-colors.lifecycle.DirtyRange
--- @field [1] integer 0-based inclusive start row
--- @field [2] number  0-based exclusive end row

--- Sorted, non-overlapping, non-adjacent dirty row ranges for one buffer.
--- @alias witch-colors.lifecycle.DirtyRanges witch-colors.lifecycle.DirtyRange[]

--- @class (private) witch-colors.lifecycle.State
--- Whether automatic rendering is active.
--- @field enabled boolean
---
--- Attached buffers: bufnr -> attachment token.
--- Attachments are retained across enable/disable cycles to avoid creating
--- duplicate callbacks. A disabled attachment detaches on its next line change.
--- @field attached table<integer, table>
---
--- Pending dirty ranges per buffer (sorted, non-overlapping, non-adjacent; [1]=start row inclusive, [2]=end row exclusive).
--- An entry also means a render is already scheduled for that buffer.
--- @field dirty table<integer, witch-colors.lifecycle.DirtyRanges>
---
--- Buffers manually disabled by `M.disable(bufnr)`.
--- @field disabled table<integer, boolean>
local state = {
    enabled = false,
    attached = {},
    dirty = {},
    disabled = {},
}

--- Check whether a buffer is excluded by config or manually disabled.
--- @param bufnr integer Buffer handle to check.
--- @return boolean disabled True when the buffer should not be rendered.
local function is_disabled(bufnr)
    return is_excluded(bufnr) or state.disabled[bufnr] == true
end

--- Resolve a buffer number argument.
--- `nil` or `0` means the current buffer.
--- @param bufnr? integer
--- @return integer
local function resolve_bufnr(bufnr)
    if bufnr == nil or bufnr == 0 then return api.nvim_get_current_buf() end
    return bufnr
end

-- ============================================================================
-- Rendering
-- ============================================================================

--- Render color marks within the rows [first_row, last_row).
---
--- The caller decides which rows need work, and must already have clipped
--- them to the visible viewport.
---
--- @param bufnr integer Buffer handle to render.
--- @param first_row integer 0-based inclusive start row.
--- @param last_row integer 0-based exclusive end row.
--- @param parsers witch-colors.ParserSpec[] Enabled parser specs.
--- @param parser_count integer Number of enabled parsers.
--- @param providers witch-colors.ProviderSpec[] Enabled provider specs.
--- @param provider_count integer Number of enabled providers.
local function render_rows(bufnr, first_row, last_row, parsers, parser_count, providers, provider_count)
    -- Remove old marks in this range only, which also drops stale ones.
    Renderer.clear(bufnr, first_row, last_row)

    -- Each entry is a list of marks from one source (parsers or providers).
    local sources = {}

    if parser_count > 0 then
        -- Parsers work on text, so read the lines of this range.
        local lines = api.nvim_buf_get_lines(bufnr, first_row, last_row, false)
        local marks, count = Scanner.collect_parser_marks(bufnr, first_row, lines, parsers, parser_count)
        if count > 0 then
            sources[#sources + 1] = marks
        end
    end

    if provider_count > 0 then
        -- Providers only need the row range.
        local marks, count = Scanner.collect_provider_marks(bufnr, first_row, last_row, providers, provider_count)
        if count > 0 then
            sources[#sources + 1] = marks
        end
    end

    if next(sources) then
        -- Decide which mark wins where sources overlap, then draw.
        local marks, count = Scanner.resolve_overlaps(unpack(sources))
        if count and count > 0 then
            Renderer.render_many(bufnr, marks)
        end
    end
end

--- Get the visible buffer rows of a window.
--- @param win integer Window handle.
--- @param line_count integer Line count of the window's buffer.
--- @return integer|nil first_row 0-based inclusive, or nil when unavailable.
--- @return integer|nil last_row 0-based exclusive, or nil when unavailable.
local function visible_rows(win, line_count)
    -- `line(expr, winid)` is window-specific; returns 0 for invalid window.
    local first_line = fn.line("w0", win)
    local last_line = fn.line("w$", win)
    if first_line == 0 or last_line == 0 then
        return nil
    end

    -- `w0` is 1-based; subtract 1 for 0-based inclusive.
    -- `w$` is 1-based inclusive; that value is also a 0-based exclusive end.
    local first_row = first_line - 1
    local last_row = math_min(last_line, line_count)

    if first_row >= last_row then
        return nil
    end

    return first_row, last_row
end

--- Drop pending work and, optionally, rendered marks for a buffer.
--- @param bufnr integer
--- @param clear_marks boolean
local function reset_buffer(bufnr, clear_marks)
    state.dirty[bufnr] = nil
    if clear_marks and api.nvim_buf_is_valid(bufnr) then
        Renderer.clear(bufnr)
    end
end

-- ============================================================================
-- Deferred rendering
-- ============================================================================

--- Sort comparator for `{ first_row, last_row }` pairs by start row.
--- @param a number[]
--- @param b number[]
--- @return boolean
local function range_starts_before(a, b)
    return a[1] < b[1]
end

--- Render the pending dirty rows of a buffer that are currently visible.
---
--- There are two sorted lists of ranges:
---   views : rows shown on screen
---   dirty : rows that changed
--- Only their intersection needs rendering. Example:
---   views = [0,40)  [100,140)
---   dirty = [10,12) [50,60) [130,200)
---   result: [10,12) [130,140)
---
--- Range cost: O(W log W + W + D), W = windows, D = dirty ranges.
---
--- @param bufnr integer Buffer handle to render.
--- @param expected witch-colors.lifecycle.DirtyRanges Batch this callback was scheduled for.
local function flush_dirty(bufnr, expected)
    -- A timer cannot be cancelled here, so an old one may still fire. If the
    -- current batch is not the one it was created for, there is nothing to do.
    if state.dirty[bufnr] ~= expected then return end

    -- Take the batch out BEFORE rendering. An invalidation that happens
    -- during rendering will then create a new batch with its own timer.
    state.dirty[bufnr] = nil

    -- The plugin was disabled, or the buffer unloaded, while we were waiting.
    if not state.enabled or not api.nvim_buf_is_loaded(bufnr) then return end

    -- The buffer became excluded while we were waiting: remove its marks.
    if is_disabled(bufnr) then
        reset_buffer(bufnr, true)
        return
    end

    -- ------------------------------------------------------------------
    -- Step 1: collect what each window of the current tabpage shows.
    -- ------------------------------------------------------------------

    -- Needed to clip viewports to the end of the buffer.
    local line_count = api.nvim_buf_line_count(bufnr)
    -- `views` is a list of { first_row, last_row }.
    local views, view_count = {}, 0

    -- 0 means the current tabpage.
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        -- Ignore windows showing other buffers.
        if api.nvim_win_get_buf(win) == bufnr then
            local first_row, last_row = visible_rows(win, line_count)
            -- nil means the window has no visible rows.
            if first_row then
                view_count = view_count + 1
                views[view_count] = { first_row, last_row }
            end
        end
    end

    -- Nothing on screen: stop before doing any scanner work.
    if view_count == 0 then return end

    -- ------------------------------------------------------------------
    -- Step 2: merge viewports, so shared rows are rendered only once.
    -- Example: [0,40) [30,70) [100,140) -> [0,70) [100,140)
    -- ------------------------------------------------------------------

    -- `views[1 .. merged_count]` holds the merged result.
    local merged_count = 1
    if view_count > 1 then
        -- Sorting by start row means overlaps can only be with the previous one.
        tbl_sort(views, range_starts_before)

        for i = 2, view_count do
            local current = views[merged_count] -- last merged range
            local view = views[i]               -- next candidate

            if view[1] <= current[2] then
                -- It starts inside (or right after) `current`: extend the end.
                -- math_max covers a view fully contained in `current`.
                current[2] = math_max(current[2], view[2])
            else
                -- There is a gap: keep it as a separate range.
                merged_count = merged_count + 1
                views[merged_count] = view
            end
        end
    end
    -- Entries after `merged_count` are leftovers and are never read.

    -- ------------------------------------------------------------------
    -- Step 3: load parsers and providers once for the whole flush.
    -- ------------------------------------------------------------------

    local parsers, parser_count = Scanner.enabled_parsers(bufnr)
    local providers, provider_count = Scanner.enabled_providers(bufnr)

    -- ------------------------------------------------------------------
    -- Step 4: intersect `views` and `dirty_ranges` with two pointers.
    -- Both are sorted, so each pointer only ever moves forward.
    -- ------------------------------------------------------------------

    local dirty_ranges = expected
    local dirty_count = #dirty_ranges
    local i = 1 -- position in `views`
    local j = 1 -- position in `dirty_ranges`

    -- Once either list is used up, no more intersections are possible.
    while i <= merged_count and j <= dirty_count do
        local view, dirty = views[i], dirty_ranges[j]

        -- An intersection starts at the LATER start...
        local first_row = math_max(view[1], dirty[1])
        -- ...and ends at the EARLIER end.
        local last_row = math_min(view[2], dirty[2])

        -- start >= end means the two ranges do not overlap.
        if first_row < last_row then
            render_rows(bufnr, first_row, last_row, parsers, parser_count, providers, provider_count)
        end

        -- Discard whichever ends first: it cannot reach anything further.
        -- The other one may still overlap the next range.
        if view[2] < dirty[2] then
            i = i + 1
        else
            j = j + 1
        end
    end
end

--- Add the rows [first_row, last_row) to the buffer's pending render batch.
---
--- Invariant: `ranges` stays sorted, non-overlapping, and non-adjacent
--- or touch. Binary search here and the two pointers in `flush_dirty` rely
--- on it. Example: adding [14,30) to [0,5) [10,15) [20,25) [40,50)
--- gives [0,5) [10,30) [40,50).
---
--- @param bufnr integer Buffer handle to mark dirty.
--- @param first_row integer 0-based inclusive start row.
--- @param last_row number 0-based exclusive end row (may be `math.huge`).
--- @param immediate? boolean Flush now instead of waiting for the timer.
local function mark_dirty(bufnr, first_row, last_row, immediate)
    -- Empty or reversed range: nothing to add.
    if first_row >= last_row then return end

    -- Reuse the pending batch, or create one.
    local ranges = state.dirty[bufnr]
    local is_new = ranges == nil -- remember it: a new batch needs a timer
    if is_new then
        ranges = {}
        state.dirty[bufnr] = ranges
    end
    local count = #ranges

    -- ------------------------------------------------------------------
    -- Step 1: binary search for `lo`, the first range with
    -- last >= first_row. Everything before it is entirely above the new one.
    -- `>=` (not `>`) makes touching ranges merge too.
    -- ------------------------------------------------------------------

    local rshift = (bit or require("bit")).rshift
    -- The answer is within [lo, hi]; count + 1 means "after the last one".
    local lo, hi = 1, count + 1
    while lo < hi do
        local mid = rshift(lo + hi, 1)

        if ranges[mid][2] < first_row then
            lo = mid + 1 -- `mid` is too high up: search after it
        else
            hi = mid -- `mid` may be the answer: keep it
        end
    end

    -- ------------------------------------------------------------------
    -- Step 2: walk forward over every range that starts no later than
    -- the new one ends. Afterwards [lo, hi) is the run to merge.
    -- ------------------------------------------------------------------

    hi = lo
    while hi <= count and ranges[hi][1] <= last_row do
        hi = hi + 1
    end

    local touched = hi - lo -- number of ranges to merge with

    -- ------------------------------------------------------------------
    -- Step 3: insert or merge.
    -- ------------------------------------------------------------------

    if touched == 0 then
        -- No neighbour: insert at `lo` so the list stays sorted.
        tbl_insert(ranges, lo, { first_row, last_row })
    else
        -- Grow the first touched range, reusing its table.
        local range = ranges[lo]
        -- Start: the earlier of its start and the new start.
        range[1] = math_min(range[1], first_row)
        -- End: the later of the LAST touched end and the new end.
        range[2] = math_max(ranges[hi - 1][2], last_row)

        -- The other touched ranges are now covered by `range`.
        local shift = touched - 1
        if shift > 0 then
            local dst = lo + 1
            if tbl_move then
                tbl_move(ranges, hi, count + shift, dst)
            else
                -- Fallback: reads past `count` return nil, which clears leftovers.
                for i = dst, count do
                    ranges[i] = ranges[i + shift]
                end
            end
        end
    end

    -- ------------------------------------------------------------------
    -- Step 4: schedule the flush, AFTER the range is in the list.
    -- ------------------------------------------------------------------

    local dispatch_flush_dirty = function()
        flush_dirty(bufnr, ranges)
    end

    if immediate then
        if vim.in_fast_event() then
            -- Most API calls are forbidden in fast events: run it later.
            vim.schedule(dispatch_flush_dirty)
        else
            -- A pending timer, if any, will see the batch is gone and stop.
            flush_dirty(bufnr, ranges)
        end
    elseif is_new then
        -- One timer per batch; later calls only add ranges to it.
        defer_fn(dispatch_flush_dirty, DEBOUNCE_MS)
    end
end

-- ============================================================================
-- Text change tracking (nvim_buf_attach)
-- ============================================================================

--- Attach to a buffer, once.
---
--- Attachments are retained across enable/disable cycles to avoid duplicate
--- callbacks. The caller must ensure the buffer is loaded and not excluded.
---
--- @param bufnr integer
local function attach_buffer(bufnr)
    if state.attached[bufnr] then return end

    -- Identifies this attachment, so an outdated callback detaches itself.
    local token = {}

    local ok = api.nvim_buf_attach(bufnr, false, {
        -- Rows [first_row, last_row) were replaced by [first_row, new_last_row).
        -- Returning true detaches.
        on_lines = function(_, buf, _, first_row, last_row, new_last_row)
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
                -- Lines were inserted or deleted, shifting all later rows.
                mark_dirty(buf, first_row, math_huge)
            else
                -- Same line count: only the replaced rows (at least one).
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

--- Run the checks shared by both schedulers and read the window's viewport.
---
--- @param win integer Window handle.
--- @return integer|nil bufnr nil when there is nothing to schedule.
--- @return integer|nil first_row 0-based inclusive.
--- @return integer|nil last_row 0-based exclusive.
local function prepare_window(win)
    -- Do nothing when disabled, or when the window was closed meanwhile.
    if not state.enabled or not api.nvim_win_is_valid(win) then
        return
    end

    local bufnr = api.nvim_win_get_buf(win)
    if not api.nvim_buf_is_loaded(bufnr) then return end

    -- Excluded buffer: drop its pending work and highlights.
    if is_disabled(bufnr) then
        reset_buffer(bufnr, true)
        return
    end

    local line_count = api.nvim_buf_line_count(bufnr)
    local first_row, last_row = visible_rows(win, line_count)
    if not first_row then return end

    -- Start tracking text changes (does nothing if already attached).
    attach_buffer(bufnr)

    return bufnr, first_row, last_row
end

--- Queue the whole visible range of a window.
--- Used for buffer display, tab entry, enable and refresh.
---
--- @param win integer Window handle.
--- @param immediate? boolean Flush now instead of waiting for the timer.
local function schedule_window(win, immediate)
    local bufnr, first_row, last_row = prepare_window(win)
    if not bufnr then return end
    --- @cast first_row integer
    --- @cast last_row integer

    mark_dirty(bufnr, first_row, last_row, immediate)
end

--- Queue the rows newly exposed in a window reported by WinScrolled.
---
--- Assumes the bottom moved by as many lines as the top (`change.topline`).
---
--- @param win integer Window handle.
--- @param change { topline: integer, width: integer, height: integer } Deltas since the last event.
local function schedule_scrolled_window(win, change)
    local bufnr, first_row, last_row = prepare_window(win)
    if not bufnr then return end

    --- @cast first_row integer
    --- @cast last_row integer

    local delta = change.topline

    if change.width ~= 0 or change.height ~= 0 then
        -- Resized: queue everything visible.
        mark_dirty(bufnr, first_row, last_row)
    elseif delta < 0 then
        -- Scrolled up: `-delta` new rows at the top.
        mark_dirty(bufnr, first_row, math_min(last_row, first_row - delta))
    elseif delta > 0 then
        -- Scrolled down: `delta` new rows at the bottom.
        mark_dirty(bufnr, math_max(first_row, last_row - delta), last_row)
    end
    -- delta == 0: no new lines (e.g. horizontal scroll), nothing to do.
end

--- Queue a full visible-range render for every window in the current tab.
local function schedule_tab_windows()
    if not state.enabled then return end
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        schedule_window(win)
    end
end

--- Queue rows for the windows reported by WinScrolled.
--- `vim.v.event` has one key per affected window plus an `all` summary.
local function schedule_scrolled_windows()
    for key, change in pairs(vim.v.event) do
        -- "all" is a summary, not a window. Other keys are window IDs.
        if key ~= "all" then
            local win = tonumber(key)
            if win then
                schedule_scrolled_window(win, change)
            end
        end
    end
end

-- ============================================================================
-- Public API
-- ============================================================================

--- Notify that provider/parser data changed for a buffer range.
---
--- @param bufnr integer 0 or nil for current buffer
--- @param first_row? integer 0-based inclusive
--- @param last_row? number 0-based exclusive
function M.invalidate(bufnr, first_row, last_row)
    if not state.enabled then return end
    -- Missing bounds default to the whole buffer.
    mark_dirty(resolve_bufnr(bufnr), first_row or 0, last_row or math_huge)
end

--- Re-render a window.
---
--- @param win? integer Window handle, `0` or `nil` for the current window.
--- @param immediate? boolean Render now instead of deferring.
function M.refresh(win, immediate)
    if not state.enabled then return end
    if not win or win == 0 then
        win = api.nvim_get_current_win()
    end
    schedule_window(win, immediate)
end

--- Enable automatic rendering.
---
--- No argument: enables globally. With `bufnr` (0 = current): that buffer only.
---
--- @param bufnr? integer
function M.enable(bufnr)
    --- Required for true-color highlight rendering.
    vim.o.termguicolors = true

    if bufnr then
        bufnr = resolve_bufnr(bufnr)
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

    api.nvim_create_autocmd({
        "BufWinEnter",
        "WinScrolled",
        "TabEnter",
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
    if bufnr then
        bufnr = resolve_bufnr(bufnr)
        if not api.nvim_buf_is_valid(bufnr) then return end
        state.disabled[bufnr] = true
        reset_buffer(bufnr, true)
        return
    end

    if not state.enabled then return end
    state.enabled = false

    -- Pending timers will fail their identity check after this.
    state.dirty = {}

    api.nvim_del_augroup_by_name(AUGROUP_NAME)

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_valid(buf) then
            Renderer.clear(buf)
        end
    end
end

return M
