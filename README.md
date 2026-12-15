# witch-colors

Highlight color values in Neovim as you edit. Put your cursor on a line with a color and `witch-colors` shows the actual color inline.

It supports common formats like hex, `rgb()` / `hsl()`, CSS named colors, Tailwind classes, CSS variables, ANSI/SGR codes, and optional LSP document colors.

Easy to use, easy to configure, easy to extend.

## Features

- 🎨 **Inline preview** — shows the actual color as you type (`bg`, `fg`, or `swatch`)
- 🔎 **Common formats** — `#hex`, `rgb()`/`rgba()`, `hsl()`/`hsla()`, CSS named colors, Tailwind classes, CSS `var(...)`, ANSI/SGR
- 🧠 **Smart by default** — parsers enable only where they make sense (CSS/JS/TS, logs, etc.)
- 🔌 **LSP colors** — optional `documentColor` provider support
- 🧩 **Extensible** — add custom parsers or providers in `setup()`
- 🧰 **Completion helpers** — built-in `blink.cmp` / `nvim-cmp` color swatch integration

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

The defaults are shown below for reference. You only need to include the keys you want to change.

```lua
require("witch-colors").setup({
  -- How colors are rendered: "bg" | "fg" | "swatch"
  style = "swatch",

  -- Used when style = "swatch"
  swatch = {
    text = "■",
    side = "left", -- "left" | "right"
  },

  -- Buffers where detection/rendering is skipped.
  excluded = {
    filetypes = { "NvimTree" },
    buftypes = {},
    buffer = nil, -- function(bufnr) return true end
  },

  -- Built-in parsers.
  parsers = {
    hex = {
      path = "witch-colors.parsers.hex",
      enabled = true,
      priority = 1,
      config = { short = false }, -- set true to support #RGB / #RGBA
    },

    rgb = {
      path = "witch-colors.parsers.rgb",
      enabled = function(_, ft)
        return ft == "css" or ft == "scss" or ft == "sass" or ft == "less"
          or ft == "html" or ft == "vue" or ft == "svelte" or ft == "astro"
          or ft == "javascript" or ft == "javascriptreact"
          or ft == "typescript" or ft == "typescriptreact"
      end,
      priority = 3,
    },

    hsl = {
      path = "witch-colors.parsers.hsl",
      enabled = function(_, ft) -- same as rgb
        return ft == "css" or ft == "scss" or ft == "sass" or ft == "less"
          or ft == "html" or ft == "vue" or ft == "svelte" or ft == "astro"
          or ft == "javascript" or ft == "javascriptreact"
          or ft == "typescript" or ft == "typescriptreact"
      end,
      priority = 4,
    },

    hsl_bare = {
      path = "witch-colors.parsers.hsl.bare",
      enabled = function(_, ft) -- css-like filetypes
        return ft == "css" or ft == "scss" or ft == "sass" or ft == "less"
          or ft == "html" or ft == "vue" or ft == "svelte" or ft == "astro"
      end,
      priority = 5,
    },

    css_named = {
      path = "witch-colors.parsers.css-named",
      enabled = function(_, ft) -- css-like filetypes
        return ft == "css" or ft == "scss" or ft == "sass" or ft == "less"
          or ft == "html" or ft == "vue" or ft == "svelte" or ft == "astro"
      end,
      priority = 6,
    },

    var_usage = {
      path = "witch-colors.parsers.var-usage",
      enabled = function(_, ft) -- same as rgb
        return ft == "css" or ft == "scss" or ft == "sass" or ft == "less"
          or ft == "html" or ft == "vue" or ft == "svelte" or ft == "astro"
          or ft == "javascript" or ft == "javascriptreact"
          or ft == "typescript" or ft == "typescriptreact"
      end,
      priority = 8,
    },

    sgr = {
      path = "witch-colors.parsers.sgr",
      enabled = function(_, ft)
        return ft == "log" or ft == "text" or ft == "conf" or ft == "config"
          or ft == "sh" or ft == "bash" or ft == "zsh"
      end,
      priority = 7,
      config = {
        raw_c1 = false,    -- raw 0x9B CSI (can conflict with UTF-8 bytes)
        legacy_rgb = false, -- non-standard 38:2:R:G:B shorthand
        mixed_sep = true,   -- mixed form like 38;2:CSID:R:G:B
        cmy_cmyk = true,    -- convert T.416 CMY/CMYK modes to RGB
      },
    },

    tailwind = {
      path = "witch-colors.parsers.tailwind",
      enabled = function(_, ft) -- same as rgb
        return ft == "css" or ft == "scss" or ft == "sass" or ft == "less"
          or ft == "html" or ft == "vue" or ft == "svelte" or ft == "astro"
          or ft == "javascript" or ft == "javascriptreact"
          or ft == "typescript" or ft == "typescriptreact"
      end,
      priority = 10,
    },
  },

  -- Event/cache-driven providers (visible range only).
  providers = {
    lsp = {
      path = "witch-colors.providers.lsp",
      enabled = false,
      priority = 100,
    },
  },
})
```

> **Updating config:** include only the keys you want to change. Nested tables are merged; lists are replaced, not appended.

## Common recipes

### Use a swatch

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

### Enable LSP document colors

```lua
require("witch-colors").setup({
  providers = {
    lsp = { enabled = true },
  },
})
```

## Custom parser

Add your own parser in `setup()`.

```lua
require("witch-colors").setup({
  parsers = {
    my_brand_color = {
      enabled = true, -- or a filetype list / function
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

`enabled` can be:

```lua
enabled = true
enabled = { "css", "scss", "html" }
enabled = function(bufnr, filetype)
  return filetype == "lua"
end
```

## Custom provider

Use a provider when colors come from an external source (not plain text matching).

```lua
require("witch-colors").setup({
  providers = {
    my_provider = {
      enabled = true,
      provide = function(_, bufnr, first_row, last_row)
        -- Return marks for visible rows
        return {
          { row = first_row, col_start = 0, col_end = 7, color = "#ff0000" },
        }
      end,
    },
  },
})
```

If your provider updates asynchronously, call:

```lua
require("witch-colors").invalidate(bufnr)
```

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
require("witch-colors").invalidate(bufnr?, first_row?, last_row?) -- re-render range (useful for providers)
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

## License

MIT
