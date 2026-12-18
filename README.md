# witch-colors

Highlight color values in Neovim as you edit. Put your cursor on a line with a color and `witch-colors` shows the actual color inline.

It supports common formats like hex, `rgb()` / `hsl()`, CSS named colors, Tailwind classes, CSS variables, Sass/Less `mix()`, xcolor (LaTeX) mixes, ANSI/SGR codes, and optional LSP document colors.

`witch-colors` is a newer plugin with a focused goal: **simple defaults, modern Neovim API, good performance, and enough power to customize when you need it**.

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

## Parser or provider?

- Use a **parser** when the color is written in the buffer text (hex/rgb/tokens/classes/variables/etc.).
- Use a **provider** when colors come from an external source that returns positioned color ranges/items (LSP `documentColor`, CLI/tool output, generated data).

**Priority (shared):**
- Parsers and providers share the **same** priority space. There is no separate "parser priority" vs "provider priority".
- When marks overlap, resolution compares all collected marks together (lower `priority` wins, then longer range, then leftmost).
- Default priority is `math.huge` for both parsers and providers, so by default they are treated equally. Only set `priority` when you really need to control which source wins an overlap.

**Async note (important):**
- `provide()` / parser `resolve()` / `parse()` are called during rendering and should return quickly (usually from cache).
- Both **parsers and providers** can support async work: fetch/read in background, cache the result, then call `require("witch-colors").invalidate(bufnr)` (buffer) or `require("witch-colors").invalidate(bufnr, first_row, last_row)` (specific range) to refresh. Visible rows are rendered automatically.
- Use a provider when the source already gives color *ranges*. Use a parser when you need to *detect/parse text* in lines.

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

## Custom parsers

A parser is a plain Lua table. Add it under a key in `parsers`.

Parsers run on buffer text (sync path). If a parser needs file/network/CLI data, do that work asynchronously in the background, cache it, and call `require("witch-colors").invalidate(bufnr)` when ready.

```lua
require("witch-colors").setup({
  parsers = {
    my_brand = {
      enabled = true, -- true | filetype list/map | function(bufnr, filetype)
      pattern = "brand%-blue",
      resolve = function(_, match)
        return {
          color = "#0055FF",
          col_start = match.col_start,
          col_end = match.col_end,
        }
      end,
    },
  },
})
```

You can define it inline, or keep it in a module and point `path` at it (loaded lazily when needed).

### Choosing `pattern` + `resolve` vs `parse`

| Approach | Best for | How it works |
| --- | --- | --- |
| **`pattern` + `resolve`** | Simple text matches (tokens, keywords, one color per match) | `witch-colors` finds Lua pattern matches in the line. `resolve()` returns a color mark for a match. |
| **`parse`** | Custom scanning, multiple matches with shared state, or non-pattern logic | You get the whole line and return marks yourself. |

If both are set, `parse` is used.

### Parser fields

```lua
my_parser = {
  path = "my.module",          -- optional: lazy-load parser module
  enabled = true,               -- true | { "css", "lua" } | function(bufnr, ft)
  priority = 20,                -- optional: lower wins (default: math.huge). Shared with providers.
  render_scope = "changed",     -- "changed" (default) | "viewport"

  -- Option A: pattern + resolve
  pattern = "my%-color%-%w+",   -- string | string[] | function(parser, line, bufnr, row)
  resolve = function(parser, match, line, bufnr, row)
    -- match: { col_start, col_end, value, pattern, captures }
    return {
      color = "#FF00AA",       -- or fg/bg/sp fields for explicit marks
      col_start = match.col_start,
      col_end = match.col_end,
    }
  end,

  -- Option B: full-line parse
  parse = function(parser, line, bufnr, row)
    return {
      { col_start = 0, col_end = 3, color = "#FF0000" },
    }
  end,

  config = {}, -- optional parser-specific options (available as parser.config)
}
```

`render_scope`:
- `"changed"` (default): optimized. When buffer changes mark rows dirty (`nvim_buf_attach`), only those dirty rows intersected with the visible viewport are re-rendered.
- `"viewport"`: always re-render the full visible viewport when any dirty change happens. **Not the performance path** — use only when the parser really needs it.

Example: a parser like `var` may need `"viewport"`. If a line defines `--test` now, but `var(--test)` elsewhere in the viewport was not resolved before (so that line was not in the dirty range), only re-rendering the changed `--test` line would miss updating those `var(--test)` usages. `render_scope = "viewport"` forces a full viewport refresh in that case.

`enabled` examples:

```lua
enabled = true
enabled = { "css", "scss", "html" }
enabled = function(bufnr, filetype)
  return filetype == "lua"
end
```

**Where to put fields (when using `path`)**
- **In `setup()` spec (required here):** `path`, `enabled`, `priority`, `render_scope`, `config`  
  (witch-colors reads these before loading the module)
- **In the lazy module file (optional here):** `parse`, `pattern`, `resolve`, and your custom methods (e.g. `parse_color`)  
  (loaded only when needed)

## Built-in providers

| Provider | Source | Default `enabled` | Notes |
| --- | --- | --- | --- |
| `lsp` | LSP `textDocument/documentColor` | `false` | Enable with `providers.lsp.enabled = true`; async, visible-range requests, cached |

## Custom providers

Use a provider when colors come from an external source that returns positioned color ranges/items (LSP, CLI, cache, generated data), not plain text matching.

```lua
require("witch-colors").setup({
  providers = {
    my_provider = {
      enabled = true, -- true | filetype list | function(bufnr, filetype)
      priority = 100,
      provide = function(provider, bufnr, first_row, last_row)
        -- Return marks for the visible range (or nil)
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
  path = "my.module",          -- optional: lazy-load provider module
  enabled = true,               -- true | { "lua" } | function(bufnr, ft)
  priority = 100,               -- optional: lower wins (default: math.huge). Shared with parsers.

  attach = function(provider) end, -- optional: called once when enabled
  detach = function(provider) end, -- optional: called when disabled

  provide = function(provider, bufnr, first_row, last_row)
    -- Return cached marks for visible rows.
    -- Each mark: { row, col_start, col_end, color = ... } (or fg/bg/sp)
    return nil
  end,

  config = {}, -- optional provider-specific options
}
```

Notes:
- `provide()` is called for visible rows.
- Keep your own cache in the provider.
- If your data updates asynchronously, call `require("witch-colors").invalidate(bufnr)` (or a range) after updating cache.
- The plugin loads lazily. If you register autocmds in `attach()`, they may miss an event that already happened (for example the current buffer was opened before attach). In that case, do an initial fetch/update in `attach()` yourself, then call `require("witch-colors").invalidate(bufnr)` to make lifecycle call `provide()` again. (`invalidate()` does not update your cache/data.)

**Where to put fields (when using `path`)**
- **In `setup()` spec (required here):** `path`, `enabled`, `priority`, `config`  
  (witch-colors reads these before loading the module)
- **In the lazy module file (optional here):** `attach`, `detach`, `provide`, and your custom methods  
  (loaded only when needed)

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

MIT
