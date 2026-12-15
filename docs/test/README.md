# witch-colors test files

Manual samples for parser/render checks. Open these files in Neovim with `witch-colors` enabled.

## Notes

- `#RGB` / `#RGBA` require `parsers.hex.config.short = true`.
- `var(--name)` / `$name` resolve from the current file + explicit `@import`/`@use`/`@forward` chain (real source flow).
- LSP colors require `providers.lsp.enabled = true` and an attached LSP with `documentColor`.
- `xcolor` mixes (`red!50`, `blue!20!black`) are enabled for TeX/LaTeX filetypes by default.
- HTTP import test: run `python3 -m http.server 8765 --bind 127.0.0.1` inside `docs/test/`, then open `colors-http.css`.

## Files

- `colors.css` - hex, 0x, rgb/rgba, hsl/hsla, bare HSL vars, named colors, var usage, @import
- `import.css` - imported CSS variables for var-usage test
- `http-vars.css` - CSS vars served over HTTP (for HTTP import test)
- `colors-http.css` - `@import url("http://...")` HTTP import test
- `colors.scss` - CSS syntax in SCSS
- `colors.html` - inline styles and class attributes
- `colors.tsx` - JS/TSX literals + Tailwind class tokens
- `colors.lua` - hex/0x values in Lua
- `colors.toml` - hex values
- `colors.json` - hex values
- `colors.yaml` - hex values
- `colors.conf` - mixed values
- `ansi.txt` - ANSI SGR color samples
- `colors.tex` - LaTeX xcolor mixes (`name!percent!name`)
