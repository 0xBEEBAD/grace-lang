# `ui`

```grace
use ui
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

## Types & Structs

### `Color`

```grace
pub struct Color
```

Zero-allocation packed RGBA color value (`Color.hex(0x6366f1)`, `Color.rgba(...)`, `Color.parse(...)`).

### `Style`

```grace
pub struct Style
```

Order-independent, immutable, zero-parsing style value passed via `style:` on any `ui { ... }` element.

Unlike order-sensitive modifier chains, `p()`/`padding` is always inside the box and `m()`/`margin`
is always outside, while `bg`, `radius`, `border`, and `shadow` always composite in the correct
order regardless of method call sequence. Every builder method returns a new immutable `Style`.

### `App`

```grace
pub struct App
```

Native cross-platform desktop application runtime (`App.new(name)`).

### `Window`

```grace
pub struct Window
```

Native top-level window hosting a Grace reactive `ui { ... }` view tree.

### `Route`

```grace
pub struct Route
```

Declarative cross-platform route node supporting nested layouts (`Outlet`), dynamic `:param`
& `*wildcard` paths, per-route loaders with SWR caching, `before_load` guards, error/pending/404
boundaries, static SSG expansion, and native mobile `Tabs`, `Stack`, and `modal`/`sheet` presentations.

### `RouteCtx`

```grace
pub struct RouteCtx
```

Typed context passed to declarative `Route` views, loaders, guards, and dynamic metadata hooks.

### `Router`

```grace
pub struct Router
```

Reactive cross-platform URL & stack router synchronized with the browser History API (`pushState`,
`replaceState`, `popstate`) on `--target web`, and a stack/tab/modal-aware navigation engine on
Desktop (GTK 4 / AppKit), Headless tests, Server-Side Rendering / SSG, and future mobile targets.

### `Signal`

```grace
pub struct Signal
```

Fine-grained reactive integer / float / boolean signal.

### `StrSignal`

```grace
pub struct StrSignal
```

Fine-grained reactive UTF-8 string signal.

### `UiCanvas`

```grace
pub struct UiCanvas
```

High-DPI 2D vector drawing context passed to `Canvas(on_draw: |ctx| { ... })`.

### `UiEvent`

```grace
pub struct UiEvent
```

UI input/pointer/keyboard event payload passed to event callbacks.

## Constants

### `MOD_SHIFT`

```grace
pub const MOD_SHIFT: i64 = 1
```

Modifier key bitmask: Shift.

### `MOD_CTRL`

```grace
pub const MOD_CTRL: i64  = 2
```

Modifier key bitmask: Control.

### `MOD_ALT`

```grace
pub const MOD_ALT: i64   = 4
```

Modifier key bitmask: Alt / Option.

### `MOD_META`

```grace
pub const MOD_META: i64  = 8
```

Modifier key bitmask: Super / Command.

## Functions

### `backend`

```grace
pub fn backend() -> str
```

Returns the default native UI backend name for the current platform (`"gtk4"`, `"appkit"`, `"web"`, or `"headless"`).

### `batch`

```grace
pub fn batch(cb: fn())
```

Executes `cb` inside a reactive batch so multiple signal updates coalesce into a single re-render.

## Methods

### `Color.hex`

```grace
pub fn hex(rgb: i64) -> Color
```

Creates an opaque sRGB color from a 24-bit hex integer (`0xRRGGBB`).

### `Color.hexa`

```grace
pub fn hexa(rgba: i64) -> Color
```

Creates an sRGB color with alpha from a 32-bit hex integer (`0xRRGGBBAA`).

### `Color.rgb`

```grace
pub fn rgb(r: i64, g: i64, b: i64) -> Color
```

Creates an opaque sRGB color from channel values in `0..255`.

### `Color.rgba`

```grace
pub fn rgba(r: i64, g: i64, b: i64, a: f64) -> Color
```

Creates an sRGB color from `r, g, b` (`0..255`) and alpha `a` (`0.0..1.0`).

### `Color.parse`

```grace
pub fn parse(s: str) -> Color
```

Parses an arbitrary CSS color string (`"#rgb"`, `"#rrggbb"`, `"#rrggbbaa"`, `"rgb(...)"`, `"rgba(...)"`).

### `Color.white`

```grace
pub fn white() -> Color
```

Returns opaque white (`#ffffff`).

### `Color.black`

```grace
pub fn black() -> Color
```

Returns opaque black (`#000000`).

### `Color.transparent`

```grace
pub fn transparent() -> Color
```

Returns fully transparent black.

### `Color.alpha`

```grace
pub fn alpha(self, a: f64) -> Color
```

Returns a copy of this color with alpha set to `a` (`0.0..1.0`).

### `Style.new`

```grace
pub fn new() -> Style
```

Creates an empty style with no properties set.

### `Style.merge`

```grace
pub fn merge(self, other: Style) -> Style
```

Returns a new style combining `self` with every explicitly set field from `other` (which wins).

### `Style.w`

```grace
pub fn w(self, px: f64) -> Style
```

Sets fixed logical width in pixels.

### `Style.h`

```grace
pub fn h(self, px: f64) -> Style
```

Sets fixed logical height in pixels.

### `Style.size`

```grace
pub fn size(self, w: f64, h: f64) -> Style
```

Sets both fixed width and height in logical pixels.

### `Style.w_pct`

```grace
pub fn w_pct(self, pct: f64) -> Style
```

Sets width as a percentage (`0.0..100.0`) of parent available width.

### `Style.h_pct`

```grace
pub fn h_pct(self, pct: f64) -> Style
```

Sets height as a percentage (`0.0..100.0`) of parent available height.

### `Style.w_full`

```grace
pub fn w_full(self) -> Style
```

Sets width to `100%` of parent available width.

### `Style.h_full`

```grace
pub fn h_full(self) -> Style
```

Sets height to `100%` of parent available height.

### `Style.fill`

```grace
pub fn fill(self) -> Style
```

Sets both width and height to `100%` of parent available space.

### `Style.min_w`

```grace
pub fn min_w(self, px: f64) -> Style
```

Sets minimum logical width in pixels.

### `Style.max_w`

```grace
pub fn max_w(self, px: f64) -> Style
```

Sets maximum logical width in pixels.

### `Style.min_h`

```grace
pub fn min_h(self, px: f64) -> Style
```

Sets minimum logical height in pixels.

### `Style.max_h`

```grace
pub fn max_h(self, px: f64) -> Style
```

Sets maximum logical height in pixels.

### `Style.p`

```grace
pub fn p(self, px: f64) -> Style
```

Sets uniform inner padding on all four sides in pixels.

### `Style.px`

```grace
pub fn px(self, px: f64) -> Style
```

Sets horizontal (left & right) inner padding in pixels.

### `Style.py`

```grace
pub fn py(self, px: f64) -> Style
```

Sets vertical (top & bottom) inner padding in pixels.

### `Style.pt`

```grace
pub fn pt(self, px: f64) -> Style
```

Sets top inner padding in pixels.

### `Style.pr`

```grace
pub fn pr(self, px: f64) -> Style
```

Sets right inner padding in pixels.

### `Style.pb`

```grace
pub fn pb(self, px: f64) -> Style
```

Sets bottom inner padding in pixels.

### `Style.pl`

```grace
pub fn pl(self, px: f64) -> Style
```

Sets left inner padding in pixels.

### `Style.m`

```grace
pub fn m(self, px: f64) -> Style
```

Sets uniform outer margin on all four sides in pixels.

### `Style.mx`

```grace
pub fn mx(self, px: f64) -> Style
```

Sets horizontal (left & right) outer margin in pixels.

### `Style.my`

```grace
pub fn my(self, px: f64) -> Style
```

Sets vertical (top & bottom) outer margin in pixels.

### `Style.mt`

```grace
pub fn mt(self, px: f64) -> Style
```

Sets top outer margin in pixels.

### `Style.mr`

```grace
pub fn mr(self, px: f64) -> Style
```

Sets right outer margin in pixels.

### `Style.mb`

```grace
pub fn mb(self, px: f64) -> Style
```

Sets bottom outer margin in pixels.

### `Style.ml`

```grace
pub fn ml(self, px: f64) -> Style
```

Sets left outer margin in pixels.

### `Style.ml_em`

```grace
pub fn ml_em(self, em: f64) -> Style
```

Sets left outer margin in `em` units (scales cleanly with `font_size` in CSS and native).

### `Style.px_clamp`

```grace
pub fn px_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid horizontal padding (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.pt_clamp`

```grace
pub fn pt_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid top padding (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.pb_clamp`

```grace
pub fn pb_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid bottom padding (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.gap_clamp`

```grace
pub fn gap_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid gap (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.sticky`

```grace
pub fn sticky(self, top_px: f64) -> Style
```

Makes this element sticky at `top_px` when scrolling on the web (no-op on desktop).

### `Style.gap`

```grace
pub fn gap(self, px: f64) -> Style
```

Sets spacing between children along both axes in pixels.

### `Style.gap_xy`

```grace
pub fn gap_xy(self, gx: f64, gy: f64) -> Style
```

Sets horizontal and vertical child spacing independently in pixels.

### `Style.flex`

```grace
pub fn flex(self, grow: f64) -> Style
```

Sets flex grow factor with `0` basis (`flex: grow 1 0px`).

### `Style.grow`

```grace
pub fn grow(self, v: f64) -> Style
```

Sets flex grow factor while keeping intrinsic basis.

### `Style.shrink`

```grace
pub fn shrink(self, v: f64) -> Style
```

Sets flex shrink factor (`0.0` prevents shrinking).

### `Style.row`

```grace
pub fn row(self) -> Style
```

Arranges children horizontally in a row.

### `Style.col`

```grace
pub fn col(self) -> Style
```

Arranges children vertically in a column.

### `Style.wrap`

```grace
pub fn wrap(self) -> Style
```

Enables multi-line flex wrapping.

### `Style.justify`

```grace
pub fn justify(self, mode: str) -> Style
```

Sets main-axis distribution (`"start"`, `"center"`, `"end"`, `"between"`, `"around"`, `"evenly"`).

### `Style.items`

```grace
pub fn items(self, mode: str) -> Style
```

Sets cross-axis alignment (`"stretch"`, `"start"`, `"center"`, `"end"`).

### `Style.align_self`

```grace
pub fn align_self(self, mode: str) -> Style
```

Overrides parent cross-axis alignment for this element (`"auto"`, `"stretch"`, `"start"`, `"center"`, `"end"`).

### `Style.center`

```grace
pub fn center(self) -> Style
```

Centers children on both main and cross axes.

### `Style.absolute`

```grace
pub fn absolute(self) -> Style
```

Positions this element absolutely relative to its parent bounds.

### `Style.relative`

```grace
pub fn relative(self) -> Style
```

Positions this element in normal flow (default).

### `Style.top`

```grace
pub fn top(self, px: f64) -> Style
```

Sets top offset in pixels for absolute positioning.

### `Style.right`

```grace
pub fn right(self, px: f64) -> Style
```

Sets right offset in pixels for absolute positioning.

### `Style.bottom`

```grace
pub fn bottom(self, px: f64) -> Style
```

Sets bottom offset in pixels for absolute positioning.

### `Style.left`

```grace
pub fn left(self, px: f64) -> Style
```

Sets left offset in pixels for absolute positioning.

### `Style.inset`

```grace
pub fn inset(self, px: f64) -> Style
```

Sets all four offsets (`top`, `right`, `bottom`, `left`) in pixels.

### `Style.z_index`

```grace
pub fn z_index(self, z: i64) -> Style
```

Sets stacking order (`z_index > 0` composites cleanly above native WebViews).

### `Style.hidden`

```grace
pub fn hidden(self, v: bool) -> Style
```

Hides or shows this element (`display: none` when `true`).

### `Style.overflow_hidden`

```grace
pub fn overflow_hidden(self) -> Style
```

Clips child content to this element's rounded bounds.

### `Style.overflow_scroll`

```grace
pub fn overflow_scroll(self) -> Style
```

Enables vertical scrolling with native overlay scrollbar.

### `Style.overflow_x_scroll`

```grace
pub fn overflow_x_scroll(self) -> Style
```

Enables horizontal scrolling for wide code blocks and tables on mobile viewports.

### `Style.cursor_pointer`

```grace
pub fn cursor_pointer(self) -> Style
```

Shows pointing-hand cursor on hover.

### `Style.pointer_none`

```grace
pub fn pointer_none(self) -> Style
```

Ignores pointer hit-testing on this element.

### `Style.bg`

```grace
pub fn bg(self, c: Color) -> Style
```

Sets solid background fill color.

### `Style.bg_gradient`

```grace
pub fn bg_gradient(self, angle_deg: f64, from: Color, to: Color) -> Style
```

Sets a linear gradient fill (`angle_deg` clockwise from top: `90` right, `135` bottom-right, `180` down).

### `Style.color`

```grace
pub fn color(self, c: Color) -> Style
```

Sets foreground text / accent color (inherited by descendant `Text` nodes).

### `Style.radius`

```grace
pub fn radius(self, px: f64) -> Style
```

Sets corner radius in logical pixels.

### `Style.radius_full`

```grace
pub fn radius_full(self) -> Style
```

Sets full pill / circular corner radius (`min(w, h) / 2`).

### `Style.border`

```grace
pub fn border(self, width: f64, c: Color) -> Style
```

Sets uniform border width and color on all four sides.

### `Style.border_t`

```grace
pub fn border_t(self, width: f64, c: Color) -> Style
```

Sets top border width and color.

### `Style.border_r`

```grace
pub fn border_r(self, width: f64, c: Color) -> Style
```

Sets right border width and color.

### `Style.border_b`

```grace
pub fn border_b(self, width: f64, c: Color) -> Style
```

Sets bottom border width and color.

### `Style.border_l`

```grace
pub fn border_l(self, width: f64, c: Color) -> Style
```

Sets left border width and color.

### `Style.border_color`

```grace
pub fn border_color(self, c: Color) -> Style
```

Updates border color without changing border widths.

### `Style.shadow`

```grace
pub fn shadow(self, x: f64, y: f64, blur: f64, c: Color) -> Style
```

Sets a custom outset drop shadow (`x`, `y`, `blur`, `color`).

### `Style.shadow_sm`

```grace
pub fn shadow_sm(self) -> Style
```

Applies a subtle small elevation drop shadow.

### `Style.shadow_md`

```grace
pub fn shadow_md(self) -> Style
```

Applies a medium card drop shadow.

### `Style.shadow_lg`

```grace
pub fn shadow_lg(self) -> Style
```

Applies a pronounced elevated drop shadow.

### `Style.shadow_none`

```grace
pub fn shadow_none(self) -> Style
```

Removes any drop shadow.

### `Style.font_size`

```grace
pub fn font_size(self, px: f64) -> Style
```

Sets font size in logical pixels.

### `Style.font_size_clamp`

```grace
pub fn font_size_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
```

Sets fluid font size (`clamp(min_px, vw_pct * vw, max_px)`).

### `Style.font_weight`

```grace
pub fn font_weight(self, w: i64) -> Style
```

Sets numeric font weight (`100..900`, e.g. `400`, `500`, `600`, `700`, `800`, `900`).

### `Style.black`

```grace
pub fn black(self) -> Style
```

Shorthand for `font_weight(900)`.

### `Style.extrabold`

```grace
pub fn extrabold(self) -> Style
```

Shorthand for `font_weight(800)`.

### `Style.bold`

```grace
pub fn bold(self) -> Style
```

Shorthand for `font_weight(700)`.

### `Style.semibold`

```grace
pub fn semibold(self) -> Style
```

Shorthand for `font_weight(600)`.

### `Style.medium`

```grace
pub fn medium(self) -> Style
```

Shorthand for `font_weight(500)`.

### `Style.letter_spacing`

```grace
pub fn letter_spacing(self, em: f64) -> Style
```

Sets letter spacing in `em` units (e.g. `-0.05` for tight display tracking, `0.08` for kickers).

### `Style.line_height`

```grace
pub fn line_height(self, mul: f64) -> Style
```

Sets line height multiplier (e.g. `0.85` for monumental display type, `1.65` for body copy).

### `Style.mono`

```grace
pub fn mono(self) -> Style
```

Selects the platform monospace font family.

### `Style.sans`

```grace
pub fn sans(self) -> Style
```

Selects the platform sans-serif UI font family.

### `Style.text_align`

```grace
pub fn text_align(self, align: str) -> Style
```

Sets horizontal text alignment (`"left"`, `"center"`, `"right"`).

### `Style.truncate`

```grace
pub fn truncate(self) -> Style
```

Truncates single-line text with an ellipsis when exceeding width.

### `Style.opacity`

```grace
pub fn opacity(self, a: f64) -> Style
```

Sets layer opacity (`0.0..1.0`).

### `Style.scale`

```grace
pub fn scale(self, v: f64) -> Style
```

Sets uniform scale transform around element center.

### `Style.translate`

```grace
pub fn translate(self, x: f64, y: f64) -> Style
```

Sets 2D translation offset in pixels.

### `Style.rotate`

```grace
pub fn rotate(self, deg: f64) -> Style
```

Sets clockwise rotation around element center in degrees.

### `Style.transition`

```grace
pub fn transition(self, ms: f64) -> Style
```

Enables cubic ease-out property transitions with duration `ms`.

### `Style.spring`

```grace
pub fn spring(self, stiffness: f64, damping: f64) -> Style
```

Enables spring-physics property transitions with `stiffness` and `damping`.

### `Style.hover`

```grace
pub fn hover(self, st: Style) -> Style
```

Applies `st` when the pointer hovers over this element.

### `Style.active`

```grace
pub fn active(self, st: Style) -> Style
```

Applies `st` while this element is actively pressed.

### `Style.focus`

```grace
pub fn focus(self, st: Style) -> Style
```

Applies `st` while this element holds keyboard focus.

### `Style.dark`

```grace
pub fn dark(self, st: Style) -> Style
```

Applies `st` when dark mode is active.

### `Style.light`

```grace
pub fn light(self, st: Style) -> Style
```

Applies `st` when light mode is active.

### `App.new`

```grace
pub fn new(name: str) -> App
```

Creates a new native UI application instance.

### `App.window`

```grace
pub fn window(mut self, title: str, width: i64, height: i64) -> Window
```

Creates and registers a native window owned by this application.

### `App.set_theme`

```grace
pub fn set_theme(mut self, mode: str)
```

Sets application color theme (`"system"`, `"dark"`, or `"light"`).

### `App.is_dark`

```grace
pub fn is_dark(self) -> bool
```

Returns `true` if dark mode is currently active (live OS appearance when `"system"`).

### `App.clipboard_get`

```grace
pub fn clipboard_get(self) -> str
```

Reads UTF-8 text from the OS clipboard (`GdkClipboard` / `NSPasteboard`).

### `App.clipboard_set`

```grace
pub fn clipboard_set(mut self, text: str)
```

Writes UTF-8 text to the OS clipboard.

### `App.open_url`

```grace
pub fn open_url(self, url: str) -> bool
```

Opens `url` in the system's default web browser.

### `App.backend`

```grace
pub fn backend(self) -> str
```

Returns the active platform backend (`"gtk4"`, `"appkit"`, `"web"`, `"ssr"`, or `"headless"`).

### `App.is_ssr`

```grace
pub fn is_ssr(self) -> bool
```

Returns `true` when running in Server-Side Rendering / Static Site Generation mode.

### `App.is_webview_available`

```grace
pub fn is_webview_available(self) -> bool
```

Returns `true` if the native WebView engine (`WebKitGTK 6.0` / `WKWebView` / browser `<iframe>`) is available.

### `App.on_interval`

```grace
pub fn on_interval(mut self, ms: i64, cb: fn()) -> i64
```

Schedules a repeating main-thread timer firing every `ms` milliseconds. Returns timer ID.

### `App.after`

```grace
pub fn after(mut self, ms: i64, cb: fn()) -> i64
```

Schedules a one-shot main-thread timer firing after `ms` milliseconds. Returns timer ID.

### `App.cancel_timer`

```grace
pub fn cancel_timer(mut self, id: i64)
```

Cancels an active timer by ID.

### `App.run`

```grace
pub fn run(mut self) -> i64
```

Runs the native OS GUI event loop until all windows close or `quit()` is called.
In SSR/SSG mode (`GRACE_SSR_OUT`), prerenders all registered routes to static HTML and exits.

### `App.run_frames`

```grace
pub fn run_frames(mut self, frames: i64, dt_ms: i64) -> i64
```

Runs `frames` deterministic headless frames of `dt_ms` milliseconds each (ideal for tests).

### `App.prerender`

```grace
pub fn prerender(mut self, out_dir: str, js_url: str, wasm_url: str) -> i64
```

Prerenders all routes registered on the active `Router` (or `"/"`) into static HTML files in `out_dir`.
When `js_url` and `wasm_url` are non-empty, appends progressive WASM hydration scripts.
Returns the number of HTML pages written, or `-1` on error.

### `App.set_api_base`

```grace
pub fn set_api_base(mut self, base_url: str)
```

Sets an optional base URL (e.g. `"http://127.0.0.1:3000"`) prepended to relative `fetch` / `.rpc()` URLs.

### `App.fetch`

```grace
pub fn fetch(mut self, method: str, url: str, body: str, content_type: str, cb: fn(i64, str))
```

Performs a non-blocking HTTP request (`method`, `url`, `body`, `content_type`) across Web (`window.fetch`),
Desktop (background HTTP thread), and Headless tests, invoking `cb(status, response_body)` on the UI thread.

### `App.fetch_get`

```grace
pub fn fetch_get(mut self, url: str, cb: fn(i64, str))
```

Convenience non-blocking HTTP GET invoking `cb(status, response_body)` on completion.

### `App.fetch_post`

```grace
pub fn fetch_post(mut self, url: str, body: str, cb: fn(i64, str))
```

Convenience non-blocking HTTP POST (`application/json`) invoking `cb(status, response_body)` on completion.

### `App.set_ssr_data`

```grace
pub fn set_ssr_data(mut self, key: str, val: str)
```

Stores a key/value payload embedded into SSR HTML (`<script id="__grace-state">`) for zero-flash WASM hydration.

### `App.get_ssr_data`

```grace
pub fn get_ssr_data(self, key: str) -> str
```

Reads hydrated SSR state for `key` (returns `""` if absent). Works identically during SSR and after browser hydration.

### `App.has_ssr_data`

```grace
pub fn has_ssr_data(self, key: str) -> bool
```

Returns `true` if hydrated SSR state contains `key`.

### `App.clear_ssr_data`

```grace
pub fn clear_ssr_data(mut self)
```

Clears all per-request SSR state entries.

### `App.on_ssr`

```grace
pub fn on_ssr(mut self, cb: fn(str))
```

Registers a per-request SSR loader hook invoked with the incoming URL before rendering each live SSR response.

### `App.serve`

```grace
pub fn serve(mut self, port: i64, static_dir: str) -> i64
```

Starts a live full-stack HTTP server on `port` serving static assets from `static_dir`,
dispatching `POST /_rpc/<fn>` for all `@server` functions, and live-SSR rendering every route.

### `App.start_server_bg`

```grace
pub fn start_server_bg(mut self, port: i64, static_dir: str) -> i64
```

Starts the live full-stack SSR + RPC server on a background thread (pass `0` for an ephemeral port). Returns bound port.

### `App.stop_server`

```grace
pub fn stop_server(mut self)
```

Stops a background full-stack server started with `start_server_bg`.

### `App.quit`

```grace
pub fn quit(mut self)
```

Exits the application event loop cleanly.

### `Window.set_title`

```grace
pub fn set_title(mut self, title: str)
```

Updates the window title bar text (and browser `document.title` / SSR `<title>`).

### `Window.set_description`

```grace
pub fn set_description(mut self, desc: str)
```

Sets the HTML `<meta name="description">` emitted during SSR/SSG and synced in the browser.

### `Window.set_status`

```grace
pub fn set_status(mut self, code: i64)
```

Sets the HTTP response status code (default `200`) used when rendering this window in live SSR server mode (e.g. `404`).

### `Window.set_router`

```grace
pub fn set_router(mut self, router: Router)
```

Associates a `Router` explicitly with this window for `<Link>` navigation and SSR prerendering.

### `Window.mount_router`

```grace
pub fn mount_router(mut self, router: Router)
```

Mounts a declarative `Router` on this window (sets the router and binds `win.render` to `router.render_view()`).

### `Window.set_size`

```grace
pub fn set_size(mut self, width: i64, height: i64)
```

Resizes the window client area to `width x height` logical pixels.

### `Window.min_size`

```grace
pub fn min_size(mut self, width: i64, height: i64)
```

Sets minimum logical window dimensions.

### `Window.max_size`

```grace
pub fn max_size(mut self, width: i64, height: i64)
```

Sets maximum logical window dimensions.

### `Window.set_resizable`

```grace
pub fn set_resizable(mut self, resizable: bool)
```

Enables or disables user window resizing.

### `Window.set_decorated`

```grace
pub fn set_decorated(mut self, decorated: bool)
```

Enables or disables OS window decorations.

### `Window.set_titlebar_style`

```grace
pub fn set_titlebar_style(mut self, style: str)
```

Sets titlebar style (`"default"`, `"unified"`, or `"hidden"`).

### `Window.width`

```grace
pub fn width(self) -> i64
```

Returns current logical window width.

### `Window.height`

```grace
pub fn height(self) -> i64
```

Returns current logical window height.

### `Window.scale`

```grace
pub fn scale(self) -> f64
```

Returns display HiDPI backing scale factor (e.g. `1.0`, `1.5`, `2.0`).

### `Window.is_dark`

```grace
pub fn is_dark(self) -> bool
```

Returns `true` if dark mode is active for this window.

### `Window.set_theme`

```grace
pub fn set_theme(mut self, mode: str)
```

Overrides this window's color theme (`"system"`, `"dark"`, or `"light"`).

### `Window.render`

```grace
pub fn render(mut self, builder: fn() -> UiNode)
```

Binds the reactive root view builder (`|| { ui { ... } }`).
Every `Signal` / `StrSignal` read inside `builder` automatically triggers batched updates.

### `Window.invalidate`

```grace
pub fn invalidate(mut self)
```

Manually marks the window dirty for re-render and repaint on the next frame.

### `Window.set_focus`

```grace
pub fn set_focus(mut self, id: str)
```

Moves keyboard focus to the element with matching `#id`.

### `Window.scroll_to`

```grace
pub fn scroll_to(mut self, id: str, x: f64, y: f64)
```

Programmatically scrolls the `ScrollView` with matching `#id` to `(x, y)`.

### `Window.webview_load_url`

```grace
pub fn webview_load_url(mut self, id: str, url: str)
```

Navigates the embedded `<WebView#id>` to `url`.

### `Window.webview_load_html`

```grace
pub fn webview_load_html(mut self, id: str, html: str, base_url: str)
```

Loads inline HTML string into the embedded `<WebView#id>` with `base_url`.

### `Window.webview_eval_js`

```grace
pub fn webview_eval_js(mut self, id: str, js: str)
```

Evaluates JavaScript inside the embedded `<WebView#id>`.

### `Window.webview_go_back`

```grace
pub fn webview_go_back(mut self, id: str)
```

Navigates the embedded `<WebView#id>` back in history.

### `Window.webview_go_forward`

```grace
pub fn webview_go_forward(mut self, id: str)
```

Navigates the embedded `<WebView#id>` forward in history.

### `Window.webview_reload`

```grace
pub fn webview_reload(mut self, id: str)
```

Reloads the embedded `<WebView#id>`.

### `Window.open_file_dialog`

```grace
pub fn open_file_dialog(mut self, title: str, filters: str) -> str
```

Opens a native OS file-open dialog (`GtkFileDialog` / `NSOpenPanel`) and returns selected path or `""`.

### `Window.save_file_dialog`

```grace
pub fn save_file_dialog(mut self, title: str, default_name: str) -> str
```

Opens a native OS file-save dialog and returns selected path or `""`.

### `Window.on_key`

```grace
pub fn on_key(mut self, cb: fn(UiEvent))
```

Registers a window-wide keyboard event handler.

### `Window.on_close`

```grace
pub fn on_close(mut self, cb: fn())
```

Registers a callback invoked when the window is closed.

### `Window.screenshot`

```grace
pub fn screenshot(mut self, path: str) -> bool
```

Captures the rendered window to a PNG file at `path`. Returns `true` on success.

### `Window.close`

```grace
pub fn close(mut self)
```

Closes this window.

### `Window.mount_headless`

```grace
pub fn mount_headless(mut self)
```

Mounts the reactive view tree and runs initial Flexbox/Grid layout without opening an OS window.

### `Window.step`

```grace
pub fn step(mut self, dt_ms: i64)
```

Flushes dirty signals, reconciles the retained tree, advances animations by `dt_ms`, and re-layouts.

### `Window.click_id`

```grace
pub fn click_id(mut self, id: str) -> bool
```

Simulates a pointer click at the center of element `#id`. Returns `true` if found and dispatched.

### `Window.click_at`

```grace
pub fn click_at(mut self, x: f64, y: f64) -> bool
```

Hit-tests and dispatches a pointer click at logical coordinates `(x, y)`.

### `Window.hover_at`

```grace
pub fn hover_at(mut self, x: f64, y: f64)
```

Dispatches a pointer move / hover enter & leave transition at `(x, y)`.

### `Window.scroll_at`

```grace
pub fn scroll_at(mut self, x: f64, y: f64, dx: f64, dy: f64)
```

Dispatches a mouse wheel / trackpad scroll delta `(dx, dy)` at `(x, y)`.

### `Window.type_into`

```grace
pub fn type_into(mut self, id: str, text: str) -> bool
```

Updates the text value of input `#id` and triggers its `on_change` / `on_input` callback.

### `Window.submit_id`

```grace
pub fn submit_id(mut self, id: str) -> bool
```

Triggers the `on_submit` callback on input `#id`.

### `Window.send_webview_msg`

```grace
pub fn send_webview_msg(mut self, id: str, msg: str) -> bool
```

Simulates a JS `window.grace.postMessage(msg)` callback from `<WebView#id>`.

### `Window.press_key`

```grace
pub fn press_key(mut self, key: str, mods: i64)
```

Dispatches a key press event (`key`, modifier bitmask `mods`).

### `Window.box_x`

```grace
pub fn box_x(self, id: str) -> f64
```

Returns computed layout `x` coordinate of element `#id`.

### `Window.box_y`

```grace
pub fn box_y(self, id: str) -> f64
```

Returns computed layout `y` coordinate of element `#id`.

### `Window.box_w`

```grace
pub fn box_w(self, id: str) -> f64
```

Returns computed layout width of element `#id`.

### `Window.box_h`

```grace
pub fn box_h(self, id: str) -> f64
```

Returns computed layout height of element `#id`.

### `Window.node_text`

```grace
pub fn node_text(self, id: str) -> str
```

Returns current rendered text content of element `#id`.

### `Window.node_prop`

```grace
pub fn node_prop(self, id: str, key: str) -> str
```

Returns property `key` of retained element `#id`.

### `Window.node_count`

```grace
pub fn node_count(self) -> i64
```

Returns total number of retained nodes currently mounted in this window.

### `Window.render_count`

```grace
pub fn render_count(self) -> i64
```

Returns total number of reactive render passes executed so far.

### `Window.active_animations`

```grace
pub fn active_animations(self) -> i64
```

Returns number of active in-flight property/spring animations.

### `Window.layout_json`

```grace
pub fn layout_json(self) -> str
```

Serializes the full laid-out retained tree (geometry, styles, text, animations) as JSON.

### `Window.render_ssr`

```grace
pub fn render_ssr(mut self) -> str
```

Renders the window's current reactive `ui { ... }` tree into a styled, responsive HTML5 fragment
(including deduplicated hover/focus CSS, real `<a href>` links, inline SVG canvases, and Shadow DOM WebViews).

### `Window.render_ssr_document`

```grace
pub fn render_ssr_document(mut self, js_url: str, wasm_url: str) -> str
```

Renders a complete standalone HTML5 document for the window's current route/state.
Pass non-empty `js_url` & `wasm_url` (e.g. `"/grace_web.js"`, `"/app.wasm"`) to enable progressive WASM hydration.

### `Route.layout`

```grace
pub fn layout(path: str) -> Route
```

Creates a layout route wrapping matched child routes rendered via `Outlet` or `@ctx.outlet()`.

### `Route.index`

```grace
pub fn index() -> Route
```

Creates an index route matching its parent layout's exact path.

### `Route.screen`

```grace
pub fn screen(path: str) -> Route
```

Creates a screen/page route (`"/docs/:slug"`, `"/posts/:id"`, `"/files/*rest"`).

### `Route.page`

```grace
pub fn page(path: str) -> Route
```

Alias for `Route.screen(path)`.

### `Route.tabs`

```grace
pub fn tabs(path: str) -> Route
```

Creates a multi-stack Tab Navigator container (each tab owns an independent stack & scroll state).

### `Route.stack`

```grace
pub fn stack(path: str) -> Route
```

Creates an explicit Stack Navigator container (keeps pushed screen entries alive for native push/pop/swipe-back).

### `Route.child`

```grace
pub fn child(self, child: Route) -> Route
```

Appends a child route to this layout, stack, or parent screen.

### `Route.tab`

```grace
pub fn tab(self, id: str, label: str, icon: str, child: Route) -> Route
```

Registers a named tab with its own independent navigation stack under a `Route.tabs(...)` node.

### `Route.id`

```grace
pub fn id(self, id: str) -> Route
```

Assigns an explicit stable route identifier.

### `Route.title`

```grace
pub fn title(self, title: str) -> Route
```

Sets the static title for this route (`<title>`, window title, or native navigation bar title).

### `Route.title_fn`

```grace
pub fn title_fn(self, cb: fn(RouteCtx) -> str) -> Route
```

Computes the title dynamically from the matched `RouteCtx` (params & loader data).

### `Route.description`

```grace
pub fn description(self, desc: str) -> Route
```

Sets the static HTML `<meta name="description">` for this route.

### `Route.description_fn`

```grace
pub fn description_fn(self, cb: fn(RouteCtx) -> str) -> Route
```

Computes the `<meta name="description">` dynamically from the matched `RouteCtx`.

### `Route.status`

```grace
pub fn status(self, code: i64) -> Route
```

Sets the default HTTP status code for live SSR rendering of this route (default `200`).

### `Route.presentation`

```grace
pub fn presentation(self, mode: str) -> Route
```

Sets native/web presentation mode: `"push"` (default), `"replace"`, `"modal"`, or `"sheet"`.

### `Route.view`

```grace
pub fn view(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the declarative UI view rendered when this route matches.

### `Route.pending`

```grace
pub fn pending(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the pending/skeleton view rendered while an uncached async `loader` is in flight.

### `Route.error_view`

```grace
pub fn error_view(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the error boundary view rendered if `ctx.set_error(...)` is called (inherited by children).

### `Route.not_found`

```grace
pub fn not_found(self, cb: fn(RouteCtx) -> UiNode) -> Route
```

Sets the 404 Not Found view rendered when no child route matches (inherited by children; sets HTTP 404).

### `Route.before_load`

```grace
pub fn before_load(self, cb: fn(RouteCtx)) -> Route
```

Registers a route guard executed top-down before loaders; may call `ctx.redirect(...)` or `ctx.set_error(...)`.

### `Route.loader`

```grace
pub fn loader(self, cb: fn(RouteCtx)) -> Route
```

Registers a per-route data loader (runs synchronously on SSR with automatic `#__grace-state` hydration,
and with SWR caching & `<Link>` hover preloading on client navigation).

### `Route.stale_ms`

```grace
pub fn stale_ms(self, ms: i64) -> Route
```

Sets the SWR loader cache freshness window in milliseconds (default `30000`; `0` always revalidates).

### `Route.prerender_param`

```grace
pub fn prerender_param(self, val: str) -> Route
```

Registers a concrete `:param` value for automatic SSG static prerendering of this dynamic route.

### `Route.prerender_path`

```grace
pub fn prerender_path(self, full_path: str) -> Route
```

Registers an explicit full URL path for automatic SSG static prerendering.

### `RouteCtx.path`

```grace
pub fn path(self) -> str
```

Returns the full matched normalized path (e.g. `"/docs/tour"`).

### `RouteCtx.full_path`

```grace
pub fn full_path(self) -> str
```

Returns the full URL including query string and hash.

### `RouteCtx.param`

```grace
pub fn param(self, name: str) -> str
```

Returns the URL-decoded dynamic `:param` or `*wildcard` matched along this route branch.

### `RouteCtx.param_i64`

```grace
pub fn param_i64(self, name: str, default_val: i64) -> i64
```

Parses matched `:param` as an `i64` (returning `default_val` if missing or invalid).

### `RouteCtx.param_f64`

```grace
pub fn param_f64(self, name: str, default_val: f64) -> f64
```

Parses matched `:param` as an `f64` (returning `default_val` if missing or invalid).

### `RouteCtx.param_bool`

```grace
pub fn param_bool(self, name: str, default_val: bool) -> bool
```

Parses matched `:param` as a `bool` (`"true"`/`"1"`/`"yes"`, else `default_val`).

### `RouteCtx.search`

```grace
pub fn search(self, key: str) -> str
```

Returns URL-decoded query/search parameter `key` (or `""`).

### `RouteCtx.search_or`

```grace
pub fn search_or(self, key: str, default_val: str) -> str
```

Returns URL-decoded query/search parameter `key` or `default_val` if absent/empty.

### `RouteCtx.search_i64`

```grace
pub fn search_i64(self, key: str, default_val: i64) -> i64
```

Parses query/search parameter `key` as an `i64` (or `default_val`).

### `RouteCtx.search_bool`

```grace
pub fn search_bool(self, key: str, default_val: bool) -> bool
```

Parses query/search parameter `key` as a `bool` (or `default_val`).

### `RouteCtx.hash`

```grace
pub fn hash(self) -> str
```

Returns the URL fragment without leading `#`.

### `RouteCtx.data`

```grace
pub fn data(self) -> str
```

Returns this route's cached or SSR-hydrated loader payload string (subscribes render pass).

### `RouteCtx.is_pending`

```grace
pub fn is_pending(self) -> bool
```

Returns `true` while this route's async loader is currently in flight.

### `RouteCtx.error`

```grace
pub fn error(self) -> str
```

Returns the error message if this route's guard or loader failed (or `""`).

### `RouteCtx.is_ssr`

```grace
pub fn is_ssr(self) -> bool
```

Returns `true` when executing during Server-Side Rendering / SSG.

### `RouteCtx.outlet`

```grace
pub fn outlet(self) -> UiNode
```

Renders the matched child route inside a layout (equivalent to placing `Outlet` inside `ui { ... }`).

### `RouteCtx.router`

```grace
pub fn router(self) -> Router
```

Returns the owning `Router`.

### `RouteCtx.set_data`

```grace
pub fn set_data(mut self, val: str)
```

Resolves this route's loader with `val` (populates SWR cache, embeds into `#__grace-state` during SSR, and re-renders).

### `RouteCtx.set_error`

```grace
pub fn set_error(mut self, err: str)
```

Marks this route as failed with `err`, activating the nearest `error_view` boundary.

### `RouteCtx.redirect`

```grace
pub fn redirect(mut self, url: str)
```

Redirects navigation to `url` (ideal inside `before_load` auth/route guards).

### `RouteCtx.navigate`

```grace
pub fn navigate(mut self, url: str)
```

Navigates to `url` by pushing onto the router.

### `RouteCtx.dismiss`

```grace
pub fn dismiss(mut self)
```

Dismisses an active `"modal"` / `"sheet"` route back to the underlying screen.

### `RouteCtx.set_title`

```grace
pub fn set_title(mut self, title: str)
```

Dynamically overrides the document/window title for this route.

### `RouteCtx.set_description`

```grace
pub fn set_description(mut self, desc: str)
```

Dynamically overrides the `<meta name="description">` for this route.

### `RouteCtx.set_status`

```grace
pub fn set_status(mut self, code: i64)
```

Dynamically overrides the live SSR HTTP status code (e.g. `404`).

### `RouteCtx.active_tab`

```grace
pub fn active_tab(self) -> str
```

Returns the active tab ID inside a `Route.tabs(...)` container (or `""`).

### `RouteCtx.tab_count`

```grace
pub fn tab_count(self) -> i64
```

Returns the number of tabs registered on this `Route.tabs(...)` container.

### `RouteCtx.tab_id`

```grace
pub fn tab_id(self, idx: i64) -> str
```

Returns the tab ID at index `idx`.

### `RouteCtx.tab_label`

```grace
pub fn tab_label(self, idx: i64) -> str
```

Returns the tab display label at index `idx`.

### `RouteCtx.tab_icon`

```grace
pub fn tab_icon(self, idx: i64) -> str
```

Returns the tab icon name at index `idx`.

### `RouteCtx.tab_href`

```grace
pub fn tab_href(self, idx: i64) -> str
```

Returns the current URL of tab `idx` (preserving its stack path or root path).

### `RouteCtx.select_tab`

```grace
pub fn select_tab(mut self, id: str)
```

Switches to tab `id` (preserving its stack; selecting the active tab pops it to root).

### `RouteCtx.stack_depth`

```grace
pub fn stack_depth(self) -> i64
```

Returns the active screen stack depth (`1` at root, `> 1` when screens are pushed).

### `RouteCtx.can_pop`

```grace
pub fn can_pop(self) -> bool
```

Returns `true` if `pop()` can pop a pushed screen or dismiss an active modal.

### `RouteCtx.pop`

```grace
pub fn pop(mut self)
```

Pops the top screen on the active stack (or dismisses an active modal / navigates back).

### `RouteCtx.is_modal`

```grace
pub fn is_modal(self) -> bool
```

Returns `true` if this route is presented as a `"modal"` or `"sheet"`.

### `RouteCtx.presentation`

```grace
pub fn presentation(self) -> str
```

Returns this route's presentation mode (`"push"`, `"replace"`, `"modal"`, or `"sheet"`).

### `Router.new`

```grace
pub fn new(initial_path: str) -> Router
```

Creates a reactive router initialized at `initial_path` (on `--target web`, automatically reads
the current browser URL; during CLI/SSR, honors `GRACE_SSR_PATH` if set).

### `Router.from_routes`

```grace
pub fn from_routes(root: Route) -> Router
```

Creates a declarative router driven by route tree `root` (auto-reads browser URL on Web).

### `Router.set_root`

```grace
pub fn set_root(mut self, root: Route)
```

Attaches a declarative `Route` tree to this router.

### `Router.render_view`

```grace
pub fn render_view(mut self) -> UiNode
```

Renders the active matched declarative route tree (including nested `Outlet`s, `Tabs`, `Stack`,
`modal`/`sheet` overlays, `pending`, `error_view`, and `not_found` boundaries).

### `Router.preload`

```grace
pub fn preload(mut self, url: str)
```

Preloads loaders for `url` into the route SWR cache (also triggered automatically on `<Link>` hover).

### `Router.set_preload`

```grace
pub fn set_preload(mut self, mode: str)
```

Configures `<Link>` hover preloading mode: `"intent"` (default) or `"off"`.

### `Router.invalidate`

```grace
pub fn invalidate(mut self)
```

Invalidates all cached route loader entries and re-runs active matched loaders.

### `Router.select_tab`

```grace
pub fn select_tab(mut self, tab_id: str)
```

Switches to tab `tab_id` in the active `Route.tabs(...)` container (tapping active tab pops to root).

### `Router.active_tab`

```grace
pub fn active_tab(self) -> str
```

Returns the currently active tab ID (subscribes render pass).

### `Router.pop`

```grace
pub fn pop(mut self)
```

Pops the top pushed screen from the active stack (or dismisses an active modal / navigates back).

### `Router.dismiss`

```grace
pub fn dismiss(mut self)
```

Dismisses an active `"modal"` / `"sheet"` route back to the underlying background route.

### `Router.is_modal`

```grace
pub fn is_modal(self) -> bool
```

Returns `true` if a `"modal"` or `"sheet"` route is currently presented over the background route.

### `Router.stack_depth`

```grace
pub fn stack_depth(self) -> i64
```

Returns the current navigation stack depth (including deep-link reconstructed entries).

### `Router.scroll_x`

```grace
pub fn scroll_x(self) -> f64
```

Returns the restored horizontal scroll offset of the current history entry.

### `Router.scroll_y`

```grace
pub fn scroll_y(self) -> f64
```

Returns the restored vertical scroll offset of the current history entry.

### `Router.path`

```grace
pub fn path(self) -> str
```

Returns the current normalized path without query or hash (e.g. `"/docs/tour"`), subscribing the active render pass.

### `Router.peek_path`

```grace
pub fn peek_path(self) -> str
```

Returns the current normalized path without subscribing the active render pass.

### `Router.full_path`

```grace
pub fn full_path(self) -> str
```

Returns the full current route including query and hash (e.g. `"/stdlib?q=tls#top"`), subscribing the active render pass.

### `Router.query_raw`

```grace
pub fn query_raw(self) -> str
```

Returns the raw query string without leading `?`, subscribing the active render pass.

### `Router.query`

```grace
pub fn query(self, key: str) -> str
```

Returns the URL-decoded value of query parameter `key` (or `""` if absent), subscribing the active render pass.

### `Router.hash`

```grace
pub fn hash(self) -> str
```

Returns the URL fragment without leading `#` (or `""`), subscribing the active render pass.

### `Router.push`

```grace
pub fn push(mut self, url: str)
```

Navigates to `url`, pushing a new history entry and syncing `window.history.pushState` on Web.

### `Router.replace`

```grace
pub fn replace(mut self, url: str)
```

Replaces the current route with `url` (`window.history.replaceState` on Web) without adding a history entry.

### `Router.back`

```grace
pub fn back(mut self)
```

Navigates one step backward in history if possible.

### `Router.forward`

```grace
pub fn forward(mut self)
```

Navigates one step forward in history if possible.

### `Router.can_back`

```grace
pub fn can_back(self) -> bool
```

Returns `true` if `back()` can navigate to a previous entry.

### `Router.can_forward`

```grace
pub fn can_forward(self) -> bool
```

Returns `true` if `forward()` can navigate to a next entry.

### `Router.matches`

```grace
pub fn matches(self, pattern: str) -> bool
```

Returns `true` if the current path matches `pattern` (exact `"/stdlib"`, dynamic `"/docs/:slug"`,
or wildcard `"/docs/*"`). Subscribes the active render pass.

### `Router.param`

```grace
pub fn param(self, pattern: str, name: str) -> str
```

Extracts URL-decoded dynamic segment `name` from the current path matched against `pattern`
(e.g. `router.param("/docs/:slug", "slug")` -> `"tour"`), or `""` if unmatched. Subscribes the active render pass.

### `Router.route`

```grace
pub fn route(mut self, path: str)
```

Registers a static route path for Static Site Generation (`grace web build` / `app.prerender`).

### `Router.route_count`

```grace
pub fn route_count(self) -> i64
```

Returns the number of registered static prerender routes.

### `Router.route_at`

```grace
pub fn route_at(self, idx: i64) -> str
```

Returns the registered static prerender route at index `idx` (or `""`).

### `Router.on_change`

```grace
pub fn on_change(mut self, cb: fn(str))
```

Registers a listener invoked with the new normalized path whenever navigation occurs.

### `Signal.new`

```grace
pub fn new(initial: i64) -> Signal
```

Creates a reactive signal initialized with `initial`.

### `Signal.from_f64`

```grace
pub fn from_f64(initial: f64) -> Signal
```

Creates a reactive floating-point signal initialized with `initial`.

### `Signal.from_bool`

```grace
pub fn from_bool(initial: bool) -> Signal
```

Creates a reactive boolean signal initialized with `initial`.

### `Signal.get`

```grace
pub fn get(self) -> i64
```

Reads the signal's `i64` value and subscribes the active render pass.

### `Signal.get_f64`

```grace
pub fn get_f64(self) -> f64
```

Reads the signal's `f64` value and subscribes the active render pass.

### `Signal.get_bool`

```grace
pub fn get_bool(self) -> bool
```

Reads the signal's `bool` value and subscribes the active render pass.

### `Signal.set`

```grace
pub fn set(mut self, val: i64)
```

Updates the `i64` value and schedules a batched UI update if changed.

### `Signal.set_f64`

```grace
pub fn set_f64(mut self, val: f64)
```

Updates the `f64` value and schedules a batched UI update if changed.

### `Signal.set_bool`

```grace
pub fn set_bool(mut self, val: bool)
```

Updates the `bool` value and schedules a batched UI update if changed.

### `Signal.add`

```grace
pub fn add(mut self, delta: i64) -> i64
```

Adds `delta` to the signal value, returning the new value.

### `Signal.toggle`

```grace
pub fn toggle(mut self) -> bool
```

Flips a boolean signal (`0 <-> 1`), returning the new boolean value.

### `Signal.peek`

```grace
pub fn peek(self) -> i64
```

Reads the `i64` value without registering a reactive subscription.

### `Signal.on_change`

```grace
pub fn on_change(mut self, cb: fn(i64))
```

Registers a change listener invoked whenever the signal's value changes.

### `StrSignal.new`

```grace
pub fn new(initial: str) -> StrSignal
```

Creates a reactive string signal initialized with `initial`.

### `StrSignal.get`

```grace
pub fn get(self) -> str
```

Reads the string value and subscribes the active render pass.

### `StrSignal.set`

```grace
pub fn set(mut self, val: str)
```

Updates the string value and schedules a batched UI update if changed.

### `StrSignal.peek`

```grace
pub fn peek(self) -> str
```

Reads the string value without registering a reactive subscription.

### `StrSignal.len`

```grace
pub fn len(self) -> i64
```

Returns byte length of the current string value.

### `StrSignal.on_change`

```grace
pub fn on_change(mut self, cb: fn(str))
```

Registers a change listener invoked whenever the string changes.

### `UiCanvas.width`

```grace
pub fn width(self) -> f64
```

Returns canvas logical width.

### `UiCanvas.height`

```grace
pub fn height(self) -> f64
```

Returns canvas logical height.

### `UiCanvas.clear`

```grace
pub fn clear(mut self, color: Color)
```

Fills the entire canvas with `color`.

### `UiCanvas.fill_rect`

```grace
pub fn fill_rect(mut self, x: f64, y: f64, w: f64, h: f64, color: Color)
```

Draws a filled rectangle.

### `UiCanvas.stroke_rect`

```grace
pub fn stroke_rect(mut self, x: f64, y: f64, w: f64, h: f64, line_w: f64, color: Color)
```

Draws a stroked rectangle outline.

### `UiCanvas.fill_rounded_rect`

```grace
pub fn fill_rounded_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, color: Color)
```

Draws a filled rounded rectangle.

### `UiCanvas.stroke_rounded_rect`

```grace
pub fn stroke_rounded_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, line_w: f64, color: Color)
```

Draws a stroked rounded rectangle outline.

### `UiCanvas.fill_circle`

```grace
pub fn fill_circle(mut self, cx: f64, cy: f64, r: f64, color: Color)
```

Draws a filled circle centered at `(cx, cy)`.

### `UiCanvas.stroke_circle`

```grace
pub fn stroke_circle(mut self, cx: f64, cy: f64, r: f64, line_w: f64, color: Color)
```

Draws a stroked circle outline.

### `UiCanvas.line`

```grace
pub fn line(mut self, x1: f64, y1: f64, x2: f64, y2: f64, line_w: f64, color: Color)
```

Draws a line segment from `(x1, y1)` to `(x2, y2)`.

### `UiCanvas.fill_gradient_rect`

```grace
pub fn fill_gradient_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, c1: Color, c2: Color, angle_deg: f64)
```

Draws a rounded rectangle filled with a linear gradient from `c1` to `c2` at `angle_deg`.

### `UiCanvas.fill_text`

```grace
pub fn fill_text(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
```

Draws anti-aliased text at `(x, y)` using the platform font engine (Pango / CoreText).

### `UiCanvas.fill_text_mono`

```grace
pub fn fill_text_mono(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
```

Draws bold monospace text left-aligned at `(x, y)`.

### `UiCanvas.fill_text_mono_right`

```grace
pub fn fill_text_mono_right(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
```

Draws bold monospace text right-aligned with right edge at `(x, y)`.

### `UiCanvas.begin_path`

```grace
pub fn begin_path(mut self)
```

Starts a new vector path.

### `UiCanvas.move_to`

```grace
pub fn move_to(mut self, x: f64, y: f64)
```

Moves path cursor to `(x, y)`.

### `UiCanvas.line_to`

```grace
pub fn line_to(mut self, x: f64, y: f64)
```

Adds a straight line segment to `(x, y)`.

### `UiCanvas.close_path`

```grace
pub fn close_path(mut self)
```

Closes the current vector path.

### `UiCanvas.fill_path`

```grace
pub fn fill_path(mut self, color: Color)
```

Fills the current vector path with `color`.

### `UiCanvas.stroke_path`

```grace
pub fn stroke_path(mut self, line_w: f64, color: Color)
```

Strokes the current vector path with `line_w` and `color`.

### `UiCanvas.save`

```grace
pub fn save(mut self)
```

Pushes the current transform & clip state onto the canvas stack.

### `UiCanvas.restore`

```grace
pub fn restore(mut self)
```

Restores the previously saved canvas state.

### `UiCanvas.translate`

```grace
pub fn translate(mut self, dx: f64, dy: f64)
```

Translates the canvas coordinate origin by `(dx, dy)`.

### `UiCanvas.scale`

```grace
pub fn scale(mut self, sx: f64, sy: f64)
```

Scales the canvas coordinate system by `(sx, sy)`.

### `UiCanvas.rotate`

```grace
pub fn rotate(mut self, rad: f64)
```

Rotates the canvas coordinate system by `rad` radians.

### `UiEvent.kind`

```grace
pub fn kind(self) -> str
```

Returns event kind (`"click"`, `"keydown"`, `"keyup"`, `"hover"`, `"scroll"`, `"change"`, `"submit"`, `"message"`).

### `UiEvent.target_id`

```grace
pub fn target_id(self) -> str
```

Returns `#id` of the target element (or `""`).

### `UiEvent.key`

```grace
pub fn key(self) -> str
```

Returns normalized key name (e.g. `"Enter"`, `"Escape"`, `"Tab"`, `"ArrowUp"`, `"a"`).

### `UiEvent.text`

```grace
pub fn text(self) -> str
```

Returns text payload associated with the event (typed text, WebView message, etc.).

### `UiEvent.x`

```grace
pub fn x(self) -> f64
```

Returns pointer `x` coordinate in logical pixels.

### `UiEvent.y`

```grace
pub fn y(self) -> f64
```

Returns pointer `y` coordinate in logical pixels.

### `UiEvent.dx`

```grace
pub fn dx(self) -> f64
```

Returns horizontal delta (e.g. scroll wheel `dx`).

### `UiEvent.dy`

```grace
pub fn dy(self) -> f64
```

Returns vertical delta (e.g. scroll wheel `dy`).

### `UiEvent.mods`

```grace
pub fn mods(self) -> i64
```

Returns modifier key bitmask (`MOD_SHIFT | MOD_CTRL | MOD_ALT | MOD_META`).

### `UiEvent.ctrl`

```grace
pub fn ctrl(self) -> bool
```

Returns `true` if Control modifier is held.

### `UiEvent.shift`

```grace
pub fn shift(self) -> bool
```

Returns `true` if Shift modifier is held.

### `UiEvent.alt`

```grace
pub fn alt(self) -> bool
```

Returns `true` if Alt/Option modifier is held.

### `UiEvent.meta`

```grace
pub fn meta(self) -> bool
```

Returns `true` if Super/Command modifier is held.

