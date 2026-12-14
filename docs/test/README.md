# witch-colors test files

Manual samples for parser/render checks. Open these files in Neovim with `witch-colors` enabled.

## Notes

- `#RGB` / `#RGBA` require `parsers.hex.config.short = true`.
- `var(--name)` resolves declarations from loaded buffers and local `@import` CSS files.
- LSP colors require `providers.lsp.enabled = true` and an attached LSP with `documentColor`.

## Files

- `colors.css` - hex, 0x, rgb/rgba, hsl/hsla, bare HSL vars, named colors, var usage, @import
- `import.css` - imported CSS variables for var-usage test
- `colors.scss` - CSS syntax in SCSS
- `colors.html` - inline styles and class attributes
- `colors.tsx` - JS/TSX literals + Tailwind class tokens
- `colors.lua` - hex/0x values in Lua
- `colors.toml` - hex values
- `colors.json` - hex values
- `colors.yaml` - hex values
- `colors.conf` - mixed values
- `ansi.txt` - ANSI SGR color samples
