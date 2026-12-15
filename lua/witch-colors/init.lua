local M = {}

--- @param opts? witch-colors.Options
function M.setup(opts)
    if opts and next(opts) then
        require("witch-colors.config").override(opts)
    end

    --- Disable LSP document color highlighting.
    --- Use Lsp Provider instead.
    vim.api.nvim_create_autocmd("LspAttach", {
      callback = function(args)
        local dc = vim.lsp.document_color
        if dc and dc.enable then
          dc.enable(false, { bufnr = args.buf })
        end
      end,
    })

    vim.schedule(M.enable)
end

--- @param bufnr? integer
function M.enable(bufnr)
    require("witch-colors.lifecycle").enable(bufnr)
end

--- @param bufnr? integer
function M.disable(bufnr)
    require("witch-colors.lifecycle").disable(bufnr)
end

--- @param win? integer
function M.refresh(win)
    require("witch-colors.lifecycle").refresh(win)
end

--- Notify lifecycle that provider cache changed for a buffer range.
---
--- Providers should call this after updating cache. Marks the range dirty;
--- the next flush re-queries enabled providers for visible rows only
--- (via `provide()`).
---
--- @param bufnr? integer Buffer handle (`0`/`nil` = current buffer)
--- @param first_row? integer 0-based inclusive row (default: 0)
--- @param last_row? integer|number 0-based exclusive row (default: end of buffer)
function M.invalidate(bufnr, first_row, last_row)
    require("witch-colors.lifecycle").invalidate(bufnr, first_row, last_row)
end

---Format a completion item with a color swatch (nvim-cmp).
---@param entry any
---@param item table
---@return table
function M.cmp_format(entry, item)
	return require("witch-colors.util.cmp").format(entry, item)
end

---blink.cmp `kind_icon` component with color swatch support.
---@param opts? { icon_gap?: string }
---@return table
function M.blink_kind_icon(opts)
	opts = opts or {}
	local icon_gap = opts.icon_gap

	return {
		text = function(ctx)
			local icon = ctx.kind_icon
			if ctx.item and ctx.item.source_name == "LSP" then
				local color = require("witch-colors.util.cmp").format(ctx.item.documentation, { kind = ctx.kind })
				if color and color.abbr and color.abbr ~= "" then
					icon = color.abbr
				end
			end
			return icon .. (icon_gap or ctx.icon_gap or "")
		end,
		highlight = function(ctx)
			local hl = "BlinkCmpKind" .. (ctx.kind or "")
			if ctx.item and ctx.item.source_name == "LSP" then
				local color = require("witch-colors.util.cmp").format(ctx.item.documentation, { kind = ctx.kind })
				if color and color.abbr_hl_group then
					hl = color.abbr_hl_group
				end
			end
			return hl
		end,
	}
end

return M
