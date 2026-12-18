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

local DEFAULT_PRIORITY = 150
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

--- @type witch-colors.RenderScope
local DEFAULT_SCOPE = "changed"
--- One namespace pair per render scope, so scopes never erase each other.
--- Created on first use: a new scope needs no change in this module.
--- @type table<witch-colors.RenderScope, { span: integer, swatch: integer }>
local NAMESPACES = setmetatable({}, {
    __index = function(t, scope)
        local namespaces = {
            span = api.nvim_create_namespace("witch-colors_" .. scope .. "_span"),
            swatch = api.nvim_create_namespace("witch-colors_" .. scope .. "_swatch"),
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
    group = api.nvim_create_augroup("witch-colors.renderer.colorscheme", { clear = true }),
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
    if bufnr and bufnr > 0 and api.nvim_win_get_buf( --[[@cast win integer]] win) ~= bufnr then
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
--- @field extmarks witch-colors.renderer.ExtmarkIndex
--- @field keep table<integer, boolean>

local DETAILS_ENABLED = { details = true }

--- @alias witch-colors.renderer.Extmark vim.api.keyset.get_extmark_item
--- @alias witch-colors.renderer.ExtmarkRowIndex table<integer, witch-colors.renderer.Extmark[]>
--- @alias witch-colors.renderer.ExtmarkIndex table<integer, table<integer, witch-colors.renderer.ExtmarkRowIndex>>

--- Lazy per-namespace extmark index for a row range.
--- Lookup shape: index[ns][row][col] = { extmark, ... }
--- Extmarks are fetched once per namespace.
local ExtmarkIndex_MT = {
    __index = function(self, ns)
        --- @type table<integer, witch-colors.renderer.ExtmarkRowIndex>
        local by_row = {}
        local list = api.nvim_buf_get_extmarks(
            self._bufnr, ns,
            { self._first_row, 0 }, { self._last_row - 1, -1 },
            DETAILS_ENABLED
        )
        for i = 1, #list do
            local e = list[i] -- { id, row, col, details }
            local row = e[2]
            local col = e[3]

            local cols = by_row[row]
            if not cols then
                cols = {}
                by_row[row] = cols
            end

            local at = cols[col]
            if not at then
                at = {}
                cols[col] = at
            end

            at[#at + 1] = e
        end

        self[ns] = by_row
        return by_row
    end,
}

--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param last_row integer 0-based exclusive
--- @return witch-colors.renderer.ExtmarkIndex
local function lazy_extmarks(bufnr, first_row, last_row)
    return setmetatable({
        _bufnr = bufnr,
        _first_row = first_row,
        _last_row = last_row,
    }, ExtmarkIndex_MT)
end

--- Draw a span highlight extmark, or keep an identical existing one.
--- @param ctx witch-colors.renderer.RenderCtx
--- @param ns integer
--- @param mark witch-colors.RowColorMark
local function draw_span(ctx, ns, mark)
    local group = ensure_group(mark, ctx.backdrop)
    if not group then return end

    nvim_buf_set_extmark(ctx.bufnr, ns, mark.row, mark.col_start, {
        end_col = mark.col_end,
        hl_group = group,
        priority = mark.extmark_priority or DEFAULT_PRIORITY,
        strict = false,
        invalidate = true,
        undo_restore = false,
    })
end



--- Draw a swatch, or keep an identical existing one.
--- @param ctx witch-colors.renderer.RenderCtx
--- @param ns integer
--- @param mark witch-colors.RowColorMark
local function draw_swatch(ctx, ns, mark)
    local group = ensure_group(mark, ctx.backdrop)
    if not group then return end

    local row = mark.row
    local col = mark.swatch_side == "right" and mark.col_end or mark.col_start
    local text = mark.swatch
    local priority = mark.extmark_priority or DEFAULT_PRIORITY

--     local row_marks = ctx.extmarks[ns][row]
--     local existing = row_marks and row_marks[col]
--
--     if existing then
--         for i = 1, #existing do
--             local d = existing[i][4]
--             local chunk = d.virt_text and d.virt_text[1]
--             if chunk and chunk[1] == text and chunk[2] == group and d.priority == priority
--                 and not ctx.keep[existing[i][1]]
--             then
--                 ctx.keep[existing[i][1]] = true
--                 return
--             end
--         end
--     end

    local id = nvim_buf_set_extmark(ctx.bufnr, ns, row, col, {
        virt_text = { { text, group } },
        virt_text_pos = "inline",
        hl_mode = "combine",
        priority = priority,
        invalidate = true,
        undo_restore = false,
        strict = false,
    })
    ctx.keep[id] = true
end
-- local function draw_swatch(ctx, ns, mark)
--     local group = ensure_group(mark, ctx.backdrop)
--     if not group then return end
--
--     local row = mark.row
--     local col = mark.swatch_side == "right" and mark.col_end or mark.col_start
--     local text = mark.swatch
--     local priority = mark.extmark_priority or DEFAULT_PRIORITY
--
--     local existing = nvim_buf_get_extmarks(
--         ctx.bufnr, ns, { row, col }, { row, col }, DETAILS_ENABLED
--     )
--
--     for i = 1, #existing do
--         local details = existing[i][4]
--         ---@cast details vim.api.keyset.extmark_details
--
--         local chunk = details.virt_text and details.virt_text[1]
--         if chunk
--             and chunk[1] == text
--             and chunk[2] == group
--             and details.priority == priority
--         then
--             return
--         end
--     end
--
--     for i = 1, #existing do
--         nvim_buf_del_extmark(ctx.bufnr, ns, existing[i][1])
--     end
--
--     nvim_buf_set_extmark(ctx.bufnr, ns, row, col, {
--         virt_text = { { text, group } },
--         virt_text_pos = "inline",
--         hl_mode = "combine",
--         priority = priority,
--         strict = false,
--     })
-- end

--- Render one mark (span or swatch).
--- @param ctx witch-colors.renderer.RenderCtx
--- @param namespaces { span: integer, swatch: integer }
--- @param mark witch-colors.RowColorMark
local function draw_mark(ctx, namespaces, mark)
    local swatch = mark.swatch
    if swatch and swatch ~= "" then
        draw_swatch(ctx, namespaces.swatch, mark)
    else
        draw_span(ctx, namespaces.span, mark)
    end
end

-- ============================================================================
-- Public API
-- ============================================================================

--- Replace the marks of one scope in [first_row, last_row).
--- Spans are cleared and redrawn; unchanged swatches stay, so text never jumps.
--- @param bufnr integer
--- @param first_row integer 0-based inclusive
--- @param last_row integer 0-based exclusive
--- @param marks witch-colors.RowColorMark[]
--- @param scope? witch-colors.RenderScope
function M.render_range(bufnr, first_row, last_row, marks, scope)
    if first_row >= last_row then return end

    local namespaces = NAMESPACES[scope or DEFAULT_SCOPE]
    local ctx = {
        bufnr = bufnr,
        backdrop = M.backdrop(bufnr),
        extmarks = lazy_extmarks(bufnr, first_row, last_row),
        keep = {},
    }

    -- The span is always cleared, so text never jumps just clear it directly
    api.nvim_buf_clear_namespace(bufnr, namespaces.span, first_row, last_row)
    api.nvim_buf_clear_namespace(bufnr, namespaces.swatch, first_row, last_row)

    for i = 1, #marks do
        draw_mark(ctx, namespaces, marks[i])
    end

    for ns, extmarks in pairs(ctx.extmarks) do
        if type(ns) == "number" then
            for _, cols in pairs(extmarks) do
                for _, list in pairs(cols) do
                    for i = 1, #list do
                        local id = list[i][1]
                        if not ctx.keep[id] then
                            nvim_buf_del_extmark(ctx.bufnr, ns, id)
                        end
                    end
                end
            end
        end
    end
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
---@param spec witch-colors.HLAttrs
---@return string|nil
function M.hl_group(spec, backgroup)
    backgroup = backgroup or M.backdrop(0)
    return ensure_group(spec, backgroup)
end

return M
