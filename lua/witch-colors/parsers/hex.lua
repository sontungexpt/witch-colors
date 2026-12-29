--- Parses hexadecimal color literals.
---
--- Supported formats:
---   #RRGGBB, #RRGGBBAA, 0xRRGGBB
---   #RGB, #RGBA when config.short = true
---
--- API:
---   parse(parser, line) -> marks|nil
---   parse_color(value) -> color|nil
---
--- @module 'witch-colors.parsers.hex'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local bit = bit or require("bit")
local bor = bit.bor

local str_byte, str_find, str_sub = string.byte, string.find, string.sub
local tonumber, type = tonumber, type

---@class witch-colors.parsers.Hex.Config
---@field short? boolean Also match short #RGB/#RGBA forms (default: false)

---@class witch-colors.parsers.Hex : witch-colors.Parser<witch-colors.parsers.Hex.Config>
local M = {
    config = {
        short = false,
    },
}

local HASH = 35 -- '#'
local ZERO = 48 -- '0'

---@param b integer|nil
---@return boolean
local function is_hex(b)
    if not b then return false end
    if b >= 48 and b <= 57 then return true end
    local l = bor(b, 32)
    return l >= 97 and l <= 102
end

---@param b integer|nil
---@return boolean
local function is_alnum(b)
    if not b then return false end
    if b >= 48 and b <= 57 then return true end
    local l = bor(b, 32)
    return l >= 97 and l <= 122
end

---@param b integer|nil
---@return boolean
local function is_tail_bad(b)
    return b == 45 or b == 95 or is_alnum(b) -- '-', '_', alnum
end

---Parse a hex color value.
---@param value string
---@return witch-colors.Color|nil
function M.parse_color(value)
    if type(value) ~= "string" then return nil end
    local len = #value
    local b = str_byte(value, 1)

    if b == HASH then
        if (len == 4 or len == 5 or len == 7 or len == 9) and str_find(value, "^%x+$", 2) then
            return value
        end
    elseif b == ZERO and len == 8 then
        local b2 = str_byte(value, 2)
        if (b2 == 120 or b2 == 88) and str_find(value, "^%x+$", 3) then -- x / X
            return tonumber(str_sub(value, 3), 16)
        end
    end

    return nil
end

---Scan a line for hex colors.
---@param parser witch-colors.ParserSpec
---@param line string
---@return witch-colors.SemanticColorMark[]|nil
function M.parse(parser, line)
    local config = parser.config
    local short = type(config) == "table" and config.short == true
    local marks ---@type witch-colors.SemanticColorMark[]?

    -- '#' forms. Plain find skips straight to candidates.
    local i = str_find(line, "#", 1, true)
    while i do
        local j = i + 1
        while is_hex(str_byte(line, j)) do j = j + 1 end
        local digits = j - i - 1

        local prev = str_byte(line, i - 1)
        if (digits == 6 or digits == 8 or (short and (digits == 3 or digits == 4)))
            and not is_tail_bad(str_byte(line, j))
            and (prev == nil or (prev ~= HASH and not is_alnum(prev)))
        then
            marks = marks or {}
            marks[#marks + 1] = {
                color = str_sub(line, i, j - 1),
                col_start = i - 1,
                col_end = j - 1,
            }
        end

        i = str_find(line, "#", j, true)
    end

    -- 0x/0X forms (scan for x/X; rarer than '0').
    for pass = 1, 2 do
        local needle = pass == 1 and "x" or "X"
        local x = str_find(line, needle, 2, true)
        while x do
            local p = x - 1
            if str_byte(line, p) == ZERO
                and not is_alnum(str_byte(line, p - 1))
                and not is_tail_bad(str_byte(line, x + 7))
            then
                local color, k = 0, x + 1
                while k <= x + 6 do
                    local b = str_byte(line, k)
                    if not is_hex(b) then break end
                    local d = b - 48
                    if d > 9 then d = bor(b, 32) - 87 end
                    color = color * 16 + d
                    k = k + 1
                end
                if k == x + 7 then
                    marks = marks or {}
                    marks[#marks + 1] = { color = color, col_start = p - 1, col_end = x + 6 }
                end
            end
            x = str_find(line, needle, x + 1, true)
        end
    end

    return marks
end

return M
