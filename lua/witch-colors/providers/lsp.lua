local api = vim.api
local tbl_move = table.move or function(src, first, last, dest, out)
    out = out or src
    for i = first, last do
        out[dest + i - first] = src[i]
    end
    return out
end

--- @type witch-colors.Provider
local M = {}

local AUGROUP = "witch-colors.providers.lsp"

--- @type integer|nil
local augroup = nil

--- @class(private) witch-colors.providers.lsp.Cache
--- @field marks witch-colors.RowColorMark[]
--- @field tick integer
--- @field pending boolean
--- @field queued boolean

--- @type table<integer, witch-colors.providers.lsp.Cache>
local cache = {}

local lsp_pos = vim.pos and vim.pos.lsp
local get_line_byte_from_position = vim.lsp.util._get_line_byte_from_position

---Convert an LSP position character offset to a buffer byte column.
---@param bufnr integer Buffer handle
---@param pos lsp.Position LSP position (`line`, `character`)
---@param encoding string LSP position encoding ("utf-8"|"utf-16"|"utf-32")
---@return integer col Byte index in the line
local function col(bufnr, pos, encoding)
    local char = pos.character or 0
    if char == 0 then return 0 end
    encoding = encoding or "utf-16"

    if lsp_pos then
        return lsp_pos(bufnr, pos, encoding).col
    end

    local line = api.nvim_buf_get_lines(bufnr, pos.line, pos.line + 1, false)[1] or ""
    if encoding == "utf-8" or encoding == "utf8" then return char end
    if get_line_byte_from_position then
        return get_line_byte_from_position(line, char, encoding)
    end
    return vim.str_byteindex(line, encoding, char, false)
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

    --- Lazy require when needed.
    local rgba01_to_marked = require("witch-colors.util.convert.common").rgba01_to_marked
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
                color = rgba01_to_marked(color.red or 0, color.green or 0, color.blue or 0, color.alpha),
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
    if next(clients) == nil then
        if cache[bufnr] then
            cache[bufnr] = nil
            require("witch-colors.lifecycle").invalidate(bufnr)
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
                if next(marks) ~= nil then
                    tbl_move(marks, 1, #marks, #merged + 1, merged)
                end

                remaining = remaining - 1
                if remaining == 0 then
                    local entry = cache[bufnr]
                    if not entry then return end

                    entry.marks = merged
                    entry.tick = api.nvim_buf_get_changedtick(bufnr)
                    entry.pending = false
                    require("witch-colors.lifecycle").invalidate(bufnr)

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
    if next(marks) == nil then
        return nil
    end

    local out, n = nil, 0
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
