--- Type declarations for witch-colors. Runtime values are plain Lua tables.
--- Columns are 0-based byte offsets; rows are 0-based buffer rows.

--- Unsigned 24-bit RGB integer: `0xRRGGBB`.
--- @alias witch-colors.ColorRGB integer

--- Marker-prefixed 33-bit ARGB integer: `0x1_AARRGGBB` (also compatible with RGB).
--- @alias witch-colors.ColorARGBMarked integer|witch-colors.ColorRGB

--- Hex color string, 24-bit RGB integer, or marker-prefixed ARGB integer.
--- @alias witch-colors.Color string|witch-colors.ColorRGB|witch-colors.ColorARGBMarked

--- RGBA channel tuple `{ r, g, b, a }`, each in `[0, 255]` (`a` is 255 when absent).
--- @alias witch-colors.RGBA [integer, integer, integer, integer]

--- @alias witch-colors.MarkStyle "bg"|"fg"|"swatch"

--- @class witch-colors.HLAttrs
--- @field fg?            witch-colors.Color|"NONE" Foreground color
--- @field bg?            witch-colors.Color|"NONE" Background color
--- @field sp?            witch-colors.Color|"NONE" Special/underline color
--- @field blend?         integer Background blend (0-100)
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

--- @class witch-colors.ColorMark : witch-colors.HLAttrs
--- @field col_start      integer 0-based inclusive byte column
--- @field col_end        integer 0-based exclusive byte column
--- @field priority?      integer Lower wins overlap conflicts (default: math.huge)
--- @field extmark_priority? integer Priority for the extmark
--- @field swatch?        string Swatch symbol to render, e.g. `"■"`
--- @field swatch_side?   "left"|"right" Position relative to the color range

--- @class witch-colors.RowColorMark : witch-colors.ColorMark
--- @field row integer 0-based buffer row

--- Semantic parser output: `color` is mapped to `fg`/`bg` by configured style.
--- @class witch-colors.SemanticColorMark : witch-colors.ColorMark
--- @field color? witch-colors.Color

--- @alias witch-colors.PatternMatch.Captures { n: integer, [integer]: any }

--- @class witch-colors.PatternMatch
--- @field col_start integer 0-based inclusive start column
--- @field col_end   integer 0-based exclusive end column
--- @field value     string matched text
--- @field pattern   string Lua pattern that produced the match
--- @field captures  witch-colors.PatternMatch.Captures captures in pattern order

--- @alias witch-colors.Parser.Pattern string|string[]


--- Callback that generates patterns for a line.
---
--- Returns:
---  - patterns: Patterns to use for the current line, or nil.
---  - is_final: Whether the returned patterns are final.
---    Defaults to true when omitted.
---    When true, the result is cached and the callback is never invoked again.
---    When false, the callback remains active for subsequent invocations.
--- @alias witch-colors.Parser.PatternCallback fun(parser: witch-colors.ParserSpec, line: string, bufnr: integer, row: integer): witch-colors.Parser.Pattern|nil, boolean|nil

--- `true` always enables; string[] matches filetype; function decides dynamically.
--- @alias witch-colors.Enabled boolean|string[]|table<string, boolean>|fun(bufnr: integer, filetype: string): boolean|nil
--- @alias witch-colors.Parser.Enabled witch-colors.Enabled
--- @alias witch-colors.Parser.Priority integer|fun(spec: witch-colors.ParserSpec, bufnr: integer): integer|nil
--- @alias witch-colors.Parser.RenderOnDirty "changes"|"viewport"

--- Parser implementation callbacks (can be lazy-loaded via `path`).
--- Parsers may expose additional custom APIs via module fields.
--- @class witch-colors.Parser: { [string]: any }
--- The parser's priority, the mark found by lower priority parsers is use when overlapping.
--- @field priority? witch-colors.Parser.Priority
--- The extmark_priority.
--- @see `vim.api.nvim_buf_set_extmark`
--- @field extmark_priority? integer
--- What to render when buffer changes make rows dirty. "viewport" re-renders the full visible viewport.
--- @field render_on_dirty? witch-colors.Parser.RenderOnDirty
--- The parser's parse callback, invoked to parse a line.
--- @field parse?   fun(parser: witch-colors.ParserSpec, line: string, bufnr: integer, row: integer): witch-colors.SemanticColorMark[]|nil
--- Static pattern(s) or a callback that generates pattern(s) for a line.
--- @field pattern? witch-colors.Parser.Pattern|witch-colors.Parser.PatternCallback
--- The parser's resolve callback, invoked when a pattern matches.
--- @field resolve? fun(parser: witch-colors.ParserSpec, match: witch-colors.PatternMatch, line: string, bufnr: integer, row: integer): witch-colors.SemanticColorMark|nil

--- Parser config entry (keyed in `config.parsers`).
--- @generic C : table
--- @class witch-colors.ParserSpec<C> : witch-colors.Parser
--- @field name?     string parser name; defaults to its key in `parsers`
--- @field enabled?  witch-colors.Parser.Enabled `true`, a filetype list/map, or fun(bufnr, filetype): boolean
--- @field config?   C parser-owned options (validate before use)
--- @field path?     string module whose implementation callbacks are loaded lazily

--- @alias witch-colors.Provider.Enabled witch-colors.Enabled
--- @alias witch-colors.Provider.Priority integer|fun(spec: witch-colors.ProviderSpec, bufnr: integer): integer|nil

--- Provider config entry.
--- @generic C : table
--- @class witch-colors.ProviderSpec<C> : witch-colors.Provider
--- @field name?     string provider name; defaults to its key in `providers`
--- @field enabled?  witch-colors.Provider.Enabled `true`, a filetype list/map, or fun(bufnr, filetype): boolean
--- @field config?   C provider-owned options (validate before use)
--- @field path?     string

--- Provider implementation callbacks (can be lazy-loaded via `path`).
---
--- Lifecycle calls `provide()` for visible ranges only. Providers should keep
--- their own cache and call `require("witch-colors").invalidate(bufnr, first_row, last_row)`
--- after updating cached data.
--- @class witch-colors.Provider
--- The priority of the provider. Color marks from lower priority providers are used when overlapping.
--- @field priority? witch-colors.Provider.Priority
--- The extmark_priority.
--- @see `vim.api.nvim_buf_set_extmark`
--- @field extmark_priority? integer
--- @field attach?  fun(provider: witch-colors.ProviderSpec) Called when the provider resolves as enabled. Not called again while it remains attached.
--- @field detach?  fun(provider: witch-colors.ProviderSpec) Called when a previously attached provider resolves as disabled.
--- @field provide? fun(provider: witch-colors.ProviderSpec, bufnr: integer, first_row: integer, last_row: integer): witch-colors.RowColorMark[]|nil Return cached marks for the requested range.

--- @class witch-colors.Config.Excluded
--- @field filetypes? string[] filetypes to skip
--- @field buftypes?  string[] buftypes to skip
--- @field buffer?    fun(bufnr: integer): boolean|nil return true to exclude this buffer

--- @class witch-colors.Config.Swatch
--- @field text string Symbol to render
--- @field side "left"|"right" Position relative to the color range

--- @class witch-colors.Config
--- @field style     witch-colors.MarkStyle
--- @field swatch    witch-colors.Config.Swatch
--- @field extmark_priority? integer
--- @field excluded  witch-colors.Config.Excluded
--- @field parsers   table<string, witch-colors.ParserSpec|false>|false
--- @field providers table<string, witch-colors.ProviderSpec|false>|false

--- @class witch-colors.Options
--- @field style?     witch-colors.MarkStyle
--- @field swatch?    witch-colors.Config.Swatch|{ text?: string, side?: "left"|"right" }
--- @field extmark_priority? integer
--- @field excluded?  witch-colors.Config.Excluded|{ filetypes?: string[], buftypes?: string[], buffer?: fun(bufnr: integer): boolean|nil }
--- @field parsers?   table<string, witch-colors.ParserSpec|false>|false
--- @field providers? table<string, witch-colors.ProviderSpec|false>|false
