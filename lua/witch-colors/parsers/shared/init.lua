--- Shared utilities for color parsers.
---
--- Provides:
--- - `BYTE`: common ASCII/byte constants
--- - `is_space` / `is_alpha` / `skip_space`: CSS whitespace helpers
--- - `create_buffer_scan()`: per-buffer changedtick-cached scan helper
--- - `parse_number()` / `parse_alpha()`

local M = {}

-- ============================================================================
-- Constants
-- ============================================================================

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
	UPPER_Z = 90,
	OPEN_SQUARE = 91,
	BACKSLASH = 92,
	CLOSE_SQUARE = 93,
	UNDERSCORE = 95,
	LOWER_A = 97,
	LOWER_F = 102,
	LOWER_M = 109,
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
function M.is_space(byte)
	return byte == BYTE.SPACE
		or byte == BYTE.TAB
		or byte == BYTE.LF
		or byte == BYTE.CR
		or byte == BYTE.FF
end

---Check whether a byte is an ASCII alphabetic character.
---@param byte integer|nil
---@return boolean
function M.is_alpha(byte)
	return byte ~= nil and ((byte >= BYTE.UPPER_A and byte <= BYTE.UPPER_Z) or (byte >= BYTE.LOWER_A and byte <= BYTE.LOWER_Z))
end

---Skip CSS whitespace.
---@param value string
---@param pos integer
---@return integer next_pos
---@return boolean had_space
function M.skip_space(value, pos)
	local len = #value
	local start = pos
	while pos <= len and M.is_space(value:byte(pos)) do
		pos = pos + 1
	end
	return pos, pos > start
end

-- ============================================================================
-- Buffer scan cache
-- ============================================================================

do
	---@type table<integer, table<integer, { tick: integer, value: any }>>
	local buffer_scans = {}
	---@type integer|nil
	local cleanup_registered = nil

	---Create a cached per-buffer scan function (keyed by changedtick).
	---
	---The optional `is_valid` callback is checked on cache hits (same tick) to
	---support external invalidation (e.g. dependency/file state changed).
	---
	---@generic R
	---@return fun(bufnr: integer, build: fun(bufnr: integer): R, is_valid: nil|fun(value: R): nil|boolean): R
	function M.create_buffer_scan()
		---@type table<integer, { tick: integer, value: any }>
		local scans = {}
		local scan_id = #buffer_scans + 1
		buffer_scans[scan_id] = scans

		if not cleanup_registered then
			cleanup_registered = vim.api.nvim_create_autocmd("BufWipeout", {
				group = vim.api.nvim_create_augroup("witch-colors.parsers.buffer-scan.bufwipeout", { clear = true }),
				callback = function(args)
					for _, bucket in pairs(buffer_scans) do
						bucket[args.buf] = nil
					end
				end,
			})
		end

		return function(bufnr, build, is_valid)
			local tick = vim.api.nvim_buf_get_changedtick(bufnr)
			local cached = scans[bufnr]
			if cached and cached.tick == tick and (is_valid == nil or is_valid(cached.value)) then
				return cached.value
			end

			local value = build(bufnr)
			scans[bufnr] = { tick = tick, value = value }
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

---Invalidate visible (window-displayed) buffers (scheduled).
---@return nil
function M.invalidate_loaded_buffers()
	vim.schedule(function()
		local wc = require("witch-colors")
		local bufs = vim.api.nvim_list_bufs()
		for i = 1, #bufs do
			local bufnr = bufs[i]
			if vim.api.nvim_buf_is_loaded(bufnr) and vim.fn.bufwinid(bufnr) ~= -1 then
				wc.invalidate(bufnr)
			end
		end
	end)
end

return M
