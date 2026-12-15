local uv = vim.uv or vim.loop

local M = {}

---@class witch-colors.file.CacheEntry
---@field mtime number
---@field text string

---@type table<string, witch-colors.file.CacheEntry>
local cache = {}

---@type table<string, fun(text: string|nil, mtime: number)[]>
local pending = {}

---Get file mtime (seconds).
---@param path string
---@return number
function M.mtime(path)
	local stat = uv.fs_stat(path)
	return (stat and stat.mtime and stat.mtime.sec) or 0
end

---Read file synchronously (optionally mtime-cached).
---@param path string
---@param opts? { cache?: boolean }
---@return string|nil text
---@return number mtime
function M.read(path, opts)
	local mtime = M.mtime(path)
	local use_cache = opts and opts.cache
	if use_cache then
		local cached = cache[path]
		if cached and cached.mtime == mtime then
			return cached.text, mtime
		end
	end

	local fd = uv.fs_open(path, "r", 438)
	if not fd then return nil, mtime end
	local stat = uv.fs_fstat(fd)
	if not stat or stat.size == nil then
		uv.fs_close(fd)
		return nil, mtime
	end

	local data = ""
	if stat.size > 0 then
		data = uv.fs_read(fd, stat.size, 0) or ""
	end
	uv.fs_close(fd)

	if type(data) ~= "string" then return nil, mtime end
	if use_cache then
		cache[path] = { mtime = mtime, text = data }
	end
	return data, mtime
end

---Read file asynchronously (deduped). Pending readers for the same path share one read.
--- Supports multiple callbacks registered for the same pending read.
---@param path string
---@param cb fun(text: string|nil, mtime: number)
---@param opts? { single?: boolean } -- single=true: do not enqueue another callback if already pending
---@return boolean started_new_read
function M.read_async(path, cb, opts)
	local waiters = pending[path]
	if waiters then
		if not (opts and opts.single) then
			waiters[#waiters + 1] = cb
		end
		return false
	end

	waiters = { cb }
	pending[path] = waiters

	local function finish(text, mtime)
		pending[path] = nil
		for i = 1, #waiters do
			pcall(waiters[i], text, mtime)
		end
	end

	uv.fs_stat(path, function(_, stat)
		local mtime = (stat and stat.mtime and stat.mtime.sec) or 0
		uv.fs_open(path, "r", 438, function(_, fd)
			if not fd then finish(nil, mtime) return end
			uv.fs_fstat(fd, function(_, st)
				if not st or st.size == nil then
					uv.fs_close(fd, function() finish(nil, mtime) end)
					return
				end
				local size = st.size
				if size <= 0 then
					uv.fs_close(fd, function() finish("", mtime) end)
					return
				end
				uv.fs_read(fd, size, 0, function(_, data)
					uv.fs_close(fd, function()
						finish(type(data) == "string" and data or nil, mtime)
					end)
				end)
			end)
		end)
	end)
	return true
end

return M
