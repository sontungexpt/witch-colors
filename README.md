# witch-colors

Highlight color values in Neovim so you can see the actual color while editing.

`witch-colors` detects common color formats (hex, rgb/hsl, CSS named colors, Tailwind classes, CSS variables, etc.) and renders them inline.

## Features

- Inline color preview (background, foreground, or swatch)
- Built-in parsers for common web/color formats
- Optional LSP `documentColor` provider
- Works automatically after `setup()`

## Requirements

- Neovim 0.10+

## Installation

### lazy.nvim

```lua
{
  "sontungexpt/witch-colors",
  config = function()
    require("witch-colors").setup()
  end,
}
```

### packer.nvim

```lua
use {
  "sontungexpt/witch-colors",
  config = function()
    require("witch-colors").setup()
  end,
}
```

## Quick start

Add this to your config:

```lua
require("witch-colors").setup()
```

That's it. Open a supported file and colors will be highlighted automatically.

## Configuration

`setup()` is optional, but you can customize behavior:

```lua
require("witch-colors").setup({
  -- "bg" | "fg" | "swatch"
  style = "swatch",

  -- Used when style = "swatch"
  swatch = {
    text = "■",
    side = "left", -- "left" | "right"
  },

  -- Skip specific buffers
  excluded = {
    filetypes = { "NvimTree", "neo-tree", "help" },
    buftypes = { "terminal" },
  },
})
```

### Common examples

**Foreground text color (instead of background):**

```lua
require("witch-colors").setup({
  style = "fg",
})
```

**Swatch symbol on the right:**

```lua
require("witch-colors").setup({
  style = "swatch",
  swatch = { text = "●", side = "right" },
})
```

**Enable ANSI/SGR color codes (for logs/text):**

```lua
require("witch-colors").setup({
  parsers = {
    sgr = { enabled = true },
  },
})
```

**Enable short hex (`#RGB` / `#RGBA`):**

```lua
require("witch-colors").setup({
  parsers = {
    hex = {
      config = { short = true },
    },
  },
})
```

**Enable LSP document colors provider:**

```lua
require("witch-colors").setup({
  providers = {
    lsp = { enabled = true },
  },
})
```

## Supported formats (built-in)

| Format | Example |
|---|---|
| Hex | `#FF5733`, `#FF5733AA`, `0xFF5733` |
| Short hex (optional) | `#F53`, `#F53A` |
| RGB / RGBA | `rgb(255, 87, 51)`, `rgba(255 87 51 / 0.5)` |
| HSL / HSLA | `hsl(240 100% 50%)`, `hsla(240, 100%, 50%, 0.5)` |
| Bare HSL (CSS vars) | `--primary: 240 100% 50%;` |
| CSS named colors | `red`, `rebeccapurple`, `aqua` |
| Tailwind classes | `bg-blue-500`, `text-red-600` |
| CSS var usage | `var(--primary)` |
| ANSI/SGR (optional) | `\033[31m`, `\033[38;2;255;0;0m` |

## Commands / Lua API

No Vim commands are required. Use Lua:

```lua
require("witch-colors").setup()          -- start/configure
require("witch-colors").enable()          -- enable (current buffer by default)
require("witch-colors").disable()         -- disable (current buffer by default)
require("witch-colors").refresh()         -- refresh current window
```

## LSP document colors

If you enable `providers.lsp` and also use Neovim's built-in `vim.lsp.document_color`, you may see duplicate highlights (for example `LspDocumentColor_*_background`).

Disable Neovim's built-in document color if needed:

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

Global alternative:

```lua
vim.lsp.document_color.enable(false)
```

## blink.cmp integration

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

For nvim-cmp:

```lua
require("cmp").setup({
  formatting = {
    format = require("witch-colors").format,
  },
})
```

## Troubleshooting

- **No colors shown:** make sure `setup()` is called and the filetype is supported/enabled.
- **Short hex not highlighted:** enable `parsers.hex.config.short = true`.
- **ANSI colors not highlighted:** enable `parsers.sgr.enabled = true`.
- **Duplicate LSP highlights:** disable Neovim built-in `vim.lsp.document_color`.

## License

MIT License
