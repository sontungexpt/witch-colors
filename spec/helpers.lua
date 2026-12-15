local M = {}

---Install a minimal `vim` stub for parser tests running outside Neovim.
---@param opts? { bufnr?: integer, lines?: string[], filetype?: string }
function M.install_vim_stub(opts)
	opts = opts or {}
	local bufnr = opts.bufnr or 1
	local lines = opts.lines or {}
	local filetype = opts.filetype or ""

	local vim = _G.vim or {}
	_G.vim = vim
	vim.b = vim.b or {}
	vim.bo = vim.bo or setmetatable({}, {
		__index = function()
			return {}
		end,
	})

	vim.islist = vim.islist or function(value)
		if type(value) ~= "table" then return false end
		local count = 0
		for key in pairs(value) do
			if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
				return false
			end
			count = count + 1
		end
		return count == #value
	end

	vim.list_contains = vim.list_contains or function(list, value)
		for i = 1, #list do
			if list[i] == value then return true end
		end
		return false
	end

	vim.trim = vim.trim or function(s)
		return (s:gsub("^%s+", ""):gsub("%s+$", ""))
	end

	vim.tbl_extend = vim.tbl_extend or function(behavior, ...)
		assert(behavior == "force" or behavior == "keep" or behavior == "error")
		local out = {}
		for i = 1, select("#", ...) do
			local t = select(i, ...)
			for k, v in pairs(t or {}) do
				if out[k] == nil or behavior == "force" then
					if not (behavior == "keep" and out[k] ~= nil) then
						out[k] = v
					end
				elseif behavior == "error" then
					error("key exists: " .. tostring(k))
				end
			end
		end
		return out
	end

	vim.api = vim.api or {}
	vim.api.nvim_list_bufs = vim.api.nvim_list_bufs or function()
		if #lines == 0 then return {} end
		return { bufnr }
	end
	vim.api.nvim_buf_is_valid = vim.api.nvim_buf_is_valid or function() return true end
	vim.api.nvim_buf_is_loaded = vim.api.nvim_buf_is_loaded or function() return true end
	vim.api.nvim_buf_get_name = vim.api.nvim_buf_get_name or function() return "" end
	vim.api.nvim_buf_get_lines = vim.api.nvim_buf_get_lines or function()
		local out = {}
		for i = 1, #lines do out[i] = lines[i] end
		return out
	end
	vim.api.nvim_buf_get_changedtick = vim.api.nvim_buf_get_changedtick or function() return 1 end
	vim.api.nvim_get_option_value = vim.api.nvim_get_option_value or function(name)
		if name == "filetype" then return filetype end
		return nil
	end
	vim.api.nvim_create_augroup = vim.api.nvim_create_augroup or function() return 1 end
	vim.api.nvim_create_autocmd = vim.api.nvim_create_autocmd or function() return 1 end

	vim.uv = vim.uv or {
		fs_stat = function() return nil end,
		fs_open = function() return nil end,
		fs_fstat = function() return nil end,
		fs_read = function() return nil end,
		fs_close = function() return true end,
	}
	vim.fs = vim.fs or {
		normalize = function(path) return path end,
		dirname = function(path) return path:match("^(.*)/") or "." end,
	}

	return {
		set_lines = function(new_lines)
			lines = new_lines or {}
		end,
	}
end

---Install a small `bit` fallback when luabitop is unavailable.
function M.install_bit_stub()
	if _G.bit then
		package.preload["bit"] = function() return _G.bit end
		return
	end

	local function band(a, b)
		local result, power = 0, 1
		while a > 0 and b > 0 do
			if a % 2 == 1 and b % 2 == 1 then result = result + power end
			a = math.floor(a / 2)
			b = math.floor(b / 2)
			power = power * 2
		end
		return result
	end

	local function bor(a, b)
		local result, power = 0, 1
		while a > 0 or b > 0 do
			if a % 2 == 1 or b % 2 == 1 then result = result + power end
			a = math.floor(a / 2)
			b = math.floor(b / 2)
			power = power * 2
		end
		return result
	end

	_G.bit = {
		band = band,
		bor = bor,
		rshift = function(a, n) return math.floor(a / 2 ^ n) end,
		lshift = function(a, n) return a * 2 ^ n end,
		tohex = function(value, digits)
			if digits < 0 then
				return string.format("%0" .. -digits .. "X", value)
			end
			return string.format("%0" .. digits .. "x", value)
		end,
	}
	package.preload["bit"] = function() return _G.bit end
end

---@param parser table
---@param line string
---@param bufnr integer
---@param row integer
---@return string[]
function M.resolve_patterns(parser, line, bufnr, row)
	local pattern = parser.pattern
	local t = type(pattern)
	if t == "function" then
		local out = pattern(parser, line, bufnr, row)
		if type(out) == "string" then return { out } end
		return out or {}
	end
	if t == "string" then return { pattern } end
	if t == "table" then return pattern end
	return {}
end

---Find one pattern match and resolve it using the parser contract.
---@param parser table
---@param line string
---@param bufnr integer
---@param row integer
---@return table|nil result
---@return table|nil match
function M.resolve_first(parser, line, bufnr, row)
	local patterns = M.resolve_patterns(parser, line, bufnr, row)
	for _, pat in ipairs(patterns) do
		local first, last = line:find(pat)
		if first then
			local match = {
				value = line:sub(first, last),
				pattern = pat,
				col_start = first - 1,
				col_end = last,
			}
			local result = parser.resolve(parser, match, line, bufnr, row)
			return result, match
		end
	end
end

return M
