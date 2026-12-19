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

Defaults below match `lua/witch-colors/config.lua`. You only need to include the keys you want to change.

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
  -- enabled accepts: true | false | { "ft", ... } | { ft = true, ... } | function(bufnr, filetype): boolean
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

```lua
require("blink.cmp").setup({
  completion = {
    menu = {
      draw = {
        components = {
          kind_icon = require("witch-colors").blink_kind_icon(),
        },
      },
    },
  },
})
```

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

- Use a **parser** when the color is written in the buffer text (hex/rgb/tokens/classes/variables/etc.).
- Use a **provider** when colors come from an external source that returns positioned color ranges/items (LSP `documentColor`, CLI/tool output, generated data).

**Priority (shared):**
- Parsers and providers share the **same** priority space. There is no separate "parser priority" vs "provider priority".
- When marks overlap, resolution compares all collected marks together (lower `priority` wins, then longer range, then leftmost).
- Default priority is `math.huge` for both parsers and providers, so by default they are treated equally. Only set `priority` when you really need to control which source wins an overlap.


### Shared fields (parser & provider)

| Field | Parser | Provider | Notes |
| --- | --- | --- | --- |
| `path` | ✅ | ✅ | Lazy-load module. |
| `enabled` | ✅ | ✅ | `true` / filetype list/map / function. |
| `priority` | ✅ | ✅ | Shared overlap priority (lower wins). |
| `extmark_priority` | ✅ | ✅ | Extmark priority. |
| `render_scope` | ✅ | ✅ | `"changed"` / `"viewport"`. |
| `config` | ✅ | ✅ | Source-specific options. |
| `parse` / `pattern` / `resolve` | ✅ | ❌ | Parser-only: detect/parse text. |
| `attach` / `detach` / `provide` | ❌ | ✅ | Provider-only: lifecycle/data source. |

**Async rule:** `parse`/`resolve`/`provide` run during render and must be fast. Do I/O async, cache results, then call `require("witch-colors").invalidate(bufnr)` (or `bufnr, first_row, last_row`).



### Custom parser

A parser is a plain Lua table registered under `parsers.<name>`.

- **Sync only during render:** `parse()` / `resolve()` should be fast (usually cache lookup).
- **Async work:** fetch/read in background, cache result, then call `require("witch-colors").invalidate(bufnr)`.

### Quick start

```lua
require("witch-colors").setup({
  parsers = {
    my_brand = {
      enabled = { "lua", "css" }, -- true | filetype list/map | fun(bufnr, ft): boolean
      pattern = "brand%-blue",    -- Lua pattern(s)
      resolve = function(_, match)
        return { color = "#0055FF", col_start = match.col_start, col_end = match.col_end }
      end,
    },
  },
})
```

### `pattern` + `resolve` or `parse`

| Use | When | Return |
| --- | --- | --- |
| `pattern` + `resolve` | Simple token/keyword matches | one mark or `nil` |
| `parse` | Custom scan/state/multiple matches per line | mark list or `nil` |

If both are set, `parse` is used.

```lua
-- parse(parser, line, bufnr, row) -> marks[] | nil
parse = function(_, line)
  local s, e = line:find("danger")
  if not s then return end
  return { { col_start = s - 1, col_end = e, color = "#ff3333" } }
end
```

### Mark shape (return value)

Both **parsers** and **providers** return color marks (same shape).

| Function | Return |
| --- | --- |
| `parser.resolve(parser, match, line, bufnr, row)` | `mark \| nil` |
| `parser.parse(parser, line, bufnr, row)` | `mark[] \| nil` |
| `provider.provide(provider, bufnr, first_row, last_row)` | `mark[] \| nil` (each mark must include `row`) |

`col_start`/`col_end` are **0-based byte offsets** (`col_end` exclusive). `row` is 0-based.

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `col_start` | `integer` | yes | Inclusive start byte column. |
| `col_end` | `integer` | yes | Exclusive end byte column. |
| `row` | `integer` | provider mark | Buffer row (0-based). Parser marks are for the current line; row is set by scanner. |
| `color` | `witch-colors.Color` (`"#RGB"` `"#RRGGBB"` `"#RRGGBBAA"` `0xRRGGBB` `0x1_AARRGGBB`) | one of `color`/`fg`/`bg` | Semantic color. Auto-mapped by config `style` (`bg` -> sets `bg`, `fg` -> sets `fg`, `swatch` -> sets `fg` + swatch). |
| `fg` | `witch-colors.Color` | no | Explicit foreground color (same field as `vim.api.keyset.highlight.fg`, but accepts witch-colors color formats). |
| `bg` | `witch-colors.Color` | no | Explicit background color. |
| `sp` | `witch-colors.Color` | no | Explicit special/underline color. |
| `blend` | `integer` (`0-100`) | no | Highlight blend (`vim.api.keyset.highlight.blend`). |
| `bold` `italic` `underline` `undercurl` `underdouble` `underdotted` `underdashed` `strikethrough` `overline` `reverse` `standout` `nocombine` `dim` `blink` `altfont` | `boolean` | no | Boolean highlight attrs (`vim.api.keyset.highlight` / `:h nvim_set_hl()`). |
| `priority` | `integer` | no | Lower wins overlap conflicts. |
| `extmark_priority` | `integer` | no | Extmark priority. |
| `swatch` | `string` | no | Swatch symbol (e.g. `"■"`). |
| `swatch_side` | `"left" \| "right"` | no | Swatch position. |

Notes:
- **Normal case:** return `color` + `col_start` + `col_end` (and `row` for providers).
- **`color` vs `fg/bg/sp`:** `color` is semantic and auto-mapped by config (`style`/swatch); `fg/bg/sp` are explicit highlight fields. Use explicit fields when you need exact control (e.g. ANSI/SGR with both `fg` and `bg`).
- If `color` is set, witch-colors normalizes it by config `style` before rendering.
- `hl_bool_attrs` sets global default boolean attrs only; mark values win.
- Only the highlight fields listed above are supported. Other `vim.api.keyset.highlight` fields are not supported (e.g. `cterm*`, `ctermfg`, `ctermbg`, `link`, `default`, `force`, `url`).

### Parser fields

```lua
my_parser = {
  path = "my.module",        -- optional: lazy-load implementation
  enabled = true,            -- true | { "css" } | { css = true } | fun(bufnr, ft)
  priority = 20,             -- optional, lower wins (shared with providers)
  render_scope = "changed",  -- "changed" (default) | "viewport"
  config = {},               -- parser-owned options

  pattern = "..." ,          -- string | string[] | fun(parser, line, bufnr, row) -> pattern(s), is_final?
  resolve = function(parser, match, line, bufnr, row) end,
  parse = function(parser, line, bufnr, row) end,
}
```

`match` fields for `resolve()`: `col_start`, `col_end`, `value`, `pattern`, `captures` (`captures[1..n]`).

### Lazy module parser (`path`)

Put load/enable fields in setup; put logic in the module.

```lua
-- init.lua / setup
parsers.my_parser = { path = "my.parser", enabled = { "lua" }, config = { color = "#00ff00" } }
```

```lua
-- lua/my/parser.lua
local M = {}
M.pattern = "my_token"
function M.resolve(parser, match)
  return { color = parser.config.color, col_start = match.col_start, col_end = match.col_end }
end
return M
```

`render_scope = "viewport"`: use only when a changed line can affect other visible lines (e.g. variable definitions). Default `"changed"` is faster.

### Custom provider

Use a provider when the source already gives positioned color ranges (LSP/CLI/cache), not text to parse.

- `provide()` is called for visible rows and must be fast (return cached marks).
- For async updates: update cache, then call `require("witch-colors").invalidate(bufnr)` (or `bufnr, first_row, last_row`).

### Quick start

```lua
require("witch-colors").setup({
  providers = {
    my_provider = {
      enabled = true,
      provide = function(_, bufnr, first_row, last_row)
        return {
          { row = first_row, col_start = 0, col_end = 7, color = "#ff0000" },
        }
      end,
    },
  },
})
```

### Provider fields

```lua
my_provider = {
  path = "my.module",        -- optional: lazy-load implementation
  enabled = true,            -- true | { "lua" } | { lua = true } | fun(bufnr, ft)
  priority = 100,            -- optional, lower wins (shared with parsers)
  config = {},               -- provider-owned options

  attach = function(provider) end, -- optional: once when enabled
  detach = function(provider) end, -- optional: when disabled
  provide = function(provider, bufnr, first_row, last_row)
    -- return cached marks for [first_row, last_row), or nil
    return nil
  end,
}
```

### Notes

- Keep your own cache; `invalidate()` only schedules a re-render (it does not fetch data).
- If you register autocmds in `attach()`, they may miss events that already happened. Do an initial fetch in `attach()` and then `invalidate(bufnr)`.
- With `path`, put `path/enabled/priority/config` in setup; put `attach/detach/provide` in the module.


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
