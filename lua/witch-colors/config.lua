local type, pairs = type, pairs
local api = vim.api
local islist = vim.islist
local list_contains = vim.list_contains

local M = {}

-- ============================================================================
-- Filetype groups
-- ============================================================================

local CSS_PREPROCESSOR_FILETYPES = {
    scss = true,
    sass = true,
    less = true,
    stylus = true,
}

local CSS_BASE_FILETYPES = {
    css = true,
    html = true,
    vue = true,
    svelte = true,
    astro = true,
    php = true,
}

local JS_TS_FILETYPES = {
    javascript = true,
    javascriptreact = true,
    typescript = true,
    typescriptreact = true,
    mdx = true,
}

--- Check if a filetype is a CSS preprocessor filetype.
---@param _ integer
---@param filetype string
---@return boolean
local function css_preprocessor_enabled(_, filetype)
  return CSS_PREPROCESSOR_FILETYPES[filetype] == true
end

---Enable for CSS-like filetypes.
---@param _ integer
---@param filetype string
---@return boolean
local function css_like_enabled(_, filetype)
    return CSS_BASE_FILETYPES[filetype] == true
        or CSS_PREPROCESSOR_FILETYPES[filetype] == true
end

---Enable for CSS-like and JS/TS filetypes.
---@param _ integer
---@param filetype string
---@return boolean
local function css_and_js_enabled(_, filetype)
    return CSS_BASE_FILETYPES[filetype] == true
        or CSS_PREPROCESSOR_FILETYPES[filetype] == true
        or JS_TS_FILETYPES[filetype] == true
end


-- ============================================================================
-- Configuration
-- ============================================================================

--- @type witch-colors.Config
local config = {
    style = "swatch",

    swatch = {
        text = "■",
        side = "left",
    },

    -- Default boolean highlight attrs applied to color marks (mark values win).
    -- e.g. { underline = true, bold = true }
    hl_bool_attrs = {},

    extmark_priority = 150,

    excluded = {
        filetypes = { "NvimTree" },
        buftypes = { },
        buffer = nil,
    },

    parsers = {
        ---@type witch-colors.ParserSpec<witch-colors.parsers.Hex.Config>
        hex = {
            path = "witch-colors.parsers.hex",
            enabled = true,
            when = { "#", "0x", "0X" },
            config = { short = false },
        },

        ---@type witch-colors.ParserSpec
        rgb = {
            path = "witch-colors.parsers.rgb",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("rgb", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        hsl = {
            path = "witch-colors.parsers.hsl",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("hsl", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        hsl_bare = {
            path = "witch-colors.parsers.hsl.bare",
            enabled = css_like_enabled,
            when = ":",
        },

        ---@type witch-colors.ParserSpec
        hwb = {
            path = "witch-colors.parsers.hwb",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("hwb", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        lab = {
            path = "witch-colors.parsers.lab",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("lab", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        lch = {
            path = "witch-colors.parsers.lch",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("lch", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        oklab = {
            path = "witch-colors.parsers.oklab",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("oklab", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        oklch = {
            path = "witch-colors.parsers.oklch",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("oklch", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        hsluv = {
            path = "witch-colors.parsers.hsluv",
            enabled = css_and_js_enabled,
            when = function(_, line) return line:lower():find("hsluv", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        css_named = {
            path = "witch-colors.parsers.css-named",
            enabled = css_like_enabled,
        },

        ---@type witch-colors.ParserSpec
        xcolor = {
            path = "witch-colors.parsers.xcolor",
            enabled = {
                tex = true,
                plaintex = true,
                latex = true,
                bib = true,
            },
            when = "!",
        },

        ---@type witch-colors.ParserSpec
        mix = {
            path = "witch-colors.parsers.mix",
            enabled = css_preprocessor_enabled,
            when = function(_, line) return line:lower():find("mix", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec
        var = {
            path = "witch-colors.parsers.var",
            enabled = css_and_js_enabled,
            render_scope = "viewport",
            when = function(_, line) return line:find("$", 1, true) ~= nil or line:lower():find("var", 1, true) ~= nil end,
        },

        ---@type witch-colors.ParserSpec<witch-colors.parsers.Sgr.Config>
        sgr = {
            path = "witch-colors.parsers.sgr",
            enabled = {
                log = true,
                text = true,
                conf = true,
                config = true,
                sh = true,
                bash = true,
                zsh = true,
                fish = true,
            },
            config = {
                -- Raw 0x9B can be a UTF-8 continuation byte.
                raw_c1 = false,

                -- Non-standard shorthand: 38:2:R:G:B. T.416 requires CSID.
                legacy_rgb = false,

                -- De facto xterm/mixed form: 38;2:CSID:R:G:B.
                mixed_sep = true,

                -- Convert T.416 CMY/CMYK modes to RGB.
                cmy_cmyk = true,
            },
        },

        ---@type witch-colors.ParserSpec
        tailwind = {
            path = "witch-colors.parsers.tailwind",
            enabled = false,
            -- enabled = css_and_js_enabled,
        },
    },

    providers = {
        ---@type witch-colors.ProviderSpec
        lsp = {
            path = "witch-colors.providers.lsp",
            enabled = false,
        },
    },
}

-- ============================================================================
-- Configuration merging
-- ============================================================================

--- Deep-merge `user` into `base`.
---
--- - If `base` is `nil`, `user` is used as-is.
--- - If types differ, `user` replaces `base`.
--- - If both are scalars, `user` replaces `base`.
--- - If both are arrays, `user` completely replaces `base`.
--- - If both are maps, they are merged recursively.
---
--- @param base any The base value.
--- @param user any The value to merge into `base`.
--- @return any merged
local function merge(base, user)
    if base == nil then return user end

    local base_type = type(base)
    if base_type ~= type(user) then
        return user
    elseif base_type ~= "table" then
        return user
    end

    --- @cast base table
    --- @cast user table

    -- Replace arrays entirely.
    if islist(base) and islist(user) then return user end

    -- Recursively merge maps.
    for k, v in pairs(user) do
        base[k] = merge(base[k], v)
    end

    return base
end

-- ============================================================================
-- Public API
-- ============================================================================

--- Check whether a buffer is excluded from color processing.
---
--- A buffer is excluded when:
--- - It is invalid.
--- - Its buffer type is listed in user configuration.
--- - Its filetype is listed in user configuration.
--- - The custom buffer exclusion predicate returns true.
---
--- @param bufnr integer Buffer handle.
--- @return boolean
M.is_excluded = function(bufnr)
    if not api.nvim_buf_is_valid(bufnr) then return true end

    local excluded = config.excluded
    local opts = { buf = bufnr }

    if excluded.buftypes and list_contains(excluded.buftypes, api.nvim_get_option_value("buftype", opts)) then return true end
    if excluded.filetypes and list_contains(excluded.filetypes, api.nvim_get_option_value("filetype", opts)) then return true end
    if excluded.buffer and excluded.buffer(bufnr) then return true end

    return false
end

--- The current configuration.
--- @type witch-colors.Config
M.current = config

--- Apply user configuration overrides.
---
--- Overrides are recursively merged into the existing configuration.
--- Lists replace their previous values, while maps are merged.
--- Invalid type changes preserve the existing configuration value.
---
--- Passing `nil` returns the current configuration without
--- modifying it.
---
--- @param override table|nil User configuration overrides.
--- @return witch-colors.Config Current configuration.
M.override = function(override)
    if override == nil then return M.current end

    for k, v in pairs(override) do
        config[k] = merge(config[k], v)
    end

    return M.current
end

return M
