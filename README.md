# witch-colors

Highlight colors in Neovim as you edit.

`witch-colors` shows the real color behind values like `#ff5733`, `rgb(...)`, `hsl(...)`, CSS named colors, Tailwind classes, and more.

## Features

- See colors inline while typing
- Multiple styles: background, text color, or swatch
- Built-in parsers for common color formats
- Easy to customize: enable/disable parsers or add your own

## Requirements

- Neovim 0.10+

## Installation

```lua
-- lazy.nvim
{
  "sontungexpt/witch-colors",
  event = "VeryLazy",
  opts = {},
}
```

```lua
-- manual
require("witch-colors").setup()
```

## Quick start

```lua
require("witch-colors").setup()
```

Open a file with colors and they will be highlighted automatically.

## Setup

You only need to pass the options you want to change.

```lua
require("witch-colors").setup({
  -- "bg" | "fg" | "swatch"
  style = "bg",

  -- Used when style = "swatch"
  swatch = {
    text = "■",
    side = "left", -- "left" | "right"
  },

  -- Skip buffers you don't want
  excluded = {
    filetypes = { "NvimTree", "neo-tree", "help" },
    buftypes = { "terminal" },
  },
})
```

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

### Enable ANSI/SGR colors

```lua
require("witch-colors").setup({
  parsers = {
    sgr = { enabled = true },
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

## Built-in parsers

| Parser | Example | Default |
|---|---|---|
| `hex` | `#ff5733`, `#ff5733aa`, `0xFF5733` | enabled |
| `rgb` | `rgb(255 87 51)`, `rgba(...)` | enabled (CSS/JS/TS) |
| `hsl` | `hsl(240 100% 50%)` | enabled (CSS/JS/TS) |
| `hsl_bare` | `--primary: 240 100% 50%;` | enabled (CSS) |
| `css_named` | `red`, `rebeccapurple` | enabled (CSS) |
| `tailwind` | `bg-blue-500` | enabled (CSS/JS/TS) |
| `var_usage` | `var(--primary)` | enabled (CSS/JS/TS) |
| `sgr` | `\033[31m` | optional |

You can disable a parser:

```lua
require("witch-colors").setup({
  parsers = {
    tailwind = { enabled = false },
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

## blink.cmp / nvim-cmp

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

```lua
require("cmp").setup({
  formatting = {
    format = require("witch-colors").cmp_format,
  },
})
```

## LSP document colors

If you enable `providers.lsp` and also use Neovim's built-in `vim.lsp.document_color`, you may see duplicate highlights.

Disable Neovim's built-in one:

```lua
vim.api.nvim_create_autocmd("LspAttach", {
  callback = function(args)
    local dc = vim.lsp.document_color
    if dc and dc.enable then
      dc.enable(false, { bufnr = args.buf })
    end
  end,
})
```

## Lua API

```lua
require("witch-colors").setup()    -- start / configure
require("witch-colors").enable()   -- enable highlighting
require("witch-colors").disable()  -- disable highlighting
require("witch-colors").refresh()  -- refresh current window
```

## License

MIT
