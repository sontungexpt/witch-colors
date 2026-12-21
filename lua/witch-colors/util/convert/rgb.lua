---@version JIT

local type, tonumber = type, tonumber
local str_find, str_byte, str_sub = string.find, string.byte, string.sub
local floor = math.floor

local bit = bit or require("bit")
local bit_band, bit_rshift, bit_tohex = bit.band, bit.rshift, bit.tohex

local M = {}

local RGB_MAX = 0xFFFFFF
local ALPHA_MARKER = 0x100000000
local ALPHA_COLOR_MAX = 0xFFFFFFFF
local ALPHA_FULL = 0xFF
local BYTE_MASK = 0xFF
local HASH = 35 -- '#'

-- bit.tohex: n > 0 -> lowercase, n < 0 -> UPPERCASE
local HEX6 = -6 -- #RRGGBB
local HEX8 = -8 -- #RRGGBBAA

-- Positional multipliers (arithmetic packing avoids signed int32 from BitOp)
local B8 = 0x100
local B16 = 0x10000
local B24 = 0x1000000

-- ============================================================================
-- Private helpers
-- ============================================================================

---Clamp to `[0, 255]` and round half-up. `NaN` becomes `0`.
---@param value number Input channel value
---@return integer byte Clamped/rounded byte value [0,255]
local function clamp_byte(value)
    if not (value > 0) then return 0 end
    if value >= 255 then return 255 end

    return floor(value + 0.5)
end

---Pack byte channels. Opaque -> `0xRRGGBB`, otherwise `0x1_AARRGGBB`.
---@param r integer Red byte [0,255]
---@param g integer Green byte [0,255]
---@param b integer Blue byte [0,255]
---@param a integer Alpha byte [0,255]
---@return witch-colors.ColorARGBMarked color Marked RGB/ARGB integer
local function pack_marked(r, g, b, a)
    if a == ALPHA_FULL then
        return r * B16 + g * B8 + b
    end

    return ALPHA_MARKER + a * B24 + r * B16 + g * B8 + b
end

---Format byte channels as `#RRGGBB` (letter case follows `HEX6`).
---@param r integer Red byte [0,255]
---@param g integer Green byte [0,255]
---@param b integer Blue byte [0,255]
---@return string hex Hex string `#RRGGBB`
local function format_hex6(r, g, b)
    return "#" .. bit_tohex(r * B16 + g * B8 + b, HEX6)
end

---Format byte channels as `#RRGGBBAA` (letter case follows `HEX8`).
---Alpha is always written, even when `FF`.
---@param r integer Red byte [0,255]
---@param g integer Green byte [0,255]
---@param b integer Blue byte [0,255]
---@param a integer Alpha byte [0,255]
---@return string hex Hex string `#RRGGBBAA`
local function format_hex8(r, g, b, a)
    return "#" .. bit_tohex(r * B24 + g * B16 + b * B8 + a, HEX8)
end

---Validate `#RGB` / `#RGBA` / `#RRGGBB` / `#RRGGBBAA` (`#` optional) without allocating.
---@param hex any Hex string input to validate
---@return integer|nil digits `3`, `4`, `6`, or `8` (excluding `#`); `nil` if invalid
---@return integer|nil init Start index (`1`, or `2` when input starts with `#`)
local function scan_hex(hex)
    if type(hex) ~= "string" then
        return nil, nil
    end

    local len = #hex
    local init = 1

    if str_byte(hex, 1) == HASH then
        init = 2
        len = len - 1
    end

    if (len ~= 3 and len ~= 4 and len ~= 6 and len ~= 8)
        or str_find(hex, "[^%x]", init)
    then
        return nil, nil
    end

    return len, init
end

---Parse `#RGB` / `#RGBA` / `#RRGGBB` / `#RRGGBBAA` (`#` optional) into a plain integer.
---Short forms are expanded (`#abc` -> `0xAABBCC`, `#abcd` -> `0xAABBCCDD`).
---@param hex any Hex string input to parse
---@return integer|nil value Parsed integer (`0xRRGGBB` or `0xRRGGBBAA`)
---@return integer|nil digits Normalized digit count (`6` or `8`)
local function parse_hex(hex)
    local digits, init = scan_hex(hex)

    if not digits then
        return nil, nil
    end

    local s = init == 2 and str_sub(hex, 2) or hex
    if digits == 3 or digits == 4 then
        s = s:gsub("%x", "%1%1")
        digits = digits * 2
    end

    return tonumber(s, 16), digits
end

---Split a parsed hex integer into byte channels. Alpha is `255` for 6 digits.
---@param value integer Parsed hex integer value
---@param digits integer Normalized hex digit count (`6` or `8`)
---@return integer r Red byte [0,255]
---@return integer g Green byte [0,255]
---@return integer b Blue byte [0,255]
---@return integer a Alpha byte [0,255]
local function unpack_hex(value, digits)
    if digits == 6 then
        return bit_band(bit_rshift(value, 16), BYTE_MASK),
            bit_band(bit_rshift(value, 8), BYTE_MASK),
            bit_band(value, BYTE_MASK),
            ALPHA_FULL
    end

    return bit_band(bit_rshift(value, 24), BYTE_MASK),
        bit_band(bit_rshift(value, 16), BYTE_MASK),
        bit_band(bit_rshift(value, 8), BYTE_MASK),
        bit_band(value, BYTE_MASK)
end

---Split a `ColorARGBMarked` into byte channels.
---@param color any Color value to unpack
---@return integer|nil r Red byte, or nil if invalid
---@return integer|nil g Green byte, or nil if invalid
---@return integer|nil b Blue byte, or nil if invalid
---@return integer|nil a Alpha byte, or nil if invalid
local function unpack_marked(color)
    if type(color) ~= "number" or color < 0 or color % 1 ~= 0 then
        return nil
    end

    if color <= RGB_MAX then
        return bit_band(bit_rshift(color, 16), BYTE_MASK),
            bit_band(bit_rshift(color, 8), BYTE_MASK),
            bit_band(color, BYTE_MASK),
            ALPHA_FULL
    end

    if color < ALPHA_MARKER or color > ALPHA_MARKER + ALPHA_COLOR_MAX then
        return nil
    end

    local packed = color - ALPHA_MARKER

    return bit_band(bit_rshift(packed, 16), BYTE_MASK),
        bit_band(bit_rshift(packed, 8), BYTE_MASK),
        bit_band(packed, BYTE_MASK),
        bit_band(bit_rshift(packed, 24), BYTE_MASK)
end

---Fill `out` with the channels, or create a new tuple when `out` is nil.
---@param out? witch-colors.RGBA Optional destination tuple to reuse
---@param r integer Red byte [0,255]
---@param g integer Green byte [0,255]
---@param b integer Blue byte [0,255]
---@param a integer Alpha byte [0,255]
---@return witch-colors.RGBA rgba RGBA tuple `{r,g,b,a}`
local function fill_rgba(out, r, g, b, a)
    if out then
        out[1], out[2], out[3], out[4] = r, g, b, a
        return out
    end

    return { r, g, b, a }
end

-- ============================================================================
-- RGB channels [0, 255]
-- ============================================================================

---Convert RGB channels to a plain `0xRRGGBB` integer.
---
---```lua
---M.rgb_to_marked(255, 128, 0) --> 0xFF8000
---```
---@param r number  Red in `[0, 255]` (clamped, rounded half-up).
---@param g number  Green in `[0, 255]`.
---@param b number  Blue in `[0, 255]`.
---@return witch-colors.ColorARGBMarked color  Always plain RGB (opaque).
---@nodiscard
---@see witch-colors.convert.rgba_to_marked
function M.rgb_to_marked(r, g, b)
    return clamp_byte(r) * B16 + clamp_byte(g) * B8 + clamp_byte(b)
end

---Convert RGB channels to `#RRGGBB` (letter case follows `HEX6`).
---
---```lua
---M.rgb_to_hex(255, 128, 0) --> "#FF8000"
---```
---@param r number  Red in `[0, 255]`.
---@param g number  Green in `[0, 255]`.
---@param b number  Blue in `[0, 255]`.
---@return string hex  `#RRGGBB`.
---@nodiscard
---@see witch-colors.convert.rgba_to_hex
function M.rgb_to_hex(r, g, b)
    return format_hex6(clamp_byte(r), clamp_byte(g), clamp_byte(b))
end

-- ============================================================================
-- RGBA channels [0, 255]
-- ============================================================================

---Convert RGBA channels to `ColorARGBMarked`.
---
---Opaque colors (`a == 255`) become plain `0xRRGGBB`, others `0x1_AARRGGBB`.
---
---```lua
---M.rgba_to_marked(255, 128, 0, 255) --> 0xFF8000
---M.rgba_to_marked(255, 128, 0, 128) --> 0x180FF8000
---```
---@param r number  Red in `[0, 255]`.
---@param g number  Green in `[0, 255]`.
---@param b number  Blue in `[0, 255]`.
---@param a number  Alpha in `[0, 255]`.
---@return witch-colors.ColorARGBMarked color Marked RGB/ARGB color integer
---@nodiscard
---@see witch-colors.convert.rgb_to_marked
function M.rgba_to_marked(r, g, b, a)
    return pack_marked(clamp_byte(r), clamp_byte(g), clamp_byte(b), clamp_byte(a))
end

---Convert RGBA channels to `#RRGGBBAA` (letter case follows `HEX8`).
---
---Alpha is always written, even when it is `255`.
---
---```lua
---M.rgba_to_hex(255, 128, 0, 128) --> "#FF800080"
---M.rgba_to_hex(255, 128, 0, 255) --> "#FF8000FF"
---```
---@param r number  Red in `[0, 255]`.
---@param g number  Green in `[0, 255]`.
---@param b number  Blue in `[0, 255]`.
---@param a number  Alpha in `[0, 255]`.
---@return string hex  `#RRGGBBAA`.
---@nodiscard
---@see witch-colors.convert.rgb_to_hex
function M.rgba_to_hex(r, g, b, a)
    return format_hex8(clamp_byte(r), clamp_byte(g), clamp_byte(b), clamp_byte(a))
end

-- ============================================================================
-- RGB(A) float channels [0, 1]   ("f" = float; alpha optional)
-- ============================================================================

---Convert float RGB(A) channels to `ColorARGBMarked`.
---
---```lua
---M.rgbaf_to_marked(1, 0.5, 0)      --> 0xFF8000
---M.rgbaf_to_marked(1, 0.5, 0, 0.5) --> 0x180FF8000
---```
---@param r number|nil  Red in `[0, 1]`, default `0`.
---@param g number|nil  Green in `[0, 1]`, default `0`.
---@param b number|nil  Blue in `[0, 1]`, default `0`.
---@param a? number     Alpha in `[0, 1]`, default `1`.
---@return witch-colors.ColorARGBMarked color Marked RGB/ARGB color integer
---@nodiscard
function M.rgbaf_to_marked(r, g, b, a)
    return pack_marked(
        clamp_byte((r or 0) * 255),
        clamp_byte((g or 0) * 255),
        clamp_byte((b or 0) * 255),
        a == nil and ALPHA_FULL or clamp_byte(a * 255)
    )
end

---Convert float RGB(A) channels to hex.
---
---Returns `#RRGGBB` when `a` is nil, otherwise `#RRGGBBAA`.
---
---```lua
---M.rgbaf_to_hex(1, 0.5, 0)      --> "#FF8000"
---M.rgbaf_to_hex(1, 0.5, 0, 1)   --> "#FF8000FF"
---```
---@param r number|nil  Red in `[0, 1]`, default `0`.
---@param g number|nil  Green in `[0, 1]`, default `0`.
---@param b number|nil  Blue in `[0, 1]`, default `0`.
---@param a? number     Alpha in `[0, 1]`; omit for a 6-digit result.
---@return string hex Hex color string
---@nodiscard
function M.rgbaf_to_hex(r, g, b, a)
    local rb = clamp_byte((r or 0) * 255)
    local gb = clamp_byte((g or 0) * 255)
    local bb = clamp_byte((b or 0) * 255)

    if a == nil then
        return format_hex6(rb, gb, bb)
    end

    return format_hex8(rb, gb, bb, clamp_byte(a * 255))
end

-- ============================================================================
-- Hex string
-- ============================================================================

---Convert `#RGB` / `#RGBA` / `#RRGGBB` / `#RRGGBBAA` (`#` optional, any letter case) to an RGBA tuple.
---
---Alpha is `255` for 3/6-digit hex.
---
---```lua
---M.hex_to_rgba("#FF8000")   --> { 255, 128, 0, 255 }
---M.hex_to_rgba("ff800080")  --> { 255, 128, 0, 128 }
---M.hex_to_rgba("#F80")      --> { 255, 136, 0, 255 }
---M.hex_to_rgba("#F808")     --> { 255, 136, 0, 136 }
---```
---@param hex string Hex string input
---@param out? witch-colors.RGBA  Table to reuse.
---@return witch-colors.RGBA|nil rgba  `nil` if `hex` is invalid.
function M.hex_to_rgba(hex, out)
    local value, digits = parse_hex(hex)

    if not value then
        return nil
    end

    return fill_rgba(out, unpack_hex(value, digits))
end

-- ============================================================================
-- ColorARGBMarked
-- ============================================================================

---Convert `ColorARGBMarked` to an RGBA tuple.
---
---Plain `0xRRGGBB` gives alpha `255`; marker form `0x1_AARRGGBB` gives the
---stored alpha (including `0`).
---
---```lua
---M.marked_to_rgba(0xFF8000)    --> { 255, 128, 0, 255 }
---M.marked_to_rgba(0x180FF8000) --> { 255, 128, 0, 128 }
---M.marked_to_rgba(-1)          --> nil
---```
---@param color witch-colors.ColorARGBMarked Marked RGB/ARGB color integer
---@param out? witch-colors.RGBA  Table to reuse.
---@return witch-colors.RGBA|nil rgba  `nil` if `color` is not a valid encoding.
function M.marked_to_rgba(color, out)
    local r, g, b, a = unpack_marked(color)

    if not r then
        return nil
    end

    return fill_rgba(out, r, g, b, a)
end

return M
