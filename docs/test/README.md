# Test files

Manual samples for parser/provider behavior. Open these files in Neovim with `witch-colors` enabled.

## Files

- `colors.css` — hex/rgb/hsl/hwb/lab/lch/oklab/oklch, named colors, `var()` fallbacks, `@import/@use` and commented-import ignore cases.
- `import.css` — imported CSS variables used by `colors.css`.
- `colors.scss` — Sass variables, `mix()`, `@use/@forward`, commented import ignore cases.
- `import.scss` — imported Sass variables used by `colors.scss`.
- `colors.tsx` — inline colors and Tailwind classes in TSX.
- `colors.html` — HTML inline style/class color cases.
- `colors.lua` — Lua string color cases.
- `colors.json` / `colors.yaml` / `colors.toml` / `colors.conf` — structured config samples.
- `colors.tex` — LaTeX `xcolor` samples.
- `ansi.txt` — ANSI/SGR escape samples.
- `colors-http.css` — HTTP import test (requires network).

## Notes

- Some parsers are filetype-gated by default.
- For `hex` short forms (`#RGB/#RGBA`), enable `parsers.hex.config.short = true`.
- LSP provider tests require `providers.lsp.enabled = true` and an active LSP with documentColor support.
