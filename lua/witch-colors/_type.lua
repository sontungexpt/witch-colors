--- Type declarations for witch-colors. Runtime values are plain Lua tables.
--- Columns are 0-based byte offsets; rows are 0-based buffer rows.

-- ============================================================================
-- Colors
-- ============================================================================

--- Unsigned 24-bit RGB integer: `0xRRGGBB`.
--- @alias witch-colors.ColorRGB integer

--- Marker-prefixed 33-bit ARGB integer: `0x1_AARRGGBB` (also compatible with RGB).
--- @alias witch-colors.ColorARGBMarked integer|witch-colors.ColorRGB

--- Hex color string, 24-bit RGB integer, or marker-prefixed ARGB integer.
--- @alias witch-colors.Color string|witch-colors.ColorRGB|witch-colors.ColorARGBMarked

--- RGBA channel tuple `{ r, g, b, a }`, each in `[0, 255]` (`a` is 255 when absent).
--- @alias witch-colors.RGBA [integer, integer, integer, integer]

-- ============================================================================
-- Marks
-- ============================================================================

--- @alias witch-colors.MarkStyle "bg"|"fg"|"swatch"

--- @class witch-colors.HLBoolAttrs
--- @field bold?          boolean
--- @field italic?        boolean
--- @field underline?     boolean
--- @field undercurl?     boolean
--- @field underdouble?   boolean
--- @field underdotted?   boolean
--- @field underdashed?   boolean
--- @field strikethrough? boolean
--- @field overline?      boolean
--- @field reverse?       boolean
--- @field standout?      boolean
--- @field nocombine?     boolean
--- @field dim?           boolean
--- @field blink?         boolean
--- @field altfont?       boolean

--- @class witch-colors.HLAttrs : witch-colors.HLBoolAttrs
--- @field fg?            witch-colors.Color|"NONE" Foreground color
--- @field bg?            witch-colors.Color|"NONE" Background color
--- @field sp?            witch-colors.Color|"NONE" Special/underline color
--- @field blend?         integer Blend level (0-100)

--- @class witch-colors.ColorMark : witch-colors.HLAttrs
--- @field col_start         integer 0-based inclusive byte column
--- @field col_end           integer 0-based exclusive byte column
--- @field priority?         integer Lower wins overlap conflicts (default: math.huge)
--- @field extmark_priority? integer Priority for the extmark
--- @field swatch?           string Swatch symbol to render, e.g. `"■"`
--- @field swatch_side?      "left"|"right" Position relative to the color range

--- @class witch-colors.RowColorMark : witch-colors.ColorMark
--- @field row integer 0-based buffer row

--- Semantic parser output: `color` is mapped to `fg`/`bg` by configured style.
--- @class witch-colors.SemanticColorMark : witch-colors.ColorMark
--- @field color? witch-colors.Color

-- ============================================================================
-- Shared by parsers and providers
-- ============================================================================

--- "changed" re-renders dirty rows; "viewport" re-renders the whole visible viewport.
--- @alias witch-colors.RenderScope "changed"|"viewport"

--- @alias witch-colors.Source.Priority integer|fun(source: witch-colors.Source, bufnr: integer): integer|nil

--- Fields shared by parser and provider implementations.
--- @generic C : table
--- @class witch-colors.Source<C>
--- @field priority?         witch-colors.Source.Priority Lower wins when marks overlap.
--- @field extmark_priority? integer See `vim.api.nvim_buf_set_extmark`.
--- @field render_scope?     witch-colors.RenderScope Defaults to "changed".
--- @field config?           C Default source options (lazy module may define defaults; spec config overrides on load).

--- `true` always enables; a list/map matches filetypes; a function decides dynamically.
--- @alias witch-colors.SourceSpec.Enabled boolean|string[]|table<string, boolean>|fun(bufnr: integer, filetype: string): boolean|nil

--- Fields shared by parser and provider config entries.
--- @generic C : table
--- @class witch-colors.SourceSpec<C> : witch-colors.Source<C>
--- @field name?    string Defaults to its key in the config.
--- @field enabled? witch-colors.SourceSpec.Enabled
--- @field path?    string Module path for lazy-loaded implementation.


-- ============================================================================
-- Parsers
-- ============================================================================

--- Reusable parser callback context (one per parse pass, mutated per line).
---@class witch-colors.LineContext
---@field bufnr integer Buffer handle
---@field line string Current line text
---@field row integer 0-based buffer row
---@field line_lowered string Lowercased current line (lazy, from cached lowered lines)

--- @alias witch-colors.PatternMatch.Captures { n: integer, [integer]: any }

--- @class witch-colors.PatternMatch
--- @field col_start integer 0-based inclusive start column
--- @field col_end   integer 0-based exclusive end column
--- @field value     string Matched text
--- @field pattern   string Lua pattern that produced the match
--- @field captures  witch-colors.PatternMatch.Captures Captures in pattern order

--- @alias witch-colors.Parser.Pattern string|string[]

--- Callback that generates patterns for a line.
---
--- Returns:
---  - patterns: Patterns to use for the current line, or nil.
---  - is_final: When true, the patterns are cached for the rest of the current
---    collection and the callback is not invoked again during it.
---    Otherwise the callback is invoked for each line.
--- @alias witch-colors.Parser.PatternCallback fun(parser: witch-colors.ParserSpec, line: string, ctx: witch-colors.LineContext): witch-colors.Parser.Pattern|nil, boolean|nil

--- Parser implementation (can be lazy-loaded via `path`).
--- Parsers may expose additional custom APIs via module fields.
--- @generic C : table
--- @class witch-colors.Parser<C> : witch-colors.Source<C>, { [string]: any }
--- @field parse?    fun(parser: witch-colors.ParserSpec, line: string, ctx: witch-colors.LineContext): witch-colors.SemanticColorMark[]|nil Parse a line.
--- @field pattern?  witch-colors.Parser.Pattern|witch-colors.Parser.PatternCallback Static pattern(s) or a generator.
--- @field resolve?  fun(parser: witch-colors.ParserSpec, match: witch-colors.PatternMatch, ctx: witch-colors.LineContext): witch-colors.SemanticColorMark|nil Called for each pattern match.

--- Keyword list for `cond` lazy-load gate.
--- Plain string matching by default (`plain ~= false`); set `lowered = true` to lowercase the line before matching (needles should be lowercase).
---@class witch-colors.ParserSpec.Cond
---@field [integer] string
---@field plain? boolean Use plain text match (default true)
---@field lowered? boolean Lowercase line before matching

--- Parser config entry (keyed in `config.parsers`).
--- @generic C : table
--- @class witch-colors.ParserSpec<C> : witch-colors.SourceSpec<C>, witch-colors.Parser<C>
--- @field cond?   string|witch-colors.ParserSpec.Cond|fun(parser: witch-colors.ParserSpec, line: string, ctx: witch-colors.LineContext): boolean One-time lazy-load gate (spec-only). Checked per line until it passes once; after pass the parser loads and `cond` is never evaluated again.

-- ============================================================================
-- Providers
-- ============================================================================

--- Provider implementation (can be lazy-loaded via `path`).
---
--- Lifecycle calls `provide()` for visible ranges only. Providers should keep
--- their own cache and call `require("witch-colors").invalidate(bufnr, first_row, last_row)`
--- after updating cached data.
--- @generic C : table
--- @class witch-colors.Provider<C> : witch-colors.Source<C>
--- @field attach?  fun(provider: witch-colors.ProviderSpec) Called when the provider resolves as enabled. Not called again while attached.
--- @field detach?  fun(provider: witch-colors.ProviderSpec) Called when an attached provider resolves as disabled.
--- @field provide? fun(provider: witch-colors.ProviderSpec, bufnr: integer, first_row: integer, last_row: integer): witch-colors.RowColorMark[]|nil Return cached marks for the range.

--- Provider config entry (keyed in `config.providers`).
--- @generic C : table
--- @class witch-colors.ProviderSpec<C> : witch-colors.SourceSpec<C>, witch-colors.Provider<C>

-- ============================================================================
-- Configuration
-- ============================================================================

--- @class witch-colors.Config.Excluded
--- @field filetypes? string[] Filetypes to skip
--- @field buftypes?  string[] Buftypes to skip
--- @field buffer?    fun(bufnr: integer): boolean|nil Return true to exclude this buffer

--- @class witch-colors.Config.Swatch
--- @field text string Symbol to render
--- @field side "left"|"right" Position relative to the color range

--- @class witch-colors.Config
--- @field style             witch-colors.MarkStyle
--- @field swatch            witch-colors.Config.Swatch
--- @field hl_bool_attrs     witch-colors.HLBoolAttrs
--- @field extmark_priority? integer
--- @field excluded          witch-colors.Config.Excluded
--- @field parsers           table<string, witch-colors.ParserSpec|false>|false
--- @field providers         table<string, witch-colors.ProviderSpec|false>|false

--- @class witch-colors.Options
--- @field style?            witch-colors.MarkStyle
--- @field swatch?           witch-colors.Config.Swatch|{ text?: string, side?: "left"|"right" }
--- @field hl_bool_attrs?    witch-colors.HLBoolAttrs
--- @field extmark_priority? integer
--- @field excluded?         witch-colors.Config.Excluded|{ filetypes?: string[], buftypes?: string[], buffer?: fun(bufnr: integer): boolean|nil }
--- @field parsers?          table<string, witch-colors.ParserSpec|false>|false
--- @field providers?        table<string, witch-colors.ProviderSpec|false>|false
