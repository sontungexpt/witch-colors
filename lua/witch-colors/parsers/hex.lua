--- Hex color parser.
---
--- Supported formats:
---   #RRGGBB    #ff5733
---   #RRGGBBAA  #ff573380
---   0xRRGGBB   0xFF5733
---   #RGB       #f53   (config.short = true)
---   #RGBA      #f538  (config.short = true)
---
--- Exports:
---   parse(parser, line) -> mark[]|nil
---   parse_color(value) -> color|nil
local bor = (bit or require("bit")).bor
local str_byte, str_find, str_sub = string.byte, string.find, string.sub
local tonumber, type = tonumber, type

---@class witch-colors.parsers.Hex.Config
---@field short? boolean Also match short #RGB/#RGBA forms (default: false)

---@class witch-colors.parsers.Hex : witch-colors.Parser
local M = {}

-- Byte classes returned by classify().
local SYMBOL = 1   -- "_" or "-"
local LETTER = 2   -- G-Z, g-z
local HEXDIGIT = 3 -- 0-9, A-F, a-f

local HASH = 35    -- '#'
local ZERO = 48    -- '0'

---@param b integer|nil
---@return integer|nil class HEXDIGIT, LETTER, SYMBOL, or nil for any other byte
local function classify(b)
    if not b then return nil end
    if b >= 48 and b <= 57 then return HEXDIGIT end -- 0-9
    local l = bor(b, 32)                            -- A-Z -> a-z
    if l >= 97 and l <= 122 then return l <= 102 and HEXDIGIT or LETTER end
    if b == 45 or b == 95 then return SYMBOL end    -- '-', '_'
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
        while classify(str_byte(line, j)) == HEXDIGIT do j = j + 1 end
        local digits = j - i - 1

        if (digits == 6 or digits == 8 or (short and (digits == 3 or digits == 4)))
            and not classify(str_byte(line, j))
            and (i == 1 or str_byte(line, i - 1) ~= HASH)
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

    -- 0x forms: search for the 'x', then check around it.
    for x = 1, 2 do
        local needle = x == 1 and "x" or "X"
        local p = str_find(line, needle, 2, true)
        while p do
            local s = p - 1
            if str_byte(line, s) == ZERO
                and (s == 1 or (classify(str_byte(line, s - 1)) or 0) < LETTER)
                and not classify(str_byte(line, p + 7))
            then
                local k = p + 1
                while k <= p + 6 and classify(str_byte(line, k)) == HEXDIGIT do k = k + 1 end
                if k == p + 7 then
                    marks = marks or {}
                    marks[#marks + 1] = {
                        color = tonumber(str_sub(line, p + 1, p + 6), 16),
                        col_start = s - 1,
                        col_end = p + 6,
                    }
                end
            end
            p = str_find(line, needle, p + 1, true)
        end
    end

    return marks
end

return M
