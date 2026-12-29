# Cookbook: Custom Parsers & Providers

This guide explains how to extend `witch-colors` with your own parsers and providers.

It covers the full API surface used by custom sources: config fields, function signatures, mark shape, async/cache patterns, and lazy-loading.

## Navigation

- [<- Back to README](./README.md)
- [1. Concepts](#1-concepts)
- [2. Quick start](#2-quick-start)
- [3. Shared source fields](#3-shared-source-fields)
- [4. Parser API](#4-parser-api)
- [5. Provider API](#5-provider-api)
- [6. Mark shape (return value)](#6-mark-shape-return-value)
- [7. Lazy-loading modules (`path`)](#7-lazy-loading-modules-path)
- [8. Async / cache / invalidation](#8-async--cache--invalidation)
- [9. Practical tips](#9-practical-tips)
- [10. Minimal checklist](#10-minimal-checklist)

## 1. Concepts

### Spec vs source (important)

- **Spec** = the entry you put in `setup({ parsers = { ... } })` / `setup({ providers = { ... } })`.
  It contains config like `path`, `enabled`, `config`, `priority`, etc.
- **Source/module** = the implementation table (inline in spec, or returned by `require(path)`).
  It contains behavior like `parse/pattern/resolve` or `attach/detach/provide`.
- When using `path`, witch-colors uses the spec and lazy-loads the module when needed. In callbacks, the first argument (`parser` / `provider`) is that source spec object (so you can read `parser.config`, `provider.priority`, etc.).

`witch-colors` renders colors from two source types:

| Source | Use when | Input | Output |
| --- | --- | --- | --- |
| **Parser** | Color is written as text in the buffer (tokens, hex/rgb vars, custom syntax) | Current line text (`line`, `row`) | Color mark(s) for that line |
| **Provider** | Color comes from an external/source-of-truth API that already knows ranges (LSP, CLI, DB, cache) | Visible row range (`first_row`, `last_row`) | Color marks with `row` for that range |

Both parsers and providers produce the same kind of **color mark**. The renderer turns marks into highlights/swatch extmarks.

### Shared behavior

- Parsers and providers share the same overlap/priority system.
- `parse` / `resolve` / `provide` run during rendering and must be fast (return cached data).
- Async work is supported by: fetch in background -> store cache -> call `require("witch-colors").invalidate(...)`.

## 2. Quick start

If you are new: copy one example below into your Neovim config, reopen a file, and you should see colors.

For full mark fields/types, see [Mark shape (return value)](#6-mark-shape-return-value).

### Parser (simplest: inline)

Put this in your `init.lua` / plugin config (then open a `.lua` or `.css` file and type `brand-blue` to test):

```lua
require("witch-colors").setup({
  parsers = {
    my_brand = {
      enabled = { "lua", "css" }, -- true | { "lua", "css" } | { lua = true } | fun(bufnr, ft): boolean
      pattern = "brand%-blue",
      resolve = function(parser, match, line, bufnr, row)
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

### Provider (simplest: inline)

```lua
require("witch-colors").setup({
  providers = {
    my_provider = {
      enabled = true,
      provide = function(provider, bufnr, first_row, last_row)
        -- Return cached marks for visible rows [first_row, last_row)
        -- row is required for provider marks.
        return {
          { row = first_row, col_start = 0, col_end = 7, color = "#ff0000" },
        }
      end,
    },
  },
})
```

**What to return:** a color mark (or list of marks). Minimal mark is `{ col_start, col_end, color }` for parser, plus `row` for provider.

## 3. Shared source fields

These fields apply to both parser specs and provider specs.

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `path` | `string` | `nil` | Lazy-load module path (`require(path)`). Use this to keep startup cheap. |
| `enabled` | `boolean \| string[] \| table<string,boolean> \| fun(bufnr, filetype): boolean\|nil` | source-specific | Controls when source is active. |
| `priority` | `integer \| fun(source, bufnr): integer\|nil` | `math.huge` | Overlap priority (lower wins). Shared across parsers/providers. |
| `extmark_priority` | `integer` | global `config.extmark_priority` | Priority passed to `nvim_buf_set_extmark`. |
| `render_scope` | `"changed" \| "viewport"` | `"changed"` | `"changed"` rerenders dirty rows; `"viewport"` rerenders visible viewport when dirty. |
| `config` | `table` | `nil` | Custom options. Read as `parser.config` / `provider.config`. Can be set in the setup spec and/or as module defaults (lazy modules). |

### Enable/disable

- Set `enabled = false` (or `parsers.my_parser = false`) to disable.
- `enabled` is evaluated per buffer (filetype-aware).

#### `enabled` examples

```lua
enabled = true
enabled = false
enabled = { "css", "scss", "html" }          -- list
enabled = { lua = true, vim = true }          -- map
enabled = function(bufnr, filetype)
  return filetype == "lua" and vim.b[bufnr].my_colors ~= false
end
```

### `priority` notes

- Lower number wins overlap conflicts.
- If equal, scanner resolution uses range/position rules (longer range, then leftmost).
- `priority` can be dynamic:

```lua
priority = function(source, bufnr)
  return vim.bo[bufnr].filetype == "markdown" and 10 or 100
end
```

### `render_scope`

- `"changed"` (default, fast): only changed/dirty rows (intersecting viewport) are re-rendered.
- `"viewport"`: when buffer changes, re-render the whole visible viewport.

Use `"viewport"` only for parsers where **one changed line can affect colors on other visible lines**.

Example: `var` parser uses `render_scope = "viewport"`.
If you change `--abc: #ffffff;` on one line, other visible lines using `var(--abc)` must update too — not only the changed line.

## 4. Parser API

A parser scans buffer text and returns marks.

**Choose one style:**
- `pattern` only: simplest. Use when the matched text itself is already a valid color (e.g. `#%x%x%x%x%x%x`).
- `pattern + resolve`: use when you need to convert a match/captures into a color.
- `parse`: best when you need custom logic (multiple formats, state, manual scanning).

Rules:
- `resolve` requires `pattern`.
- `pattern` can be used without `resolve` (match text is used as `color`).
- `parse` can be used alone.

### Optional: `when` (parser only, performance)

`when` is a cheap per-line check (spec-only). If it doesn't match, the parser is skipped for that line.

```lua
parsers.var = {
  path = "witch-colors.parsers.var",
  enabled = css_and_js_enabled,
  when = function(_, line)
    return line:find("$", 1, true) ~= nil or line:lower():find("var", 1, true) ~= nil
  end,
}
```

Values:
- `"var("` — plain text keyword
- `{ "#", "0x", "0X" }` — any plain text keyword
- `function(parser, line, bufnr, row) return true end` — custom logic

### A) `pattern` + `resolve` (simple)

Use when Lua patterns can find the token and one match maps to one color.

```lua
my_parser = {
  pattern = "my%-color%-%w+", -- string | string[]
  resolve = function(parser, match, line, bufnr, row)
    -- return one mark or nil
  end,
}
```

#### `pattern` forms

Patterns use **Lua pattern** syntax (`%d`, `%w`, `%-` for literal `-`), not regex.

```lua
pattern = "0x%x%x%x%x%x%x" -- single Lua pattern
pattern = { "0x%x%x%x%x%x%x", "#%x%x%x%x%x%x" } -- multiple patterns

-- Dynamic pattern(s) per line.
-- Return:
--   patterns, is_final
-- is_final=true means: cache patterns for this collection (don't call again per line)
pattern = function(parser, line, bufnr, row)
  if line:find("color", 1, true) then
    return "color%((%d+),(%d+),(%d+)%)", false
  end
  return nil
end
```

#### `resolve()` signature

```lua
---@param parser witch-colors.ParserSpec
---@param match { col_start: integer, col_end: integer, value: string, pattern: string, captures: { n: integer, [integer]: any } }
---@param line string
---@param bufnr integer
---@param row integer
---@return witch-colors.SemanticColorMark|nil
resolve = function(parser, match, line, bufnr, row) end
```

`match` fields:
- `col_start`: 0-based inclusive byte column
- `col_end`: 0-based exclusive byte column
- `value`: matched text (`line:sub(col_start+1, col_end)`)
- `pattern`: the Lua pattern that matched
- `captures`: Lua captures from `string.find` (`captures[1]` = first capture, `captures.n` = capture count)

### B) `parse()` (full control)

Use when you need custom scanning/state/multiple marks per line.

```lua
my_parser = {
  parse = function(parser, line, bufnr, row)
    -- return mark[] or nil
  end,
}
```

#### `parse()` signature

```lua
---@param parser witch-colors.ParserSpec
---@param line string
---@param bufnr integer
---@param row integer
---@return witch-colors.SemanticColorMark[]|nil
parse = function(parser, line, bufnr, row) end
```

Notes:
- `resolve` is only used with `pattern`.
- `pattern` without `resolve` uses the matched text as `color`.
- Prefer one style per parser (`parse` or `pattern/resolve`) to keep behavior clear.
- Return `nil` or `{}` when no marks found.
- Columns are bytes (Lua string indices converted to 0-based).
- Parser marks do not need `row` (scanner sets current row).

## 5. Provider API

Providers are for external/structured color sources.

### `provide()` signature

```lua
---@param provider witch-colors.ProviderSpec
---@param bufnr integer
---@param first_row integer  -- 0-based inclusive
---@param last_row integer   -- 0-based exclusive
---@return witch-colors.RowColorMark[]|nil
provide = function(provider, bufnr, first_row, last_row) end
```

Return marks inside the requested visible range (`[first_row, last_row)`, 0-based). Each mark must include `row`.

### `attach()` / `detach()`

```lua
attach = function(provider)
  -- called once when provider resolves as enabled
end

detach = function(provider)
  -- called when an attached provider becomes disabled
end
```

Use `attach()` to register autocmds/listeners or to start initial fetch.
Use `detach()` to cleanup if needed.

Important: if you register autocmds in `attach()`, you may miss events that already happened. Do an initial fetch in `attach()` and call `invalidate(bufnr)`.

## 6. Mark shape (return value)

Parsers and providers return the same color-mark shape.

| Function | Return |
| --- | --- |
| `resolve()` | `mark \| nil` |
| `parse()` | `mark[] \| nil` |
| `provide()` | `mark[] \| nil` (each mark must include `row`) |

### Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
| `col_start` | `integer` | yes | 0-based inclusive byte column. |
| `col_end` | `integer` | yes | 0-based exclusive byte column. |
| `row` | `integer` | provider | 0-based row. Parser marks are line-local; scanner sets row. |
| `color` | `witch-colors.Color` | usually | Semantic color. Accepted: `"#RGB"`, `"#RRGGBB"`, `"#RRGGBBAA"`, `0xRRGGBB`, marker-prefixed `0x1_AARRGGBB`. |
| `fg` | `witch-colors.Color` | no | Explicit foreground color. |
| `bg` | `witch-colors.Color` | no | Explicit background color. |
| `sp` | `witch-colors.Color` | no | Explicit special/underline color. |
| `blend` | `integer` | no | `0-100`. |
| `bold` `italic` `underline` `undercurl` `underdouble` `underdotted` `underdashed` `strikethrough` `overline` `reverse` `standout` `nocombine` `dim` `blink` `altfont` | `boolean` | no | Boolean highlight attrs. |
| `priority` | `integer` | no | Mark-level overlap priority (lower wins). |
| `extmark_priority` | `integer` | no | Extmark priority override. |
| `swatch` | `string` | no | Swatch symbol. |
| `swatch_side` | `"left" \| "right"` | no | Swatch side. |

### `color` vs explicit `fg/bg/sp`

- `color` is **semantic** and is auto-mapped by config `style`:
  - `style = "bg"` -> sets `bg`
  - `style = "fg"` -> sets `fg`
  - `style = "swatch"` -> sets `fg` and swatch
- `fg/bg/sp`/`blend`/boolean attrs are explicit highlight attrs.
- If you set `color`, witch-colors normalizes it by config style. Use explicit `fg/bg/sp` when you need exact control (e.g. ANSI with both foreground and background).
- `fg/bg/sp` accept witch-colors color formats (not only raw `nvim_set_hl` numeric colors).

### Supported highlight attrs

Supported (same names as `vim.api.keyset.highlight` / `:h nvim_set_hl()`):
- Color/special: `fg`, `bg`, `sp`, `blend`
- Boolean: `bold`, `italic`, `underline`, `undercurl`, `underdouble`, `underdotted`, `underdashed`, `strikethrough`, `overline`, `reverse`, `standout`, `nocombine`, `dim`, `blink`, `altfont`

Not supported: other `vim.api.keyset.highlight` fields such as `cterm*`, `ctermfg`, `ctermbg`, `link`, `default`, `force`, `url`.

Global defaults for boolean attrs can be configured:

```lua
require("witch-colors").setup({
  hl_bool_attrs = { underline = true },
})
```

Mark-provided values win over `hl_bool_attrs`.

## 7. Lazy-loading modules (`path`)

Use `path` when your parser/provider gets bigger. Keep setup small; put code in a module.

### Choose a style

| Style | Use when | Where code lives |
| --- | --- | --- |
| **Inline** | Small/quick parser | everything in `setup()` |
| **Lazy module (`path`)** | Reusable/bigger parser | code + defaults in a module file |

### Option A — Inline (no module file)

```lua
require("witch-colors").setup({
  parsers = {
    my_brand = {
      enabled = { "lua" },
      pattern = "brand%-blue",
      resolve = function(_, match)
        return { color = "#0055FF", col_start = match.col_start, col_end = match.col_end }
      end,
    },
  },
})
```

### Option B — Lazy module (recommended)

**Mental model (3 rules):**

1. **Setup spec** tells witch-colors *when* to load (`path`, `enabled`, `when`).
2. **Module** contains the real code and default `config`.
3. If both have `config`, **spec config overrides module defaults** on first load (deep merge).

#### File layout

```text
~/.config/nvim/
  init.lua                  # setup spec (small)
  lua/my/colors/parser.lua  # module (code + defaults)
```

#### What goes where

| Field | Setup spec (`init.lua`) | Module (`lua/...`) | Notes |
| --- | --- | --- | --- |
| `path` | ✅ required | ❌ | Module to `require()`. |
| `enabled` | ✅ required | ❌ | Checked before loading module. |
| `when` | ✅ optional (parser) | ❌ | Spec-only prefilter (runs before load). |
| `config` | ✅ optional override | ✅ recommended defaults | Spec overrides module defaults on first lazy load. |
| `parse` / `pattern` / `resolve` | optional (inline) | ✅ recommended | Parser logic. |
| `attach` / `detach` / `provide` | optional (inline) | ✅ recommended | Provider logic. |
| `priority` / `render_scope` / `extmark_priority` | optional | ✅ recommended | Can be in either place. |

### Config: defaults in module, overrides in setup

This is the recommended pattern.

**Step 1 — module owns defaults (`M.config`)**

```lua
-- lua/my/colors/parser.lua
local M = {
  config = {
    token = "my_token",
    color = "#00ff00",
    style = { bold = false },
  },
}

function M.pattern(parser)
  return parser.config.token -- or M.config
end

function M.resolve(parser, match)
  return { color = parser.config.color, col_start = match.col_start, col_end = match.col_end }
end

return M
```

**Step 2 — setup only overrides what it needs**

```lua
-- init.lua
require("witch-colors").setup({
  parsers = {
    my_parser = {
      path = "my.colors.parser",
      enabled = { "lua" },
      config = {
        token = "acme_token",   -- override
        style = { bold = true }, -- deep-merged
      },
    },
  },
})
```

**Result:** final config is module defaults + your overrides.

Notes:
- `parser.config` and `M.config` are the same config table (after lazy load/merge).
- Merge behavior is the same as `setup()`: maps merge recursively, lists replace.
- `when` stays in spec because it is checked before loading the module.
- Inline specs (no `path`) just use `parser.config` / `provider.config` directly.

### Provider module example (same config pattern)

```lua
-- lua/my/colors/provider.lua
local M = {
  config = { command = { "my-cli", "colors" } }, -- defaults
}
local cache = {}

function M.provide(provider, bufnr, first_row, last_row)
  local cmd = provider.config.command -- or M.config.command
  -- fetch using cmd, store in cache, invalidate...
  return cache[bufnr]
end

return M
```

```lua
-- init.lua
require("witch-colors").setup({
  providers = {
    my_provider = {
      path = "my.colors.provider",
      enabled = true,
      -- config = { command = { ... } }, -- optional override
    },
  },
})
```

## 8. Async / cache / invalidation

### Invalidate API

```lua
require("witch-colors").invalidate()                 -- current buffer
require("witch-colors").invalidate(bufnr)            -- whole buffer
require("witch-colors").invalidate(bufnr, first_row, last_row) -- range
```

`invalidate()` marks rows dirty and schedules render. It does **not** fetch data for you.

### Recommended async pattern

1. Check cache in `parse`/`resolve`/`provide`.
2. If missing, start async job (once).
3. Store result in cache.
4. Call `invalidate(bufnr, ...)` on completion.
5. Return current cached marks immediately.

This keeps rendering non-blocking.

### Async provider example (range-aware)

```lua
local M = {}
local cache_by_buf = {} ---@type table<integer, witch-colors.RowColorMark[]>
local pending = {} ---@type table<integer, boolean>

local function fetch(bufnr)
  if pending[bufnr] then return end
  pending[bufnr] = true

  vim.system({ "my-color-tool", vim.api.nvim_buf_get_name(bufnr) }, { text = true }, function(res)
    pending[bufnr] = nil
    if res.code ~= 0 then return end

    -- Parse tool output into marks: { row, col_start, col_end, color = ... }
    cache_by_buf[bufnr] = vim.json.decode(res.stdout)

    vim.schedule(function()
      require("witch-colors").invalidate(bufnr)
    end)
  end)
end

function M.attach(_)
  -- optional: prefetch current buffer
end

function M.provide(_, bufnr, first_row, last_row)
  fetch(bufnr)
  local all = cache_by_buf[bufnr]
  if not all then return nil end

  local out = {}
  for i = 1, #all do
    local m = all[i]
    if m.row >= first_row and m.row < last_row then
      out[#out + 1] = m
    end
  end
  return out
end

return M
```

## 9. Practical tips

- Start with a fixed color and a simple pattern/token, then add real parsing logic.
- Patterns are Lua patterns, not regex.
- Prefer `color` for normal parser/provider output; use explicit `fg/bg/sp` only when needed.
- Keep `render_scope = "changed"` unless correctness requires `viewport`.
- Use `priority` only for real overlap conflicts.
- For `path` modules, keep `enabled`/`when` in setup spec; put default `config` in the module and use spec `config` only for overrides.
- Return `nil` when there is nothing to render.
- Make async callbacks safe: check buffer validity (`vim.api.nvim_buf_is_valid`) before invalidating if needed.

## 10. Minimal checklist

- [ ] Pick parser (text) or provider (ranges/source API)
- [ ] Set `enabled`
- [ ] Return marks with correct `col_start`/`col_end` (and `row` for provider)
- [ ] Use `color` (normal) or explicit `fg/bg/sp` (advanced)
- [ ] Cache + `invalidate()` for async
- [ ] Use `render_scope = "viewport"` only when necessary
