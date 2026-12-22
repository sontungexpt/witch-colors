--- Shared utilities for parser implementations.
---
--- Supported formats:
---   Color-function bodies: modern "R G B / A" and legacy "R, G, B, A"
---
--- API:
---   BYTE constants, is_alpha/skip_space
---   create_buffer_scan, create_buffer_state
---   parse_number(token), parse_alpha(token)
---   match_modern_color_parts(body), match_legacy_color_parts(body)
---
--- @module 'witch-colors.parsers.shared'
--- @author Tran Vo Son Tung
--- @license Apache-2.0

local vim = vim
local str_match = string.match

local M = {}

-- ============================================================================
-- Constants
-- ============================================================================

---@enum witch-colors.parsers.shared.Byte
local BYTE = {
    TAB = 9,
    LF = 10,
    FF = 12,
    CR = 13,
    SPACE = 32,

    DOUBLE_QUOTE = 34,
    HASH = 35,
    DOLLAR = 36,
    PERCENT = 37,
    SINGLE_QUOTE = 39,
    OPEN_ROUND = 40,
    CLOSE_ROUND = 41,
    PLUS = 43,
    COMMA = 44,
    HYPHEN = 45,
    DOT = 46,
    SLASH = 47,
    DIGIT_0 = 48,
    DIGIT_9 = 57,
    COLON = 58,
    SEMICOLON = 59,
    LT = 60,
    EQUALS = 61,
    GT = 62,
    QUESTION = 63,
    AT = 64,
    UPPER_A = 65,
    UPPER_F = 70,
    UPPER_R = 82,
    UPPER_V = 86,
    UPPER_Z = 90,
    OPEN_SQUARE = 91,
    BACKSLASH = 92,
    CLOSE_SQUARE = 93,
    UNDERSCORE = 95,
    LOWER_A = 97,
    LOWER_F = 102,
    LOWER_M = 109,
    LOWER_R = 114,
    LOWER_V = 118,
    LOWER_X = 120,
    LOWER_Z = 122,
    OPEN_BRACE = 123,
    CLOSE_BRACE = 125,
}

M.BYTE = BYTE

-- ============================================================================
-- Byte helpers
-- ============================================================================

---Check whether a byte is CSS whitespace.
---@param byte integer|nil
---@return boolean
local function is_space(byte)
    return byte == BYTE.SPACE
        or byte == BYTE.TAB
        or byte == BYTE.LF
        or byte == BYTE.CR
        or byte == BYTE.FF
end
M.is_space = is_space

---Check whether a byte is an ASCII alphabetic character.
---@param byte integer|nil
---@return boolean
function M.is_alpha(byte)
    return byte ~= nil
        and ((byte >= BYTE.UPPER_A and byte <= BYTE.UPPER_Z)
            or (byte >= BYTE.LOWER_A and byte <= BYTE.LOWER_Z))
end

---Skip CSS whitespace.
---@param value string
---@param pos integer
---@return integer next_pos
---@return boolean had_space
function M.skip_space(value, pos)
    local len = #value
    local start = pos
    while pos <= len and is_space(value:byte(pos)) do
        pos = pos + 1
    end
    return pos, pos > start
end

-- ============================================================================
-- Buffer state / scan cache
-- ============================================================================

do
    ---@class witch-colors.parsers.shared.BufferScanEntry
    ---@field tick? integer
    ---@field value any

    ---@alias witch-colors.parsers.shared.BufferScan table<integer, witch-colors.parsers.shared.BufferScanEntry>

    -- Shared BufWipeout cleanup (one autocmd for all tracked buffer tables) ----

    ---@type table<integer, any>[]
    local tracked = {}
    local cleanup_registered = false

    local function track(t)
        tracked[#tracked + 1] = t
        if not cleanup_registered then
            cleanup_registered = true
            vim.api.nvim_create_autocmd("BufWipeout", {
                callback = function(args)
                    local bufnr = args.buf
                    for i = 1, #tracked do
                        tracked[i][bufnr] = nil
                    end
                end,
            })
        end
        return t
    end

    -- Per-buffer raw state ----------------------------------------------------

    ---Create a per-buffer raw state table (no tick validation).
    ---Cleared on BufWipeout via the shared buffer cleanup autocmd.
    ---@generic V
    ---@return table<integer, V>
    function M.create_buffer_state()
        return track({})
    end

    -- Per-buffer scan cache ---------------------------------------------------

    ---Create a cached per-buffer scan function (keyed by changedtick).
    ---
    ---The optional `is_cache_valid` callback is checked on cache hits (same tick) to
    ---support external invalidation (e.g. dependency/file state changed).
    ---@generic R
    ---@param is_cache_valid? fun(value: R, bufnr: integer): boolean
    ---@return fun(bufnr: integer, build: fun(bufnr: integer, cached: R|nil): R, force: nil|boolean): R
    function M.create_buffer_scan(is_cache_valid)
        ---@type witch-colors.parsers.shared.BufferScan
        local scans = track({})

        -- Custom validation.
        if is_cache_valid then
            return function(bufnr, build, force)
                local cached = scans[bufnr]

                if not force and cached and is_cache_valid(cached.value, bufnr) then
                    return cached.value
                end

                local value = build(bufnr, cached and cached.value)
                scans[bufnr] = { value = value }

                return value
            end
        end

        -- Changedtick validation.
        return function(bufnr, build, force)
            local tick = vim.api.nvim_buf_get_changedtick(bufnr)
            local cached = scans[bufnr]

            if not force and cached and cached.tick == tick then
                return cached.value
            end

            local value = build(bufnr, cached and cached.value)
            scans[bufnr] = {
                tick = tick,
                value = value,
            }

            return value
        end
    end
end

-- ============================================================================
-- Parse helpers
-- ============================================================================

---Parse a numeric token (integer/decimal, optional sign), with optional trailing `%`.
---Examples: "10" -> (10, false), "50%" -> (50, true), "-.5" -> (-0.5, false)
---@param tok string|nil
---@return number|nil value Parsed number, or nil if invalid
---@return boolean is_percent True when token ended with `%`
function M.parse_number(tok)
    if type(tok) ~= "string" then return nil, false end
    local n, pct = tok:match("^([%+%-]?%d*%.?%d+)(%%?)$")
    if not n then return nil, false end
    return tonumber(n), pct == "%"
end

---Parse an optional alpha/opacity token.
---Missing token is valid (returns nil, true). Percent is normalized to 0..1.
---Examples: nil -> (nil, true), "0.5" -> (0.5, true), "50%" -> (0.5, true)
---@param tok string|nil
---@return number|nil alpha Normalized alpha (0..1 for %), or nil if omitted/invalid
---@return boolean ok True when token is missing or a valid number/percent
function M.parse_alpha(tok)
    if tok == nil then return nil, true end
    local a, ap = M.parse_number(tok)
    if not a then return nil, false end
    return ap and (a / 100) or a, true
end

-- ============================================================================
-- Color-function component matching
-- ============================================================================
-- These helpers split the text *inside* a color function into 4 raw tokens:
--   channel 1, channel 2, channel 3, and an optional alpha.
--
-- They do NOT parse numbers/units; callers use parse_number()/parse_alpha().
--
-- Supported syntaxes:
--   Modern (space):  "L a b"  or  "L a b / A"
--   Legacy (comma):  "L, a, b" or "L, a, b, A"

local WS = "[ \t\n\r\f]"          -- CSS whitespace
local TOKEN = "([^ \t\n\r\f,/]+)" -- one raw channel/alpha token (stops at whitespace, comma, slash)

-- Modern syntax: `c1 c2 c3 [/ alpha]`
-- Captures: c1, c2, c3, and the position where optional alpha may begin.
local MODERN_COMPONENTS = "^" .. WS .. "*" .. TOKEN .. WS .. "+" .. TOKEN .. WS .. "+" .. TOKEN .. WS .. "*()"
local MODERN_ALPHA = "^/" .. WS .. "*" .. TOKEN .. WS .. "*$"

-- Legacy syntax: `c1, c2, c3 [, alpha]`
-- Captures: c1, c2, c3, and the position where optional alpha may begin.
local COMMA_SEP = WS .. "*," .. WS .. "*"
local LEGACY_COMPONENTS = "^" .. WS .. "*" .. TOKEN .. COMMA_SEP .. TOKEN .. COMMA_SEP .. TOKEN .. WS .. "*()"
local LEGACY_ALPHA = "^," .. WS .. "*" .. TOKEN .. WS .. "*$"

---Match 3 channel tokens and an optional alpha token from a color-function body.
---@param body string Text inside the parens
---@param components_pattern string Lua pattern that captures 3 channel tokens and the alpha start position
---@param alpha_pattern string Lua pattern that captures the alpha token from the alpha start position
---@return string|nil c1, string|nil c2, string|nil c3, string|nil alpha
local function match_channel_tokens(body, components_pattern, alpha_pattern)
    local c1, c2, c3, pos = str_match(body, components_pattern)
    if not c1 then return nil end
    if pos > #body then return c1, c2, c3 end

    local alpha = str_match(body, alpha_pattern, pos)
    if not alpha then return nil end
    return c1, c2, c3, alpha
end

---Match modern space-separated color components: `c1 c2 c3 [/ alpha]`.
---@param body string Text inside the parens
---@return string|nil c1, string|nil c2, string|nil c3, string|nil alpha
function M.match_modern_color_parts(body)
    return match_channel_tokens(body, MODERN_COMPONENTS, MODERN_ALPHA)
end

---Match legacy comma-separated color components: `c1, c2, c3 [, alpha]`.
---@param body string Text inside the parens
---@return string|nil c1, string|nil c2, string|nil c3, string|nil alpha
function M.match_legacy_color_parts(body)
    return match_channel_tokens(body, LEGACY_COMPONENTS, LEGACY_ALPHA)
end

return M
