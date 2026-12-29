# witch-colors

Fast, async-friendly color highlighting for Neovim.

## Navigation

- [Preview](#preview)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Setup](#setup)
- [Built-in parsers](#built-in-parsers)
- [Built-in providers](#built-in-providers)
- [Completion integration](#completion-integration)
- [Lua API](#lua-api)
- [Common recipes](#common-recipes)
- [Extend (custom parser/provider)](#extend-custom-parserprovider)
- [Cookbook (detailed)](./COOKBOOK.md)
- [LSP document colors](#lsp-document-colors)
- [License](#license)

## Preview

| | |
| --- | --- |
| ![preview 1](./docs/preview/preview1.png) | ![preview 2](./docs/preview/preview2.png) |

## Features

- 🚀 **Easy to try** — `setup({})` works out of the box with sensible filetype-scoped defaults and a small API (`setup/enable/disable/refresh/invalidate`).
- 🎨 **Inline, real-color preview** — see the actual color as you type (`swatch`, `fg`, or `bg`), not just text guesses.
- 🔎 **Wide format coverage** — `#hex`/`0xRGB`, `rgb()`/`hsl()`, `hwb()`, `lab()`/`lch()`, `oklab()`/`oklch()`, `hsluv()`, CSS named colors, Tailwind classes, ANSI/SGR, Sass/Less `mix()`, LaTeX `xcolor` mixes (`red!50`).
- ⚙️ **Clean, modern config** — clear parser/provider specs (`path`, `enabled`, `priority`, `config`) built on Neovim 0.10+ primitives (extmarks/namespaces/`nvim_set_hl`).
- 🧩 **Parser + provider model** — parsers handle text patterns; providers handle positioned/external sources (like LSP), so each source stays simple.
- ⚡ **Async-friendly by design** — variable resolution (`var(--name)` / `$name`, including `@import`/`@use`/`@forward`) and project `tailwind.config.json` colors are async & cached; providers can refresh with `invalidate()` without blocking rendering.
- 🧠 **Smart by default** — visible-range rendering, dirty-range refreshes, and per-buffer control keep it fast.
- 🔌 **LSP document colors (optional)** — use the built-in provider instead of Neovim’s `vim.lsp.document_color`.
- 🛠️ **Easy to extend** — add custom parsers/providers, plus built-in `blink.cmp` / `nvim-cmp` color helpers.

## Requirements

- **Neovim >= 0.10**

## Installation

```lua
-- lazy.nvim
{
  "sontungexpt/witch-colors",
  lazy = false, -- Already lazy by default designed
  opts = {}, -- passed to require("witch-colors").setup()
}
```

```lua
-- vim.pack (Neovim 0.12+)
-- Note: vim.pack does not call setup() for you.
vim.pack.add({
  { src = "https://github.com/sontungexpt/witch-colors" },
})
require("witch-colors").setup({})
```

No configuration is required. `opts = {}` uses the defaults and enables the built-in parsers.

## Setup

The smallest working config:

```lua
require("witch-colors").setup({})
```

Open a file with colors and they will be highlighted automatically.

### Default config

You don't need to copy this. `setup({})` already uses these defaults.
<details>
<summary>Show full default config (reference)</summary>

```lua
local CSS_PREPROCESSOR_FILETYPES = { scss = true, sass = true, less = true, stylus = true }
local CSS_BASE_FILETYPES = { css = true, html = true, vue = true, svelte = true, astro = true, php = true }
local JS_TS_FILETYPES = { javascript = true, javascriptreact = true, typescript = true, typescriptreact = true, mdx = true }

local function css_preprocessor_enabled(_, filetype)
  return CSS_PREPROCESSOR_FILETYPES[filetype] == true
end
local function css_like_enabled(_, filetype)
  return CSS_BASE_FILETYPES[filetype] == true
    or CSS_PREPROCESSOR_FILETYPES[filetype] == true
end
local function css_and_js_enabled(_, filetype)
  return CSS_BASE_FILETYPES[filetype] == true
    or CSS_PREPROCESSOR_FILETYPES[filetype] == true
    or JS_TS_FILETYPES[filetype] == true
end

require("witch-colors").setup({
  style = "swatch",

  swatch = {
    text = "■",
    side = "left", -- "left" | "right"
  },

  -- Default boolean highlight attrs applied to color marks (mark values win).
  -- e.g. { underline = true, bold = true }
  hl_bool_attrs = {},

  extmark_priority = 150,

  -- Buffers where detection/rendering is skipped.
  excluded = {
    filetypes = { "NvimTree" },
    buftypes = {},
    buffer = nil, -- function(bufnr) return true end
  },

  -- Built-in parsers.
  -- enabled accepts:
  --   true                      always enabled (no filetype/lazy gating)
  --   false                     disabled
  --   { "css", "lua" }          enabled for listed filetypes
  --   { css = true, lua = true } enabled by filetype map
  --   function(bufnr, ft)       custom gating (recommended for lazy/perf)
  -- Prefer filetype/function gating when possible; use `true` only when you really want it everywhere.
  -- priority is optional (number | fun(spec, bufnr): number). Lower wins. Default: math.huge.
  -- render_scope is optional ("changed" | "viewport"). Default: "changed".
  -- Priority is shared between parser and provider results (not separate spaces).
  parsers = {
    hex = {
      path = "witch-colors.parsers.hex",
      enabled = true,
      config = { short = false }, -- set true to support #RGB / #RGBA
    },

    rgb = {
      path = "witch-colors.parsers.rgb",
      enabled = css_and_js_enabled,
    },

    hsl = {
      path = "witch-colors.parsers.hsl",
      enabled = css_and_js_enabled,
    },

    hsl_bare = {
      path = "witch-colors.parsers.hsl.bare",
      enabled = css_like_enabled,
    },

    hwb = {
      path = "witch-colors.parsers.hwb",
      enabled = css_and_js_enabled,
    },
    lab = {
      path = "witch-colors.parsers.lab",
      enabled = css_and_js_enabled,
    },
    lch = {
      path = "witch-colors.parsers.lch",
      enabled = css_and_js_enabled,
    },
    oklab = {
      path = "witch-colors.parsers.oklab",
      enabled = css_and_js_enabled,
    },
    oklch = {
      path = "witch-colors.parsers.oklch",
      enabled = css_and_js_enabled,
    },
    hsluv = {
      path = "witch-colors.parsers.hsluv",
      enabled = css_and_js_enabled,
    },

    css_named = {
      path = "witch-colors.parsers.css-named",
      enabled = css_like_enabled,
    },

    xcolor = {
      path = "witch-colors.parsers.xcolor",
      enabled = {
        tex = true,
        plaintex = true,
        latex = true,
        bib = true,
      },
    },

    mix = {
      path = "witch-colors.parsers.mix",
      enabled = css_preprocessor_enabled,
    },

    var = {
      path = "witch-colors.parsers.var",
      enabled = css_and_js_enabled,
      render_scope = "viewport",
    },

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

    tailwind = {
      path = "witch-colors.parsers.tailwind",
      enabled = css_and_js_enabled,
    },
  },

  -- Event/cache-driven providers (visible range only).
  providers = {
    lsp = {
      path = "witch-colors.providers.lsp",
      enabled = false,
    },
  },
})
```
</details>

> **Updating config:** include only the keys you want to change. Nested tables are merged; lists are replaced, not appended.

## Built-in parsers

**Filetype groups used by defaults**
- **CSS-like:** `css`, `scss`, `sass`, `less`, `stylus`, `html`, `vue`, `svelte`, `astro`, `php`
- **+ Script:** CSS-like + `javascript`, `javascriptreact`, `typescript`, `typescriptreact`, `mdx`

| Parser | Matches | Default `enabled` | Notes |
| --- | --- | --- | --- |
| `hex` | `#RGB`/`#RGBA` (short, opt-in), `#RRGGBB`/`#RRGGBBAA`, `0xRRGGBB` | `true` | Set `config.short = true` for `#RGB/#RGBA` |
| `rgb` | `rgb()` / `rgba()` | CSS-like + Script | Comma/space syntax, `%` alpha |
| `hsl` | `hsl()` / `hsla()` | CSS-like + Script | Supports modern syntax |
| `hsl_bare` | `--name: 210 50% 40% / .5;` | CSS-like filetypes | Bare HSL in custom property values |
| `hwb` | `hwb()` | CSS-like + Script |  |
| `lab` | `lab()` | CSS-like + Script |  |
| `lch` | `lch()` | CSS-like + Script |  |
| `oklab` | `oklab()` | CSS-like + Script |  |
| `oklch` | `oklch()` | CSS-like + Script |  |
| `hsluv` | `hsluv()` | CSS-like + Script |  |
| `css_named` | `red`, `rebeccapurple`, ... | CSS-like filetypes | Case-insensitive |
| `xcolor` | `red!50`, `blue!20!black` | `tex`, `plaintex`, `latex`, `bib` | LaTeX xcolor mix syntax |
| `mix` | `mix(#fff, #000, 50%)` | `scss`, `sass`, `less`, `stylus` | Sass/Less/Stylus color blend |
| `var` | `var(--name)`, `$name` | CSS-like + Script | Resolves `--var`/`$sass` refs (fallbacks, nested `var()`, interpolation); async cached local/HTTP `@import`/`@use`/`@forward` |
| `sgr` | ANSI/SGR escape codes | `log`, `text`, `conf`, `config`, `sh`, `bash`, `zsh`, `fish` | Foreground/background/underline colors |
| `tailwind` | `bg-red-500`, `text-sky-300`, ... | CSS-like + Script | Merges project `tailwind.config.json` colors (async, cached) |

## Built-in providers

| Provider | Source | Default `enabled` | Notes |
| --- | --- | --- | --- |
| `lsp` | LSP `textDocument/documentColor` | `false` | Enable with `providers.lsp.enabled = true`; async, visible-range requests, cached |
## Completion integration

### blink.cmp

Use a custom `kind_icon` component (recommended, so you can keep your own icon/highlight logic):

```lua
require("blink.cmp").setup({
  completion = {
    menu = {
      draw = {
        components = {
          kind_icon = {
            text = function(ctx)
              local icon = ctx.kind_icon
              local ok, wc = pcall(require, "witch-colors")
              if ok and ctx.item and ctx.item.source_name == "LSP" then
                local color = wc.cmp_format(ctx.item.documentation, { kind = ctx.kind })
                if color and color.abbr and color.abbr ~= "" then
                  icon = color.abbr
                end
              end
              return icon .. (ctx.icon_gap or "")
            end,
            highlight = function(ctx)
              local hl = "BlinkCmpKind" .. (ctx.kind or "")
              local ok, wc = pcall(require, "witch-colors")
              if ok and ctx.item and ctx.item.source_name == "LSP" then
                local color = wc.cmp_format(ctx.item.documentation, { kind = ctx.kind })
                if color and color.abbr_hl_group then
                  hl = color.abbr_hl_group
                end
              end
              return hl
            end,
          },
        },
      },
    },
  },
})
```

> `require("witch-colors").blink_kind_icon()` is deprecated. Use the snippet above instead.

### nvim-cmp

```lua
require("cmp").setup({
  formatting = {
    format = require("witch-colors").cmp_format,
  },
})
```

## Lua API

```lua
require("witch-colors").setup(opts?)   -- start / configure
require("witch-colors").enable()       -- enable highlighting
require("witch-colors").disable()      -- disable highlighting
require("witch-colors").refresh()      -- refresh current window
require("witch-colors").invalidate(bufnr?, first_row?, last_row?) -- mark buffer/range dirty
```

## Common recipes

### Change a swatch

```lua
require("witch-colors").setup({
  style = "swatch",
  swatch = { text = "●", side = "right" },
})
```

### Use foreground color

```lua
require("witch-colors").setup({
  style = "fg",
})
```

### Enable short hex (`#RGB` / `#RGBA`)

```lua
require("witch-colors").setup({
  parsers = {
    hex = { config = { short = true } },
  },
})
```

### Disable a parser

```lua
require("witch-colors").setup({
  parsers = {
    tailwind = { enabled = false },
  },
})
```

### Make a parser faster (skip unrelated lines)

`when` is a cheap per-line check (string, string list, or function). If it doesn't match, the parser is skipped for that line.

```lua
require("witch-colors").setup({
  parsers = {
    hex = { when = { "#", "0x", "0X" } },
    var = {
      when = function(_, line)
        return line:find("$", 1, true) ~= nil or line:lower():find("var", 1, true) ~= nil
      end,
    },
  },
})
```

### Disable all parsers

```lua
require("witch-colors").setup({
  parsers = false,
})
```

### Disable all providers

```lua
require("witch-colors").setup({
  providers = false,
})
```

### Enable LSP document colors

```lua
require("witch-colors").setup({
  providers = {
    lsp = { enabled = true },
  },
})
```

## Extend (custom parser/provider)

New to this? Start with [COOKBOOK.md](./COOKBOOK.md) (step-by-step copy/paste examples, API, mark fields, async, lazy modules).

`render_scope`: use `"changed"` (default) for normal parsers. Use `"viewport"` only when a change on one line can affect colors on other visible lines (e.g. `var` parser: changing `--abc: #fff;` must refresh other lines using `var(--abc)`).

Lazy parser/provider config (recommended for custom modules): put defaults in the module (`M.config = { ... }`). When loaded via `path`, `spec.config` is merged into the module config on first access.

```lua
-- lua/my/parser.lua
local M = {
  config = { prefix = "brand-" },
}

function M.parse(parser, line)
  local prefix = parser.config.prefix
  -- use prefix...
end

return M
```

```lua
require("witch-colors").setup({
  parsers = {
    my_parser = {
      path = "my.parser",
      enabled = { "lua" },
      config = { prefix = "acme-" }, -- merged into M.config on first lazy load
    },
  },
})
```

Quick parser example:

```lua
require("witch-colors").setup({
  parsers = {
    my_brand = {
      enabled = { "lua", "css" },
      pattern = "brand%-blue",
      resolve = function(_, match)
        return { color = "#0055FF", col_start = match.col_start, col_end = match.col_end }
      end,
    },
  },
})
```

Quick provider example:

```lua
require("witch-colors").setup({
  providers = {
    my_provider = {
      enabled = true,
      provide = function(_, _, first_row)
        return { { row = first_row, col_start = 0, col_end = 7, color = "#ff0000" } }
      end,
    },
  },
})
```

## LSP document colors

`witch-colors` disables Neovim's built-in `vim.lsp.document_color` by default (on `LspAttach`), so you don't get duplicate highlights.

If you want LSP colors, enable the built-in provider. It will help you use LSP document colors better and consistent with plugin instead of give you strange highlighting:

```lua
require("witch-colors").setup({
  providers = {
    lsp = { enabled = true },
  },
})
```

## Credits

Inspired by [nvim-highlight-colors](https://github.com/brenoprata10/nvim-highlight-colors).

## License

[Apache-2.0](./LICENSE)
