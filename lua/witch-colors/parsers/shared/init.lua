--- Shared utilities for color parsers.
---
--- Provides:
--- - `BYTE`: common ASCII/byte constants
--- - `is_space` / `skip_space`: CSS whitespace helpers
--- - `create_buffer_scan()`: per-buffer changedtick-cached scan helper
--- - `parse_number_token()` / `split_params()` / `parse_alpha()` / `color_mark()`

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
	---@return fun(bufnr: integer, build: fun(bufnr: integer): any): any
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

		return function(bufnr, build)
			local tick = vim.api.nvim_buf_get_changedtick(bufnr)
			local cached = scans[bufnr]
			if cached and cached.tick == tick then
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

---Parse a number token, optionally with trailing `%`.
---@param tok string|nil
---@return number|nil value
---@return boolean is_percent
function M.parse_number_token(tok)
	if type(tok) ~= "string" then return nil, false end
	local n = tok:match("^([%+%-]?%d*%.?%d+)%%$")
	if n then return tonumber(n), true end
	n = tok:match("^([%+%-]?%d*%.?%d+)$")
	if n then return tonumber(n), false end
	return nil, false
end

---Split function params into tokens (space/comma/slash separated).
---@param body string
---@return string[]
function M.split_params(body)
	local t = {}
	local n = 0
	for x in body:gmatch("[^%s/(),]+") do
		n = n + 1
		t[n] = x
	end
	return t
end

---Parse optional alpha token (number or percent).
---@param tok string|nil
---@return number|nil alpha
---@return boolean ok
function M.parse_alpha(tok)
	if tok == nil then return nil, true end
	local a, ap = M.parse_number_token(tok)
	if not a then return nil, false end
	return ap and (a / 100) or a, true
end

---Build a semantic color mark from a parser match.
---@param color witch-colors.Color|nil
---@param match witch-colors.PatternMatch
---@return witch-colors.SemanticColorMark|nil
function M.color_mark(color, match)
	if not color then return nil end
	return { color = color, col_start = match.col_start, col_end = match.col_end }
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
