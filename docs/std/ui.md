# `std.ui`

```grace
use std.ui
```

Grace Native Cross-Platform UI Framework (`std.ui`).

Zero-JS-VM, zero-GC, zero-external-toolchain native UI powered by Grace's compile-time
`ui { ... }` DSL, order-independent zero-parsing `Style` & `Color` builders, Flexbox + CSS Grid
layout, fine-grained reactive signals, frame-clock spring/easing animations, 2D Canvas, and
native WebView embedding:

- **Linux:** GDK 4 / GTK 4 + GPU-accelerated GSK scene graph + Pango/Cairo + lazy WebKitGTK 6.0 (pure C `dlopen`)
- **macOS:** AppKit + QuartzCore (`CALayer`) + CoreGraphics/CoreText + `WKWebView` (pure C ObjC runtime `dlopen`)
- **Web (`--target web`):** WebAssembly (`wasm32-wasi` reactor, ~110 KB) + zero-dependency Browser DOM, HiDPI Canvas2D & `<iframe>` WebView IPC
- **Headless:** Deterministic layout, event simulation, animation stepping & JSON tree snapshots for `grace test`

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/ui.grace)

## Types & Structs

### `Color` · [L25](https://github.com/egoist/grace/blob/master/std/ui.grace#L25)

```grace
pub struct Color
```

Zero-allocation packed RGBA color value (`Color.hex(0x6366f1)`, `Color.rgba(...)`, `Color.parse(...)`).

### `Style` · [L53](https://github.com/egoist/grace/blob/master/std/ui.grace#L53)

```grace
pub struct Style
```

Order-independent, immutable, zero-parsing style value passed via `style:` on any `ui { ... }` element.

Unlike order-sensitive modifier chains, `p()`/`padding` is always inside the box and `m()`/`margin`
is always outside, while `bg`, `radius`, `border`, and `shadow` always composite in the correct
order regardless of method call sequence. Every builder method returns a new immutable `Style`.

### `App` · [L282](https://github.com/egoist/grace/blob/master/std/ui.grace#L282)

```grace
pub struct App
```

Native cross-platform desktop application runtime (`App.new(name)`).

### `Window` · [L351](https://github.com/egoist/grace/blob/master/std/ui.grace#L351)

```grace
pub struct Window
```

Native top-level window hosting a Grace reactive `ui { ... }` view tree.

### `Route` · [L476](https://github.com/egoist/grace/blob/master/std/ui.grace#L476)

```grace
pub struct Route
```

Declarative cross-platform route node supporting nested layouts (`Outlet`), dynamic `:param`
& `*wildcard` paths, per-route loaders with SWR caching, `before_load` guards, error/pending/404
boundaries, static SSG expansion, and native mobile `Tabs`, `Stack`, and `modal`/`sheet` presentations.

### `RouteCtx` · [L532](https://github.com/egoist/grace/blob/master/std/ui.grace#L532)

```grace
pub struct RouteCtx
```

Typed context passed to declarative `Route` views, loaders, guards, and dynamic metadata hooks.

### `Router` · [L617](https://github.com/egoist/grace/blob/master/std/ui.grace#L617)

```grace
pub struct Router
```

Reactive cross-platform URL & stack router synchronized with the browser History API (`pushState`,
`replaceState`, `popstate`) on `--target web`, and a stack/tab/modal-aware navigation engine on
Desktop (GTK 4 / AppKit), Headless tests, Server-Side Rendering / SSG, and future mobile targets.

### `Signal` · [L693](https://github.com/egoist/grace/blob/master/std/ui.grace#L693)

```grace
pub struct Signal
```

Fine-grained reactive integer / float / boolean signal.

### `StrSignal` · [L725](https://github.com/egoist/grace/blob/master/std/ui.grace#L725)

```grace
pub struct StrSignal
```

Fine-grained reactive UTF-8 string signal.

### `UiCanvas` · [L743](https://github.com/egoist/grace/blob/master/std/ui.grace#L743)

```grace
pub struct UiCanvas
```

High-DPI 2D vector drawing context passed to `Canvas(on_draw: |ctx| { ... })`.

### `UiEvent` · [L799](https://github.com/egoist/grace/blob/master/std/ui.grace#L799)

```grace
pub struct UiEvent
```

UI input/pointer/keyboard event payload passed to event callbacks.

## Constants

### `MOD_SHIFT` · [L16](https://github.com/egoist/grace/blob/master/std/ui.grace#L16)

```grace
pub const MOD_SHIFT: i64 = 1
```

Modifier key bitmask: Shift.

### `MOD_CTRL` · [L18](https://github.com/egoist/grace/blob/master/std/ui.grace#L18)

```grace
pub const MOD_CTRL: i64  = 2
```

Modifier key bitmask: Control.

### `MOD_ALT` · [L20](https://github.com/egoist/grace/blob/master/std/ui.grace#L20)

```grace
pub const MOD_ALT: i64   = 4
```

Modifier key bitmask: Alt / Option.

### `MOD_META` · [L22](https://github.com/egoist/grace/blob/master/std/ui.grace#L22)

```grace
pub const MOD_META: i64  = 8
```

Modifier key bitmask: Super / Command.

## Functions

### `backend` · [L831](https://github.com/egoist/grace/blob/master/std/ui.grace#L831)

```grace
pub fn backend() -> str
```

Returns the default native UI backend name for the current platform (`"gtk4"`, `"appkit"`, `"web"`, or `"headless"`).

### `batch` · [L836](https://github.com/egoist/grace/blob/master/std/ui.grace#L836)

```grace
pub fn batch(cb: fn())
```

Executes `cb` inside a reactive batch so multiple signal updates coalesce into a single re-render.

## Methods

### `Color.hex` · [L29](https://github.com/egoist/grace/blob/master/std/ui.grace#L29)

```grace
pub fn hex(rgb: i64) -> Color
```

Creates an opaque sRGB color from a 24-bit hex integer (`0xRRGGBB`).

### `Color.hexa` · [L31](https://github.com/egoist/grace/blob/master/std/ui.grace#L31)

```grace
pub fn hexa(rgba: i64) -> Color
```

Creates an sRGB color with alpha from a 32-bit hex integer (`0xRRGGBBAA`).

### `Color.rgb` · [L33](https://github.com/egoist/grace/blob/master/std/ui.grace#L33)

```grace
pub fn rgb(r: i64, g: i64, b: i64) -> Color
```

Creates an opaque sRGB color from channel values in `0..255`.

### `Color.rgba` · [L35](https://github.com/egoist/grace/blob/master/std/ui.grace#L35)

```grace
pub fn rgba(r: i64, g: i64, b: i64, a: f64) -> Color
```

Creates an sRGB color from `r, g, b` (`0..255`) and alpha `a` (`0.0..1.0`).

### `Color.parse` · [L37](https://github.com/egoist/grace/blob/master/std/ui.grace#L37)

```grace
pub fn parse(s: str) -> Color
```

Parses an arbitrary CSS color string (`"#rgb"`, `"#rrggbb"`, `"#rrggbbaa"`, `"rgb(...)"`, `"rgba(...)"`).

### `Color.white` · [L39](https://github.com/egoist/grace/blob/master/std/ui.grace#L39)

```grace
pub fn white() -> Color
```

Returns opaque white (`#ffffff`).

### `Color.black` · [L41](https://github.com/egoist/grace/blob/master/std/ui.grace#L41)

```grace
pub fn black() -> Color
```

Returns opaque black (`#000000`).

### `Color.transparent` · [L43](https://github.com/egoist/grace/blob/master/std/ui.grace#L43)

```grace
pub fn transparent() -> Color
```

Returns fully transparent black.

### `Color.alpha` · [L45](https://github.com/egoist/grace/blob/master/std/ui.grace#L45)

```grace
pub fn alpha(self, a: f64) -> Color
```

Returns a copy of this color with alpha set to `a` (`0.0..1.0`).

### `Style.new` · [L57](https://github.com/egoist/grace/blob/master/std/ui.grace#L57)

```grace
pub fn new() -> Style
```

Creates an empty style with no properties set.

### `Style.merge` · [L59](https://github.com/egoist/grace/blob/master/std/ui.grace#L59)

```grace
pub fn merge(self, other: Style) -> Style
```

Returns a new style combining `self` with every explicitly set field from `other` (which wins).

### `Style.w` · [L64](https://github.com/egoist/grace/blob/master/std/ui.grace#L64)

```grace
pub fn w(self, px: f64) -> Style
```

Sets fixed logical width in pixels.

### `Style.h` · [L66](https://github.com/egoist/grace/blob/master/std/ui.grace#L66)

```grace
pub fn h(self, px: f64) -> Style
```

Sets fixed logical height in pixels.

### `Style.size` · [L68](https://github.com/egoist/grace/blob/master/std/ui.grace#L68)

```grace
pub fn size(self, w: f64, h: f64) -> Style
```

Sets both fixed width and height in logical pixels.

### `Style.w_pct` · [L70](https://github.com/egoist/grace/blob/master/std/ui.grace#L70)

```grace
pub fn w_pct(self, pct: f64) -> Style
```

Sets width as a percentage (`0.0..100.0`) of parent available width.

### `Style.h_pct` · [L72](https://github.com/egoist/grace/blob/master/std/ui.grace#L72)

```grace
pub fn h_pct(self, pct: f64) -> Style
```

Sets height as a percentage (`0.0..100.0`) of parent available height.

### `Style.w_full` · [L74](https://github.com/egoist/grace/blob/master/std/ui.grace#L74)

```grace
pub fn w_full(self) -> Style
```

Sets width to `100%` of parent available width.

### `Style.h_full` · [L76](https://github.com/egoist/grace/blob/master/std/ui.grace#L76)

```grace
pub fn h_full(self) -> Style
```

Sets height to `100%` of parent available height.

### `Style.fill` · [L78](https://github.com/egoist/grace/blob/master/std/ui.grace#L78)

```grace
pub fn fill(self) -> Style
```

Sets both width and height to `100%` of parent available space.

### `Style.min_w` · [L80](https://github.com/egoist/grace/blob/master/std/ui.grace#L80)

```grace
pub fn min_w(self, px: f64) -> Style
```

Sets minimum logical width in pixels.

### `Style.max_w` · [L82](https://github.com/egoist/grace/blob/master/std/ui.grace#L82)

```grace
pub fn max_w(self, px: f64) -> Style
```

Sets maximum logical width in pixels.

### `Style.min_h` · [L84](https://github.com/egoist/grace/blob/master/std/ui.grace#L84)

```grace
pub fn min_h(self, px: f64) -> Style
```

Sets minimum logical height in pixels.

### `Style.max_h` · [L86](https://github.com/egoist/grace/blob/master/std/ui.grace#L86)

```grace
pub fn max_h(self, px: f64) -> Style
```

Sets maximum logical height in pixels.

### `Style.p` · [L91](https://github.com/egoist/grace/blob/master/std/ui.grace#L91)

```grace
pub fn p(self, px: f64) -> Style
```

Sets uniform inner padding on all four sides in pixels.

### `Style.px` · [L93](https://github.com/egoist/grace/blob/master/std/ui.grace#L93)

```grace
pub fn px(self, px: f64) -> Style
```

Sets horizontal (left & right) inner padding in pixels.

### `Style.py` · [L95](https://github.com/egoist/grace/blob/master/std/ui.grace#L95)

```grace
pub fn py(self, px: f64) -> Style
```

Sets vertical (top & bottom) inner padding in pixels.

### `Style.pt` · [L97](https://github.com/egoist/grace/blob/master/std/ui.grace#L97)

```grace
pub fn pt(self, px: f64) -> Style
```

Sets top inner padding in pixels.

### `Style.pr` · [L99](https://github.com/egoist/grace/blob/master/std/ui.grace#L99)

```grace
pub fn pr(self, px: f64) -> Style
```

Sets right inner padding in pixels.

### `Style.pb` · [L101](https://github.com/egoist/grace/blob/master/std/ui.grace#L101)

```grace
pub fn pb(self, px: f64) -> Style
```

Sets bottom inner padding in pixels.

### `Style.pl` · [L103](https://github.com/egoist/grace/blob/master/std/ui.grace#L103)

```grace
pub fn pl(self, px: f64) -> Style
```

Sets left inner padding in pixels.

### `Style.m` · [L105](https://github.com/egoist/grace/blob/master/std/ui.grace#L105)

```grace
pub fn m(self, px: f64) -> Style
```

Sets uniform outer margin on all four sides in pixels.

### `Style.mx` · [L107](https://github.com/egoist/grace/blob/master/std/ui.grace#L107)

```grace
pub fn mx(self, px: f64) -> Style
```

Sets horizontal (left & right) outer margin in pixels.

### `Style.my` · [L109](https://github.com/egoist/grace/blob/master/std/ui.grace#L109)

```grace
pub fn my(self, px: f64) -> Style
```

Sets vertical (top & bottom) outer margin in pixels.

### `Style.mt` · [L111](https://github.com/egoist/grace/blob/master/std/ui.grace#L111)

```grace
pub fn mt(self, px: f64) -> Style
```

Sets top outer margin in pixels.

### `Style.mr` · [L113](https://github.com/egoist/grace/blob/master/std/ui.grace#L113)

```grace
pub fn mr(self, px: f64) -> Style
```

Sets right outer margin in pixels.

### `Style.mb` · [L115](https://github.com/egoist/grace/blob/master/std/ui.grace#L115)

```grace
pub fn mb(self, px: f64) -> Style
```

Sets bottom outer margin in pixels.

### `Style.ml` · [L117](https://github.com/egoist/grace/blob/master/std/ui.grace#L117)

```grace
pub fn ml(self, px: f64) -> Style
```

Sets left outer margin in pixels.

### `Style.ml_em` · [L119](https://github.com/egoist/grace/blob/master/std/ui.grace#L119)

```grace
pub fn ml_em(self, em: f64) -> Style
```

Sets left outer margin in `em` units (scales cleanly with `font_size` in CSS and native).

### `Style.px_clamp` · [L121](https://github.com/egoist/grace/blob/master/std/ui.grace#L121)

```grace
pub fn px_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid horizontal padding (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.pt_clamp` · [L123](https://github.com/egoist/grace/blob/master/std/ui.grace#L123)

```grace
pub fn pt_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid top padding (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.pb_clamp` · [L125](https://github.com/egoist/grace/blob/master/std/ui.grace#L125)

```grace
pub fn pb_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid bottom padding (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.gap_clamp` · [L127](https://github.com/egoist/grace/blob/master/std/ui.grace#L127)

```grace
pub fn gap_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid gap (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.sticky` · [L129](https://github.com/egoist/grace/blob/master/std/ui.grace#L129)

```grace
pub fn sticky(self, top_px: f64) -> Style
```

Makes this element sticky at `top_px` when scrolling on the web (no-op on desktop).

### `Style.gap` · [L134](https://github.com/egoist/grace/blob/master/std/ui.grace#L134)

```grace
pub fn gap(self, px: f64) -> Style
```

Sets spacing between children along both axes in pixels.

### `Style.gap_xy` · [L136](https://github.com/egoist/grace/blob/master/std/ui.grace#L136)

```grace
pub fn gap_xy(self, gx: f64, gy: f64) -> Style
```

Sets horizontal and vertical child spacing independently in pixels.

### `Style.flex` · [L138](https://github.com/egoist/grace/blob/master/std/ui.grace#L138)

```grace
pub fn flex(self, grow: f64) -> Style
```

Sets flex grow factor with `0` basis (`flex: grow 1 0px`).

### `Style.grow` · [L140](https://github.com/egoist/grace/blob/master/std/ui.grace#L140)

```grace
pub fn grow(self, v: f64) -> Style
```

Sets flex grow factor while keeping intrinsic basis.

### `Style.shrink` · [L142](https://github.com/egoist/grace/blob/master/std/ui.grace#L142)

```grace
pub fn shrink(self, v: f64) -> Style
```

Sets flex shrink factor (`0.0` prevents shrinking).

### `Style.row` · [L144](https://github.com/egoist/grace/blob/master/std/ui.grace#L144)

```grace
pub fn row(self) -> Style
```

Arranges children horizontally in a row.

### `Style.col` · [L146](https://github.com/egoist/grace/blob/master/std/ui.grace#L146)

```grace
pub fn col(self) -> Style
```

Arranges children vertically in a column.

### `Style.wrap` · [L148](https://github.com/egoist/grace/blob/master/std/ui.grace#L148)

```grace
pub fn wrap(self) -> Style
```

Enables multi-line flex wrapping.

### `Style.justify` · [L150](https://github.com/egoist/grace/blob/master/std/ui.grace#L150)

```grace
pub fn justify(self, mode: str) -> Style
```

Sets main-axis distribution (`"start"`, `"center"`, `"end"`, `"between"`, `"around"`, `"evenly"`).

### `Style.items` · [L152](https://github.com/egoist/grace/blob/master/std/ui.grace#L152)

```grace
pub fn items(self, mode: str) -> Style
```

Sets cross-axis alignment (`"stretch"`, `"start"`, `"center"`, `"end"`).

### `Style.align_self` · [L154](https://github.com/egoist/grace/blob/master/std/ui.grace#L154)

```grace
pub fn align_self(self, mode: str) -> Style
```

Overrides parent cross-axis alignment for this element (`"auto"`, `"stretch"`, `"start"`, `"center"`, `"end"`).

### `Style.center` · [L156](https://github.com/egoist/grace/blob/master/std/ui.grace#L156)

```grace
pub fn center(self) -> Style
```

Centers children on both main and cross axes.

### `Style.absolute` · [L158](https://github.com/egoist/grace/blob/master/std/ui.grace#L158)

```grace
pub fn absolute(self) -> Style
```

Positions this element absolutely relative to its parent bounds.

### `Style.relative` · [L160](https://github.com/egoist/grace/blob/master/std/ui.grace#L160)

```grace
pub fn relative(self) -> Style
```

Positions this element in normal flow (default).

### `Style.top` · [L162](https://github.com/egoist/grace/blob/master/std/ui.grace#L162)

```grace
pub fn top(self, px: f64) -> Style
```

Sets top offset in pixels for absolute positioning.

### `Style.right` · [L164](https://github.com/egoist/grace/blob/master/std/ui.grace#L164)

```grace
pub fn right(self, px: f64) -> Style
```

Sets right offset in pixels for absolute positioning.

### `Style.bottom` · [L166](https://github.com/egoist/grace/blob/master/std/ui.grace#L166)

```grace
pub fn bottom(self, px: f64) -> Style
```

Sets bottom offset in pixels for absolute positioning.

### `Style.left` · [L168](https://github.com/egoist/grace/blob/master/std/ui.grace#L168)

```grace
pub fn left(self, px: f64) -> Style
```

Sets left offset in pixels for absolute positioning.

### `Style.inset` · [L170](https://github.com/egoist/grace/blob/master/std/ui.grace#L170)

```grace
pub fn inset(self, px: f64) -> Style
```

Sets all four offsets (`top`, `right`, `bottom`, `left`) in pixels.

### `Style.z_index` · [L172](https://github.com/egoist/grace/blob/master/std/ui.grace#L172)

```grace
pub fn z_index(self, z: i64) -> Style
```

Sets stacking order (`z_index > 0` composites cleanly above native WebViews).

### `Style.hidden` · [L174](https://github.com/egoist/grace/blob/master/std/ui.grace#L174)

```grace
pub fn hidden(self, v: bool) -> Style
```

Hides or shows this element (`display: none` when `true`).

### `Style.overflow_hidden` · [L176](https://github.com/egoist/grace/blob/master/std/ui.grace#L176)

```grace
pub fn overflow_hidden(self) -> Style
```

Clips child content to this element's rounded bounds.

### `Style.overflow_scroll` · [L178](https://github.com/egoist/grace/blob/master/std/ui.grace#L178)

```grace
pub fn overflow_scroll(self) -> Style
```

Enables vertical scrolling with native overlay scrollbar.

### `Style.overflow_x_scroll` · [L180](https://github.com/egoist/grace/blob/master/std/ui.grace#L180)

```grace
pub fn overflow_x_scroll(self) -> Style
```

Enables horizontal scrolling for wide code blocks and tables on mobile viewports.

### `Style.cursor_pointer` · [L182](https://github.com/egoist/grace/blob/master/std/ui.grace#L182)

```grace
pub fn cursor_pointer(self) -> Style
```

Shows pointing-hand cursor on hover.

### `Style.pointer_none` · [L184](https://github.com/egoist/grace/blob/master/std/ui.grace#L184)

```grace
pub fn pointer_none(self) -> Style
```

Ignores pointer hit-testing on this element.

### `Style.bg` · [L189](https://github.com/egoist/grace/blob/master/std/ui.grace#L189)

```grace
pub fn bg(self, c: Color) -> Style
```

Sets solid background fill color.

### `Style.bg_gradient` · [L191](https://github.com/egoist/grace/blob/master/std/ui.grace#L191)

```grace
pub fn bg_gradient(self, angle_deg: f64, from: Color, to: Color) -> Style
```

Sets a linear gradient fill (`angle_deg` clockwise from top: `90` right, `135` bottom-right, `180` down).

### `Style.color` · [L193](https://github.com/egoist/grace/blob/master/std/ui.grace#L193)

```grace
pub fn color(self, c: Color) -> Style
```

Sets foreground text / accent color (inherited by descendant `Text` nodes).

### `Style.radius` · [L195](https://github.com/egoist/grace/blob/master/std/ui.grace#L195)

```grace
pub fn radius(self, px: f64) -> Style
```

Sets corner radius in logical pixels.

### `Style.radius_full` · [L197](https://github.com/egoist/grace/blob/master/std/ui.grace#L197)

```grace
pub fn radius_full(self) -> Style
```

Sets full pill / circular corner radius (`min(w, h) / 2`).

### `Style.border` · [L199](https://github.com/egoist/grace/blob/master/std/ui.grace#L199)

```grace
pub fn border(self, width: f64, c: Color) -> Style
```

Sets uniform border width and color on all four sides.

### `Style.border_t` · [L201](https://github.com/egoist/grace/blob/master/std/ui.grace#L201)

```grace
pub fn border_t(self, width: f64, c: Color) -> Style
```

Sets top border width and color.

### `Style.border_r` · [L203](https://github.com/egoist/grace/blob/master/std/ui.grace#L203)

```grace
pub fn border_r(self, width: f64, c: Color) -> Style
```

Sets right border width and color.

### `Style.border_b` · [L205](https://github.com/egoist/grace/blob/master/std/ui.grace#L205)

```grace
pub fn border_b(self, width: f64, c: Color) -> Style
```

Sets bottom border width and color.

### `Style.border_l` · [L207](https://github.com/egoist/grace/blob/master/std/ui.grace#L207)

```grace
pub fn border_l(self, width: f64, c: Color) -> Style
```

Sets left border width and color.

### `Style.border_color` · [L209](https://github.com/egoist/grace/blob/master/std/ui.grace#L209)

```grace
pub fn border_color(self, c: Color) -> Style
```

Updates border color without changing border widths.

### `Style.shadow` · [L211](https://github.com/egoist/grace/blob/master/std/ui.grace#L211)

```grace
pub fn shadow(self, x: f64, y: f64, blur: f64, c: Color) -> Style
```

Sets a custom outset drop shadow (`x`, `y`, `blur`, `color`).

### `Style.shadow_sm` · [L213](https://github.com/egoist/grace/blob/master/std/ui.grace#L213)

```grace
pub fn shadow_sm(self) -> Style
```

Applies a subtle small elevation drop shadow.

### `Style.shadow_md` · [L215](https://github.com/egoist/grace/blob/master/std/ui.grace#L215)

```grace
pub fn shadow_md(self) -> Style
```

Applies a medium card drop shadow.

### `Style.shadow_lg` · [L217](https://github.com/egoist/grace/blob/master/std/ui.grace#L217)

```grace
pub fn shadow_lg(self) -> Style
```

Applies a pronounced elevated drop shadow.

### `Style.shadow_none` · [L219](https://github.com/egoist/grace/blob/master/std/ui.grace#L219)

```grace
pub fn shadow_none(self) -> Style
```

Removes any drop shadow.

### `Style.font_size` · [L224](https://github.com/egoist/grace/blob/master/std/ui.grace#L224)

```grace
pub fn font_size(self, px: f64) -> Style
```

Sets font size in logical pixels.

### `Style.font_size_clamp` · [L226](https://github.com/egoist/grace/blob/master/std/ui.grace#L226)

```grace
pub fn font_size_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid font size (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.font_weight` · [L228](https://github.com/egoist/grace/blob/master/std/ui.grace#L228)

```grace
pub fn font_weight(self, w: i64) -> Style
```

Sets numeric font weight (`100..900`, e.g. `400`, `500`, `600`, `700`, `800`, `900`).

### `Style.black` · [L230](https://github.com/egoist/grace/blob/master/std/ui.grace#L230)

```grace
pub fn black(self) -> Style
```

Shorthand for `font_weight(900)`.

### `Style.extrabold` · [L232](https://github.com/egoist/grace/blob/master/std/ui.grace#L232)

```grace
pub fn extrabold(self) -> Style
```

Shorthand for `font_weight(800)`.

### `Style.bold` · [L234](https://github.com/egoist/grace/blob/master/std/ui.grace#L234)

```grace
pub fn bold(self) -> Style
```

Shorthand for `font_weight(700)`.

### `Style.semibold` · [L236](https://github.com/egoist/grace/blob/master/std/ui.grace#L236)

```grace
pub fn semibold(self) -> Style
```

Shorthand for `font_weight(600)`.

### `Style.medium` · [L238](https://github.com/egoist/grace/blob/master/std/ui.grace#L238)

```grace
pub fn medium(self) -> Style
```

Shorthand for `font_weight(500)`.

### `Style.letter_spacing` · [L240](https://github.com/egoist/grace/blob/master/std/ui.grace#L240)

```grace
pub fn letter_spacing(self, em: f64) -> Style
```

Sets letter spacing in `em` units (e.g. `-0.05` for tight display tracking, `0.08` for kickers).

### `Style.line_height` · [L242](https://github.com/egoist/grace/blob/master/std/ui.grace#L242)

```grace
pub fn line_height(self, mul: f64) -> Style
```

Sets line height multiplier (e.g. `0.85` for monumental display type, `1.65` for body copy).

### `Style.mono` · [L244](https://github.com/egoist/grace/blob/master/std/ui.grace#L244)

```grace
pub fn mono(self) -> Style
```

Selects the platform monospace font family.

### `Style.sans` · [L246](https://github.com/egoist/grace/blob/master/std/ui.grace#L246)

```grace
pub fn sans(self) -> Style
```

Selects the platform sans-serif UI font family.

### `Style.text_align` · [L248](https://github.com/egoist/grace/blob/master/std/ui.grace#L248)

```grace
pub fn text_align(self, align: str) -> Style
```

Sets horizontal text alignment (`"left"`, `"center"`, `"right"`).

### `Style.truncate` · [L250](https://github.com/egoist/grace/blob/master/std/ui.grace#L250)

```grace
pub fn truncate(self) -> Style
```

Truncates single-line text with an ellipsis when exceeding width.

### `Style.opacity` · [L255](https://github.com/egoist/grace/blob/master/std/ui.grace#L255)

```grace
pub fn opacity(self, a: f64) -> Style
```

Sets layer opacity (`0.0..1.0`).

### `Style.scale` · [L257](https://github.com/egoist/grace/blob/master/std/ui.grace#L257)

```grace
pub fn scale(self, v: f64) -> Style
```

Sets uniform scale transform around element center.

### `Style.translate` · [L259](https://github.com/egoist/grace/blob/master/std/ui.grace#L259)

```grace
pub fn translate(self, x: f64, y: f64) -> Style
```

Sets 2D translation offset in pixels.

### `Style.rotate` · [L261](https://github.com/egoist/grace/blob/master/std/ui.grace#L261)

```grace
pub fn rotate(self, deg: f64) -> Style
```

Sets clockwise rotation around element center in degrees.

### `Style.transition` · [L263](https://github.com/egoist/grace/blob/master/std/ui.grace#L263)

```grace
pub fn transition(self, ms: f64) -> Style
```

Enables cubic ease-out property transitions with duration `ms`.

### `Style.spring` · [L265](https://github.com/egoist/grace/blob/master/std/ui.grace#L265)

```grace
pub fn spring(self, stiffness: f64, damping: f64) -> Style
```

Enables spring-physics property transitions with `stiffness` and `damping`.

### `Style.hover` · [L270](https://github.com/egoist/grace/blob/master/std/ui.grace#L270)

```grace
pub fn hover(self, st: Style) -> Style
```

Applies `st` when the pointer hovers over this element.

### `Style.active` · [L272](https://github.com/egoist/grace/blob/master/std/ui.grace#L272)

```grace
pub fn active(self, st: Style) -> Style
```

Applies `st` while this element is actively pressed.

### `Style.focus` · [L274](https://github.com/egoist/grace/blob/master/std/ui.grace#L274)

```grace
pub fn focus(self, st: Style) -> Style
```

Applies `st` while this element holds keyboard focus.

### `Style.dark` · [L276](https://github.com/egoist/grace/blob/master/std/ui.grace#L276)

```grace
pub fn dark(self, st: Style) -> Style
```

Applies `st` when dark mode is active.

### `Style.light` · [L278](https://github.com/egoist/grace/blob/master/std/ui.grace#L278)

```grace
pub fn light(self, st: Style) -> Style
```

Applies `st` when light mode is active.

### `App.new` · [L286](https://github.com/egoist/grace/blob/master/std/ui.grace#L286)

```grace
pub fn new(name: str) -> App
```

Creates a new native UI application instance.

### `App.window` · [L288](https://github.com/egoist/grace/blob/master/std/ui.grace#L288)

```grace
pub fn window(mut self, title: str, width: i64, height: i64) -> Window
```

Creates and registers a native window owned by this application.

### `App.set_theme` · [L290](https://github.com/egoist/grace/blob/master/std/ui.grace#L290)

```grace
pub fn set_theme(mut self, mode: str)
```

Sets application color theme (`"system"`, `"dark"`, or `"light"`).

### `App.is_dark` · [L292](https://github.com/egoist/grace/blob/master/std/ui.grace#L292)

```grace
pub fn is_dark(self) -> bool
```

Returns `true` if dark mode is currently active (live OS appearance when `"system"`).

### `App.clipboard_get` · [L294](https://github.com/egoist/grace/blob/master/std/ui.grace#L294)

```grace
pub fn clipboard_get(self) -> str
```

Reads UTF-8 text from the OS clipboard (`GdkClipboard` / `NSPasteboard`).

### `App.clipboard_set` · [L296](https://github.com/egoist/grace/blob/master/std/ui.grace#L296)

```grace
pub fn clipboard_set(mut self, text: str)
```

Writes UTF-8 text to the OS clipboard.

### `App.open_url` · [L298](https://github.com/egoist/grace/blob/master/std/ui.grace#L298)

```grace
pub fn open_url(self, url: str) -> bool
```

Opens `url` in the system's default web browser.

### `App.backend` · [L300](https://github.com/egoist/grace/blob/master/std/ui.grace#L300)

```grace
pub fn backend(self) -> str
```

Returns the active platform backend (`"gtk4"`, `"appkit"`, `"web"`, `"ssr"`, or `"headless"`).

### `App.is_ssr` · [L302](https://github.com/egoist/grace/blob/master/std/ui.grace#L302)

```grace
pub fn is_ssr(self) -> bool
```

Returns `true` when running in Server-Side Rendering / Static Site Generation mode.

### `App.is_webview_available` · [L304](https://github.com/egoist/grace/blob/master/std/ui.grace#L304)

```grace
pub fn is_webview_available(self) -> bool
```

Returns `true` if the native WebView engine (`WebKitGTK 6.0` / `WKWebView` / browser `<iframe>`) is available.

### `App.on_interval` · [L306](https://github.com/egoist/grace/blob/master/std/ui.grace#L306)

```grace
pub fn on_interval(mut self, ms: i64, cb: fn()) -> i64
```

Schedules a repeating main-thread timer firing every `ms` milliseconds. Returns timer ID.

### `App.after` · [L308](https://github.com/egoist/grace/blob/master/std/ui.grace#L308)

```grace
pub fn after(mut self, ms: i64, cb: fn()) -> i64
```

Schedules a one-shot main-thread timer firing after `ms` milliseconds. Returns timer ID.

### `App.cancel_timer` · [L310](https://github.com/egoist/grace/blob/master/std/ui.grace#L310)

```grace
pub fn cancel_timer(mut self, id: i64)
```

Cancels an active timer by ID.

### `App.run` · [L313](https://github.com/egoist/grace/blob/master/std/ui.grace#L313)

```grace
pub fn run(mut self) -> i64
```

Runs the native OS GUI event loop until all windows close or `quit()` is called.
In SSR/SSG mode (`GRACE_SSR_OUT`), prerenders all registered routes to static HTML and exits.

### `App.run_frames` · [L315](https://github.com/egoist/grace/blob/master/std/ui.grace#L315)

```grace
pub fn run_frames(mut self, frames: i64, dt_ms: i64) -> i64
```

Runs `frames` deterministic headless frames of `dt_ms` milliseconds each (ideal for tests).

### `App.prerender` · [L319](https://github.com/egoist/grace/blob/master/std/ui.grace#L319)

```grace
pub fn prerender(mut self, out_dir: str, js_url: str, wasm_url: str) -> i64
```

Prerenders all routes registered on the active `Router` (or `"/"`) into static HTML files in `out_dir`.
When `js_url` and `wasm_url` are non-empty, appends progressive WASM hydration scripts.
Returns the number of HTML pages written, or `-1` on error.

### `App.set_api_base` · [L321](https://github.com/egoist/grace/blob/master/std/ui.grace#L321)

```grace
pub fn set_api_base(mut self, base_url: str)
```

Sets an optional base URL (e.g. `"http://127.0.0.1:3000"`) prepended to relative `fetch` / `.rpc()` URLs.

### `App.fetch` · [L324](https://github.com/egoist/grace/blob/master/std/ui.grace#L324)

```grace
pub fn fetch(mut self, method: str, url: str, body: str, content_type: str, cb: fn(i64, str))
```

Performs a non-blocking HTTP request (`method`, `url`, `body`, `content_type`) across Web (`window.fetch`),
Desktop (background HTTP thread), and Headless tests, invoking `cb(status, response_body)` on the UI thread.

### `App.fetch_get` · [L326](https://github.com/egoist/grace/blob/master/std/ui.grace#L326)

```grace
pub fn fetch_get(mut self, url: str, cb: fn(i64, str))
```

Convenience non-blocking HTTP GET invoking `cb(status, response_body)` on completion.

### `App.fetch_post` · [L328](https://github.com/egoist/grace/blob/master/std/ui.grace#L328)

```grace
pub fn fetch_post(mut self, url: str, body: str, cb: fn(i64, str))
```

Convenience non-blocking HTTP POST (`application/json`) invoking `cb(status, response_body)` on completion.

### `App.set_ssr_data` · [L330](https://github.com/egoist/grace/blob/master/std/ui.grace#L330)

```grace
pub fn set_ssr_data(mut self, key: str, val: str)
```

Stores a key/value payload embedded into SSR HTML (`<script id="__grace-state">`) for zero-flash WASM hydration.

### `App.get_ssr_data` · [L332](https://github.com/egoist/grace/blob/master/std/ui.grace#L332)

```grace
pub fn get_ssr_data(self, key: str) -> str
```

Reads hydrated SSR state for `key` (returns `""` if absent). Works identically during SSR and after browser hydration.

### `App.has_ssr_data` · [L334](https://github.com/egoist/grace/blob/master/std/ui.grace#L334)

```grace
pub fn has_ssr_data(self, key: str) -> bool
```

Returns `true` if hydrated SSR state contains `key`.

### `App.clear_ssr_data` · [L336](https://github.com/egoist/grace/blob/master/std/ui.grace#L336)

```grace
pub fn clear_ssr_data(mut self)
```

Clears all per-request SSR state entries.

### `App.on_ssr` · [L338](https://github.com/egoist/grace/blob/master/std/ui.grace#L338)

```grace
pub fn on_ssr(mut self, cb: fn(str))
```

Registers a per-request SSR loader hook invoked with the incoming URL before rendering each live SSR response.

### `App.serve` · [L341](https://github.com/egoist/grace/blob/master/std/ui.grace#L341)

```grace
pub fn serve(mut self, port: i64, static_dir: str) -> i64
```

Starts a live full-stack HTTP server on `port` serving static assets from `static_dir`,
dispatching `POST /_rpc/<fn>` for all `@server` functions, and live-SSR rendering every route.

### `App.start_server_bg` · [L343](https://github.com/egoist/grace/blob/master/std/ui.grace#L343)

```grace
pub fn start_server_bg(mut self, port: i64, static_dir: str) -> i64
```

Starts the live full-stack SSR + RPC server on a background thread (pass `0` for an ephemeral port). Returns bound port.

### `App.stop_server` · [L345](https://github.com/egoist/grace/blob/master/std/ui.grace#L345)

```grace
pub fn stop_server(mut self)
```

Stops a background full-stack server started with `start_server_bg`.

### `App.quit` · [L347](https://github.com/egoist/grace/blob/master/std/ui.grace#L347)

```grace
pub fn quit(mut self)
```

Exits the application event loop cleanly.

### `Window.set_title` · [L355](https://github.com/egoist/grace/blob/master/std/ui.grace#L355)

```grace
pub fn set_title(mut self, title: str)
```

Updates the window title bar text (and browser `document.title` / SSR `<title>`).

### `Window.set_description` · [L357](https://github.com/egoist/grace/blob/master/std/ui.grace#L357)

```grace
pub fn set_description(mut self, desc: str)
```

Sets the HTML `<meta name="description">` emitted during SSR/SSG and synced in the browser.

### `Window.set_status` · [L359](https://github.com/egoist/grace/blob/master/std/ui.grace#L359)

```grace
pub fn set_status(mut self, code: i64)
```

Sets the HTTP response status code (default `200`) used when rendering this window in live SSR server mode (e.g. `404`).

### `Window.set_router` · [L361](https://github.com/egoist/grace/blob/master/std/ui.grace#L361)

```grace
pub fn set_router(mut self, router: Router)
```

Associates a `Router` explicitly with this window for `<Link>` navigation and SSR prerendering.

### `Window.mount_router` · [L363](https://github.com/egoist/grace/blob/master/std/ui.grace#L363)

```grace
pub fn mount_router(mut self, router: Router)
```

Mounts a declarative `Router` on this window (sets the router and binds `win.render` to `router.render_view()`).

### `Window.set_size` · [L365](https://github.com/egoist/grace/blob/master/std/ui.grace#L365)

```grace
pub fn set_size(mut self, width: i64, height: i64)
```

Resizes the window client area to `width x height` logical pixels.

### `Window.min_size` · [L367](https://github.com/egoist/grace/blob/master/std/ui.grace#L367)

```grace
pub fn min_size(mut self, width: i64, height: i64)
```

Sets minimum logical window dimensions.

### `Window.max_size` · [L369](https://github.com/egoist/grace/blob/master/std/ui.grace#L369)

```grace
pub fn max_size(mut self, width: i64, height: i64)
```

Sets maximum logical window dimensions.

### `Window.set_resizable` · [L371](https://github.com/egoist/grace/blob/master/std/ui.grace#L371)

```grace
pub fn set_resizable(mut self, resizable: bool)
```

Enables or disables user window resizing.

### `Window.set_decorated` · [L373](https://github.com/egoist/grace/blob/master/std/ui.grace#L373)

```grace
pub fn set_decorated(mut self, decorated: bool)
```

Enables or disables OS window decorations.

### `Window.set_titlebar_style` · [L375](https://github.com/egoist/grace/blob/master/std/ui.grace#L375)

```grace
pub fn set_titlebar_style(mut self, style: str)
```

Sets titlebar style (`"default"`, `"unified"`, or `"hidden"`).

### `Window.width` · [L377](https://github.com/egoist/grace/blob/master/std/ui.grace#L377)

```grace
pub fn width(self) -> i64
```

Returns current logical window width.

### `Window.height` · [L379](https://github.com/egoist/grace/blob/master/std/ui.grace#L379)

```grace
pub fn height(self) -> i64
```

Returns current logical window height.

### `Window.scale` · [L381](https://github.com/egoist/grace/blob/master/std/ui.grace#L381)

```grace
pub fn scale(self) -> f64
```

Returns display HiDPI backing scale factor (e.g. `1.0`, `1.5`, `2.0`).

### `Window.is_dark` · [L383](https://github.com/egoist/grace/blob/master/std/ui.grace#L383)

```grace
pub fn is_dark(self) -> bool
```

Returns `true` if dark mode is active for this window.

### `Window.set_theme` · [L385](https://github.com/egoist/grace/blob/master/std/ui.grace#L385)

```grace
pub fn set_theme(mut self, mode: str)
```

Overrides this window's color theme (`"system"`, `"dark"`, or `"light"`).

### `Window.render` · [L388](https://github.com/egoist/grace/blob/master/std/ui.grace#L388)

```grace
pub fn render(mut self, builder: fn() -> UiNode)
```

Binds the reactive root view builder (`|| { ui { ... } }`).
Every `Signal` / `StrSignal` read inside `builder` automatically triggers batched updates.

### `Window.invalidate` · [L390](https://github.com/egoist/grace/blob/master/std/ui.grace#L390)

```grace
pub fn invalidate(mut self)
```

Manually marks the window dirty for re-render and repaint on the next frame.

### `Window.set_focus` · [L392](https://github.com/egoist/grace/blob/master/std/ui.grace#L392)

```grace
pub fn set_focus(mut self, id: str)
```

Moves keyboard focus to the element with matching `#id`.

### `Window.scroll_to` · [L394](https://github.com/egoist/grace/blob/master/std/ui.grace#L394)

```grace
pub fn scroll_to(mut self, id: str, x: f64, y: f64)
```

Programmatically scrolls the `ScrollView` with matching `#id` to `(x, y)`.

### `Window.webview_load_url` · [L396](https://github.com/egoist/grace/blob/master/std/ui.grace#L396)

```grace
pub fn webview_load_url(mut self, id: str, url: str)
```

Navigates the embedded `<WebView#id>` to `url`.

### `Window.webview_load_html` · [L398](https://github.com/egoist/grace/blob/master/std/ui.grace#L398)

```grace
pub fn webview_load_html(mut self, id: str, html: str, base_url: str)
```

Loads inline HTML string into the embedded `<WebView#id>` with `base_url`.

### `Window.webview_eval_js` · [L400](https://github.com/egoist/grace/blob/master/std/ui.grace#L400)

```grace
pub fn webview_eval_js(mut self, id: str, js: str)
```

Evaluates JavaScript inside the embedded `<WebView#id>`.

### `Window.webview_go_back` · [L402](https://github.com/egoist/grace/blob/master/std/ui.grace#L402)

```grace
pub fn webview_go_back(mut self, id: str)
```

Navigates the embedded `<WebView#id>` back in history.

### `Window.webview_go_forward` · [L404](https://github.com/egoist/grace/blob/master/std/ui.grace#L404)

```grace
pub fn webview_go_forward(mut self, id: str)
```

Navigates the embedded `<WebView#id>` forward in history.

### `Window.webview_reload` · [L406](https://github.com/egoist/grace/blob/master/std/ui.grace#L406)

```grace
pub fn webview_reload(mut self, id: str)
```

Reloads the embedded `<WebView#id>`.

### `Window.open_file_dialog` · [L408](https://github.com/egoist/grace/blob/master/std/ui.grace#L408)

```grace
pub fn open_file_dialog(mut self, title: str, filters: str) -> str
```

Opens a native OS file-open dialog (`GtkFileDialog` / `NSOpenPanel`) and returns selected path or `""`.

### `Window.save_file_dialog` · [L410](https://github.com/egoist/grace/blob/master/std/ui.grace#L410)

```grace
pub fn save_file_dialog(mut self, title: str, default_name: str) -> str
```

Opens a native OS file-save dialog and returns selected path or `""`.

### `Window.on_key` · [L412](https://github.com/egoist/grace/blob/master/std/ui.grace#L412)

```grace
pub fn on_key(mut self, cb: fn(UiEvent))
```

Registers a window-wide keyboard event handler.

### `Window.on_close` · [L414](https://github.com/egoist/grace/blob/master/std/ui.grace#L414)

```grace
pub fn on_close(mut self, cb: fn())
```

Registers a callback invoked when the window is closed.

### `Window.screenshot` · [L416](https://github.com/egoist/grace/blob/master/std/ui.grace#L416)

```grace
pub fn screenshot(mut self, path: str) -> bool
```

Captures the rendered window to a PNG file at `path`. Returns `true` on success.

### `Window.close` · [L418](https://github.com/egoist/grace/blob/master/std/ui.grace#L418)

```grace
pub fn close(mut self)
```

Closes this window.

### `Window.mount_headless` · [L423](https://github.com/egoist/grace/blob/master/std/ui.grace#L423)

```grace
pub fn mount_headless(mut self)
```

Mounts the reactive view tree and runs initial Flexbox/Grid layout without opening an OS window.

### `Window.step` · [L425](https://github.com/egoist/grace/blob/master/std/ui.grace#L425)

```grace
pub fn step(mut self, dt_ms: i64)
```

Flushes dirty signals, reconciles the retained tree, advances animations by `dt_ms`, and re-layouts.

### `Window.click_id` · [L427](https://github.com/egoist/grace/blob/master/std/ui.grace#L427)

```grace
pub fn click_id(mut self, id: str) -> bool
```

Simulates a pointer click at the center of element `#id`. Returns `true` if found and dispatched.

### `Window.click_at` · [L429](https://github.com/egoist/grace/blob/master/std/ui.grace#L429)

```grace
pub fn click_at(mut self, x: f64, y: f64) -> bool
```

Hit-tests and dispatches a pointer click at logical coordinates `(x, y)`.

### `Window.hover_at` · [L431](https://github.com/egoist/grace/blob/master/std/ui.grace#L431)

```grace
pub fn hover_at(mut self, x: f64, y: f64)
```

Dispatches a pointer move / hover enter & leave transition at `(x, y)`.

### `Window.scroll_at` · [L433](https://github.com/egoist/grace/blob/master/std/ui.grace#L433)

```grace
pub fn scroll_at(mut self, x: f64, y: f64, dx: f64, dy: f64)
```

Dispatches a mouse wheel / trackpad scroll delta `(dx, dy)` at `(x, y)`.

### `Window.type_into` · [L435](https://github.com/egoist/grace/blob/master/std/ui.grace#L435)

```grace
pub fn type_into(mut self, id: str, text: str) -> bool
```

Updates the text value of input `#id` and triggers its `on_change` / `on_input` callback.

### `Window.submit_id` · [L437](https://github.com/egoist/grace/blob/master/std/ui.grace#L437)

```grace
pub fn submit_id(mut self, id: str) -> bool
```

Triggers the `on_submit` callback on input `#id`.

### `Window.send_webview_msg` · [L439](https://github.com/egoist/grace/blob/master/std/ui.grace#L439)

```grace
pub fn send_webview_msg(mut self, id: str, msg: str) -> bool
```

Simulates a JS `window.grace.postMessage(msg)` callback from `<WebView#id>`.

### `Window.press_key` · [L441](https://github.com/egoist/grace/blob/master/std/ui.grace#L441)

```grace
pub fn press_key(mut self, key: str, mods: i64)
```

Dispatches a key press event (`key`, modifier bitmask `mods`).

### `Window.box_x` · [L443](https://github.com/egoist/grace/blob/master/std/ui.grace#L443)

```grace
pub fn box_x(self, id: str) -> f64
```

Returns computed layout `x` coordinate of element `#id`.

### `Window.box_y` · [L445](https://github.com/egoist/grace/blob/master/std/ui.grace#L445)

```grace
pub fn box_y(self, id: str) -> f64
```

Returns computed layout `y` coordinate of element `#id`.

### `Window.box_w` · [L447](https://github.com/egoist/grace/blob/master/std/ui.grace#L447)

```grace
pub fn box_w(self, id: str) -> f64
```

Returns computed layout width of element `#id`.

### `Window.box_h` · [L449](https://github.com/egoist/grace/blob/master/std/ui.grace#L449)

```grace
pub fn box_h(self, id: str) -> f64
```

Returns computed layout height of element `#id`.

### `Window.node_text` · [L451](https://github.com/egoist/grace/blob/master/std/ui.grace#L451)

```grace
pub fn node_text(self, id: str) -> str
```

Returns current rendered text content of element `#id`.

### `Window.node_prop` · [L453](https://github.com/egoist/grace/blob/master/std/ui.grace#L453)

```grace
pub fn node_prop(self, id: str, key: str) -> str
```

Returns property `key` of retained element `#id`.

### `Window.node_count` · [L455](https://github.com/egoist/grace/blob/master/std/ui.grace#L455)

```grace
pub fn node_count(self) -> i64
```

Returns total number of retained nodes currently mounted in this window.

### `Window.render_count` · [L457](https://github.com/egoist/grace/blob/master/std/ui.grace#L457)

```grace
pub fn render_count(self) -> i64
```

Returns total number of reactive render passes executed so far.

### `Window.active_animations` · [L459](https://github.com/egoist/grace/blob/master/std/ui.grace#L459)

```grace
pub fn active_animations(self) -> i64
```

Returns number of active in-flight property/spring animations.

### `Window.layout_json` · [L461](https://github.com/egoist/grace/blob/master/std/ui.grace#L461)

```grace
pub fn layout_json(self) -> str
```

Serializes the full laid-out retained tree (geometry, styles, text, animations) as JSON.

### `Window.render_ssr` · [L467](https://github.com/egoist/grace/blob/master/std/ui.grace#L467)

```grace
pub fn render_ssr(mut self) -> str
```

Renders the window's current reactive `ui { ... }` tree into a styled, responsive HTML5 fragment
(including deduplicated hover/focus CSS, real `<a href>` links, inline SVG canvases, and Shadow DOM WebViews).

### `Window.render_ssr_document` · [L470](https://github.com/egoist/grace/blob/master/std/ui.grace#L470)

```grace
pub fn render_ssr_document(mut self, js_url: str, wasm_url: str) -> str
```

Renders a complete standalone HTML5 document for the window's current route/state.
Pass non-empty `js_url` & `wasm_url` (e.g. `"/grace_web.js"`, `"/app.wasm"`) to enable progressive WASM hydration.

### `Route.layout` · [L480](https://github.com/egoist/grace/blob/master/std/ui.grace#L480)

```grace
pub fn layout(path: str) -> Route
```

Creates a layout route wrapping matched child routes rendered via `Outlet` or `@ctx.outlet()`.

### `Route.index` · [L482](https://github.com/egoist/grace/blob/master/std/ui.grace#L482)

```grace
pub fn index() -> Route
```

Creates an index route matching its parent layout's exact path.

### `Route.screen` · [L484](https://github.com/egoist/grace/blob/master/std/ui.grace#L484)

```grace
pub fn screen(path: str) -> Route
```

Creates a screen/page route (`"/docs/:slug"`, `"/posts/:id"`, `"/files/*rest"`).

### `Route.page` · [L486](https://github.com/egoist/grace/blob/master/std/ui.grace#L486)

```grace
pub fn page(path: str) -> Route
```

Alias for `Route.screen(path)`.

### `Route.tabs` · [L488](https://github.com/egoist/grace/blob/master/std/ui.grace#L488)

```grace
pub fn tabs(path: str) -> Route
```

Creates a multi-stack Tab Navigator container (each tab owns an independent stack & scroll state).

### `Route.stack` · [L490](https://github.com/egoist/grace/blob/master/std/ui.grace#L490)

```grace
pub fn stack(path: str) -> Route
```

Creates an explicit Stack Navigator container (keeps pushed screen entries alive for native push/pop/swipe-back).

### `Route.child` · [L493](https://github.com/egoist/grace/blob/master/std/ui.grace#L493)

```grace
pub fn child(self, child: Route) -> Route
```

Appends a child route to this layout, stack, or parent screen.

### `Route.tab` · [L495](https://github.com/egoist/grace/blob/master/std/ui.grace#L495)

```grace
pub fn tab(self, id: str, label: str, icon: str, child: Route) -> Route
```

Registers a named tab with its own independent navigation stack under a `Route.tabs(...)` node.

### `Route.id` · [L497](https://github.com/egoist/grace/blob/master/std/ui.grace#L497)

```grace
pub fn id(self, id: str) -> Route
```

Assigns an explicit stable route identifier.

### `Route.title` · [L499](https://github.com/egoist/grace/blob/master/std/ui.grace#L499)

```grace
pub fn title(self, title: str) -> Route
```

Sets the static title for this route (`<title>`, window title, or native navigation bar title).

### `Route.title_fn` · [L501](https://github.com/egoist/grace/blob/master/std/ui.grace#L501)

```grace
pub fn title_fn(self, cb: fn(RouteCtx) -> str) -> Route
```

Computes the title dynamically from the matched `RouteCtx` (params & loader data).

### `Route.description` · [L503](https://github.com/egoist/grace/blob/master/std/ui.grace#L503)

```grace
pub fn description(self, desc: str) -> Route
```

Sets the static HTML `<meta name="description">` for this route.

### `Route.description_fn` · [L505](https://github.com/egoist/grace/blob/master/std/ui.grace#L505)

```grace
pub fn description_fn(self, cb: fn(RouteCtx) -> str) -> Route
```

Computes the `<meta name="description">` dynamically from the matched `RouteCtx`.

### `Route.status` · [L507](https://github.com/egoist/grace/blob/master/std/ui.grace#L507)

```grace
pub fn status(self, code: i64) -> Route
```

Sets the default HTTP status code for live SSR rendering of this route (default `200`).

### `Route.presentation` · [L509](https://github.com/egoist/grace/blob/master/std/ui.grace#L509)

```grace
pub fn presentation(self, mode: str) -> Route
```

Sets native/web presentation mode: `"push"` (default), `"replace"`, `"modal"`, or `"sheet"`.

### `Route.view` · [L511](https://github.com/egoist/grace/blob/master/std/ui.grace#L511)

```grace
pub fn view(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the declarative UI view rendered when this route matches.

### `Route.pending` · [L513](https://github.com/egoist/grace/blob/master/std/ui.grace#L513)

```grace
pub fn pending(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the pending/skeleton view rendered while an uncached async `loader` is in flight.

### `Route.error_view` · [L515](https://github.com/egoist/grace/blob/master/std/ui.grace#L515)

```grace
pub fn error_view(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the error boundary view rendered if `ctx.set_error(...)` is called (inherited by children).

### `Route.not_found` · [L517](https://github.com/egoist/grace/blob/master/std/ui.grace#L517)

```grace
pub fn not_found(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the 404 Not Found view rendered when no child route matches (inherited by children; sets HTTP 404).

### `Route.before_load` · [L519](https://github.com/egoist/grace/blob/master/std/ui.grace#L519)

```grace
pub fn before_load(self, cb: fn(RouteCtx)) -> Route
```

Registers a route guard executed top-down before loaders; may call `ctx.redirect(...)` or `ctx.set_error(...)`.

### `Route.loader` · [L522](https://github.com/egoist/grace/blob/master/std/ui.grace#L522)

```grace
pub fn loader(self, cb: fn(RouteCtx)) -> Route
```

Registers a per-route data loader (runs synchronously on SSR with automatic `#__grace-state` hydration,
and with SWR caching & `<Link>` hover preloading on client navigation).

### `Route.stale_ms` · [L524](https://github.com/egoist/grace/blob/master/std/ui.grace#L524)

```grace
pub fn stale_ms(self, ms: i64) -> Route
```

Sets the SWR loader cache freshness window in milliseconds (default `30000`; `0` always revalidates).

### `Route.prerender_param` · [L526](https://github.com/egoist/grace/blob/master/std/ui.grace#L526)

```grace
pub fn prerender_param(self, val: str) -> Route
```

Registers a concrete `:param` value for automatic SSG static prerendering of this dynamic route.

### `Route.prerender_path` · [L528](https://github.com/egoist/grace/blob/master/std/ui.grace#L528)

```grace
pub fn prerender_path(self, full_path: str) -> Route
```

Registers an explicit full URL path for automatic SSG static prerendering.

### `RouteCtx.path` · [L536](https://github.com/egoist/grace/blob/master/std/ui.grace#L536)

```grace
pub fn path(self) -> str
```

Returns the full matched normalized path (e.g. `"/docs/tour"`).

### `RouteCtx.full_path` · [L538](https://github.com/egoist/grace/blob/master/std/ui.grace#L538)

```grace
pub fn full_path(self) -> str
```

Returns the full URL including query string and hash.

### `RouteCtx.param` · [L540](https://github.com/egoist/grace/blob/master/std/ui.grace#L540)

```grace
pub fn param(self, name: str) -> str
```

Returns the URL-decoded dynamic `:param` or `*wildcard` matched along this route branch.

### `RouteCtx.param_i64` · [L542](https://github.com/egoist/grace/blob/master/std/ui.grace#L542)

```grace
pub fn param_i64(self, name: str, default_val: i64) -> i64
```

Parses matched `:param` as an `i64` (returning `default_val` if missing or invalid).

### `RouteCtx.param_f64` · [L544](https://github.com/egoist/grace/blob/master/std/ui.grace#L544)

```grace
pub fn param_f64(self, name: str, default_val: f64) -> f64
```

Parses matched `:param` as an `f64` (returning `default_val` if missing or invalid).

### `RouteCtx.param_bool` · [L546](https://github.com/egoist/grace/blob/master/std/ui.grace#L546)

```grace
pub fn param_bool(self, name: str, default_val: bool) -> bool
```

Parses matched `:param` as a `bool` (`"true"`/`"1"`/`"yes"`, else `default_val`).

### `RouteCtx.search` · [L548](https://github.com/egoist/grace/blob/master/std/ui.grace#L548)

```grace
pub fn search(self, key: str) -> str
```

Returns URL-decoded query/search parameter `key` (or `""`).

### `RouteCtx.search_or` · [L550](https://github.com/egoist/grace/blob/master/std/ui.grace#L550)

```grace
pub fn search_or(self, key: str, default_val: str) -> str
```

Returns URL-decoded query/search parameter `key` or `default_val` if absent/empty.

### `RouteCtx.search_i64` · [L552](https://github.com/egoist/grace/blob/master/std/ui.grace#L552)

```grace
pub fn search_i64(self, key: str, default_val: i64) -> i64
```

Parses query/search parameter `key` as an `i64` (or `default_val`).

### `RouteCtx.search_bool` · [L554](https://github.com/egoist/grace/blob/master/std/ui.grace#L554)

```grace
pub fn search_bool(self, key: str, default_val: bool) -> bool
```

Parses query/search parameter `key` as a `bool` (or `default_val`).

### `RouteCtx.hash` · [L556](https://github.com/egoist/grace/blob/master/std/ui.grace#L556)

```grace
pub fn hash(self) -> str
```

Returns the URL fragment without leading `#`.

### `RouteCtx.data` · [L558](https://github.com/egoist/grace/blob/master/std/ui.grace#L558)

```grace
pub fn data(self) -> str
```

Returns this route's cached or SSR-hydrated loader payload string (subscribes render pass).

### `RouteCtx.is_pending` · [L560](https://github.com/egoist/grace/blob/master/std/ui.grace#L560)

```grace
pub fn is_pending(self) -> bool
```

Returns `true` while this route's async loader is currently in flight.

### `RouteCtx.error` · [L562](https://github.com/egoist/grace/blob/master/std/ui.grace#L562)

```grace
pub fn error(self) -> str
```

Returns the error message if this route's guard or loader failed (or `""`).

### `RouteCtx.is_ssr` · [L564](https://github.com/egoist/grace/blob/master/std/ui.grace#L564)

```grace
pub fn is_ssr(self) -> bool
```

Returns `true` when executing during Server-Side Rendering / SSG.

### `RouteCtx.outlet` · [L566](https://github.com/egoist/grace/blob/master/std/ui.grace#L566)

```grace
pub fn outlet(self) -> UiNode
```

Renders the matched child route inside a layout (equivalent to placing `Outlet` inside `ui { ... }`).

### `RouteCtx.router` · [L568](https://github.com/egoist/grace/blob/master/std/ui.grace#L568)

```grace
pub fn router(self) -> Router
```

Returns the owning `Router`.

### `RouteCtx.set_data` · [L570](https://github.com/egoist/grace/blob/master/std/ui.grace#L570)

```grace
pub fn set_data(mut self, val: str)
```

Resolves this route's loader with `val` (populates SWR cache, embeds into `#__grace-state` during SSR, and re-renders).

### `RouteCtx.set_error` · [L572](https://github.com/egoist/grace/blob/master/std/ui.grace#L572)

```grace
pub fn set_error(mut self, err: str)
```

Marks this route as failed with `err`, activating the nearest `error_view` boundary.

### `RouteCtx.redirect` · [L574](https://github.com/egoist/grace/blob/master/std/ui.grace#L574)

```grace
pub fn redirect(mut self, url: str)
```

Redirects navigation to `url` (ideal inside `before_load` auth/route guards).

### `RouteCtx.navigate` · [L576](https://github.com/egoist/grace/blob/master/std/ui.grace#L576)

```grace
pub fn navigate(mut self, url: str)
```

Navigates to `url` by pushing onto the router.

### `RouteCtx.dismiss` · [L578](https://github.com/egoist/grace/blob/master/std/ui.grace#L578)

```grace
pub fn dismiss(mut self)
```

Dismisses an active `"modal"` / `"sheet"` route back to the underlying screen.

### `RouteCtx.set_title` · [L580](https://github.com/egoist/grace/blob/master/std/ui.grace#L580)

```grace
pub fn set_title(mut self, title: str)
```

Dynamically overrides the document/window title for this route.

### `RouteCtx.set_description` · [L582](https://github.com/egoist/grace/blob/master/std/ui.grace#L582)

```grace
pub fn set_description(mut self, desc: str)
```

Dynamically overrides the `<meta name="description">` for this route.

### `RouteCtx.set_status` · [L584](https://github.com/egoist/grace/blob/master/std/ui.grace#L584)

```grace
pub fn set_status(mut self, code: i64)
```

Dynamically overrides the live SSR HTTP status code (e.g. `404`).

### `RouteCtx.active_tab` · [L589](https://github.com/egoist/grace/blob/master/std/ui.grace#L589)

```grace
pub fn active_tab(self) -> str
```

Returns the active tab ID inside a `Route.tabs(...)` container (or `""`).

### `RouteCtx.tab_count` · [L591](https://github.com/egoist/grace/blob/master/std/ui.grace#L591)

```grace
pub fn tab_count(self) -> i64
```

Returns the number of tabs registered on this `Route.tabs(...)` container.

### `RouteCtx.tab_id` · [L593](https://github.com/egoist/grace/blob/master/std/ui.grace#L593)

```grace
pub fn tab_id(self, idx: i64) -> str
```

Returns the tab ID at index `idx`.

### `RouteCtx.tab_label` · [L595](https://github.com/egoist/grace/blob/master/std/ui.grace#L595)

```grace
pub fn tab_label(self, idx: i64) -> str
```

Returns the tab display label at index `idx`.

### `RouteCtx.tab_icon` · [L597](https://github.com/egoist/grace/blob/master/std/ui.grace#L597)

```grace
pub fn tab_icon(self, idx: i64) -> str
```

Returns the tab icon name at index `idx`.

### `RouteCtx.tab_href` · [L599](https://github.com/egoist/grace/blob/master/std/ui.grace#L599)

```grace
pub fn tab_href(self, idx: i64) -> str
```

Returns the current URL of tab `idx` (preserving its stack path or root path).

### `RouteCtx.select_tab` · [L601](https://github.com/egoist/grace/blob/master/std/ui.grace#L601)

```grace
pub fn select_tab(mut self, id: str)
```

Switches to tab `id` (preserving its stack; selecting the active tab pops it to root).

### `RouteCtx.stack_depth` · [L603](https://github.com/egoist/grace/blob/master/std/ui.grace#L603)

```grace
pub fn stack_depth(self) -> i64
```

Returns the active screen stack depth (`1` at root, `> 1` when screens are pushed).

### `RouteCtx.can_pop` · [L605](https://github.com/egoist/grace/blob/master/std/ui.grace#L605)

```grace
pub fn can_pop(self) -> bool
```

Returns `true` if `pop()` can pop a pushed screen or dismiss an active modal.

### `RouteCtx.pop` · [L607](https://github.com/egoist/grace/blob/master/std/ui.grace#L607)

```grace
pub fn pop(mut self)
```

Pops the top screen on the active stack (or dismisses an active modal / navigates back).

### `RouteCtx.is_modal` · [L609](https://github.com/egoist/grace/blob/master/std/ui.grace#L609)

```grace
pub fn is_modal(self) -> bool
```

Returns `true` if this route is presented as a `"modal"` or `"sheet"`.

### `RouteCtx.presentation` · [L611](https://github.com/egoist/grace/blob/master/std/ui.grace#L611)

```grace
pub fn presentation(self) -> str
```

Returns this route's presentation mode (`"push"`, `"replace"`, `"modal"`, or `"sheet"`).

### `Router.new` · [L622](https://github.com/egoist/grace/blob/master/std/ui.grace#L622)

```grace
pub fn new(initial_path: str) -> Router
```

Creates a reactive router initialized at `initial_path` (on `--target web`, automatically reads
the current browser URL; during CLI/SSR, honors `GRACE_SSR_PATH` if set).

### `Router.from_routes` · [L624](https://github.com/egoist/grace/blob/master/std/ui.grace#L624)

```grace
pub fn from_routes(root: Route) -> Router
```

Creates a declarative router driven by route tree `root` (auto-reads browser URL on Web).

### `Router.set_root` · [L626](https://github.com/egoist/grace/blob/master/std/ui.grace#L626)

```grace
pub fn set_root(mut self, root: Route)
```

Attaches a declarative `Route` tree to this router.

### `Router.render_view` · [L629](https://github.com/egoist/grace/blob/master/std/ui.grace#L629)

```grace
pub fn render_view(mut self) -> UiNode
```

Renders the active matched declarative route tree (including nested `Outlet`s, `Tabs`, `Stack`,
`modal`/`sheet` overlays, `pending`, `error_view`, and `not_found` boundaries).

### `Router.preload` · [L631](https://github.com/egoist/grace/blob/master/std/ui.grace#L631)

```grace
pub fn preload(mut self, url: str)
```

Preloads loaders for `url` into the route SWR cache (also triggered automatically on `<Link>` hover).

### `Router.set_preload` · [L633](https://github.com/egoist/grace/blob/master/std/ui.grace#L633)

```grace
pub fn set_preload(mut self, mode: str)
```

Configures `<Link>` hover preloading mode: `"intent"` (default) or `"off"`.

### `Router.invalidate` · [L635](https://github.com/egoist/grace/blob/master/std/ui.grace#L635)

```grace
pub fn invalidate(mut self)
```

Invalidates all cached route loader entries and re-runs active matched loaders.

### `Router.select_tab` · [L637](https://github.com/egoist/grace/blob/master/std/ui.grace#L637)

```grace
pub fn select_tab(mut self, tab_id: str)
```

Switches to tab `tab_id` in the active `Route.tabs(...)` container (tapping active tab pops to root).

### `Router.active_tab` · [L639](https://github.com/egoist/grace/blob/master/std/ui.grace#L639)

```grace
pub fn active_tab(self) -> str
```

Returns the currently active tab ID (subscribes render pass).

### `Router.pop` · [L641](https://github.com/egoist/grace/blob/master/std/ui.grace#L641)

```grace
pub fn pop(mut self)
```

Pops the top pushed screen from the active stack (or dismisses an active modal / navigates back).

### `Router.dismiss` · [L643](https://github.com/egoist/grace/blob/master/std/ui.grace#L643)

```grace
pub fn dismiss(mut self)
```

Dismisses an active `"modal"` / `"sheet"` route back to the underlying background route.

### `Router.is_modal` · [L645](https://github.com/egoist/grace/blob/master/std/ui.grace#L645)

```grace
pub fn is_modal(self) -> bool
```

Returns `true` if a `"modal"` or `"sheet"` route is currently presented over the background route.

### `Router.stack_depth` · [L647](https://github.com/egoist/grace/blob/master/std/ui.grace#L647)

```grace
pub fn stack_depth(self) -> i64
```

Returns the current navigation stack depth (including deep-link reconstructed entries).

### `Router.scroll_x` · [L649](https://github.com/egoist/grace/blob/master/std/ui.grace#L649)

```grace
pub fn scroll_x(self) -> f64
```

Returns the restored horizontal scroll offset of the current history entry.

### `Router.scroll_y` · [L651](https://github.com/egoist/grace/blob/master/std/ui.grace#L651)

```grace
pub fn scroll_y(self) -> f64
```

Returns the restored vertical scroll offset of the current history entry.

### `Router.path` · [L653](https://github.com/egoist/grace/blob/master/std/ui.grace#L653)

```grace
pub fn path(self) -> str
```

Returns the current normalized path without query or hash (e.g. `"/docs/tour"`), subscribing the active render pass.

### `Router.peek_path` · [L655](https://github.com/egoist/grace/blob/master/std/ui.grace#L655)

```grace
pub fn peek_path(self) -> str
```

Returns the current normalized path without subscribing the active render pass.

### `Router.full_path` · [L657](https://github.com/egoist/grace/blob/master/std/ui.grace#L657)

```grace
pub fn full_path(self) -> str
```

Returns the full current route including query and hash (e.g. `"/stdlib?q=tls#top"`), subscribing the active render pass.

### `Router.query_raw` · [L659](https://github.com/egoist/grace/blob/master/std/ui.grace#L659)

```grace
pub fn query_raw(self) -> str
```

Returns the raw query string without leading `?`, subscribing the active render pass.

### `Router.query` · [L661](https://github.com/egoist/grace/blob/master/std/ui.grace#L661)

```grace
pub fn query(self, key: str) -> str
```

Returns the URL-decoded value of query parameter `key` (or `""` if absent), subscribing the active render pass.

### `Router.hash` · [L663](https://github.com/egoist/grace/blob/master/std/ui.grace#L663)

```grace
pub fn hash(self) -> str
```

Returns the URL fragment without leading `#` (or `""`), subscribing the active render pass.

### `Router.push` · [L665](https://github.com/egoist/grace/blob/master/std/ui.grace#L665)

```grace
pub fn push(mut self, url: str)
```

Navigates to `url`, pushing a new history entry and syncing `window.history.pushState` on Web.

### `Router.replace` · [L667](https://github.com/egoist/grace/blob/master/std/ui.grace#L667)

```grace
pub fn replace(mut self, url: str)
```

Replaces the current route with `url` (`window.history.replaceState` on Web) without adding a history entry.

### `Router.back` · [L669](https://github.com/egoist/grace/blob/master/std/ui.grace#L669)

```grace
pub fn back(mut self)
```

Navigates one step backward in history if possible.

### `Router.forward` · [L671](https://github.com/egoist/grace/blob/master/std/ui.grace#L671)

```grace
pub fn forward(mut self)
```

Navigates one step forward in history if possible.

### `Router.can_back` · [L673](https://github.com/egoist/grace/blob/master/std/ui.grace#L673)

```grace
pub fn can_back(self) -> bool
```

Returns `true` if `back()` can navigate to a previous entry.

### `Router.can_forward` · [L675](https://github.com/egoist/grace/blob/master/std/ui.grace#L675)

```grace
pub fn can_forward(self) -> bool
```

Returns `true` if `forward()` can navigate to a next entry.

### `Router.matches` · [L678](https://github.com/egoist/grace/blob/master/std/ui.grace#L678)

```grace
pub fn matches(self, pattern: str) -> bool
```

Returns `true` if the current path matches `pattern` (exact `"/stdlib"`, dynamic `"/docs/:slug"`,
or wildcard `"/docs/*"`). Subscribes the active render pass.

### `Router.param` · [L681](https://github.com/egoist/grace/blob/master/std/ui.grace#L681)

```grace
pub fn param(self, pattern: str, name: str) -> str
```

Extracts URL-decoded dynamic segment `name` from the current path matched against `pattern`
(e.g. `router.param("/docs/:slug", "slug")` -> `"tour"`), or `""` if unmatched. Subscribes the active render pass.

### `Router.route` · [L683](https://github.com/egoist/grace/blob/master/std/ui.grace#L683)

```grace
pub fn route(mut self, path: str)
```

Registers a static route path for Static Site Generation (`grace web build` / `app.prerender`).

### `Router.route_count` · [L685](https://github.com/egoist/grace/blob/master/std/ui.grace#L685)

```grace
pub fn route_count(self) -> i64
```

Returns the number of registered static prerender routes.

### `Router.route_at` · [L687](https://github.com/egoist/grace/blob/master/std/ui.grace#L687)

```grace
pub fn route_at(self, idx: i64) -> str
```

Returns the registered static prerender route at index `idx` (or `""`).

### `Router.on_change` · [L689](https://github.com/egoist/grace/blob/master/std/ui.grace#L689)

```grace
pub fn on_change(mut self, cb: fn(str))
```

Registers a listener invoked with the new normalized path whenever navigation occurs.

### `Signal.new` · [L697](https://github.com/egoist/grace/blob/master/std/ui.grace#L697)

```grace
pub fn new(initial: i64) -> Signal
```

Creates a reactive signal initialized with `initial`.

### `Signal.from_f64` · [L699](https://github.com/egoist/grace/blob/master/std/ui.grace#L699)

```grace
pub fn from_f64(initial: f64) -> Signal
```

Creates a reactive floating-point signal initialized with `initial`.

### `Signal.from_bool` · [L701](https://github.com/egoist/grace/blob/master/std/ui.grace#L701)

```grace
pub fn from_bool(initial: bool) -> Signal
```

Creates a reactive boolean signal initialized with `initial`.

### `Signal.get` · [L703](https://github.com/egoist/grace/blob/master/std/ui.grace#L703)

```grace
pub fn get(self) -> i64
```

Reads the signal's `i64` value and subscribes the active render pass.

### `Signal.get_f64` · [L705](https://github.com/egoist/grace/blob/master/std/ui.grace#L705)

```grace
pub fn get_f64(self) -> f64
```

Reads the signal's `f64` value and subscribes the active render pass.

### `Signal.get_bool` · [L707](https://github.com/egoist/grace/blob/master/std/ui.grace#L707)

```grace
pub fn get_bool(self) -> bool
```

Reads the signal's `bool` value and subscribes the active render pass.

### `Signal.set` · [L709](https://github.com/egoist/grace/blob/master/std/ui.grace#L709)

```grace
pub fn set(mut self, val: i64)
```

Updates the `i64` value and schedules a batched UI update if changed.

### `Signal.set_f64` · [L711](https://github.com/egoist/grace/blob/master/std/ui.grace#L711)

```grace
pub fn set_f64(mut self, val: f64)
```

Updates the `f64` value and schedules a batched UI update if changed.

### `Signal.set_bool` · [L713](https://github.com/egoist/grace/blob/master/std/ui.grace#L713)

```grace
pub fn set_bool(mut self, val: bool)
```

Updates the `bool` value and schedules a batched UI update if changed.

### `Signal.add` · [L715](https://github.com/egoist/grace/blob/master/std/ui.grace#L715)

```grace
pub fn add(mut self, delta: i64) -> i64
```

Adds `delta` to the signal value, returning the new value.

### `Signal.toggle` · [L717](https://github.com/egoist/grace/blob/master/std/ui.grace#L717)

```grace
pub fn toggle(mut self) -> bool
```

Flips a boolean signal (`0 <-> 1`), returning the new boolean value.

### `Signal.peek` · [L719](https://github.com/egoist/grace/blob/master/std/ui.grace#L719)

```grace
pub fn peek(self) -> i64
```

Reads the `i64` value without registering a reactive subscription.

### `Signal.on_change` · [L721](https://github.com/egoist/grace/blob/master/std/ui.grace#L721)

```grace
pub fn on_change(mut self, cb: fn(i64))
```

Registers a change listener invoked whenever the signal's value changes.

### `StrSignal.new` · [L729](https://github.com/egoist/grace/blob/master/std/ui.grace#L729)

```grace
pub fn new(initial: str) -> StrSignal
```

Creates a reactive string signal initialized with `initial`.

### `StrSignal.get` · [L731](https://github.com/egoist/grace/blob/master/std/ui.grace#L731)

```grace
pub fn get(self) -> str
```

Reads the string value and subscribes the active render pass.

### `StrSignal.set` · [L733](https://github.com/egoist/grace/blob/master/std/ui.grace#L733)

```grace
pub fn set(mut self, val: str)
```

Updates the string value and schedules a batched UI update if changed.

### `StrSignal.peek` · [L735](https://github.com/egoist/grace/blob/master/std/ui.grace#L735)

```grace
pub fn peek(self) -> str
```

Reads the string value without registering a reactive subscription.

### `StrSignal.len` · [L737](https://github.com/egoist/grace/blob/master/std/ui.grace#L737)

```grace
pub fn len(self) -> i64
```

Returns byte length of the current string value.

### `StrSignal.on_change` · [L739](https://github.com/egoist/grace/blob/master/std/ui.grace#L739)

```grace
pub fn on_change(mut self, cb: fn(str))
```

Registers a change listener invoked whenever the string changes.

### `UiCanvas.width` · [L747](https://github.com/egoist/grace/blob/master/std/ui.grace#L747)

```grace
pub fn width(self) -> f64
```

Returns canvas logical width.

### `UiCanvas.height` · [L749](https://github.com/egoist/grace/blob/master/std/ui.grace#L749)

```grace
pub fn height(self) -> f64
```

Returns canvas logical height.

### `UiCanvas.clear` · [L751](https://github.com/egoist/grace/blob/master/std/ui.grace#L751)

```grace
pub fn clear(mut self, color: Color)
```

Fills the entire canvas with `color`.

### `UiCanvas.fill_rect` · [L753](https://github.com/egoist/grace/blob/master/std/ui.grace#L753)

```grace
pub fn fill_rect(mut self, x: f64, y: f64, w: f64, h: f64, color: Color)
```

Draws a filled rectangle.

### `UiCanvas.stroke_rect` · [L755](https://github.com/egoist/grace/blob/master/std/ui.grace#L755)

```grace
pub fn stroke_rect(mut self, x: f64, y: f64, w: f64, h: f64, line_w: f64, color: Color)
```

Draws a stroked rectangle outline.

### `UiCanvas.fill_rounded_rect` · [L757](https://github.com/egoist/grace/blob/master/std/ui.grace#L757)

```grace
pub fn fill_rounded_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, color: Color)
```

Draws a filled rounded rectangle.

### `UiCanvas.stroke_rounded_rect` · [L759](https://github.com/egoist/grace/blob/master/std/ui.grace#L759)

```grace
pub fn stroke_rounded_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, line_w: f64, color: Color)
```

Draws a stroked rounded rectangle outline.

### `UiCanvas.fill_circle` · [L761](https://github.com/egoist/grace/blob/master/std/ui.grace#L761)

```grace
pub fn fill_circle(mut self, cx: f64, cy: f64, r: f64, color: Color)
```

Draws a filled circle centered at `(cx, cy)`.

### `UiCanvas.stroke_circle` · [L763](https://github.com/egoist/grace/blob/master/std/ui.grace#L763)

```grace
pub fn stroke_circle(mut self, cx: f64, cy: f64, r: f64, line_w: f64, color: Color)
```

Draws a stroked circle outline.

### `UiCanvas.line` · [L765](https://github.com/egoist/grace/blob/master/std/ui.grace#L765)

```grace
pub fn line(mut self, x1: f64, y1: f64, x2: f64, y2: f64, line_w: f64, color: Color)
```

Draws a line segment from `(x1, y1)` to `(x2, y2)`.

### `UiCanvas.fill_gradient_rect` · [L767](https://github.com/egoist/grace/blob/master/std/ui.grace#L767)

```grace
pub fn fill_gradient_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, c1: Color, c2: Color, angle_deg: f64)
```

Draws a rounded rectangle filled with a linear gradient from `c1` to `c2` at `angle_deg`.

### `UiCanvas.fill_text` · [L769](https://github.com/egoist/grace/blob/master/std/ui.grace#L769)

```grace
pub fn fill_text(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
```

Draws anti-aliased text at `(x, y)` using the platform font engine (Pango / CoreText).

### `UiCanvas.fill_text_mono` · [L771](https://github.com/egoist/grace/blob/master/std/ui.grace#L771)

```grace
pub fn fill_text_mono(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
```

Draws bold monospace text left-aligned at `(x, y)`.

### `UiCanvas.fill_text_mono_right` · [L773](https://github.com/egoist/grace/blob/master/std/ui.grace#L773)

```grace
pub fn fill_text_mono_right(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
```

Draws bold monospace text right-aligned with right edge at `(x, y)`.

### `UiCanvas.begin_path` · [L775](https://github.com/egoist/grace/blob/master/std/ui.grace#L775)

```grace
pub fn begin_path(mut self)
```

Starts a new vector path.

### `UiCanvas.move_to` · [L777](https://github.com/egoist/grace/blob/master/std/ui.grace#L777)

```grace
pub fn move_to(mut self, x: f64, y: f64)
```

Moves path cursor to `(x, y)`.

### `UiCanvas.line_to` · [L779](https://github.com/egoist/grace/blob/master/std/ui.grace#L779)

```grace
pub fn line_to(mut self, x: f64, y: f64)
```

Adds a straight line segment to `(x, y)`.

### `UiCanvas.close_path` · [L781](https://github.com/egoist/grace/blob/master/std/ui.grace#L781)

```grace
pub fn close_path(mut self)
```

Closes the current vector path.

### `UiCanvas.fill_path` · [L783](https://github.com/egoist/grace/blob/master/std/ui.grace#L783)

```grace
pub fn fill_path(mut self, color: Color)
```

Fills the current vector path with `color`.

### `UiCanvas.stroke_path` · [L785](https://github.com/egoist/grace/blob/master/std/ui.grace#L785)

```grace
pub fn stroke_path(mut self, line_w: f64, color: Color)
```

Strokes the current vector path with `line_w` and `color`.

### `UiCanvas.save` · [L787](https://github.com/egoist/grace/blob/master/std/ui.grace#L787)

```grace
pub fn save(mut self)
```

Pushes the current transform & clip state onto the canvas stack.

### `UiCanvas.restore` · [L789](https://github.com/egoist/grace/blob/master/std/ui.grace#L789)

```grace
pub fn restore(mut self)
```

Restores the previously saved canvas state.

### `UiCanvas.translate` · [L791](https://github.com/egoist/grace/blob/master/std/ui.grace#L791)

```grace
pub fn translate(mut self, dx: f64, dy: f64)
```

Translates the canvas coordinate origin by `(dx, dy)`.

### `UiCanvas.scale` · [L793](https://github.com/egoist/grace/blob/master/std/ui.grace#L793)

```grace
pub fn scale(mut self, sx: f64, sy: f64)
```

Scales the canvas coordinate system by `(sx, sy)`.

### `UiCanvas.rotate` · [L795](https://github.com/egoist/grace/blob/master/std/ui.grace#L795)

```grace
pub fn rotate(mut self, rad: f64)
```

Rotates the canvas coordinate system by `rad` radians.

### `UiEvent.kind` · [L803](https://github.com/egoist/grace/blob/master/std/ui.grace#L803)

```grace
pub fn kind(self) -> str
```

Returns event kind (`"click"`, `"keydown"`, `"keyup"`, `"hover"`, `"scroll"`, `"change"`, `"submit"`, `"message"`).

### `UiEvent.target_id` · [L805](https://github.com/egoist/grace/blob/master/std/ui.grace#L805)

```grace
pub fn target_id(self) -> str
```

Returns `#id` of the target element (or `""`).

### `UiEvent.key` · [L807](https://github.com/egoist/grace/blob/master/std/ui.grace#L807)

```grace
pub fn key(self) -> str
```

Returns normalized key name (e.g. `"Enter"`, `"Escape"`, `"Tab"`, `"ArrowUp"`, `"a"`).

### `UiEvent.text` · [L809](https://github.com/egoist/grace/blob/master/std/ui.grace#L809)

```grace
pub fn text(self) -> str
```

Returns text payload associated with the event (typed text, WebView message, etc.).

### `UiEvent.x` · [L811](https://github.com/egoist/grace/blob/master/std/ui.grace#L811)

```grace
pub fn x(self) -> f64
```

Returns pointer `x` coordinate in logical pixels.

### `UiEvent.y` · [L813](https://github.com/egoist/grace/blob/master/std/ui.grace#L813)

```grace
pub fn y(self) -> f64
```

Returns pointer `y` coordinate in logical pixels.

### `UiEvent.dx` · [L815](https://github.com/egoist/grace/blob/master/std/ui.grace#L815)

```grace
pub fn dx(self) -> f64
```

Returns horizontal delta (e.g. scroll wheel `dx`).

### `UiEvent.dy` · [L817](https://github.com/egoist/grace/blob/master/std/ui.grace#L817)

```grace
pub fn dy(self) -> f64
```

Returns vertical delta (e.g. scroll wheel `dy`).

### `UiEvent.mods` · [L819](https://github.com/egoist/grace/blob/master/std/ui.grace#L819)

```grace
pub fn mods(self) -> i64
```

Returns modifier key bitmask (`MOD_SHIFT | MOD_CTRL | MOD_ALT | MOD_META`).

### `UiEvent.ctrl` · [L821](https://github.com/egoist/grace/blob/master/std/ui.grace#L821)

```grace
pub fn ctrl(self) -> bool
```

Returns `true` if Control modifier is held.

### `UiEvent.shift` · [L823](https://github.com/egoist/grace/blob/master/std/ui.grace#L823)

```grace
pub fn shift(self) -> bool
```

Returns `true` if Shift modifier is held.

### `UiEvent.alt` · [L825](https://github.com/egoist/grace/blob/master/std/ui.grace#L825)

```grace
pub fn alt(self) -> bool
```

Returns `true` if Alt/Option modifier is held.

### `UiEvent.meta` · [L827](https://github.com/egoist/grace/blob/master/std/ui.grace#L827)

```grace
pub fn meta(self) -> bool
```

Returns `true` if Super/Command modifier is held.

