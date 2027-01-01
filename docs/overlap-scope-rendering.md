# Overlap / render-scope issue (current behavior)

## Status
Documentation only (no fix implemented). This describes the current behavior and why the issue happens.

## Example case
```css
color: var(--missing, hsl(0 100% 50%));
background: var(--missing, rgb(255 0 0));
```

Two parsers can produce marks for the same text:

- `var` parser: full call range
  - row 0: `var(--missing, hsl(0 100% 50%))` (`7..38`)
  - row 1: `var(--missing, rgb(255 0 0))` (`12..40`)
- `hsl` parser: inner fallback `hsl(0 100% 50%)` (`22..37`)
- `rgb` parser: inner fallback `rgb(255 0 0)` (`28..40`)

The ranges overlap.

## Current behavior (how it works now)

### 1. Parser/provider scope grouping
`scanner.enabled_parsers()` / `scanner.enabled_providers()` group enabled sources by `render_scope`:

- default scope: `"changed"`
- `var` parser is configured with `render_scope = "viewport"` (`lua/witch-colors/config.lua`)
- groups are returned as `table<witch-colors.RenderScope, source[]>`

So in this case:
- `changed` group contains `hsl`, `rgb`, etc.
- `viewport` group contains `var`

### 2. Lifecycle renders each scope separately
`lifecycle.flush_dirty()`:
- gets `parsers_group = Scanner.enabled_parsers(bufnr)`
- gets `providers_group = Scanner.enabled_providers(bufnr)`
- computes visible ranges
- loops scopes and calls `SCOPE_HANDLERS[scope](ctx, parsers, providers)`

`SCOPE_HANDLERS`:
- `changed`: renders **dirty ∩ visible** ranges only
- `viewport`: renders **all visible** ranges

Each handler calls `render_rows(bufnr, first_row, last_row, parsers, providers, scope)`.

Important: each scope pass receives only that scope’s parser/provider list.

### 3. Overlap resolution happens inside one collect pass
`render_rows()` does:

```lua
local marks = Scanner.collect_marks(bufnr, first_row, last_row, parsers, providers)
Renderer.render_range(bufnr, first_row, last_row, marks, scope)
```

`Scanner.collect_marks()`:
- collects parser marks for the range
- collects provider marks for the range
- if any marks exist, resolves overlaps via `Scanner.resolve_overlaps(bufnr, marks)`

`resolve_overlaps()` is correct for marks passed into it:
- non-overlapping marks pass through
- overlapping marks are resolved by: lower priority, then longer span, then leftmost start
- blocked marks are dropped

For the example, when `var` and `hsl/rgb` are in the same resolved set, `var` wins because it has the longer span (same default priority).

### 4. Renderer draws per scope in separate namespaces
`renderer` keeps one namespace pair per render scope:

- `witch-color_span_<scope>`
- `witch-color_swatch_<scope>`

When rendering a scope/range it clears only that scope’s namespaces for that range and draws marks for that scope.

This is intentional so one scope pass does not erase another scope’s extmarks.

## Why the issue happens

### Primary reason: cross-scope marks are never overlap-resolved together
Because lifecycle renders `changed` and `viewport` as separate passes, each pass resolves overlaps only within its own source list.

Result for the example:
- `changed` pass sees `hsl`/`rgb` marks (no `var` in that pass) -> inner marks can survive
- `viewport` pass sees `var` mark (no `hsl/rgb` in that pass) -> `var` mark survives

Both passes are valid in isolation, but there is no global/cross-scope overlap resolution.

### Secondary reason: separate namespaces make both visible
Even though the passes are independent, their extmarks are also independent (different namespaces). A later scope pass does not clear the other scope’s namespace.

So both winners-from-different-passes can remain visible at the same time.

## What this means
- The overlap resolver itself is not “wrong” for a single mark set.
- The issue is architectural: **scope-split compute + scope-split draw + no cross-scope merge**.

## Observed/debugged result (clean setup)
For the single line:
```css
color: var(--missing, hsl(0 100% 50%));
```
Raw marks (before cross-scope issue):
- `hsl`: `22..37`
- `var`: `7..38`

Resolved together: only `var` (`7..38`) remains.
But in normal plugin flow they may be produced/rendered by different scopes, so they can appear together.

## Important constraint (why not “just run all parsers everywhere”)
A naive fix is to pass the union of all parsers/providers into every scope pass. That fixes overlap correctness for the rendered range, but has cost/behavior tradeoffs:

- `changed` pass range is small (dirty∩visible): extra cost is usually small.
- `viewport` pass range is full visible viewport: this would run changed-scope parsers on the full viewport too (unnecessary work).

Also scope exists to control when/where computation happens (e.g. `var` needs viewport-wide recompute behavior), so compute scope and overlap resolution should be coordinated carefully.

## Related design tension (swatch vs paint)
There is also a product/UX tension:

- For `bg`/`fg` paint, overlapping marks should usually collapse to one (clear).
- For `swatch` style, nested colors at different positions can be useful (e.g. show outer `var(...)` and inner fallback color), as long as the same swatch anchor/position is not duplicated.

Current resolver is strict range-overlap blocking (good for paint), not style/anchor-aware. This interacts with the scope issue but is a separate decision.