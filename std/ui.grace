//! Grace Native Cross-Platform UI Framework (`std.ui`).
//!
//! Zero-JS-VM, zero-GC, zero-external-toolchain native UI powered by Grace's compile-time
//! `ui { ... }` DSL, order-independent zero-parsing `Style` & `Color` builders, Flexbox + CSS Grid
//! layout, fine-grained reactive signals, frame-clock spring/easing animations, 2D Canvas, and
//! native WebView embedding:
//!
//! - **Linux:** GDK 4 / GTK 4 + GPU-accelerated GSK scene graph + Pango/Cairo + lazy WebKitGTK 6.0 (pure C `dlopen`)
//! - **macOS:** AppKit + QuartzCore (`CALayer`) + CoreGraphics/CoreText + `WKWebView` (pure C ObjC runtime `dlopen`)
//! - **Web (`--target web`):** WebAssembly (`wasm32-wasi` reactor, ~110 KB) + zero-dependency Browser DOM, HiDPI Canvas2D & `<iframe>` WebView IPC
//! - **Headless:** Deterministic layout, event simulation, animation stepping & JSON tree snapshots for `grace test`

use std.web.{UiNode}

/// Modifier key bitmask: Shift.
pub const MOD_SHIFT: i64 = 1
/// Modifier key bitmask: Control.
pub const MOD_CTRL: i64  = 2
/// Modifier key bitmask: Alt / Option.
pub const MOD_ALT: i64   = 4
/// Modifier key bitmask: Super / Command.
pub const MOD_META: i64  = 8

/// Zero-allocation packed RGBA color value (`Color.hex(0x6366f1)`, `Color.rgba(...)`, `Color.parse(...)`).
pub struct Color

impl Color {
    /// Creates an opaque sRGB color from a 24-bit hex integer (`0xRRGGBB`).
    pub fn hex(rgb: i64) -> Color
    /// Creates an sRGB color with alpha from a 32-bit hex integer (`0xRRGGBBAA`).
    pub fn hexa(rgba: i64) -> Color
    /// Creates an opaque sRGB color from channel values in `0..255`.
    pub fn rgb(r: i64, g: i64, b: i64) -> Color
    /// Creates an sRGB color from `r, g, b` (`0..255`) and alpha `a` (`0.0..1.0`).
    pub fn rgba(r: i64, g: i64, b: i64, a: f64) -> Color
    /// Parses an arbitrary CSS color string (`"#rgb"`, `"#rrggbb"`, `"#rrggbbaa"`, `"rgb(...)"`, `"rgba(...)"`).
    pub fn parse(s: str) -> Color
    /// Returns opaque white (`#ffffff`).
    pub fn white() -> Color
    /// Returns opaque black (`#000000`).
    pub fn black() -> Color
    /// Returns fully transparent black.
    pub fn transparent() -> Color
    /// Returns a copy of this color with alpha set to `a` (`0.0..1.0`).
    pub fn alpha(self, a: f64) -> Color
}

/// Order-independent, immutable, zero-parsing style value passed via `style:` on any `ui { ... }` element.
///
/// Unlike order-sensitive modifier chains, `p()`/`padding` is always inside the box and `m()`/`margin`
/// is always outside, while `bg`, `radius`, `border`, and `shadow` always composite in the correct
/// order regardless of method call sequence. Every builder method returns a new immutable `Style`.
pub struct Style

impl Style {
    /// Creates an empty style with no properties set.
    pub fn new() -> Style
    /// Returns a new style combining `self` with every explicitly set field from `other` (which wins).
    pub fn merge(self, other: Style) -> Style

    // --- Sizing ---

    /// Sets fixed logical width in pixels.
    pub fn w(self, px: f64) -> Style
    /// Sets fixed logical height in pixels.
    pub fn h(self, px: f64) -> Style
    /// Sets both fixed width and height in logical pixels.
    pub fn size(self, w: f64, h: f64) -> Style
    /// Sets width as a percentage (`0.0..100.0`) of parent available width.
    pub fn w_pct(self, pct: f64) -> Style
    /// Sets height as a percentage (`0.0..100.0`) of parent available height.
    pub fn h_pct(self, pct: f64) -> Style
    /// Sets width to `100%` of parent available width.
    pub fn w_full(self) -> Style
    /// Sets height to `100%` of parent available height.
    pub fn h_full(self) -> Style
    /// Sets both width and height to `100%` of parent available space.
    pub fn fill(self) -> Style
    /// Sets minimum logical width in pixels.
    pub fn min_w(self, px: f64) -> Style
    /// Sets maximum logical width in pixels.
    pub fn max_w(self, px: f64) -> Style
    /// Sets minimum logical height in pixels.
    pub fn min_h(self, px: f64) -> Style
    /// Sets maximum logical height in pixels.
    pub fn max_h(self, px: f64) -> Style

    // --- Inner Padding & Outer Margin (Order-Independent) ---

    /// Sets uniform inner padding on all four sides in pixels.
    pub fn p(self, px: f64) -> Style
    /// Sets horizontal (left & right) inner padding in pixels.
    pub fn px(self, px: f64) -> Style
    /// Sets vertical (top & bottom) inner padding in pixels.
    pub fn py(self, px: f64) -> Style
    /// Sets top inner padding in pixels.
    pub fn pt(self, px: f64) -> Style
    /// Sets right inner padding in pixels.
    pub fn pr(self, px: f64) -> Style
    /// Sets bottom inner padding in pixels.
    pub fn pb(self, px: f64) -> Style
    /// Sets left inner padding in pixels.
    pub fn pl(self, px: f64) -> Style
    /// Sets uniform outer margin on all four sides in pixels.
    pub fn m(self, px: f64) -> Style
    /// Sets horizontal (left & right) outer margin in pixels.
    pub fn mx(self, px: f64) -> Style
    /// Sets vertical (top & bottom) outer margin in pixels.
    pub fn my(self, px: f64) -> Style
    /// Sets top outer margin in pixels.
    pub fn mt(self, px: f64) -> Style
    /// Sets right outer margin in pixels.
    pub fn mr(self, px: f64) -> Style
    /// Sets bottom outer margin in pixels.
    pub fn mb(self, px: f64) -> Style
    /// Sets left outer margin in pixels.
    pub fn ml(self, px: f64) -> Style
    /// Sets left outer margin in `em` units (scales cleanly with `font_size` in CSS and native).
    pub fn ml_em(self, em: f64) -> Style
    /// Sets fluid horizontal padding (`clamp(min_px, vw_pct * vw, max_px)`).
    pub fn px_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
    /// Sets fluid top padding (`clamp(min_px, vw_pct * vw, max_px)`).
    pub fn pt_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
    /// Sets fluid bottom padding (`clamp(min_px, vw_pct * vw, max_px)`).
    pub fn pb_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
    /// Sets fluid gap (`clamp(min_px, vw_pct * vw, max_px)`).
    pub fn gap_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
    /// Makes this element sticky at `top_px` when scrolling on the web (no-op on desktop).
    pub fn sticky(self, top_px: f64) -> Style

    // --- Layout, Flexbox & Positioning (No Scope Restrictions) ---

    /// Sets spacing between children along both axes in pixels.
    pub fn gap(self, px: f64) -> Style
    /// Sets horizontal and vertical child spacing independently in pixels.
    pub fn gap_xy(self, gx: f64, gy: f64) -> Style
    /// Sets flex grow factor with `0` basis (`flex: grow 1 0px`).
    pub fn flex(self, grow: f64) -> Style
    /// Sets flex grow factor while keeping intrinsic basis.
    pub fn grow(self, v: f64) -> Style
    /// Sets flex shrink factor (`0.0` prevents shrinking).
    pub fn shrink(self, v: f64) -> Style
    /// Arranges children horizontally in a row.
    pub fn row(self) -> Style
    /// Arranges children vertically in a column.
    pub fn col(self) -> Style
    /// Enables multi-line flex wrapping.
    pub fn wrap(self) -> Style
    /// Sets main-axis distribution (`"start"`, `"center"`, `"end"`, `"between"`, `"around"`, `"evenly"`).
    pub fn justify(self, mode: str) -> Style
    /// Sets cross-axis alignment (`"stretch"`, `"start"`, `"center"`, `"end"`).
    pub fn items(self, mode: str) -> Style
    /// Overrides parent cross-axis alignment for this element (`"auto"`, `"stretch"`, `"start"`, `"center"`, `"end"`).
    pub fn align_self(self, mode: str) -> Style
    /// Centers children on both main and cross axes.
    pub fn center(self) -> Style
    /// Positions this element absolutely relative to its parent bounds.
    pub fn absolute(self) -> Style
    /// Positions this element in normal flow (default).
    pub fn relative(self) -> Style
    /// Sets top offset in pixels for absolute positioning.
    pub fn top(self, px: f64) -> Style
    /// Sets right offset in pixels for absolute positioning.
    pub fn right(self, px: f64) -> Style
    /// Sets bottom offset in pixels for absolute positioning.
    pub fn bottom(self, px: f64) -> Style
    /// Sets left offset in pixels for absolute positioning.
    pub fn left(self, px: f64) -> Style
    /// Sets all four offsets (`top`, `right`, `bottom`, `left`) in pixels.
    pub fn inset(self, px: f64) -> Style
    /// Sets stacking order (`z_index > 0` composites cleanly above native WebViews).
    pub fn z_index(self, z: i64) -> Style
    /// Hides or shows this element (`display: none` when `true`).
    pub fn hidden(self, v: bool) -> Style
    /// Clips child content to this element's rounded bounds.
    pub fn overflow_hidden(self) -> Style
    /// Enables vertical scrolling with native overlay scrollbar.
    pub fn overflow_scroll(self) -> Style
    /// Enables horizontal scrolling for wide code blocks and tables on mobile viewports.
    pub fn overflow_x_scroll(self) -> Style
    /// Shows pointing-hand cursor on hover.
    pub fn cursor_pointer(self) -> Style
    /// Ignores pointer hit-testing on this element.
    pub fn pointer_none(self) -> Style

    // --- Visuals, Borders, Gradients & Shadows ---

    /// Sets solid background fill color.
    pub fn bg(self, c: Color) -> Style
    /// Sets a linear gradient fill (`angle_deg` clockwise from top: `90` right, `135` bottom-right, `180` down).
    pub fn bg_gradient(self, angle_deg: f64, from: Color, to: Color) -> Style
    /// Sets foreground text / accent color (inherited by descendant `Text` nodes).
    pub fn color(self, c: Color) -> Style
    /// Sets corner radius in logical pixels.
    pub fn radius(self, px: f64) -> Style
    /// Sets full pill / circular corner radius (`min(w, h) / 2`).
    pub fn radius_full(self) -> Style
    /// Sets uniform border width and color on all four sides.
    pub fn border(self, width: f64, c: Color) -> Style
    /// Sets top border width and color.
    pub fn border_t(self, width: f64, c: Color) -> Style
    /// Sets right border width and color.
    pub fn border_r(self, width: f64, c: Color) -> Style
    /// Sets bottom border width and color.
    pub fn border_b(self, width: f64, c: Color) -> Style
    /// Sets left border width and color.
    pub fn border_l(self, width: f64, c: Color) -> Style
    /// Updates border color without changing border widths.
    pub fn border_color(self, c: Color) -> Style
    /// Sets a custom outset drop shadow (`x`, `y`, `blur`, `color`).
    pub fn shadow(self, x: f64, y: f64, blur: f64, c: Color) -> Style
    /// Applies a subtle small elevation drop shadow.
    pub fn shadow_sm(self) -> Style
    /// Applies a medium card drop shadow.
    pub fn shadow_md(self) -> Style
    /// Applies a pronounced elevated drop shadow.
    pub fn shadow_lg(self) -> Style
    /// Removes any drop shadow.
    pub fn shadow_none(self) -> Style

    // --- Typography ---

    /// Sets font size in logical pixels.
    pub fn font_size(self, px: f64) -> Style
    /// Sets fluid font size (`clamp(min_px, vw_pct * vw, max_px)`).
    pub fn font_size_clamp(self, min_px: f64, vw_pct: f64, max_px: f64) -> Style
    /// Sets numeric font weight (`100..900`, e.g. `400`, `500`, `600`, `700`, `800`, `900`).
    pub fn font_weight(self, w: i64) -> Style
    /// Shorthand for `font_weight(900)`.
    pub fn black(self) -> Style
    /// Shorthand for `font_weight(800)`.
    pub fn extrabold(self) -> Style
    /// Shorthand for `font_weight(700)`.
    pub fn bold(self) -> Style
    /// Shorthand for `font_weight(600)`.
    pub fn semibold(self) -> Style
    /// Shorthand for `font_weight(500)`.
    pub fn medium(self) -> Style
    /// Sets letter spacing in `em` units (e.g. `-0.05` for tight display tracking, `0.08` for kickers).
    pub fn letter_spacing(self, em: f64) -> Style
    /// Sets line height multiplier (e.g. `0.85` for monumental display type, `1.65` for body copy).
    pub fn line_height(self, mul: f64) -> Style
    /// Selects the platform monospace font family.
    pub fn mono(self) -> Style
    /// Selects the platform sans-serif UI font family.
    pub fn sans(self) -> Style
    /// Sets horizontal text alignment (`"left"`, `"center"`, `"right"`).
    pub fn text_align(self, align: str) -> Style
    /// Truncates single-line text with an ellipsis when exceeding width.
    pub fn truncate(self) -> Style

    // --- Transforms & Motion ---

    /// Sets layer opacity (`0.0..1.0`).
    pub fn opacity(self, a: f64) -> Style
    /// Sets uniform scale transform around element center.
    pub fn scale(self, v: f64) -> Style
    /// Sets 2D translation offset in pixels.
    pub fn translate(self, x: f64, y: f64) -> Style
    /// Sets clockwise rotation around element center in degrees.
    pub fn rotate(self, deg: f64) -> Style
    /// Enables cubic ease-out property transitions with duration `ms`.
    pub fn transition(self, ms: f64) -> Style
    /// Enables spring-physics property transitions with `stiffness` and `damping`.
    pub fn spring(self, stiffness: f64, damping: f64) -> Style

    // --- Built-in State & Theme Overrides ---

    /// Applies `st` when the pointer hovers over this element.
    pub fn hover(self, st: Style) -> Style
    /// Applies `st` while this element is actively pressed.
    pub fn active(self, st: Style) -> Style
    /// Applies `st` while this element holds keyboard focus.
    pub fn focus(self, st: Style) -> Style
    /// Applies `st` when dark mode is active.
    pub fn dark(self, st: Style) -> Style
    /// Applies `st` when light mode is active.
    pub fn light(self, st: Style) -> Style
}

/// Native cross-platform desktop application runtime (`App.new(name)`).
pub struct App

impl App {
    /// Creates a new native UI application instance.
    pub fn new(name: str) -> App
    /// Creates and registers a native window owned by this application.
    pub fn window(mut self, title: str, width: i64, height: i64) -> Window
    /// Sets application color theme (`"system"`, `"dark"`, or `"light"`).
    pub fn set_theme(mut self, mode: str)
    /// Returns `true` if dark mode is currently active (live OS appearance when `"system"`).
    pub fn is_dark(self) -> bool
    /// Reads UTF-8 text from the OS clipboard (`GdkClipboard` / `NSPasteboard`).
    pub fn clipboard_get(self) -> str
    /// Writes UTF-8 text to the OS clipboard.
    pub fn clipboard_set(mut self, text: str)
    /// Opens `url` in the system's default web browser.
    pub fn open_url(self, url: str) -> bool
    /// Returns the active platform backend (`"gtk4"`, `"appkit"`, `"web"`, `"ssr"`, or `"headless"`).
    pub fn backend(self) -> str
    /// Returns `true` when running in Server-Side Rendering / Static Site Generation mode.
    pub fn is_ssr(self) -> bool
    /// Returns `true` if the native WebView engine (`WebKitGTK 6.0` / `WKWebView` / browser `<iframe>`) is available.
    pub fn is_webview_available(self) -> bool
    /// Schedules a repeating main-thread timer firing every `ms` milliseconds. Returns timer ID.
    pub fn on_interval(mut self, ms: i64, cb: fn()) -> i64
    /// Schedules a one-shot main-thread timer firing after `ms` milliseconds. Returns timer ID.
    pub fn after(mut self, ms: i64, cb: fn()) -> i64
    /// Cancels an active timer by ID.
    pub fn cancel_timer(mut self, id: i64)
    /// Runs the native OS GUI event loop until all windows close or `quit()` is called.
    /// In SSR/SSG mode (`GRACE_SSR_OUT`), prerenders all registered routes to static HTML and exits.
    pub fn run(mut self) -> i64
    /// Runs `frames` deterministic headless frames of `dt_ms` milliseconds each (ideal for tests).
    pub fn run_frames(mut self, frames: i64, dt_ms: i64) -> i64
    /// Prerenders all routes registered on the active `Router` (or `"/"`) into static HTML files in `out_dir`.
    /// When `js_url` and `wasm_url` are non-empty, appends progressive WASM hydration scripts.
    /// Returns the number of HTML pages written, or `-1` on error.
    pub fn prerender(mut self, out_dir: str, js_url: str, wasm_url: str) -> i64
    /// Sets an optional base URL (e.g. `"http://127.0.0.1:3000"`) prepended to relative `fetch` / `.rpc()` URLs.
    pub fn set_api_base(mut self, base_url: str)
    /// Performs a non-blocking HTTP request (`method`, `url`, `body`, `content_type`) across Web (`window.fetch`),
    /// Desktop (background HTTP thread), and Headless tests, invoking `cb(status, response_body)` on the UI thread.
    pub fn fetch(mut self, method: str, url: str, body: str, content_type: str, cb: fn(i64, str))
    /// Convenience non-blocking HTTP GET invoking `cb(status, response_body)` on completion.
    pub fn fetch_get(mut self, url: str, cb: fn(i64, str))
    /// Convenience non-blocking HTTP POST (`application/json`) invoking `cb(status, response_body)` on completion.
    pub fn fetch_post(mut self, url: str, body: str, cb: fn(i64, str))
    /// Stores a key/value payload embedded into SSR HTML (`<script id="__grace-state">`) for zero-flash WASM hydration.
    pub fn set_ssr_data(mut self, key: str, val: str)
    /// Reads hydrated SSR state for `key` (returns `""` if absent). Works identically during SSR and after browser hydration.
    pub fn get_ssr_data(self, key: str) -> str
    /// Returns `true` if hydrated SSR state contains `key`.
    pub fn has_ssr_data(self, key: str) -> bool
    /// Clears all per-request SSR state entries.
    pub fn clear_ssr_data(mut self)
    /// Registers a per-request SSR loader hook invoked with the incoming URL before rendering each live SSR response.
    pub fn on_ssr(mut self, cb: fn(str))
    /// Starts a live full-stack HTTP server on `port` serving static assets from `static_dir`,
    /// dispatching `POST /_rpc/<fn>` for all `@server` functions, and live-SSR rendering every route.
    pub fn serve(mut self, port: i64, static_dir: str) -> i64
    /// Starts the live full-stack SSR + RPC server on a background thread (pass `0` for an ephemeral port). Returns bound port.
    pub fn start_server_bg(mut self, port: i64, static_dir: str) -> i64
    /// Stops a background full-stack server started with `start_server_bg`.
    pub fn stop_server(mut self)
    /// Exits the application event loop cleanly.
    pub fn quit(mut self)
}

/// Native top-level window hosting a Grace reactive `ui { ... }` view tree.
pub struct Window

impl Window {
    /// Updates the window title bar text (and browser `document.title` / SSR `<title>`).
    pub fn set_title(mut self, title: str)
    /// Sets the HTML `<meta name="description">` emitted during SSR/SSG and synced in the browser.
    pub fn set_description(mut self, desc: str)
    /// Sets the HTTP response status code (default `200`) used when rendering this window in live SSR server mode (e.g. `404`).
    pub fn set_status(mut self, code: i64)
    /// Associates a `Router` explicitly with this window for `<Link>` navigation and SSR prerendering.
    pub fn set_router(mut self, router: Router)
    /// Mounts a declarative `Router` on this window (sets the router and binds `win.render` to `router.render_view()`).
    pub fn mount_router(mut self, router: Router)
    /// Resizes the window client area to `width x height` logical pixels.
    pub fn set_size(mut self, width: i64, height: i64)
    /// Sets minimum logical window dimensions.
    pub fn min_size(mut self, width: i64, height: i64)
    /// Sets maximum logical window dimensions.
    pub fn max_size(mut self, width: i64, height: i64)
    /// Enables or disables user window resizing.
    pub fn set_resizable(mut self, resizable: bool)
    /// Enables or disables OS window decorations.
    pub fn set_decorated(mut self, decorated: bool)
    /// Sets titlebar style (`"default"`, `"unified"`, or `"hidden"`).
    pub fn set_titlebar_style(mut self, style: str)
    /// Returns current logical window width.
    pub fn width(self) -> i64
    /// Returns current logical window height.
    pub fn height(self) -> i64
    /// Returns display HiDPI backing scale factor (e.g. `1.0`, `1.5`, `2.0`).
    pub fn scale(self) -> f64
    /// Returns `true` if dark mode is active for this window.
    pub fn is_dark(self) -> bool
    /// Overrides this window's color theme (`"system"`, `"dark"`, or `"light"`).
    pub fn set_theme(mut self, mode: str)
    /// Binds the reactive root view builder (`|| { ui { ... } }`).
    /// Every `Signal` / `StrSignal` read inside `builder` automatically triggers batched updates.
    pub fn render(mut self, builder: fn() -> UiNode)
    /// Manually marks the window dirty for re-render and repaint on the next frame.
    pub fn invalidate(mut self)
    /// Moves keyboard focus to the element with matching `#id`.
    pub fn set_focus(mut self, id: str)
    /// Programmatically scrolls the `ScrollView` with matching `#id` to `(x, y)`.
    pub fn scroll_to(mut self, id: str, x: f64, y: f64)
    /// Navigates the embedded `<WebView#id>` to `url`.
    pub fn webview_load_url(mut self, id: str, url: str)
    /// Loads inline HTML string into the embedded `<WebView#id>` with `base_url`.
    pub fn webview_load_html(mut self, id: str, html: str, base_url: str)
    /// Evaluates JavaScript inside the embedded `<WebView#id>`.
    pub fn webview_eval_js(mut self, id: str, js: str)
    /// Navigates the embedded `<WebView#id>` back in history.
    pub fn webview_go_back(mut self, id: str)
    /// Navigates the embedded `<WebView#id>` forward in history.
    pub fn webview_go_forward(mut self, id: str)
    /// Reloads the embedded `<WebView#id>`.
    pub fn webview_reload(mut self, id: str)
    /// Opens a native OS file-open dialog (`GtkFileDialog` / `NSOpenPanel`) and returns selected path or `""`.
    pub fn open_file_dialog(mut self, title: str, filters: str) -> str
    /// Opens a native OS file-save dialog and returns selected path or `""`.
    pub fn save_file_dialog(mut self, title: str, default_name: str) -> str
    /// Registers a window-wide keyboard event handler.
    pub fn on_key(mut self, cb: fn(UiEvent))
    /// Registers a callback invoked when the window is closed.
    pub fn on_close(mut self, cb: fn())
    /// Captures the rendered window to a PNG file at `path`. Returns `true` on success.
    pub fn screenshot(mut self, path: str) -> bool
    /// Closes this window.
    pub fn close(mut self)

    // --- Deterministic Headless & Live Inspection / Simulation APIs ---

    /// Mounts the reactive view tree and runs initial Flexbox/Grid layout without opening an OS window.
    pub fn mount_headless(mut self)
    /// Flushes dirty signals, reconciles the retained tree, advances animations by `dt_ms`, and re-layouts.
    pub fn step(mut self, dt_ms: i64)
    /// Simulates a pointer click at the center of element `#id`. Returns `true` if found and dispatched.
    pub fn click_id(mut self, id: str) -> bool
    /// Hit-tests and dispatches a pointer click at logical coordinates `(x, y)`.
    pub fn click_at(mut self, x: f64, y: f64) -> bool
    /// Dispatches a pointer move / hover enter & leave transition at `(x, y)`.
    pub fn hover_at(mut self, x: f64, y: f64)
    /// Dispatches a mouse wheel / trackpad scroll delta `(dx, dy)` at `(x, y)`.
    pub fn scroll_at(mut self, x: f64, y: f64, dx: f64, dy: f64)
    /// Updates the text value of input `#id` and triggers its `on_change` / `on_input` callback.
    pub fn type_into(mut self, id: str, text: str) -> bool
    /// Triggers the `on_submit` callback on input `#id`.
    pub fn submit_id(mut self, id: str) -> bool
    /// Simulates a JS `window.grace.postMessage(msg)` callback from `<WebView#id>`.
    pub fn send_webview_msg(mut self, id: str, msg: str) -> bool
    /// Dispatches a key press event (`key`, modifier bitmask `mods`).
    pub fn press_key(mut self, key: str, mods: i64)
    /// Returns computed layout `x` coordinate of element `#id`.
    pub fn box_x(self, id: str) -> f64
    /// Returns computed layout `y` coordinate of element `#id`.
    pub fn box_y(self, id: str) -> f64
    /// Returns computed layout width of element `#id`.
    pub fn box_w(self, id: str) -> f64
    /// Returns computed layout height of element `#id`.
    pub fn box_h(self, id: str) -> f64
    /// Returns current rendered text content of element `#id`.
    pub fn node_text(self, id: str) -> str
    /// Returns property `key` of retained element `#id`.
    pub fn node_prop(self, id: str, key: str) -> str
    /// Returns total number of retained nodes currently mounted in this window.
    pub fn node_count(self) -> i64
    /// Returns total number of reactive render passes executed so far.
    pub fn render_count(self) -> i64
    /// Returns number of active in-flight property/spring animations.
    pub fn active_animations(self) -> i64
    /// Serializes the full laid-out retained tree (geometry, styles, text, animations) as JSON.
    pub fn layout_json(self) -> str

    // --- Server-Side Rendering (SSR) & Static Site Generation (SSG) ---

    /// Renders the window's current reactive `ui { ... }` tree into a styled, responsive HTML5 fragment
    /// (including deduplicated hover/focus CSS, real `<a href>` links, inline SVG canvases, and Shadow DOM WebViews).
    pub fn render_ssr(mut self) -> str
    /// Renders a complete standalone HTML5 document for the window's current route/state.
    /// Pass non-empty `js_url` & `wasm_url` (e.g. `"/grace_web.js"`, `"/app.wasm"`) to enable progressive WASM hydration.
    pub fn render_ssr_document(mut self, js_url: str, wasm_url: str) -> str
}

/// Declarative cross-platform route node supporting nested layouts (`Outlet`), dynamic `:param`
/// & `*wildcard` paths, per-route loaders with SWR caching, `before_load` guards, error/pending/404
/// boundaries, static SSG expansion, and native mobile `Tabs`, `Stack`, and `modal`/`sheet` presentations.
pub struct Route

impl Route {
    /// Creates a layout route wrapping matched child routes rendered via `Outlet` or `@ctx.outlet()`.
    pub fn layout(path: str) -> Route
    /// Creates an index route matching its parent layout's exact path.
    pub fn index() -> Route
    /// Creates a screen/page route (`"/docs/:slug"`, `"/posts/:id"`, `"/files/*rest"`).
    pub fn screen(path: str) -> Route
    /// Alias for `Route.screen(path)`.
    pub fn page(path: str) -> Route
    /// Creates a multi-stack Tab Navigator container (each tab owns an independent stack & scroll state).
    pub fn tabs(path: str) -> Route
    /// Creates an explicit Stack Navigator container (keeps pushed screen entries alive for native push/pop/swipe-back).
    pub fn stack(path: str) -> Route

    /// Appends a child route to this layout, stack, or parent screen.
    pub fn child(self, child: Route) -> Route
    /// Registers a named tab with its own independent navigation stack under a `Route.tabs(...)` node.
    pub fn tab(self, id: str, label: str, icon: str, child: Route) -> Route
    /// Assigns an explicit stable route identifier.
    pub fn id(self, id: str) -> Route
    /// Sets the static title for this route (`<title>`, window title, or native navigation bar title).
    pub fn title(self, title: str) -> Route
    /// Computes the title dynamically from the matched `RouteCtx` (params & loader data).
    pub fn title_fn(self, cb: fn(RouteCtx) -> str) -> Route
    /// Sets the static HTML `<meta name="description">` for this route.
    pub fn description(self, desc: str) -> Route
    /// Computes the `<meta name="description">` dynamically from the matched `RouteCtx`.
    pub fn description_fn(self, cb: fn(RouteCtx) -> str) -> Route
    /// Sets the default HTTP status code for live SSR rendering of this route (default `200`).
    pub fn status(self, code: i64) -> Route
    /// Sets native/web presentation mode: `"push"` (default), `"replace"`, `"modal"`, or `"sheet"`.
    pub fn presentation(self, mode: str) -> Route
    /// Sets the declarative UI view rendered when this route matches.
    pub fn view(self, cb: fn(RouteCtx) -> UiNode) -> Route
    /// Sets the pending/skeleton view rendered while an uncached async `loader` is in flight.
    pub fn pending(self, cb: fn(RouteCtx) -> UiNode) -> Route
    /// Sets the error boundary view rendered if `ctx.set_error(...)` is called (inherited by children).
    pub fn error_view(self, cb: fn(RouteCtx) -> UiNode) -> Route
    /// Sets the 404 Not Found view rendered when no child route matches (inherited by children; sets HTTP 404).
    pub fn not_found(self, cb: fn(RouteCtx) -> UiNode) -> Route
    /// Registers a route guard executed top-down before loaders; may call `ctx.redirect(...)` or `ctx.set_error(...)`.
    pub fn before_load(self, cb: fn(RouteCtx)) -> Route
    /// Registers a per-route data loader (runs synchronously on SSR with automatic `#__grace-state` hydration,
    /// and with SWR caching & `<Link>` hover preloading on client navigation).
    pub fn loader(self, cb: fn(RouteCtx)) -> Route
    /// Sets the SWR loader cache freshness window in milliseconds (default `30000`; `0` always revalidates).
    pub fn stale_ms(self, ms: i64) -> Route
    /// Registers a concrete `:param` value for automatic SSG static prerendering of this dynamic route.
    pub fn prerender_param(self, val: str) -> Route
    /// Registers an explicit full URL path for automatic SSG static prerendering.
    pub fn prerender_path(self, full_path: str) -> Route
}

/// Typed context passed to declarative `Route` views, loaders, guards, and dynamic metadata hooks.
pub struct RouteCtx

impl RouteCtx {
    /// Returns the full matched normalized path (e.g. `"/docs/tour"`).
    pub fn path(self) -> str
    /// Returns the full URL including query string and hash.
    pub fn full_path(self) -> str
    /// Returns the URL-decoded dynamic `:param` or `*wildcard` matched along this route branch.
    pub fn param(self, name: str) -> str
    /// Parses matched `:param` as an `i64` (returning `default_val` if missing or invalid).
    pub fn param_i64(self, name: str, default_val: i64) -> i64
    /// Parses matched `:param` as an `f64` (returning `default_val` if missing or invalid).
    pub fn param_f64(self, name: str, default_val: f64) -> f64
    /// Parses matched `:param` as a `bool` (`"true"`/`"1"`/`"yes"`, else `default_val`).
    pub fn param_bool(self, name: str, default_val: bool) -> bool
    /// Returns URL-decoded query/search parameter `key` (or `""`).
    pub fn search(self, key: str) -> str
    /// Returns URL-decoded query/search parameter `key` or `default_val` if absent/empty.
    pub fn search_or(self, key: str, default_val: str) -> str
    /// Parses query/search parameter `key` as an `i64` (or `default_val`).
    pub fn search_i64(self, key: str, default_val: i64) -> i64
    /// Parses query/search parameter `key` as a `bool` (or `default_val`).
    pub fn search_bool(self, key: str, default_val: bool) -> bool
    /// Returns the URL fragment without leading `#`.
    pub fn hash(self) -> str
    /// Returns this route's cached or SSR-hydrated loader payload string (subscribes render pass).
    pub fn data(self) -> str
    /// Returns `true` while this route's async loader is currently in flight.
    pub fn is_pending(self) -> bool
    /// Returns the error message if this route's guard or loader failed (or `""`).
    pub fn error(self) -> str
    /// Returns `true` when executing during Server-Side Rendering / SSG.
    pub fn is_ssr(self) -> bool
    /// Renders the matched child route inside a layout (equivalent to placing `Outlet` inside `ui { ... }`).
    pub fn outlet(self) -> UiNode
    /// Returns the owning `Router`.
    pub fn router(self) -> Router
    /// Resolves this route's loader with `val` (populates SWR cache, embeds into `#__grace-state` during SSR, and re-renders).
    pub fn set_data(mut self, val: str)
    /// Marks this route as failed with `err`, activating the nearest `error_view` boundary.
    pub fn set_error(mut self, err: str)
    /// Redirects navigation to `url` (ideal inside `before_load` auth/route guards).
    pub fn redirect(mut self, url: str)
    /// Navigates to `url` by pushing onto the router.
    pub fn navigate(mut self, url: str)
    /// Dismisses an active `"modal"` / `"sheet"` route back to the underlying screen.
    pub fn dismiss(mut self)
    /// Dynamically overrides the document/window title for this route.
    pub fn set_title(mut self, title: str)
    /// Dynamically overrides the `<meta name="description">` for this route.
    pub fn set_description(mut self, desc: str)
    /// Dynamically overrides the live SSR HTTP status code (e.g. `404`).
    pub fn set_status(mut self, code: i64)

    // --- Native Multi-Stack Tabs, Stack & Modal Introspection ---

    /// Returns the active tab ID inside a `Route.tabs(...)` container (or `""`).
    pub fn active_tab(self) -> str
    /// Returns the number of tabs registered on this `Route.tabs(...)` container.
    pub fn tab_count(self) -> i64
    /// Returns the tab ID at index `idx`.
    pub fn tab_id(self, idx: i64) -> str
    /// Returns the tab display label at index `idx`.
    pub fn tab_label(self, idx: i64) -> str
    /// Returns the tab icon name at index `idx`.
    pub fn tab_icon(self, idx: i64) -> str
    /// Returns the current URL of tab `idx` (preserving its stack path or root path).
    pub fn tab_href(self, idx: i64) -> str
    /// Switches to tab `id` (preserving its stack; selecting the active tab pops it to root).
    pub fn select_tab(mut self, id: str)
    /// Returns the active screen stack depth (`1` at root, `> 1` when screens are pushed).
    pub fn stack_depth(self) -> i64
    /// Returns `true` if `pop()` can pop a pushed screen or dismiss an active modal.
    pub fn can_pop(self) -> bool
    /// Pops the top screen on the active stack (or dismisses an active modal / navigates back).
    pub fn pop(mut self)
    /// Returns `true` if this route is presented as a `"modal"` or `"sheet"`.
    pub fn is_modal(self) -> bool
    /// Returns this route's presentation mode (`"push"`, `"replace"`, `"modal"`, or `"sheet"`).
    pub fn presentation(self) -> str
}

/// Reactive cross-platform URL & stack router synchronized with the browser History API (`pushState`,
/// `replaceState`, `popstate`) on `--target web`, and a stack/tab/modal-aware navigation engine on
/// Desktop (GTK 4 / AppKit), Headless tests, Server-Side Rendering / SSG, and future mobile targets.
pub struct Router

impl Router {
    /// Creates a reactive router initialized at `initial_path` (on `--target web`, automatically reads
    /// the current browser URL; during CLI/SSR, honors `GRACE_SSR_PATH` if set).
    pub fn new(initial_path: str) -> Router
    /// Creates a declarative router driven by route tree `root` (auto-reads browser URL on Web).
    pub fn from_routes(root: Route) -> Router
    /// Attaches a declarative `Route` tree to this router.
    pub fn set_root(mut self, root: Route)
    /// Renders the active matched declarative route tree (including nested `Outlet`s, `Tabs`, `Stack`,
    /// `modal`/`sheet` overlays, `pending`, `error_view`, and `not_found` boundaries).
    pub fn render_view(mut self) -> UiNode
    /// Preloads loaders for `url` into the route SWR cache (also triggered automatically on `<Link>` hover).
    pub fn preload(mut self, url: str)
    /// Configures `<Link>` hover preloading mode: `"intent"` (default) or `"off"`.
    pub fn set_preload(mut self, mode: str)
    /// Invalidates all cached route loader entries and re-runs active matched loaders.
    pub fn invalidate(mut self)
    /// Switches to tab `tab_id` in the active `Route.tabs(...)` container (tapping active tab pops to root).
    pub fn select_tab(mut self, tab_id: str)
    /// Returns the currently active tab ID (subscribes render pass).
    pub fn active_tab(self) -> str
    /// Pops the top pushed screen from the active stack (or dismisses an active modal / navigates back).
    pub fn pop(mut self)
    /// Dismisses an active `"modal"` / `"sheet"` route back to the underlying background route.
    pub fn dismiss(mut self)
    /// Returns `true` if a `"modal"` or `"sheet"` route is currently presented over the background route.
    pub fn is_modal(self) -> bool
    /// Returns the current navigation stack depth (including deep-link reconstructed entries).
    pub fn stack_depth(self) -> i64
    /// Returns the restored horizontal scroll offset of the current history entry.
    pub fn scroll_x(self) -> f64
    /// Returns the restored vertical scroll offset of the current history entry.
    pub fn scroll_y(self) -> f64
    /// Returns the current normalized path without query or hash (e.g. `"/docs/tour"`), subscribing the active render pass.
    pub fn path(self) -> str
    /// Returns the current normalized path without subscribing the active render pass.
    pub fn peek_path(self) -> str
    /// Returns the full current route including query and hash (e.g. `"/stdlib?q=tls#top"`), subscribing the active render pass.
    pub fn full_path(self) -> str
    /// Returns the raw query string without leading `?`, subscribing the active render pass.
    pub fn query_raw(self) -> str
    /// Returns the URL-decoded value of query parameter `key` (or `""` if absent), subscribing the active render pass.
    pub fn query(self, key: str) -> str
    /// Returns the URL fragment without leading `#` (or `""`), subscribing the active render pass.
    pub fn hash(self) -> str
    /// Navigates to `url`, pushing a new history entry and syncing `window.history.pushState` on Web.
    pub fn push(mut self, url: str)
    /// Replaces the current route with `url` (`window.history.replaceState` on Web) without adding a history entry.
    pub fn replace(mut self, url: str)
    /// Navigates one step backward in history if possible.
    pub fn back(mut self)
    /// Navigates one step forward in history if possible.
    pub fn forward(mut self)
    /// Returns `true` if `back()` can navigate to a previous entry.
    pub fn can_back(self) -> bool
    /// Returns `true` if `forward()` can navigate to a next entry.
    pub fn can_forward(self) -> bool
    /// Returns `true` if the current path matches `pattern` (exact `"/stdlib"`, dynamic `"/docs/:slug"`,
    /// or wildcard `"/docs/*"`). Subscribes the active render pass.
    pub fn matches(self, pattern: str) -> bool
    /// Extracts URL-decoded dynamic segment `name` from the current path matched against `pattern`
    /// (e.g. `router.param("/docs/:slug", "slug")` -> `"tour"`), or `""` if unmatched. Subscribes the active render pass.
    pub fn param(self, pattern: str, name: str) -> str
    /// Registers a static route path for Static Site Generation (`grace web build` / `app.prerender`).
    pub fn route(mut self, path: str)
    /// Returns the number of registered static prerender routes.
    pub fn route_count(self) -> i64
    /// Returns the registered static prerender route at index `idx` (or `""`).
    pub fn route_at(self, idx: i64) -> str
    /// Registers a listener invoked with the new normalized path whenever navigation occurs.
    pub fn on_change(mut self, cb: fn(str))
}

/// Fine-grained reactive integer / float / boolean signal.
pub struct Signal

impl Signal {
    /// Creates a reactive signal initialized with `initial`.
    pub fn new(initial: i64) -> Signal
    /// Creates a reactive floating-point signal initialized with `initial`.
    pub fn from_f64(initial: f64) -> Signal
    /// Creates a reactive boolean signal initialized with `initial`.
    pub fn from_bool(initial: bool) -> Signal
    /// Reads the signal's `i64` value and subscribes the active render pass.
    pub fn get(self) -> i64
    /// Reads the signal's `f64` value and subscribes the active render pass.
    pub fn get_f64(self) -> f64
    /// Reads the signal's `bool` value and subscribes the active render pass.
    pub fn get_bool(self) -> bool
    /// Updates the `i64` value and schedules a batched UI update if changed.
    pub fn set(mut self, val: i64)
    /// Updates the `f64` value and schedules a batched UI update if changed.
    pub fn set_f64(mut self, val: f64)
    /// Updates the `bool` value and schedules a batched UI update if changed.
    pub fn set_bool(mut self, val: bool)
    /// Adds `delta` to the signal value, returning the new value.
    pub fn add(mut self, delta: i64) -> i64
    /// Flips a boolean signal (`0 <-> 1`), returning the new boolean value.
    pub fn toggle(mut self) -> bool
    /// Reads the `i64` value without registering a reactive subscription.
    pub fn peek(self) -> i64
    /// Registers a change listener invoked whenever the signal's value changes.
    pub fn on_change(mut self, cb: fn(i64))
}

/// Fine-grained reactive UTF-8 string signal.
pub struct StrSignal

impl StrSignal {
    /// Creates a reactive string signal initialized with `initial`.
    pub fn new(initial: str) -> StrSignal
    /// Reads the string value and subscribes the active render pass.
    pub fn get(self) -> str
    /// Updates the string value and schedules a batched UI update if changed.
    pub fn set(mut self, val: str)
    /// Reads the string value without registering a reactive subscription.
    pub fn peek(self) -> str
    /// Returns byte length of the current string value.
    pub fn len(self) -> i64
    /// Registers a change listener invoked whenever the string changes.
    pub fn on_change(mut self, cb: fn(str))
}

/// High-DPI 2D vector drawing context passed to `Canvas(on_draw: |ctx| { ... })`.
pub struct UiCanvas

impl UiCanvas {
    /// Returns canvas logical width.
    pub fn width(self) -> f64
    /// Returns canvas logical height.
    pub fn height(self) -> f64
    /// Fills the entire canvas with `color`.
    pub fn clear(mut self, color: Color)
    /// Draws a filled rectangle.
    pub fn fill_rect(mut self, x: f64, y: f64, w: f64, h: f64, color: Color)
    /// Draws a stroked rectangle outline.
    pub fn stroke_rect(mut self, x: f64, y: f64, w: f64, h: f64, line_w: f64, color: Color)
    /// Draws a filled rounded rectangle.
    pub fn fill_rounded_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, color: Color)
    /// Draws a stroked rounded rectangle outline.
    pub fn stroke_rounded_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, line_w: f64, color: Color)
    /// Draws a filled circle centered at `(cx, cy)`.
    pub fn fill_circle(mut self, cx: f64, cy: f64, r: f64, color: Color)
    /// Draws a stroked circle outline.
    pub fn stroke_circle(mut self, cx: f64, cy: f64, r: f64, line_w: f64, color: Color)
    /// Draws a line segment from `(x1, y1)` to `(x2, y2)`.
    pub fn line(mut self, x1: f64, y1: f64, x2: f64, y2: f64, line_w: f64, color: Color)
    /// Draws a rounded rectangle filled with a linear gradient from `c1` to `c2` at `angle_deg`.
    pub fn fill_gradient_rect(mut self, x: f64, y: f64, w: f64, h: f64, radius: f64, c1: Color, c2: Color, angle_deg: f64)
    /// Draws anti-aliased text at `(x, y)` using the platform font engine (Pango / CoreText).
    pub fn fill_text(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
    /// Draws bold monospace text left-aligned at `(x, y)`.
    pub fn fill_text_mono(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
    /// Draws bold monospace text right-aligned with right edge at `(x, y)`.
    pub fn fill_text_mono_right(mut self, x: f64, y: f64, text: str, font_size: f64, color: Color)
    /// Starts a new vector path.
    pub fn begin_path(mut self)
    /// Moves path cursor to `(x, y)`.
    pub fn move_to(mut self, x: f64, y: f64)
    /// Adds a straight line segment to `(x, y)`.
    pub fn line_to(mut self, x: f64, y: f64)
    /// Closes the current vector path.
    pub fn close_path(mut self)
    /// Fills the current vector path with `color`.
    pub fn fill_path(mut self, color: Color)
    /// Strokes the current vector path with `line_w` and `color`.
    pub fn stroke_path(mut self, line_w: f64, color: Color)
    /// Pushes the current transform & clip state onto the canvas stack.
    pub fn save(mut self)
    /// Restores the previously saved canvas state.
    pub fn restore(mut self)
    /// Translates the canvas coordinate origin by `(dx, dy)`.
    pub fn translate(mut self, dx: f64, dy: f64)
    /// Scales the canvas coordinate system by `(sx, sy)`.
    pub fn scale(mut self, sx: f64, sy: f64)
    /// Rotates the canvas coordinate system by `rad` radians.
    pub fn rotate(mut self, rad: f64)
}

/// UI input/pointer/keyboard event payload passed to event callbacks.
pub struct UiEvent

impl UiEvent {
    /// Returns event kind (`"click"`, `"keydown"`, `"keyup"`, `"hover"`, `"scroll"`, `"change"`, `"submit"`, `"message"`).
    pub fn kind(self) -> str
    /// Returns `#id` of the target element (or `""`).
    pub fn target_id(self) -> str
    /// Returns normalized key name (e.g. `"Enter"`, `"Escape"`, `"Tab"`, `"ArrowUp"`, `"a"`).
    pub fn key(self) -> str
    /// Returns text payload associated with the event (typed text, WebView message, etc.).
    pub fn text(self) -> str
    /// Returns pointer `x` coordinate in logical pixels.
    pub fn x(self) -> f64
    /// Returns pointer `y` coordinate in logical pixels.
    pub fn y(self) -> f64
    /// Returns horizontal delta (e.g. scroll wheel `dx`).
    pub fn dx(self) -> f64
    /// Returns vertical delta (e.g. scroll wheel `dy`).
    pub fn dy(self) -> f64
    /// Returns modifier key bitmask (`MOD_SHIFT | MOD_CTRL | MOD_ALT | MOD_META`).
    pub fn mods(self) -> i64
    /// Returns `true` if Control modifier is held.
    pub fn ctrl(self) -> bool
    /// Returns `true` if Shift modifier is held.
    pub fn shift(self) -> bool
    /// Returns `true` if Alt/Option modifier is held.
    pub fn alt(self) -> bool
    /// Returns `true` if Super/Command modifier is held.
    pub fn meta(self) -> bool
}

/// Returns the default native UI backend name for the current platform (`"gtk4"`, `"appkit"`, `"web"`, or `"headless"`).
pub fn backend() -> str {
    __rt.nui_default_backend()
}

/// Executes `cb` inside a reactive batch so multiple signal updates coalesce into a single re-render.
pub fn batch(cb: fn()) {
    __rt.nui_batch(cb)
}
