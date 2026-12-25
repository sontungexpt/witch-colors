local type, tonumber, pairs = type, tonumber, pairs
local setmetatable = setmetatable
local str_sub, str_byte = string.sub, string.byte
local floor = math.floor
local concat, tbl_sort = table.concat, table.sort

local bit = bit or require("bit")
local band, rshift = bit.band, bit.rshift
local bor, lshift = bit.bor, bit.lshift

local vim = vim
local api = vim.api

local nvim_set_hl = api.nvim_set_hl
local nvim_get_hl = api.nvim_get_hl
local nvim_get_color_by_name = api.nvim_get_color_by_name
local nvim_buf_set_extmark = api.nvim_buf_set_extmark
local nvim_buf_get_extmarks = api.nvim_buf_get_extmarks
local nvim_buf_del_extmark = api.nvim_buf_del_extmark
local nvim_buf_clear_namespace = api.nvim_buf_clear_namespace

local M = {}

-- ============================================================================
-- Constants
-- ============================================================================

local HL_GROUP_PREFIX = "witch-colors_"

local HASH = str_byte("#")

local BLACK, WHITE, RGB_MAX = 0x000000, 0xFFFFFF, 0xFFFFFF
local CHANNEL_MAX, CHANNEL_MASK = 0xFF, 0xFF
local RED_SHIFT, GREEN_SHIFT, ALPHA_SHIFT = 16, 8, 24
local ALPHA_FULL, ALPHA_MARKER = 0xFF, 0x100000000
local ARGB_MAX = ALPHA_MARKER + 0xFFFFFFFF
local HEX_EXPAND_SHIFT, BLEND_ROUND = 4, 0.5

-- WCAG / sRGB
local WCAG_THRESHOLD = 0.179
local SRGB_THRESHOLD, SRGB_LINEAR = 0.04045, 12.92
local SRGB_OFFSET, SRGB_SCALE, SRGB_EXPONENT = 0.055, 1.055, 2.4

--- Maps supported Neovim highlight attributes to their bit positions.
--- @type table<string, integer>
local HL_ATTR_BITS = {
    --- Color range
    fg = 0,
    bg = 1,
    sp = 2,

    --- string|number range
    blend = 3,

    --- Boolean range
    bold = 4,
    italic = 5,
    underline = 6,
    undercurl = 7,
    underdouble = 8,
    underdotted = 9,
    underdashed = 10,
    strikethrough = 11,
    overline = 12,
    reverse = 13,
    standout = 14,
    nocombine = 15,
    dim = 16,
    blink = 17,
    altfont = 18,
}

local HL_MAX_COLOR_BIT = 2
local HL_MAX_NON_BOOL_BIT = 3
local HL_FG_MASK = lshift(1, 0)

--- Returns whether the given value is a valid highlight attribute value.
--- @param att string a highlight attribute
--- @return boolean whether the attribute is a valid highlight attribute
M.is_valid_hl_attr = function(att)
    return HL_ATTR_BITS[att] ~= nil
end

--- Returns whether the given value is a valid boolean highlight attribute value.
--- @param att string a highlight attribute
--- @return boolean whether the attribute is a valid boolean highlight attribute
M.is_valid_bool_hl_attr = function(att)
    local b = HL_ATTR_BITS[att]
    return b and b > HL_MAX_NON_BOOL_BIT
end

--- @type witch-colors.RenderScope
local DEFAULT_SCOPE = "changed"
--- One namespace pair per render scope, so scopes never erase each other.
--- Created on first use: a new scope needs no change in this module.
--- @type table<witch-colors.RenderScope, { span: integer, swatch: integer }>
local NAMESPACES = setmetatable({}, {
    __index = function(t, scope)
        local namespaces = {
            span = api.nvim_create_namespace("witch-color_span_" .. scope),
            swatch = api.nvim_create_namespace("witch-color_swatch_" .. scope),
        }
        t[scope] = namespaces
        return namespaces
    end,
})

-- ============================================================================
-- Caches
-- Only composited colors depend on the backdrop, so only they are keyed by it.
-- ============================================================================

--- @type table<string, witch-colors.ColorARGBMarked|false>
local parsed_cache = {}

--- @type table<string, string>
local group_cache = {}

--- Composited colors per backdrop: `rgb_cache[backdrop][color] = rgb|false`.
--- @type table<witch-colors.ColorRGB, table<witch-colors.ColorARGBMarked, witch-colors.ColorRGB|false>>
local rgb_cache = {}

api.nvim_create_autocmd("ColorScheme", {
    callback = function()
        group_cache = {}
        rgb_cache = {}
    end,
})

-- ============================================================================
-- Backdrop
-- ============================================================================


--- Background color behind a buffer, taken from a window that shows it.
--- @param bufnr? integer Defaults to the current window.
--- @return witch-colors.ColorRGB
function M.backdrop(bufnr)
    ---@type integer?
    local win = api.nvim_get_current_win()
    if bufnr and bufnr > 0 and api.nvim_win_get_buf(win --[[@as integer]]) ~= bufnr then
        win = nil
        for _, w in ipairs(api.nvim_list_wins()) do
            if api.nvim_win_get_buf(w) == bufnr then
                win = w
                break
            end
        end
    end

    local group = "Normal"
    if win then
        ---@cast win integer
        local is_float = api.nvim_win_get_config(win).relative ~= ""
        group = is_float and "NormalFloat" or "Normal"

        for key, val in vim.wo[win].winhighlight:gmatch("([^:,]+):([^,]+)") do
            if key == group then
                group = val
                break
            end
        end
    end

    return nvim_get_hl(0, { name = group, link = false, create = false }).bg
        or (vim.o.background == "light" and WHITE or BLACK)
end

-- ============================================================================
-- Colors
-- ============================================================================

--- Select black or white text for maximum readability against an RGB background.
--- Uses WCAG relative luminance.
--- @param rgb_bg witch-colors.ColorRGB Background color in 0xRRGGBB format.
--- @return witch-colors.ColorRGB
local function readable_foreground(rgb_bg)
    local r = band(rshift(rgb_bg, RED_SHIFT), CHANNEL_MASK) / CHANNEL_MAX
    local g = band(rshift(rgb_bg, GREEN_SHIFT), CHANNEL_MASK) / CHANNEL_MAX
    local b = band(rgb_bg, CHANNEL_MASK) / CHANNEL_MAX

    r = r <= SRGB_THRESHOLD and (r / SRGB_LINEAR) or (((r + SRGB_OFFSET) / SRGB_SCALE) ^ SRGB_EXPONENT)
    g = g <= SRGB_THRESHOLD and (g / SRGB_LINEAR) or (((g + SRGB_OFFSET) / SRGB_SCALE) ^ SRGB_EXPONENT)
    b = b <= SRGB_THRESHOLD and (b / SRGB_LINEAR) or (((b + SRGB_OFFSET) / SRGB_SCALE) ^ SRGB_EXPONENT)

    local luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
    return luminance > WCAG_THRESHOLD and BLACK or WHITE
end

--- Expand a 4-bit hexadecimal channel into an 8-bit channel.
--- @param nibble integer
--- @return integer
local function expand_nibble(nibble)
    return bor(lshift(nibble, HEX_EXPAND_SHIFT), nibble)
end

--- Parse supported color notation into its packed integer representation.
---
--- Supported:
---   * Named colors and #RRGGBB handled by Neovim.
---   * #RGB
---   * #RGBA
---   * #RRGGBBAA
---
--- Encoding:
---   * 0x000000–0xFFFFFF: opaque RGB.
---   * 0x1_AARRGGBB: marker-prefixed ARGB.
---
--- @param value string
--- @return witch-colors.ColorARGBMarked|nil
local function parse_color(value)
    -- This handle #RRGGBB and Neovim colorname
    local color = nvim_get_color_by_name(value)
    if color >= 0 then return color end

    if str_byte(value, 1) ~= HASH then return nil end

    local len = #value

    if len == 4 then
        local n = tonumber(str_sub(value, 2, 4), 16)
        if not n then return nil end

        local r = rshift(n, 8)
        local g = band(rshift(n, 4), 0xF)
        local b = band(n, 0xF)
        return bor(
            lshift(expand_nibble(r), RED_SHIFT),
            lshift(expand_nibble(g), GREEN_SHIFT),
            expand_nibble(b)
        )
    end

    if len == 5 then
        local n = tonumber(str_sub(value, 2, 5), 16)
        if not n then return nil end

        local r = band(rshift(n, 12), 0xF)
        local g = band(rshift(n, 8), 0xF)
        local b = band(rshift(n, 4), 0xF)
        local a = band(n, 0xF)

        local rgb = bor(
            lshift(expand_nibble(r), RED_SHIFT),
            lshift(expand_nibble(g), GREEN_SHIFT),
            expand_nibble(b)
        )
        local alpha = expand_nibble(a)
        if alpha == ALPHA_FULL then return rgb end
        return ALPHA_MARKER + alpha * 0x1000000 + rgb
    end

    if len == 9 then
        local n = tonumber(str_sub(value, 2, 9), 16)
        if not n then return nil end

        local rgb = rshift(n, 8)
        local alpha = band(n, 0xFF)
        if alpha == ALPHA_FULL then return rgb end
        return ALPHA_MARKER + alpha * 0x1000000 + rgb
    end

    return nil
end

--- Normalize a color input to a packed ARGB/RGB integer.
--- @param color witch-colors.Color
--- @return integer|nil
local function normalize_color(color)
    local color_type = type(color)
    if color_type == "number" then
        return color % 1 == 0 and color or nil
    elseif color_type ~= "string" then
        return nil
    end

    local cached = parsed_cache[color]
    if cached == nil then
        cached = parse_color(color) or false
        parsed_cache[color] = cached
    end

    return cached or nil
end

--- Composite a packed color over the backdrop. Results are cached per backdrop.
--- @param color witch-colors.ColorARGBMarked
--- @param backdrop witch-colors.ColorRGB
--- @return witch-colors.ColorRGB|nil
local function resolve_color(color, backdrop)
    -- Cache is per backdrop because translucent colors depend on it.
    local cache = rgb_cache[backdrop]
    if not cache then
        cache = {}
        rgb_cache[backdrop] = cache
    end

    local cached = cache[color]
    if cached == false then return nil end
    if cached ~= nil then return cached end

    -- Accept plain RGB (0xRRGGBB) or marker-prefixed ARGB (0x1AARRGGBB).
    if color < 0 or (color > RGB_MAX and color < ALPHA_MARKER) or color > ARGB_MAX then
        cache[color] = false
        return nil
    end

    local resolved = color

    -- Marker-prefixed ARGB: unpack alpha/RGB and composite over backdrop.
    if color > RGB_MAX then
        local packed = color - ALPHA_MARKER
        local alpha = band(rshift(packed, ALPHA_SHIFT), CHANNEL_MASK) / ALPHA_FULL

        local r = band(rshift(packed, RED_SHIFT), CHANNEL_MASK)
        local g = band(rshift(packed, GREEN_SHIFT), CHANNEL_MASK)
        local b = band(packed, CHANNEL_MASK)

        local br = band(rshift(backdrop, RED_SHIFT), CHANNEL_MASK)
        local bg = band(rshift(backdrop, GREEN_SHIFT), CHANNEL_MASK)
        local bb = band(backdrop, CHANNEL_MASK)

        resolved = bor(
            lshift(floor(r * alpha + br * (1 - alpha) + BLEND_ROUND), RED_SHIFT),
            lshift(floor(g * alpha + bg * (1 - alpha) + BLEND_ROUND), GREEN_SHIFT),
            floor(b * alpha + bb * (1 - alpha) + BLEND_ROUND)
        )
    end

    cache[color] = resolved
    return resolved
end

-- ============================================================================
-- Highlight groups
-- ============================================================================

--- Compares values by type, then by native ordering.
--- @param a number|string
--- @param b number|string
--- @return boolean
local function number_string_less(a, b)
    local ta, tb = type(a), type(b)
    return ta == tb and a < b or ta < tb
end

--- Resolve and validate normalized Neovim highlight attributes.
---
--- The core must translate semantic fields such as `color` into `fg` or
--- `bg` before passing marks to the drawer.
---
--- Color attributes and blend are stored with their actual values.
--- Enabled boolean attributes are stored as true and represented in the mask.
--- Disabled boolean attributes are omitted.
---
--- The cache key consists of:
---   1. The attribute mask.
---   2. The values of fg, bg, sp, and blend, when present.
---
--- @param spec witch-colors.HLAttrs
--- @param backdrop witch-colors.ColorRGB
--- @return vim.api.keyset.highlight|nil attrs
--- @return string|nil cache_key
local function build_hl_attrs(spec, backdrop)
    local attrs = {}
    local mask = 0

    ---@type (string|number)[]
    local key_values = {}
    local key_count = 0

    for key, value in pairs(spec) do
        local attr_bit = HL_ATTR_BITS[key]

        if attr_bit ~= nil then
            if attr_bit <= HL_MAX_COLOR_BIT then
                if value ~= "NONE" then
                    local color = normalize_color(value)
                    if color == nil then return nil end

                    value = resolve_color(color, backdrop)
                    if value == nil then return nil end
                end

                attrs[key] = value
                mask = bor(mask, lshift(1, attr_bit))

                --- Add value to serialization
                key_count = key_count + 1
                key_values[key_count] = value
            elseif attr_bit <= HL_MAX_NON_BOOL_BIT then
                --- All string and number values are passed directly to nvim_set_hl
                --- If user provides invalid values, nvim_set_hl will raise an error

                attrs[key] = value
                mask = bor(mask, lshift(1, attr_bit))

                --- Add value to serialization
                key_count = key_count + 1
                key_values[key_count] = value
            elseif value then
                --- All true boolean values are passed as `true` to nvim_set_hl
                attrs[key] = true
                mask = bor(mask, lshift(1, attr_bit))
            end
        end
    end

    if mask == 0 then return nil end

    local bg = attrs.bg
    if bg ~= nil and bg ~= "NONE" and attrs.fg == nil then
        local fg = readable_foreground(bg)
        mask = bor(mask, HL_FG_MASK)
        attrs.fg = fg

        --- Add value to serialization
        key_count = key_count + 1
        key_values[key_count] = fg
    end

    if key_count > 1 then
        tbl_sort(key_values, number_string_less)
    end

    --- Add the mask to the end of the key values
    key_count = key_count + 1
    key_values[key_count] = mask

    --- No need to convert value to string here because we only support string and number for key_values

    return attrs, concat(key_values, "_")
end

--- Get or define a highlight group for the complete mark.
--- @param spec witch-colors.HLAttrs
--- @param backdrop witch-colors.ColorRGB
--- @return string|nil
local function ensure_group(spec, backdrop)
    local attrs, key = build_hl_attrs(spec, backdrop)
    if not attrs then return nil end
    --- @cast key string

    local cached = group_cache[key]
    if cached then return cached end

    local group = HL_GROUP_PREFIX .. key

    nvim_set_hl(0, group, attrs)
    group_cache[key] = group

    return group
end

-- ============================================================================
-- Extmarks
-- ============================================================================

--- @class (private) witch-colors.renderer.RenderCtx
--- @field bufnr integer
--- @field backdrop witch-colors.ColorRGB

---Get span extmark start column for a mark.
---@param mark witch-colors.RowColorMark Source mark
---@return integer col Start column for span highlight
local function span_col(mark)
    return mark.col_start
end

---Get swatch extmark column for a mark (left/right side).
---@param mark witch-colors.RowColorMark Source mark
---@return integer col Column where swatch virtual text is placed
local function swatch_col(mark)
    return mark.swatch_side == "right" and mark.col_end or mark.col_start
end

---Sort comparator for swatch marks by (row, swatch column, col_start).
---@param a witch-colors.RowColorMark First mark
---@param b witch-colors.RowColorMark Second mark
---@return boolean before True when `a` should come before `b`
local function swatch_before(a, b)
    if a.row ~= b.row then return a.row < b.row end
    local ca, cb = swatch_col(a), swatch_col(b)
    if ca ~= cb then return ca < cb end
    return a.col_start < b.col_start
end

---Create or update a span highlight extmark.
---@param bufnr integer Target buffer handle
---@param ns integer Namespace id
---@param row integer 0-based row
---@param mark witch-colors.RowColorMark Source mark
---@param group string Highlight group name
---@param id? integer Existing extmark id to update
---@return integer extmark_id Created/updated extmark id
local function set_span(bufnr, ns, row, mark, group, id)
    return nvim_buf_set_extmark(bufnr, ns, row, mark.col_start, {
        id = id,
        end_col = mark.col_end,
        hl_group = group,
        priority = mark.extmark_priority,
        strict = false,
        invalidate = true,
        undo_restore = false,
    })
end

---Create or update an inline swatch virtual-text extmark.
---@param bufnr integer Target buffer handle
---@param ns integer Namespace id
---@param row integer 0-based row
---@param mark witch-colors.RowColorMark Source mark
---@param group string Highlight group name
---@param id? integer Existing extmark id to update
---@return integer extmark_id Created/updated extmark id
local function set_swatch(bufnr, ns, row, mark, group, id)
    return nvim_buf_set_extmark(bufnr, ns, row, swatch_col(mark), {
        id = id,
        virt_text = { { mark.swatch, group } },
        virt_text_pos = "inline",
        hl_mode = "combine",
        priority = mark.extmark_priority,
        strict = false,
        invalidate = true,
        undo_restore = false,
    })
end

---Check whether an existing span extmark matches the desired mark/group.
---@param details vim.api.keyset.extmark_details Existing extmark details
---@param mark witch-colors.RowColorMark Desired mark
---@param group string Desired highlight group
---@param row integer Expected row
---@return boolean same True when no update is needed
local function span_same(details, mark, group, row)
    return details.end_col == mark.col_end
        and details.end_row == row
        and details.hl_group == group
        and details.priority == mark.extmark_priority
end

---Check whether an existing swatch extmark matches the desired mark/group.
---@param details vim.api.keyset.extmark_details Existing extmark details
---@param mark witch-colors.RowColorMark Desired mark
---@param group string Desired highlight group
---@param _row integer Expected row (unused)
---@return boolean same True when no update is needed
local function swatch_same(details, mark, group, _row)
    local vt = details.virt_text
    local chunk = vt and vt[1]
    return (details.virt_text_pos == "inline"
        and details.hl_mode == "combine"
        and details.priority == mark.extmark_priority
        and vt ~= nil and #vt == 1
        and chunk ~= nil and chunk[1] == mark.swatch and chunk[2] == group) == true
end

--- Sync extmarks in [first_row, last_row) with desired marks (url-open style).
---
--- Both existing extmarks and desired marks are in (row, col) order, so we merge-walk:
---   existing before desired -> stale extmark, delete it
---   desired before existing -> missing extmark, create it
---   same position           -> keep if identical, otherwise update by id
--- Then delete leftover existing / create leftover desired.
---
--- @param ctx witch-colors.renderer.RenderCtx
--- @param ns integer
--- @param first_row integer
--- @param last_row integer
--- @param marks witch-colors.RowColorMark[]
--- @param count integer
--- @param is_swatch boolean
local function sync_marks(ctx, ns, first_row, last_row, marks, count, is_swatch)
    if first_row >= last_row then return end
    local bufnr, backdrop = ctx.bufnr, ctx.backdrop
    if count == 0 then
        nvim_buf_clear_namespace(bufnr, ns, first_row, last_row)
        return
    end

    -- Marks are sorted by (row, col_start). Swatches may be placed at col_end
    -- (side="right"), so only re-sort swatches when a right-side mark exists.
    if is_swatch and count > 1 then
        for i = 1, count do
            if marks[i].swatch_side == "right" then
                tbl_sort(marks, swatch_before)
                break
            end
        end
    end

    -- Pick kind-specific operations once to avoid per-item branching.
    local set = is_swatch and set_swatch or set_span
    local same = is_swatch and swatch_same or span_same
    local get_col = is_swatch and swatch_col or span_col

    local existing = nvim_buf_get_extmarks(bufnr, ns, { first_row, 0 }, { last_row - 1, -1 }, { details = true })
    --- @cast existing vim.api.keyset.get_extmark_item[]
    local ecount = #existing

    -- Fast path: nothing in range yet, just draw.
    if ecount == 0 then
        for i = 1, count do
            local mark = marks[i]
            local group = ensure_group(mark, backdrop)
            if group then
                set(bufnr, ns, mark.row, mark, group)
            end
        end
        return
    end

    -- Merge-walk: advance the side that is "behind" in (row, col) order.
    local m, l = 1, 1
    while m <= ecount and l <= count do
        local ex = existing[m]
        --- @cast ex vim.api.keyset.get_extmark_item
        local mark = marks[l]
        local row = mark.row
        local col = get_col(mark)
        local ex_row, ex_col = ex[2], ex[3]

        if ex_row < row or (ex_row == row and ex_col < col) then
            -- Existing extmark has no matching desired mark here.
            nvim_buf_del_extmark(bufnr, ns, ex[1])
            m = m + 1
        elseif ex_row > row or ex_col > col then
            -- Desired mark has no existing extmark here.
            local group = ensure_group(mark, backdrop)
            if group then
                set(bufnr, ns, row, mark, group)
            end
            l = l + 1
        else
            -- Same position: update only when visual payload differs.
            local details = ex[4]
            --- @cast details vim.api.keyset.extmark_details
            local group = ensure_group(mark, backdrop)
            if not group then
                nvim_buf_del_extmark(bufnr, ns, ex[1])
            elseif not same(details, mark, group, row) then
                set(bufnr, ns, row, mark, group, ex[1])
            end
            m, l = m + 1, l + 1
        end
    end

    -- Drop stale extmarks after the last matched desired mark.
    for i = m, ecount do
        local ex = existing[i]
        --- @cast ex vim.api.keyset.get_extmark_item
        nvim_buf_del_extmark(bufnr, ns, ex[1])
    end
    -- Draw remaining desired marks after the last matched extmark.
    for i = l, count do
        local mark = marks[i]
        local group = ensure_group(mark, backdrop)
        if group then
            set(bufnr, ns, mark.row, mark, group)
        end
    end
end

--- Draw one mark without syncing (used by append_marks).
--- @param ctx witch-colors.renderer.RenderCtx
--- @param namespaces { span: integer, swatch: integer }
--- @param mark witch-colors.RowColorMark
local function draw_mark(ctx, namespaces, mark)
    local group = ensure_group(mark, ctx.backdrop)
    if not group then return end

    local swatch = mark.swatch
    if swatch and swatch ~= "" then
        set_swatch(ctx.bufnr, namespaces.swatch, mark.row, mark, group)
    else
        set_span(ctx.bufnr, namespaces.span, mark.row, mark, group)
    end
end

-- ============================================================================
-- Public API
-- ============================================================================

--- Replace the marks of one scope in [first_row, last_row).
--- Existing extmarks are synced in place (stale removed, changed updated, unchanged kept).
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param last_row integer 0-based exclusive
--- @param marks witch-colors.RowColorMark[]
--- @param scope? witch-colors.RenderScope
function M.render_range(bufnr, first_row, last_row, marks, scope)
    if first_row >= last_row then return end

    local namespaces = NAMESPACES[scope or DEFAULT_SCOPE]
    local n = #marks
    local span_marks, span_count = {}, 0
    local swatch_marks, swatch_count = {}, 0

    for i = 1, n do
        local mark = marks[i]
        local swatch = mark.swatch
        if swatch and swatch ~= "" then
            swatch_count = swatch_count + 1
            swatch_marks[swatch_count] = mark
        else
            span_count = span_count + 1
            span_marks[span_count] = mark
        end
    end

    local ctx = { bufnr = bufnr, backdrop = M.backdrop(bufnr) }
    sync_marks(ctx, namespaces.span, first_row, last_row, span_marks, span_count, false)
    sync_marks(ctx, namespaces.swatch, first_row, last_row, swatch_marks, swatch_count, true)
end

--- Add marks without removing existing marks.
--- @param bufnr integer
--- @param marks witch-colors.RowColorMark[]
--- @param scope? witch-colors.RenderScope
function M.append_marks(bufnr, marks, scope)
    local namespaces = NAMESPACES[scope or DEFAULT_SCOPE]
    local ctx = {
        bufnr = bufnr,
        backdrop = M.backdrop(bufnr),
    }

    for i = 1, #marks do
        draw_mark(ctx, namespaces, marks[i])
    end
end

--- Clear a row range; all scopes unless `scope` is given.
--- @param bufnr integer
--- @param first_row? integer
--- @param last_row? integer
--- @param scope? witch-colors.RenderScope
function M.clear_range(bufnr, first_row, last_row, scope)
    first_row = first_row or 0
    last_row = last_row or -1

    for name, namespaces in pairs(NAMESPACES) do
        if not scope or scope == name then
            nvim_buf_clear_namespace(bufnr, namespaces.span, first_row, last_row)
            nvim_buf_clear_namespace(bufnr, namespaces.swatch, first_row, last_row)
        end
    end
end

---Get or create a highlight group for a mark-like color spec.
---@param spec witch-colors.HLAttrs Highlight/color spec
---@param backgroup? witch-colors.ColorRGB Backdrop color (defaults to current window backdrop)
---@return string|nil group Highlight group name, or nil when spec is invalid
function M.hl_group(spec, backgroup)
    backgroup = backgroup or M.backdrop(0)
    return ensure_group(spec, backgroup)
end

return M
