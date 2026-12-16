local api = vim.api
local lifecycle = require("witch-colors.lifecycle")

--- @type witch-colors.Provider
local M = {}

local AUGROUP = "witch-colors.providers.lsp"

--- @type integer|nil
local augroup = nil

--- @class witch-colors.providers.lsp.Cache
--- @field marks witch-colors.RowColorMark[]
--- @field tick integer
--- @field pending boolean
--- @field queued boolean

--- @type table<integer, witch-colors.providers.lsp.Cache>
local cache = {}

---Convert LSP color (0..1 floats) to witch-colors ARGB/RGB marked integer.
---@param color lsp.Color
---@return integer
local function to_color(color)
    ---Convert 0..1 float channel to 0..255 byte.
    ---@param x number
    ---@return integer
    local function channel(x)
        x = math.floor((x * 255) + 0.5)
        if x < 0 then x = 0 end
        if x > 255 then x = 255 end
        return x
    end

    local r, g, b = channel(color.red or 0), channel(color.green or 0), channel(color.blue or 0)
    local rgb = r * 0x10000 + g * 0x100 + b
    local a = color.alpha

    if a == nil or a >= 1 then
        return rgb
    end

    local alpha = channel(a)
    if alpha == 0xff then
        return rgb
    end

    return 0x100000000 + alpha * 0x1000000 + rgb
end

---Convert LSP position to buffer byte column.
---@param bufnr integer
---@param pos lsp.Position
---@param encoding string
---@return integer
local function col(bufnr, pos, encoding)
    local ok, byte = pcall(vim.lsp.util._get_line_byte_from_position, bufnr, pos, encoding)
    if ok and type(byte) == "number" then
        return byte
    end
    return pos.character or 0
end

---Convert LSP documentColor result to row marks.
---@param bufnr integer
---@param result lsp.ColorInformation[]|nil
---@param encoding string
---@return witch-colors.RowColorMark[]
local function make_marks(bufnr, result, encoding)
    if type(result) ~= "table" then return {} end

    local marks = {}
    local n = 0

    for _, item in ipairs(result) do
        local color = item.color
        local range = item.range
        if color and range and range.start and range["end"] and range.start.line == range["end"].line then
            local row = range.start.line
            n = n + 1
            marks[n] = {
                row = row,
                col_start = col(bufnr, range.start, encoding),
                col_end = col(bufnr, range["end"], encoding),
                color = to_color(color),
            }
        end
    end

    return marks
end

---Request document colors from attached LSP clients and update cache.
---@param bufnr integer
---@return nil
local function request(bufnr)
    if not api.nvim_buf_is_valid(bufnr) then
        return
    end

    local c = cache[bufnr]
    if c and c.pending then
        c.queued = true
        return
    end

    local clients = vim.lsp.get_clients({ bufnr = bufnr, method = "textDocument/documentColor" })
    if #clients == 0 then
        if cache[bufnr] then
            cache[bufnr] = nil
            lifecycle.invalidate(bufnr)
        end
        return
    end

    c = c or { marks = {}, tick = -1, pending = false, queued = false }
    c.pending = true
    c.queued = false
    cache[bufnr] = c

    local params = { textDocument = vim.lsp.util.make_text_document_params(bufnr) }

    local remaining = #clients
    local merged = {}

    for _, client in ipairs(clients) do
        ---Handle one LSP client documentColor response.
        ---@param _ lsp.ResponseError|nil
        ---@param result lsp.ColorInformation[]|nil
        ---@return nil
        local function on_result(_, result)
            vim.schedule(function()
                if not api.nvim_buf_is_valid(bufnr) then
                    cache[bufnr] = nil
                    return
                end

                local marks = make_marks(bufnr, result, client.offset_encoding or "utf-16")
                for i = 1, #marks do
                    merged[#merged + 1] = marks[i]
                end

                remaining = remaining - 1
                if remaining == 0 then
                    local entry = cache[bufnr]
                    if not entry then return end

                    entry.marks = merged
                    entry.tick = api.nvim_buf_get_changedtick(bufnr)
                    entry.pending = false
                    lifecycle.invalidate(bufnr)

                    if entry.queued then
                        entry.queued = false
                        request(bufnr)
                    end
                end
            end)
        end

        client:request("textDocument/documentColor", params, on_result, bufnr)
    end
end

function M.attach(_)
    if augroup then return end

    augroup = api.nvim_create_augroup(AUGROUP, { clear = true })

    api.nvim_create_autocmd({ "LspAttach", "BufWipeout" }, {
        group = augroup,
        callback = function(args)
            local event = args.event
            if event == "BufWipeout" then
                cache[args.buf] = nil
            else
                request(args.buf)
            end
        end,
    })
end

function M.detach(_)
    if augroup then
        pcall(api.nvim_del_augroup_by_id, augroup)
        augroup = nil
    end
    cache = {}
end

function M.provide(_, bufnr, first_row, last_row)
    local tick = api.nvim_buf_get_changedtick(bufnr)
    local c = cache[bufnr]

    if not c or c.tick ~= tick then
        -- Tick changed: no stale cache, request async.
        request(bufnr)
        return nil
    end

    -- Tick unchanged: use cache, but still request async.
    request(bufnr)

    local marks = c.marks
    if #marks == 0 then
        return nil
    end

    local out
    local n = 0
    for i = 1, #marks do
        local mark = marks[i]
        if mark.row >= first_row and mark.row < last_row then
            n = n + 1
            out = out or {}
            out[n] = mark
        end
    end

    return out
end

return M
