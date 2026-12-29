# Guide: Native Cross-Platform Desktop UI (`std.ui` + `ui { ... }`)

Grace includes a **100% native, zero-JS-VM, zero-external-toolchain desktop UI framework** built directly on Grace's compile-time `ui { ... }` View DSL:

- **Linux:** Native **GDK 4 / GTK 4 + GPU-accelerated GSK (`GskRenderNode`) + Pango/Cairo + lazy WebKitGTK 6.0**, loaded dynamically via pure-C `dlopen` (zero GTK dev headers or `-lgtk-4` link flags needed at compile time, works across GTK 4.6 through 4.24+).
- **macOS:** Native **AppKit + QuartzCore (`CALayer`) + CoreGraphics/CoreText + `WKWebView`**, loaded via pure-C Objective-C runtime + `dlopen` (zero `.m` files or `-framework` linker flags, ARM64 & x86_64 ABI-safe).
- **Web (`--target web`) & SSR/SSG:** **WebAssembly (`wasm32-wasi`) + zero-dependency Browser DOM host + built-in Server-Side Rendering & Static Site Generation** — compiles the exact same Grace UI app to prerendered multi-route HTML5+CSS static files (with inline `<svg>` for `Canvas`, Declarative Shadow DOM for `WebView`, real `<a href>` `Link`s, and per-route `<title>` / `<meta name="description">`) that work with JavaScript disabled and atomically hydrate into live WASM with browser History API routing (`pushState` / `replaceState` / `popstate`). Zero JS VM, zero Node/npm/Vite, and optional single-file standalone `.html` output.
- **Headless:** Deterministic layout, event simulation, animation stepping, and JSON layout inspection for sub-5 ms `grace test` UI suites.

## Quick Start

```grace
use std.ui.{App, Signal, StrSignal, Color, Style}
use std.web.{UiNode}

fn main() -> i64 {
    let count = Signal.new(0)
    let name  = StrSignal.new("Grace")

    let app = App.new("Counter")
    let win = app.window("Grace Counter", 640, 420)

    let root = Style.new().fill().p(32).center().bg(Color.hex(0x09090b)).color(Color.hex(0xf4f4f5))
    let btn  = Style.new().px(16).py(8).radius(10).bg(Color.hex(0x27272a)).hover(Style.new().bg(Color.hex(0x3f3f46)))
    let pri  = btn.bg(Color.hex(0x4f46e5)).color(Color.white()).hover(Style.new().bg(Color.hex(0x6366f1)))

    win.render(|| {
        let c = count.get()
        let nm = name.get()
        ui {
            VStack(gap: 20, style: root) {
                Text(style: Style.new().font_size(30).bold()) { "Hello, $nm! ($c)" }
                Input(
                    value: nm,
                    placeholder: "Your name...",
                    style: Style.new().w(260).radius(10).bg(Color.hex(0x18181b)).border(1, Color.hex(0x3f3f46)),
                    on_change: |v| { name.set(v) }
                )
                HStack(gap: 12) {
                    Button(style: btn, on_click: || { let _ = count.add(-1) }) { "-" }
                    Button(style: pri, on_click: || { let _ = count.add(1) }) { "+" }
                }
            }
        }
    })

    app.run()
}
```

Compile and run in milliseconds on desktop or in any web browser:

```bash
# Native desktop (Linux GDK 4 / GTK 4 or macOS AppKit)
grace run examples/native_ui_studio.grace
grace build examples/native_ui_studio.grace --release -o grace-studio

# Web browser (WebAssembly + SSR/SSG + real Browser DOM — same source code!)
grace run examples/native_ui_studio.grace --target web --port 8080
grace build examples/native_ui_studio.grace --target web --release -o dist
grace build examples/native_ui_studio.grace --target web --release -o grace-studio.html
grace build examples/native_ui_studio.grace --target web --no-ssr -o dist-spa
```

## Core Architecture

1. **Compile-Time `ui { ... }` DSL + Order-Independent `Style` & `Color`:**
   - Supports semantic elements (`VStack`, `HStack`, `ZStack`, `Grid`, `Box`, `Card`, `ScrollView`, `Spacer`, `Divider`, `Badge`, `Text`, `H1`, `H2`, `H3`, `P`, `Code`, `Span`, `Button`, `Link`, `Input`, `PasswordInput`, `TextArea`, `Switch`, `Checkbox`, `Slider`, `Progress`, `Image`, `Canvas`, `WebView`).
   - **First-class immutable `Style` values** (`style: Style.new().p(16).bg(Color.hex(0x18181b)).radius(12)`):
     - **Zero runtime string parsing** — every dimension, color, border, shadow, gradient, transform, and transition is a typed value, so arbitrary dynamic runtime values (`w(user_width)`, `bg(Color.parse(user_hex))`) work identically to static constants.
     - **Order-independent box model** — `p()`/`px()`/`py()` is always inner padding, `m()` is always outer margin, and `bg`/`radius`/`border`/`shadow` always composite in the proper visual order regardless of method call order.
     - **No receiver-scope traps** — `.flex(1)`, `.align_self("center")`, `.absolute().top(12).right(16)`, and `.z_index(20)` live directly on `Style`.
     - **Built-in state & theme overrides** — `.hover(st)`, `.active(st)`, `.focus(st)`, `.dark(st)`, `.light(st)` (including nested `.dark(Style.new()...hover(...))`) and `.merge(other)` for composable design systems.
     - **Container `gap` ergonomics** — pass `gap:` / `gap_x:` / `gap_y:` directly on `VStack`, `HStack`, `Grid`, and `ScrollView` (plus `cols:` on `Grid`).
   - **Zero-allocation packed `Color`:** `Color.hex(0x6366f1)`, `Color.hexa(0x6366f1cc)`, `Color.rgb(r, g, b)`, `Color.rgba(r, g, b, a)`, `Color.parse(str)`, `Color.white()`, `Color.black()`, `Color.transparent()`, and `c.alpha(0.5)` — shared cleanly by both `Style` and `UiCanvas`.
   - Inline capturing closures directly in attributes (`on_click: || { ... }`, `on_change: |v| { ... }`, `on_toggle: |b| { ... }`, `on_slide: |v| { ... }`, `on_draw: |ctx| { ... }`, `on_message: |m| { ... }`).

2. **Fine-Grained Reactivity & Keyed Reconciliation:**
   - `Signal` and `StrSignal` automatically subscribe the active window on `.get()` and schedule coalesced re-renders on `.set()`.
   - Use `ui.batch(|| { ... })` to coalesce multiple mutations into a single render pass.
   - Retained elements are reconciled by `key` / `#id` / position, preserving native widgets (`GtkEntry`, `NSTextField`, `WebKitWebView`, `WKWebView`), keyboard focus, scroll offsets, and in-flight spring animations.

3. **Native Embedded `WebView` with Zero Airspace Bugs:**
   - Uses `WebKitWebView` (GTK 4 GSK rounded clip + sibling overlays) on Linux, `WKWebView` (`CALayer` rounded corners + `GraceOverlayView`) on macOS, and sandboxed `<iframe>` on Web.
   - Automatically injects `window.grace.postMessage(msg)` for JS-to-Grace IPC (`on_message: |m| { ... }`) and supports Grace-to-JS via `win.webview_eval_js(id, js)` across desktop and browser identically.
   - Loaded lazily via `dlopen` on desktop so apps without `<WebView>` pay zero WebKit RAM or dependency overhead.

4. **Deterministic Headless UI Testing:**
   - Call `win.mount_headless()`, `win.click_id(...)`, `win.type_into(...)`, `win.scroll_at(...)`, `win.step(dt_ms)`, `win.box_w(id)`, `win.render_ssr()`, and `win.layout_json()` inside standard `test "..." { ... }` blocks with zero display server required. See [tests/native_ui_tests.grace](../tests/native_ui_tests.grace).

## Declarative Universal Routing (`Route`, `RouteCtx`, `Outlet`, `Router` & `Link`)

`std.ui` ships a declarative, universal route-tree router combining **TanStack Router** capabilities for the web (nested layouts, `<Outlet />`, route loaders with SWR cache, automatic `#__grace-state` SSR hydration, `<Link>` hover intent preloading, `before_load` guards with HTTP 302 redirects, typed params & search params, per-route error/pending/404 boundaries, automatic SSG discovery, and per-history scroll restoration) with **native iOS/Android navigation patterns** (multi-stack `Route.tabs`, `Route.stack` with cold deep-link `pop()` parent reconstruction, and `presentation("modal" | "sheet")` overlays):

```grace
use std.str
use std.ui.{App, Router, Route, RouteCtx, Style, Color}
use std.web.{UiNode}

fn main() -> i64 {
    let app = App.new("DocsSite")
    let win = app.window("Grace Docs", 1280, 800)

    let docs = Route.layout("/docs")
        .view(|_| {
            ui {
                HStack(gap: 24, style: Style.new().flex(1).w_full()) {
                    VStack(gap: 8, style: Style.new().w(220)) {
                        Link(href: "/docs") { "Overview" }
                        Link(href: "/docs/tour") { "Language Tour" }
                        Link(href: "/docs/effects") { "Effects" }
                    }
                    Outlet // splices matched child route (`/docs` index or `/docs/:slug`)
                }
            }
        })
        .child(
            Route.index()
                .title("Overview · Docs")
                .view(|_| { ui { H1 { "Getting Started" } } })
        )
        .child(
            Route.screen("/:slug")
                .prerender_param("tour")
                .prerender_param("effects")
                .title_fn(|ctx| { str.concat(ctx.param("slug"), " · Docs") })
                .description_fn(|ctx| { str.concat("Documentation for ", ctx.param("slug")) })
                .view(|ctx| {
                    let slug = ctx.param("slug")
                    ui { H1 { "Guide: $slug" } }
                })
        )

    let root = Route.layout("/")
        .view(|_| {
            ui {
                VStack(gap: 16, style: Style.new().fill().p(32)) {
                    HStack(gap: 20) {
                        Link(href: "/") { "Home" }
                        Link(href: "/docs/tour") { "Tour" }
                        Link(href: "https://github.com/egoist/grace", external: true) { "GitHub ↗" }
                    }
                    Outlet
                }
            }
        })
        .not_found(|ctx| {
            let bad = ctx.path()
            ui { H1 { "404 — Not found: $bad" } }
        })
        .child(Route.index().title("Home · Docs").view(|_| { ui { H1 { "Welcome" } } }))
        .child(docs)

    // Mounts the route tree, syncs History API on Web, and auto-discovers SSG routes!
    let router = Router.from_routes(root)
    win.mount_router(router)
    app.run()
}
```

### Route Tree & TanStack-Class Web Features

- **Route Node Kinds:** `Route.layout(path)`, `Route.index()`, `Route.screen(path)` (alias `Route.page(path)`), `Route.tabs(path)`, and `Route.stack(path)`.
- **Nested Layouts & Specificity:** Place bare `Outlet` inside `ui { ... }` (or `@ctx.outlet()`) to splice child routes at arbitrary nesting depth. Children match in strict specificity order: `index` → static segment → pathless container → `:param` → `*wildcard`. Unmatched paths render the nearest ancestor `.not_found(|ctx| ...)` inside its parent layout with automatic HTTP status `404`.
- **Typed `RouteCtx` Accessors:** `ctx.param(k)`, `ctx.param_i64(k, def)`, `ctx.param_f64(k, def)`, `ctx.param_bool(k, def)`, `ctx.search(k)`, `ctx.search_or(k, def)`, `ctx.search_i64(k, def)`, `ctx.search_bool(k, def)`, `ctx.hash()`, `ctx.path()`, `ctx.full_path()`, `ctx.is_ssr()`, and `ctx.router()`.
- **Route Guards (`before_load`):** `.before_load(|ctx| { if !authed { ctx.redirect("/login") } })` redirects seamlessly on client navigation and emits a real **HTTP `302 Found`** with `Location:` header during live SSR.
- **Per-Route Loaders, SWR Cache, Preloading & SSR Hydration:**
  - `.loader(|ctx| { ... })` runs synchronously during SSR (calling `ctx.set_data(val)` automatically writes into `<script id="__grace-state">` under `__r:<route_id>|<url>`) and hydrates on client boot with **zero flash and zero duplicate network fetch**.
  - `.stale_ms(ms)` enables stale-while-revalidate caching; `router.invalidate()` forces fresh reload; `.pending(|ctx| ...)` renders while loading (when no stale data exists); `.error_view(|ctx| ...)` catches `ctx.set_error(msg)` with parent-layout boundary inheritance.
  - Hovering any `<Link href="...">` triggers **intent preloading** automatically (disable globally via `router.set_preload("off")` or per-link via `preload: "off"`).
- **Per-Route Head Metadata & Scroll Restoration:** `.title(...)`, `.title_fn(|ctx| ...)`, `.description(...)`, `.description_fn(|ctx| ...)`, `.status(code)`, plus dynamic `ctx.set_title`/`ctx.set_description`/`ctx.set_status`. Primary `ScrollView` scroll offsets are saved per history entry and automatically restored on `router.back()` / `router.forward()` (`router.scroll_x()`, `router.scroll_y()`).
- **Real `<a href>` Links:** `<Link href="/docs/tour">` renders a real HTML `<a>` in both SSR and live Browser DOM. Unmodified clicks perform instant client-side WASM navigation via `history.pushState`, while Cmd/Ctrl/Shift/Alt/middle-click and `external: true` / `target: "_blank"` preserve native browser tab/link behavior.

### Native Mobile Navigation Patterns (`Tabs`, `Stack`, `modal` / `sheet`)

- **Multi-Stack Tabs (`Route.tabs`):** Attach independent child stacks with `.tab(id, label, icon, child_route)`. Switching tabs via `router.select_tab(id)` or `ctx.select_tab(id)` remembers and restores each tab's deep navigation URL; selecting the already-active tab pops cleanly back to that tab's root (standard iOS/Android tab bar behavior). Inspect tabs inside `.view(|ctx| ...)` with `ctx.active_tab()`, `ctx.tab_count()`, `ctx.tab_id(i)`, `ctx.tab_label(i)`, `ctx.tab_icon(i)`, and `ctx.tab_href(i)`.
- **Navigation Stacks & Deep-Link Reconstruction (`Route.stack`):** `ctx.stack_depth()`, `ctx.can_pop()`, and `ctx.pop()` / `router.pop()` pop history when navigating in-app, and **automatically reconstruct the logical parent URL** on cold deep links (e.g., deep-linking directly into `/app/feed/42` with `can_back() == false` still reports `stack_depth() == 2` and `pop()` navigates cleanly to `/app/feed`).
- **Modal & Sheet Presentations:** Set `.presentation("modal")` or `.presentation("sheet")` on any route (or `.presentation("replace")` for history-replacing steps). Modal and sheet routes render in a `ZStack` overlay with a clickable dimmed backdrop **on top of the live background route**, and dismiss cleanly via backdrop tap, `ctx.dismiss()`, or `router.dismiss()`.

*(Imperative `Router.new("/")` with `router.matches(...)`, `router.param(...)`, `router.route(...)`, and `win.render(...)` remains fully supported for lightweight apps.)*

## Server-Side Rendering (SSR) & Static Site Generation (SSG)

Every `std.ui` app supports both **build-time Static Site Generation (SSG)** and **on-demand live HTTP Server-Side Rendering (SSR)** using the exact same UI tree:

### 1. Automatic Static Site Generation (SSG)

When you run `grace web build <dir> -o dist` or `grace build app.grace --target web -o dist`, Grace automatically:
1. Compiles your app to WebAssembly (`dist/app.wasm`) + writes the zero-dependency host (`dist/grace_web.js`).
2. Compiles and runs your app natively in SSR mode (`app.is_ssr() == true`), automatically discovering every static route and `.prerender_param(...)` / `.prerender_path(...)` expansion from your declarative `Route` tree (as well as any routes registered with `router.route(...)`).
3. Emits a complete static HTML5 file for every route (`dist/index.html`, `dist/docs/tour/index.html`, ...) containing:
   - Per-route `<title>` and `<meta name="description">`.
   - Responsive Flexbox/Grid inline CSS plus deduplicated `:hover` / `:active` / `:focus` stylesheet rules.
   - Real semantic `<a href>`, `<h1>`–`<h3>`, `<p>`, `<input>`, and `<button>` elements.
   - Inline `<svg>` vector rendering of `<Canvas>` draw commands.
   - CSS-isolated Declarative Shadow DOM (`<template shadowrootmode="open">`) for inline `<WebView html=...>` content with `<script>` tags stripped.
   - Atomic progressive hydration: pages render immediately with zero JavaScript; when `grace_web.js` + `app.wasm` finish loading, the live WASM tree replaces the static DOM in a single frame while preserving `#page` scroll position.

Pass `--no-ssr` to `grace build --target web` if you want an empty SPA shell instead, or invoke `app.prerender(out_dir, "/grace_web.js", "/app.wasm")` directly from Grace code.

### 2. Live HTTP Server-Side Rendering & Full-Stack Server Functions (`@server fn`)

For dynamic, database-backed, or authenticated full-stack web apps (a zero-Node, zero-bundler replacement for TanStack Start / Next.js), combine `@server fn` with declarative route `.loader(|ctx| ...)`:

```grace
use std.fs
use std.str
use std.ui.{App, Router, Route, Style, Color}
use std.web.{UiNode}

@server
fn load_notes() -> str with fs.Read {
    // Runs ONLY in the native HTTP server binary — body & secrets are stripped from app.wasm!
    fs.read_text("notes.txt")
}

@server
fn add_note(text: str) -> str with fs.Read + fs.Write {
    let _ = fs.append_text("notes.txt", str.concat(text, "\n"))
    fs.read_text("notes.txt")
}

fn main() -> i64 {
    let app = App.new("Notes")
    let win = app.window("Notes", 960, 640)

    let root = Route.layout("/")
        .view(|_| { ui { VStack(style: Style.new().fill().p(32)) { Outlet } } })
        .not_found(|ctx| {
            let bad = ctx.path()
            ui { Text { "404: $bad" } }
        })
        .child(
            Route.index()
                .id("notes-index")
                .title("Notes · Grace")
                .stale_ms(30000)
                .loader(|ctx| {
                    // Runs synchronously on SSR (auto-hydrating `#__grace-state`) and via RPC on client!
                    if ctx.is_ssr() {
                        ctx.set_data(load_notes())
                    } else {
                        load_notes.rpc(|data| { ctx.set_data(data) })
                    }
                })
                .view(|ctx| {
                    let cur = ctx.data()
                    ui {
                        VStack(gap: 16) {
                            Text { "$cur" }
                            Button(on_click: || {
                                // Type-safe JSON RPC over POST /_rpc/add_note (auto-generated by compiler!)
                                add_note.rpc("Saved from browser!", |updated| {
                                    ctx.set_data(updated)
                                })
                            }) { "Add Note on Server" }
                        }
                    }
                })
        )

    let router = Router.from_routes(root)
    win.mount_router(router)
    app.run()
}
```

- **Zero-Leakage Client/Server Code Splitting:** When compiling `--target web`, the compiler **strips every `@server fn` body** completely from `app.wasm` (zero secrets, DB credentials, or server code ever reach the browser) and compiles `.rpc(...)` / `.rpc_with_status(...)` into typed JSON RPC calls over browser `window.fetch` (`POST /_rpc/<fn>`).
- **Zero-Config Dev & Production Builds:**
  ```bash
  # Live dev server (compiles app.wasm + native SSR+RPC server in milliseconds)
  grace run examples/fullstack_app.grace --target web --port 3000

  # Production full-stack bundle (`dist/server` native binary + `dist/public/app.wasm`)
  grace build examples/fullstack_app.grace --target web --release -o dist
  PORT=3000 ./dist/server
  ```
- **Direct Async HTTP `fetch` & Low-Level SSR:** Call any external or custom REST endpoint from `on_click` with `app.fetch(method, url, body, content_type, |status, resp| { ... })` (`app.fetch_get` / `app.fetch_post`), render custom HTML with `win.render_ssr()` / `win.render_ssr_document("/grace_web.js", "/app.wasm")`, or embed the server directly with `app.serve(port, static_dir)`. See [examples/fullstack_app.grace](../examples/fullstack_app.grace).
