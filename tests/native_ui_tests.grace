// tests/native_ui_tests.grace — Deterministic End-to-End Tests for Grace Native UI (`std.ui`).
//
// Verifies immutable order-independent `Style` & packed `Color`, `.merge()`, dynamic runtime values,
// container `gap:` / `Grid(cols: ...)`, Flexbox/Grid/ZStack layout, built-in `.hover()`/`.dark()`/
// `.light()` overrides, fine-grained Signals + batching, keyed reconciliation, spring/easing
// animations, interactive controls, ScrollView, 2D Canvas, WebView IPC, keyboard events, timers,
// and JSON layout inspection — all running headlessly in milliseconds!

use std.str
use std.fs
use std.rt_fs_sys_time.{fs_temp_dir_create}
use std.ui
use std.ui.{App, Window, Router, Route, RouteCtx, Signal, StrSignal, Color, Style, UiCanvas, UiEvent}
use std.web.{UiNode}

test "immutable style composition, order independence, and dynamic values" {
    let dyn_w = Signal.from_f64(240.0)
    let dyn_hex = StrSignal.new("#6366f1")
    let app = App.new("StyleTest")
    let win = app.window("StyleTest", 800, 500)

    // Reusable immutable base style created once outside render()
    let base_box = Style.new().p(16).radius(12).bg(Color.hex(0x18181b))

    win.render(|| {
        let w = dyn_w.get_f64()
        let col = Color.parse(dyn_hex.get())
        // Order-independent box model: p() before bg() == bg() before p()
        let order_a = Style.new().size(180, 60).p(12).bg(col).radius(8)
        let order_b = Style.new().radius(8).bg(col).p(12).size(180, 60)
        // Immutable derivations from shared `base_box` + `.merge()`
        let left_card = base_box.w(w).h(80)
        let right_card = base_box.merge(Style.new().size(140, 80).bg(Color.rgb(52, 211, 153)))

        ui {
            VStack#root(gap: 12, style: Style.new().fill().p(20)) {
                HStack(gap: 16) {
                    Box#left(style: left_card) { Text { "Left" } }
                    Box#right(style: right_card) { Text { "Right" } }
                }
                HStack(gap: 10) {
                    Box#oa(style: order_a) { Text { "A" } }
                    Box#ob(style: order_b) { Text { "B" } }
                }
            }
        }
    })
    win.mount_headless()

    assert win.box_w("left") == 240.0
    assert win.box_h("left") == 80.0
    assert win.box_w("right") == 140.0
    assert win.box_x("right") == win.box_x("left") + 240.0 + 16.0
    assert win.box_w("oa") == win.box_w("ob")
    assert win.box_h("oa") == win.box_h("ob")
    assert win.box_y("oa") == win.box_y("left") + 80.0 + 12.0

    // Runtime arbitrary dynamic update (no static class list!)
    dyn_w.set_f64(317.5)
    dyn_hex.set("rgba(236, 72, 153, 0.8)")
    win.step(16)
    assert win.box_w("left") == 317.5
    assert win.box_w("right") == 140.0
}

test "flexbox, css grid, container gap, and zstack absolute layout geometry" {
    let app = App.new("LayoutTest")
    let win = app.window("LayoutTest", 1000, 600)
    win.render(|| {
        ui {
            HStack#root(style: Style.new().fill()) {
                VStack#sidebar(gap: 8, style: Style.new().w(200).h_full().p(16)) {
                    Text#s1 { "Sidebar" }
                }
                VStack#main(gap: 16, style: Style.new().flex(1).h_full().p(20)) {
                    Grid#cards(cols: 3, gap: 12) {
                        Box#c1(style: Style.new().h(80))
                        Box#c2(style: Style.new().h(80))
                        Box#c3(style: Style.new().h(80))
                        Box#c4(style: Style.new().h(100))
                    }
                    ZStack#stage(style: Style.new().flex(1).relative()) {
                        Box#base(style: Style.new().fill())
                        Box#badge(style: Style.new().absolute().top(12).right(16).size(120, 32).z_index(10))
                    }
                }
            }
        }
    })
    win.mount_headless()

    assert win.box_x("sidebar") == 0.0
    assert win.box_w("sidebar") == 200.0
    assert win.box_h("sidebar") == 600.0
    assert win.box_x("main") == 200.0
    assert win.box_w("main") == 800.0

    // 3-col grid inside main (800 - 2*20 padding = 760px; 3 cols + 2*12 gap => 736/3 = 245.33px)
    let cw = win.box_w("c1")
    assert cw > 244.0 && cw < 247.0
    assert win.box_x("c2") > win.box_x("c1") + 250.0
    assert win.box_x("c3") > win.box_x("c2") + 250.0
    assert win.box_y("c4") > win.box_y("c1") + 80.0
    assert win.box_h("c4") == 100.0

    // Absolute badge anchored to top-right of ZStack#stage
    let sx = win.box_x("stage")
    let sw = win.box_w("stage")
    let sy = win.box_y("stage")
    assert win.box_w("badge") == 120.0
    assert win.box_h("badge") == 32.0
    assert win.box_y("badge") == sy + 12.0
    assert win.box_x("badge") == sx + sw - 16.0 - 120.0

    let lj = win.layout_json()
    assert str.contains(lj, "\"id\":\"sidebar\"")
    assert str.contains(lj, "\"id\":\"badge\"")
}

test "fine-grained signals, batch coalescing, and button clicks" {
    let count = Signal.new(0)
    let label = StrSignal.new("Ready")
    let app = App.new("SignalTest")
    let win = app.window("SignalTest", 640, 400)

    win.render(|| {
        let c = count.get()
        let l = label.get()
        ui {
            VStack#root(gap: 16, style: Style.new().fill().p(24)) {
                Text#out { "$l: $c" }
                Button#inc(style: Style.new().size(140, 40), on_click: || {
                    let _ = count.add(1)
                    label.set("Clicked")
                }) { "Increment" }
            }
        }
    })
    win.mount_headless()
    assert win.render_count() == 1
    assert str.eq(win.node_text("out"), "Ready: 0")

    // Batch 4 mutations -> coalesced into a single re-render on next step!
    ui.batch(|| {
        count.set(1)
        count.set(2)
        count.set(3)
        label.set("Batched")
    })
    win.step(16)
    assert win.render_count() == 2
    assert str.eq(win.node_text("out"), "Batched: 3")

    // Real hit-tested click on #inc button
    assert win.click_id("inc")
    assert count.get() == 4
    assert str.eq(win.node_text("out"), "Clicked: 4")
}

test "interactive switch, checkbox, slider, input, spring animations, and scrollview" {
    let on = Signal.from_bool(false)
    let agreed = Signal.from_bool(false)
    let vol = Signal.from_f64(25.0)
    let query = StrSignal.new("")
    let submitted = StrSignal.new("")

    let app = App.new("ControlsTest")
    let win = app.window("ControlsTest", 800, 500)
    let row_style = Style.new().w_full().h(48).radius(10).bg(Color.hex(0x27272a))
    win.render(|| {
        let is_on = on.get_bool()
        let is_ag = agreed.get_bool()
        let v = vol.get_f64()
        let q = query.get()
        ui {
            VStack#root(gap: 12, style: Style.new().fill().p(16)) {
                HStack(gap: 16, style: Style.new().items("center")) {
                    Switch#sw(checked: is_on, on_toggle: |c| { on.set_bool(c) })
                    Checkbox#cb(checked: is_ag, on_toggle: |c| { agreed.set_bool(c) })
                    Slider#sl(style: Style.new().w(200), min: 0, max: 100, value: v, on_slide: |nv| { vol.set_f64(nv) })
                }
                Input#search(style: Style.new().w(300), value: q, placeholder: "Search...",
                    on_change: |s| { query.set(s) },
                    on_submit: |s| { submitted.set(s) }
                )
                ScrollView#list(gap: 8, style: Style.new().flex(1).p(8)) {
                    for i in 0..20 {
                        Box(key: "row-$i", style: row_style) {
                            Text { "Item $i" }
                        }
                    }
                }
            }
        }
    })
    win.mount_headless()

    // Toggle switch -> flips bool and starts spring animation!
    assert !on.get_bool()
    assert win.click_id("sw")
    assert on.get_bool()
    assert win.active_animations() > 0

    // Advance spring animation frames until settled
    let _ = app.run_frames(60, 16)
    assert win.active_animations() == 0

    // Toggle checkbox
    assert win.click_id("cb")
    assert agreed.get_bool()

    // Click near 75% of slider width
    let sx = win.box_x("sl")
    let sy = win.box_y("sl") + win.box_h("sl") * 0.5
    let sw_w = win.box_w("sl")
    assert win.click_at(sx + sw_w * 0.75, sy)
    assert vol.get_f64() > 65.0 && vol.get_f64() < 85.0

    // Input typing + submit
    assert win.type_into("search", "grace ui")
    assert str.eq(query.get(), "grace ui")
    assert win.submit_id("search")
    assert str.eq(submitted.get(), "grace ui")

    // ScrollView preserves scroll position across re-renders
    let lx = win.box_x("list") + 20.0
    let ly = win.box_y("list") + 20.0
    win.scroll_at(lx, ly, 0.0, 140.0)
    assert str.contains(win.layout_json(), "\"scroll_y\":140.00")
    query.set("still scrolled")
    win.step(16)
    assert str.contains(win.layout_json(), "\"scroll_y\":140.00")
}

test "webview bidirectional ipc, canvas with typed colors, keyboard shortcuts, and timers" {
    let last_msg = StrSignal.new("")
    let last_key = StrSignal.new("")
    let ticks = Signal.new(0)
    let draws = Signal.new(0)

    let app = App.new("BridgeTest")
    let win = app.window("BridgeTest", 800, 600)
    win.on_key(|ev| {
        if ev.ctrl() {
            last_key.set(str.concat("ctrl+", ev.key()))
        } else {
            last_key.set(ev.key())
        }
    })
    let tid = app.on_interval(20, || { let _ = ticks.add(1) })

    win.render(|| {
        ui {
            VStack#root(gap: 12, style: Style.new().fill().p(16)) {
                WebView#wv(
                    url: "https://grace.egoist.dev",
                    style: Style.new().flex(1).radius(14),
                    on_message: |m| { last_msg.set(m) }
                )
                Canvas#cv(style: Style.new().h(120), on_draw: |ctx| {
                    let _ = draws.add(1)
                    ctx.clear(Color.hex(0x09090b))
                    ctx.fill_rounded_rect(8.0, 8.0, 100.0, 40.0, 8.0, Color.hex(0x6366f1))
                    ctx.fill_circle(160.0, 40.0, 20.0, Color.rgba(236, 72, 153, 0.9))
                    ctx.fill_text(16.0, 60.0, "Grace Canvas", 14.0, Color.white())
                })
            }
        }
    })
    win.mount_headless()

    // WebView URL + JS->Grace IPC
    assert str.eq(win.node_prop("wv", "url"), "https://grace.egoist.dev")
    assert win.send_webview_msg("wv", "ping:42")
    assert str.eq(last_msg.get(), "ping:42")

    // Keyboard shortcut with modifier
    win.press_key("k", ui.MOD_CTRL)
    assert str.eq(last_key.get(), "ctrl+k")

    // Timers + cancel_timer in deterministic frame runner
    let _ = app.run_frames(5, 20)
    assert ticks.get() == 5
    app.cancel_timer(tid)
    let _ = app.run_frames(5, 20)
    assert ticks.get() == 5

    assert str.len(ui.backend()) > 0
    let _ = draws.get()
}

test "hover/dark/light style overrides, textarea, and keyed reconciliation" {
    let hovered = Signal.from_bool(false)
    let reversed = Signal.from_bool(false)
    let notes = StrSignal.new("initial")

    let app = App.new("StateTest")
    let win = app.window("StateTest", 720, 480)
    win.set_theme("dark")

    let root_st = Style.new()
        .fill().p(16).bg(Color.hex(0xfafafa))
        .dark(Style.new().bg(Color.hex(0x09090b)))

    let hover_btn_st = Style.new()
        .size(160, 40).radius(10)
        .bg(Color.hex(0xe4e4e7)).transition(150)
        .hover(Style.new().bg(Color.hex(0x4f46e5)).scale(1.04))
        .dark(Style.new().bg(Color.hex(0x27272a)).hover(Style.new().bg(Color.hex(0x6366f1)).scale(1.05)))

    win.render(|| {
        let rev = reversed.get_bool()
        let txt = notes.get()
        ui {
            VStack#root(gap: 12, style: root_st) {
                HStack(gap: 12, style: Style.new().items("center")) {
                    Button#hover-btn(
                        style: hover_btn_st,
                        on_hover: |h| { hovered.set_bool(h) }
                    ) { "Hover Me" }
                    Badge#pill(style: Style.new().bg(Color.hex(0x4f46e5)).color(Color.white())) { "v1" }
                }
                TextArea#notes(value: txt, style: Style.new().h(90), on_change: |v| { notes.set(v) })
                VStack#keyed(gap: 8) {
                    if !rev {
                        Box#k1(key: "alpha", style: Style.new().h(30)) { Text { "Alpha" } }
                        Box#k2(key: "beta", style: Style.new().h(30)) { Text { "Beta" } }
                    } else {
                        Box#k2(key: "beta", style: Style.new().h(30)) { Text { "Beta" } }
                        Box#k1(key: "alpha", style: Style.new().h(30)) { Text { "Alpha" } }
                    }
                }
            }
        }
    })
    win.mount_headless()

    assert win.is_dark()
    assert !hovered.get_bool()
    let hx = win.box_x("hover-btn") + win.box_w("hover-btn") * 0.5
    let hy = win.box_y("hover-btn") + win.box_h("hover-btn") * 0.5
    win.hover_at(hx, hy)
    assert hovered.get_bool()
    assert win.active_animations() > 0
    let _ = app.run_frames(20, 16)
    assert win.active_animations() == 0
    assert str.contains(win.layout_json(), "\"scale\":1.050")
    win.hover_at(1.0, 1.0)
    assert !hovered.get_bool()

    // Live theme switching dark -> light -> dark
    win.set_theme("light")
    assert !win.is_dark()
    win.set_theme("dark")
    assert win.is_dark()

    // TextArea typing
    assert win.type_into("notes", "line 1\nline 2")
    assert str.eq(notes.get(), "line 1\nline 2")
    assert str.eq(win.node_text("notes"), "line 1\nline 2")

    // Keyed reorder swaps vertical positions cleanly
    let y1_before = win.box_y("k1")
    let y2_before = win.box_y("k2")
    assert y1_before < y2_before
    reversed.set_bool(true)
    win.step(16)
    assert win.box_y("k2") < win.box_y("k1")
}

test "display typography (letter_spacing, line_height, black/extrabold) and mono canvas text" {
    let app = App.new("TypoTest")
    let win = app.window("TypoTest", 900, 500)
    win.render(|| {
        ui {
            VStack#root(gap: 12, style: Style.new().fill().p(24).items("start").bg(Color.hex(0x050505))) {
                Text#tight(style: Style.new().font_size(80).black().line_height(0.80).letter_spacing(-0.068).color(Color.hex(0xf5f3ee))) { "GRACE." }
                Text#loose(style: Style.new().font_size(80).extrabold().line_height(1.20).letter_spacing(0.08).color(Color.hex(0xf5f3ee))) { "GRACE." }
                Canvas#mono-cv(style: Style.new().w_full().h(80), on_draw: |ctx| {
                    ctx.clear(Color.hex(0x050505))
                    ctx.fill_text_mono(0.0, 8.0, "SCOPED ARENA", 16.0, Color.hex(0xf5f3ee))
                    ctx.fill_text_mono_right(ctx.width(), 8.0, "135 ms", 16.0, Color.hex(0x00e599))
                })
            }
        }
    })
    win.mount_headless()

    assert win.box_w("tight") < win.box_w("loose")
    assert win.box_h("tight") < win.box_h("loose")
    assert win.box_h("mono-cv") == 80.0
}

test "router url matching, params, query decoding, hash, and history stack" {
    let r = Router.new("/docs/tour/?tab=2&q=hello%20world#intro")
    assert str.eq(r.path(), "/docs/tour")
    assert str.eq(r.peek_path(), "/docs/tour")
    assert str.eq(r.full_path(), "/docs/tour?tab=2&q=hello%20world#intro")
    assert str.eq(r.query_raw(), "tab=2&q=hello%20world")
    assert str.eq(r.query("tab"), "2")
    assert str.eq(r.query("q"), "hello world")
    assert str.eq(r.query("missing"), "")
    assert str.eq(r.hash(), "intro")

    // Exact, :param, and *wildcard pattern matching
    assert r.matches("/docs/tour")
    assert !r.matches("/docs")
    assert r.matches("/docs/:slug")
    assert str.eq(r.param("/docs/:slug", "slug"), "tour")
    assert r.matches("/docs/*rest")
    assert str.eq(r.param("/docs/*rest", "rest"), "tour")
    assert !r.matches("/stdlib/:mod")

    // Normalization of /index.html and trailing slashes
    let changes = Signal.new(0)
    let last_path = StrSignal.new("")
    r.on_change(|p| {
        let _ = changes.add(1)
        last_path.set(p)
    })

    r.push("/docs/index.html")
    assert str.eq(r.path(), "/docs")
    assert changes.get() == 1
    assert str.eq(last_path.get(), "/docs")
    assert r.can_back()
    assert !r.can_forward()

    r.push("/posts/42/comments?sort=top#c9")
    assert r.matches("/posts/:id/:section")
    assert str.eq(r.param("/posts/:id/:section", "id"), "42")
    assert str.eq(r.param("/posts/:id/:section", "section"), "comments")
    assert str.eq(r.query("sort"), "top")
    assert str.eq(r.hash(), "c9")

    // History back / forward / replace
    r.back()
    assert str.eq(r.path(), "/docs")
    assert r.can_back()
    assert r.can_forward()

    r.forward()
    assert str.eq(r.path(), "/posts/42/comments")
    assert !r.can_forward()

    r.replace("/stdlib?q=tls")
    assert str.eq(r.path(), "/stdlib")
    assert str.eq(r.query("q"), "tls")
    r.back()
    assert str.eq(r.path(), "/docs")

    // Static route manifest registration for SSG
    r.route("/")
    r.route("/docs/")
    r.route("/docs/tour")
    r.route("/docs/tour") // deduplicated
    assert r.route_count() == 3
    assert str.eq(r.route_at(0), "/")
    assert str.eq(r.route_at(1), "/docs")
    assert str.eq(r.route_at(2), "/docs/tour")
}

test "Link element auto-routing, reactive re-render, and custom on_click" {
    let app = App.new("LinkTest")
    let win = app.window("LinkTest", 800, 500)
    let router = Router.new("/")
    win.set_router(router)
    let custom_hits = Signal.new(0)

    win.render(|| {
        let p = router.path()
        let post_id = if router.matches("/posts/:id") { router.param("/posts/:id", "id") } else { "none" }
        ui {
            VStack#root(gap: 12, style: Style.new().fill().p(20)) {
                Text#loc { "path=$p id=$post_id" }
                HStack(gap: 12) {
                    Link#to-post(href: "/posts/42", style: Style.new().size(140, 36)) { "Open Post 42" }
                    Link#custom-nav(
                        href: "/posts/99",
                        style: Style.new().size(140, 36),
                        on_click: || {
                            let _ = custom_hits.add(1)
                            router.push("/override")
                        }
                    ) { "Override" }
                    Link#ext-link(href: "https://grace.egoist.dev", external: true, style: Style.new().size(140, 36)) { "External" }
                }
            }
        }
    })
    win.mount_headless()
    assert str.eq(win.node_text("loc"), "path=/ id=none")

    // Clicking internal Link automatically pushes href and re-renders!
    assert win.click_id("to-post")
    assert str.eq(router.path(), "/posts/42")
    assert str.eq(win.node_text("loc"), "path=/posts/42 id=42")

    // Custom on_click that navigates prevents duplicate push of href
    assert win.click_id("custom-nav")
    assert custom_hits.get() == 1
    assert str.eq(router.path(), "/override")
    assert str.eq(win.node_text("loc"), "path=/override id=none")

    // Back returns directly to /posts/42 (no duplicate /posts/99 entry)
    router.back()
    win.step(16)
    assert str.eq(router.path(), "/posts/42")
    assert str.eq(win.node_text("loc"), "path=/posts/42 id=42")
}

test "server-side rendering (render_ssr, render_ssr_document) and static site prerendering" {
    let app = App.new("SsrTest")
    let win = app.window("SsrTest", 1024, 640)
    let router = Router.new("/")
    win.set_router(router)
    router.route("/")
    router.route("/docs/tour")
    router.route("/about")

    let sync_meta = || {
        let p = router.peek_path()
        if str.eq(p, "/docs/tour") {
            win.set_title("Tour · SsrTest")
            win.set_description("Language tour static page.")
        } else if str.eq(p, "/about") {
            win.set_title("About · SsrTest")
            win.set_description("About SsrTest static page.")
        } else {
            win.set_title("Home · SsrTest")
            win.set_description("Home static landing page.")
        }
    }
    sync_meta()
    router.on_change(|_| { sync_meta() })

    let link_st = Style.new().px(12).py(6).color(Color.hex(0xf5f3ee)).hover(Style.new().color(Color.hex(0xff3b1f)))
    let sample_doc = "<!DOCTYPE html><html><head><style>:root{--ink:#fff}body{color:var(--ink)}</style></head><body><h1>Tour Heading</h1><p>Zero JS static HTML.</p><script>window.__xss=1;</script></body></html>"

    win.render(|| {
        let p = router.path()
        ui {
            VStack#root(gap: 16, style: Style.new().fill().bg(Color.hex(0x050505)).color(Color.hex(0xf5f3ee))) {
                HStack(gap: 16) {
                    Link#nav-home(href: "/", style: link_st) { "Home" }
                    Link#nav-docs(href: "/docs/tour", style: link_st) { "Tour" }
                    Link#nav-about(href: "/about", style: link_st) { "About" }
                }
                if str.eq(p, "/docs/tour") {
                    WebView#doc-wv(html: sample_doc, style: Style.new().flex(1).w_full())
                } else if str.eq(p, "/about") {
                    Text#about-body { "Built with Grace SSR." }
                } else {
                    VStack(gap: 12) {
                        H1#hero-title(style: Style.new().font_size(48).black()) { "Static Grace." }
                        Canvas#chart(style: Style.new().w(400).h(120), on_draw: |ctx| {
                            ctx.clear(Color.hex(0x050505))
                            ctx.fill_rect(10.0, 10.0, 120.0, 24.0, Color.hex(0x00e599))
                            ctx.fill_text_mono(16.0, 48.0, "SCOPED ARENA", 14.0, Color.hex(0xf5f3ee))
                        })
                    }
                }
            }
        }
    })

    // 1. Fragment SSR on home route (inline SVG canvas + real <a href> + :hover CSS + semantic <h1>)
    let frag = win.render_ssr()
    assert str.contains(frag, "<a id=\"nav-docs\"")
    assert str.contains(frag, "href=\"/docs/tour\"")
    assert str.contains(frag, "<h1 id=\"hero-title\"")
    assert str.contains(frag, "Static Grace.</h1>")
    assert str.contains(frag, "<svg id=\"chart\"")
    assert str.contains(frag, "fill=\"#00e599\"")
    assert str.contains(frag, "SCOPED ARENA")
    assert str.contains(frag, ":hover{color:#ff3b1f!important;}")

    // 2. Full HTML5 document SSR with hydration boot script
    let doc_html = win.render_ssr_document("/grace_web.js", "/app.wasm")
    assert str.contains(doc_html, "<!doctype html>")
    assert str.contains(doc_html, "<title>Home · SsrTest</title>")
    assert str.contains(doc_html, "<meta name=\"description\" content=\"Home static landing page.\">")
    assert str.contains(doc_html, "data-grace-ssr=\"1\"")
    assert str.contains(doc_html, "<script src=\"/grace_web.js\"></script>")
    assert str.contains(doc_html, "window.__graceBootWeb({wasmUrl:\"/app.wasm\"});")

    // 3. Multi-route static site prerendering (`app.prerender`) including Declarative Shadow DOM WebView!
    let tmp_dir = fs_temp_dir_create("grace_ssr_")
    assert str.len(tmp_dir) > 0
    defer { assert fs.remove_all(tmp_dir) }
    let n_written = app.prerender(tmp_dir, "/grace_web.js", "/app.wasm")
    assert n_written == 3

    let home_f = fs.read_text(str.concat(tmp_dir, "/index.html"))
    let tour_f = fs.read_text(str.concat(tmp_dir, "/docs/tour/index.html"))
    let about_f = fs.read_text(str.concat(tmp_dir, "/about/index.html"))

    assert str.contains(home_f, "<title>Home · SsrTest</title>")
    assert str.contains(home_f, "<svg id=\"chart\"")

    assert str.contains(tour_f, "<title>Tour · SsrTest</title>")
    assert str.contains(tour_f, "<meta name=\"description\" content=\"Language tour static page.\">")
    assert str.contains(tour_f, "<template shadowrootmode=\"open\">")
    assert str.contains(tour_f, ":host{--ink:#fff}")
    assert str.contains(tour_f, ".grace-wv-body{color:var(--ink)}")
    assert str.contains(tour_f, "<h1>Tour Heading</h1>")
    assert !str.contains(tour_f, "window.__xss")

    assert str.contains(about_f, "<title>About · SsrTest</title>")
    assert str.contains(about_f, "Built with Grace SSR.")
}

static mut g_test_rpc_store: str = "init"
static mut g_test_rpc_void_hits: i64 = 0

@server
fn srv_echo_quote(author: str, msg: str) -> str {
    str.concat(author, str.concat(": ", msg))
}

@server
fn srv_compute_score(base: i64, mul: f64, bonus: bool) -> f64 {
    var out = (base as f64) * mul
    if bonus { out = out + 2.5 }
    out
}

@server
fn srv_is_even(n: i64) -> bool {
    (n % 2) == 0
}

@server
fn srv_bump_void(delta: i64) {
    g_test_rpc_void_hits += delta
}

@server
fn srv_append_item(item: str) -> str {
    g_test_rpc_store = str.concat(g_test_rpc_store, str.concat(",", item))
    g_test_rpc_store
}

@server
fn srv_get_items() -> str {
    g_test_rpc_store
}

test "@server fn typed RPC (.rpc and .rpc_with_status) across str, i64, f64, bool, void" {
    let app = App.new("RpcUnitTest")
    let win = app.window("RpcUnitTest", 640, 400)
    let echoed = StrSignal.new("")
    let score_sig = Signal.from_f64(0.0)
    let even_sig = Signal.from_bool(false)
    let status_sig = Signal.new(0)
    let void_done = Signal.from_bool(false)

    win.render(|| {
        let e = echoed.get()
        ui {
            VStack#root(gap: 8, style: Style.new().fill().p(16)) {
                Text#echo-out { "$e" }
                Button#b-str(style: Style.new().size(120, 32), on_click: || {
                    srv_echo_quote.rpc("alice", "say \"hi\"\nline2", |res| {
                        echoed.set(res)
                    })
                }) { "Str RPC" }
                Button#b-num(style: Style.new().size(120, 32), on_click: || {
                    srv_compute_score.rpc_with_status(4, 2.5, true, |st, val| {
                        status_sig.set(st)
                        score_sig.set_f64(val)
                    })
                }) { "Float RPC" }
                Button#b-bool(style: Style.new().size(120, 32), on_click: || {
                    srv_is_even.rpc(42, |ok| { even_sig.set_bool(ok) })
                }) { "Bool RPC" }
                Button#b-void(style: Style.new().size(120, 32), on_click: || {
                    srv_bump_void.rpc(7, || { void_done.set_bool(true) })
                }) { "Void RPC" }
            }
        }
    })
    win.mount_headless()

    assert win.click_id("b-str")
    assert str.eq(echoed.get(), "alice: say \"hi\"\nline2")
    assert str.eq(win.node_text("echo-out"), "alice: say \"hi\"\nline2")

    assert win.click_id("b-num")
    assert status_sig.get() == 200
    assert score_sig.get_f64() == 12.5

    assert win.click_id("b-bool")
    assert even_sig.get_bool()

    g_test_rpc_void_hits = 0
    assert win.click_id("b-void")
    assert void_done.get_bool()
    assert g_test_rpc_void_hits == 7
}

test "live full-stack SSR+RPC HTTP server (start_server_bg, on_ssr, __grace-state, 404, remote fetch/rpc)" {
    g_test_rpc_store = "alpha"
    let app = App.new("FullStackHttpTest")
    let win = app.window("FullStackHttpTest", 800, 500)
    let router = Router.new("/")
    win.set_router(router)
    let items_sig = StrSignal.new("")

    app.on_ssr(|_| {
        let cur = srv_get_items()
        app.set_ssr_data("items", cur)
        app.set_ssr_data("xss", "</script><evil>")
        items_sig.set(cur)
    })

    win.render(|| {
        let p = router.path()
        let it = items_sig.get()
        if str.eq(p, "/") {
            win.set_title("Home · FullStack")
            win.set_status(200)
        } else {
            win.set_title("404 · FullStack")
            win.set_status(404)
        }
        ui {
            VStack#root(gap: 10, style: Style.new().fill().p(16)) {
                Text#items-out { "items=$it" }
                Button#add-remote(style: Style.new().size(140, 36), on_click: || {
                    srv_append_item.rpc("beta", |updated| {
                        items_sig.set(updated)
                    })
                }) { "Add Beta" }
            }
        }
    })
    win.mount_headless()

    let port = app.start_server_bg(0, "")
    assert port > 0
    let base = str.concat("http://127.0.0.1:", str.from_i64(port))
    app.set_api_base(base)

    // 1. Live SSR GET / over real loopback TCP HTTP
    let home_st = Signal.new(0)
    let home_body = StrSignal.new("")
    app.fetch_get("/", |st, body| {
        home_st.set(st)
        home_body.set(body)
    })
    assert home_st.get() == 200
    assert str.contains(home_body.get(), "<title>Home · FullStack</title>")
    assert str.contains(home_body.get(), "items=alpha")
    assert str.contains(home_body.get(), "<script id=\"__grace-state\" type=\"application/json\">")
    assert str.contains(home_body.get(), "<\\/script><evil>")

    // 2. Live SSR 404 status code on unknown route
    let nf_st = Signal.new(0)
    app.fetch_get("/does-not-exist", |st, _| { nf_st.set(st) })
    assert nf_st.get() == 404

    // 3. Click #add-remote -> executes POST http://127.0.0.1:<port>/_rpc/srv_append_item over real TCP!
    assert win.click_id("add-remote")
    assert str.eq(items_sig.get(), "alpha,beta")
    assert str.eq(win.node_text("items-out"), "items=alpha,beta")

    // 4. Subsequent GET / live SSR now renders the updated server state!
    let home_body2 = StrSignal.new("")
    app.fetch_get("/", |_, body| { home_body2.set(body) })
    assert str.contains(home_body2.get(), "items=alpha,beta")

    app.stop_server()
}

test "declarative route tree, nested layouts, Outlet, specificity, typed params/search, and dynamic meta" {
    let app = App.new("DeclRouteTest")
    let win = app.window("DeclRouteTest", 900, 600)

    let docs = Route.layout("/docs")
        .view(|ctx| {
            // Test explicit `@ctx.outlet()` inside nested layout
            ui {
                HStack#docs-shell(gap: 8, style: Style.new().flex(1).w_full()) {
                    Text#docs-nav { "DOCS_SIDEBAR" }
                    @ctx.outlet()
                }
            }
        })
        .child(
            Route.index()
                .title("Docs Home")
                .view(|_| { ui { Text#docs-body { "DOCS_INDEX" } } })
        )
        .child(
            Route.screen("/new")
                .title("New Doc")
                .view(|_| { ui { Text#docs-body { "DOCS_STATIC_NEW" } } })
        )
        .child(
            Route.screen("/:slug")
                .title_fn(|ctx| { str.concat("Doc: ", ctx.param("slug")) })
                .description_fn(|ctx| { str.concat("Guide for ", ctx.param("slug")) })
                .view(|ctx| {
                    let s = ctx.param("slug")
                    ui { Text#docs-body { "DOC_SLUG=$s" } }
                })
        )
        .child(
            Route.screen("/*rest")
                .title("CatchAll")
                .view(|ctx| {
                    let r = ctx.param("rest")
                    ui { Text#docs-body { "DOC_WILD=$r" } }
                })
        )

    let typed_screen = Route.screen("/items/:id/:price/:active")
        .title("Typed Item")
        .view(|ctx| {
            let id = ctx.param_i64("id", -1)
            let price = ctx.param_f64("price", 0.0)
            let act = ctx.param_bool("active", false)
            let q = ctx.search_or("q", "none")
            let page = ctx.search_i64("page", 1)
            let draft = ctx.search_bool("draft", false)
            let h = ctx.hash()
            let p10 = (price * 10.0) as i64
            let a_i: i64 = if act { 1 } else { 0 }
            let d_i: i64 = if draft { 1 } else { 0 }
            ui {
                Text#typed-out { "id=$id|p10=$p10|act=$a_i|q=$q|pg=$page|dr=$d_i|h=$h" }
            }
        })

    let root = Route.layout("/")
        .view(|ctx| {
            let p = ctx.path()
            ui {
                VStack#app-shell(gap: 0, style: Style.new().fill()) {
                    Text#top-bar { "SHELL:$p" }
                    Outlet
                }
            }
        })
        .not_found(|ctx| {
            let bad = ctx.path()
            ui { Text#nf-view { "CUSTOM_404:$bad" } }
        })
        .child(
            Route.index()
                .title("Root Home")
                .description("Welcome home")
                .view(|_| { ui { Text#home-body { "HOME_INDEX" } } })
        )
        .child(docs)
        .child(typed_screen)

    let router = Router.from_routes(root)
    win.mount_router(router)
    win.mount_headless()

    assert str.eq(win.node_text("top-bar"), "SHELL:/")
    assert str.eq(win.node_text("home-body"), "HOME_INDEX")

    // Nested layout index
    router.push("/docs")
    win.step(16.0)
    assert str.eq(win.node_text("docs-nav"), "DOCS_SIDEBAR")
    assert str.eq(win.node_text("docs-body"), "DOCS_INDEX")

    // Route specificity: static `/docs/new` beats `/:slug`
    router.push("/docs/new")
    win.step(16.0)
    assert str.eq(win.node_text("docs-body"), "DOCS_STATIC_NEW")

    // Dynamic param `/:slug` + dynamic `title_fn` & `description_fn`
    router.push("/docs/ownership")
    win.step(16.0)
    assert str.eq(win.node_text("docs-body"), "DOC_SLUG=ownership")
    let doc_html = win.render_ssr_document("/grace_web.js", "/app.wasm")
    assert str.contains(doc_html, "<title>Doc: ownership</title>")
    assert str.contains(doc_html, "content=\"Guide for ownership\"")

    // Wildcard `/*rest` beats nothing above it and catches multi-segment remainder
    router.push("/docs/a/b/c")
    win.step(16.0)
    assert str.eq(win.node_text("docs-body"), "DOC_WILD=a/b/c")

    // Typed params, search params, and hash
    router.push("/items/42/3.5/true?q=grace&page=7&draft=yes#sec2")
    win.step(16.0)
    assert str.eq(win.node_text("typed-out"), "id=42|p10=35|act=1|q=grace|pg=7|dr=1|h=sec2")

    // 404 renders `.not_found` INSIDE the root layout shell
    router.push("/no/such/page")
    win.step(16.0)
    assert str.eq(win.node_text("top-bar"), "SHELL:/no/such/page")
    assert str.eq(win.node_text("nf-view"), "CUSTOM_404:/no/such/page")
}

test "route before_load guards, client redirect, and live HTTP 302 redirect" {
    let app = App.new("GuardTest")
    let win = app.window("GuardTest", 640, 400)
    let logged_in = Signal.from_bool(false)

    let root = Route.layout("/")
        .view(|_| { ui { VStack#shell(style: Style.new().fill()) { Outlet } } })
        .child(
            Route.index().title("Public").view(|_| { ui { Text#page { "PUBLIC" } } })
        )
        .child(
            Route.screen("/login").title("Login").view(|_| { ui { Text#page { "LOGIN_FORM" } } })
        )
        .child(
            Route.screen("/admin")
                .title("Admin")
                .before_load(|ctx| {
                    if !logged_in.get_bool() {
                        ctx.redirect("/login")
                    }
                })
                .view(|_| { ui { Text#page { "SECRET_ADMIN" } } })
        )

    let router = Router.from_routes(root)
    win.mount_router(router)
    win.mount_headless()

    assert str.eq(win.node_text("page"), "PUBLIC")

    // Client-side navigation to /admin while logged out redirects to /login
    router.push("/admin")
    win.step(16.0)
    assert str.eq(router.path(), "/login")
    assert str.eq(win.node_text("page"), "LOGIN_FORM")

    // Live HTTP server returns real HTTP 302 on /admin while logged out
    let port = app.start_server_bg(0, "")
    assert port > 0
    app.set_api_base(str.concat("http://127.0.0.1:", str.from_i64(port)))
    let st_admin = Signal.new(0)
    app.fetch_get("/admin", |st, _| { st_admin.set(st) })
    assert st_admin.get() == 302

    // Once logged in, /admin succeeds on both HTTP (200) and client navigation
    logged_in.set_bool(true)
    let st_ok = Signal.new(0)
    let body_ok = StrSignal.new("")
    app.fetch_get("/admin", |st, body| {
        st_ok.set(st)
        body_ok.set(body)
    })
    assert st_ok.get() == 200
    assert str.contains(body_ok.get(), "SECRET_ADMIN")

    app.stop_server()
}

test "route loaders, pending/error boundaries, SWR cache, hover intent preload, and SSR state hydration" {
    let app = App.new("LoaderTest")
    let win = app.window("LoaderTest", 800, 500)
    let load_calls = Signal.new(0)
    let fail_mode = Signal.from_bool(false)
    let preload_calls = Signal.new(0)
    let async_mode = Signal.from_bool(true)

    let root = Route.layout("/")
        .view(|_| {
            ui {
                VStack#shell(gap: 8, style: Style.new().fill().p(12)) {
                    Link#lnk-pre(href: "/prefetched", style: Style.new().size(180, 36)) { "Prefetch Me" }
                    Outlet
                }
            }
        })
        .error_view(|ctx| {
            let e = ctx.error()
            ui { Text#err-box { "INHERITED_ERR:$e" } }
        })
        .child(
            Route.index().view(|_| { ui { Text#body { "HOME" } } })
        )
        .child(
            Route.screen("/data")
                .id("data-route")
                .stale_ms(60000)
                .loader(|ctx| {
                    let c = load_calls.add(1)
                    if fail_mode.get_bool() {
                        ctx.set_error("db_offline")
                    } else if ctx.is_ssr() || !async_mode.get_bool() {
                        ctx.set_data(str.concat("loaded_", str.from_i64(c)))
                    } else {
                        // Leave pending on first call until timer resolves!
                        let _ = app.after(20, || {
                            ctx.set_data(str.concat("async_", str.from_i64(c)))
                        })
                    }
                })
                .pending(|_| { ui { Text#pending-box { "LOADING_SPINNER" } } })
                .view(|ctx| {
                    let d = ctx.data()
                    ui { Text#data-box { "DATA:$d" } }
                })
        )
        .child(
            Route.screen("/prefetched")
                .id("pre-route")
                .stale_ms(60000)
                .loader(|ctx| {
                    let n = preload_calls.add(1)
                    ctx.set_data(str.concat("pre_", str.from_i64(n)))
                })
                .view(|ctx| {
                    let d = ctx.data()
                    ui { Text#pre-box { "PRE:$d" } }
                })
        )

    let router = Router.from_routes(root)
    win.mount_router(router)
    win.mount_headless()

    // 1. Hovering `<Link href="/prefetched">` triggers intent preload BEFORE click!
    assert preload_calls.get() == 0
    win.hover_at(50.0, 24.0)
    assert preload_calls.get() == 1
    // Navigating to `/prefetched` now hits the warm SWR cache (still 1 call, instant data!)
    router.push("/prefetched")
    win.step(16.0)
    assert preload_calls.get() == 1
    assert str.eq(win.node_text("pre-box"), "PRE:pre_1")

    // 2. Async loader displays `.pending` first, then swaps to `.view` when timer resolves
    router.push("/data")
    win.step(16.0)
    assert str.eq(win.node_text("pending-box"), "LOADING_SPINNER")
    let _ = app.run_frames(2, 20)
    assert str.eq(win.node_text("data-box"), "DATA:async_1")
    assert load_calls.get() == 1

    // 3. SWR cache hit: navigate away and back -> still 1 load call while within stale_ms!
    router.push("/")
    win.step(16.0)
    router.push("/data")
    win.step(16.0)
    assert load_calls.get() == 1
    assert str.eq(win.node_text("data-box"), "DATA:async_1")

    // 4. `router.invalidate()` bypasses SWR cache and triggers fresh load
    async_mode.set_bool(false)
    router.invalidate()
    win.step(16.0)
    assert load_calls.get() == 2
    assert str.eq(win.node_text("data-box"), "DATA:loaded_2")

    // 5. Loader error bubbles to parent `.error_view`
    fail_mode.set_bool(true)
    router.invalidate()
    win.step(16.0)
    assert str.eq(win.node_text("err-box"), "INHERITED_ERR:db_offline")

    // 6. SSR automatically writes route loader output into `#__grace-state` under `__r:<id>|<path>`
    fail_mode.set_bool(false)
    router.invalidate()
    let ssr_doc = win.render_ssr_document("/grace_web.js", "/app.wasm")
    assert str.contains(ssr_doc, "id=\"__grace-state\"")
    assert str.contains(ssr_doc, "__r:data-route|/data")
}

test "native tabs multi-stack, deep-link pop reconstruction, modal/sheet overlay, scroll restoration, and auto SSG" {
    let app = App.new("MobileNavTest")
    let win = app.window("MobileNavTest", 800, 600)

    let feed_stack = Route.stack("/feed")
        .child(
            Route.index().title("Feed").view(|_| {
                ui {
                    ScrollView#feed-scroll(style: Style.new().size(760, 200)) {
                        VStack(gap: 8, style: Style.new().w_full()) {
                            for i in 0..20 {
                                Box(style: Style.new().w_full().h(40)) {
                                    Text { "Feed Row $i" }
                                }
                            }
                        }
                    }
                }
            })
        )
        .child(
            Route.screen("/:id")
                .prerender_param("alpha")
                .prerender_param("beta")
                .title_fn(|ctx| { str.concat("Post ", ctx.param("id")) })
                .view(|ctx| {
                    let id = ctx.param("id")
                    let dep = ctx.stack_depth()
                    ui { Text#feed-detail { "POST=$id|DEPTH=$dep" } }
                })
        )

    let search_stack = Route.stack("/search")
        .child(
            Route.index().title("Search").view(|_| { ui { Text#search-home { "SEARCH_ROOT" } } })
        )
        .child(
            Route.screen("/:q").view(|ctx| {
                let q = ctx.param("q")
                ui { Text#search-detail { "QUERY=$q" } }
            })
        )

    let tabs = Route.tabs("/app")
        .view(|ctx| {
            let act = ctx.active_tab()
            let cnt = ctx.tab_count()
            let lbl0 = ctx.tab_label(0)
            let href1 = ctx.tab_href(1)
            ui {
                VStack#tabs-shell(gap: 0, style: Style.new().fill()) {
                    Text#tab-status { "TAB=$act|CNT=$cnt|L0=$lbl0|H1=$href1" }
                    Outlet
                }
            }
        })
        .tab("feed", "Feed", "F", feed_stack)
        .tab("search", "Search", "S", search_stack)

    let compose_sheet = Route.screen("/compose")
        .presentation("sheet")
        .title("Compose Sheet")
        .view(|ctx| {
            let m: i64 = if ctx.is_modal() { 1 } else { 0 }
            let pr = ctx.presentation()
            ui {
                VStack#sheet-inner(gap: 8, style: Style.new().p(16)) {
                    Text#sheet-info { "MODAL=$m|PRES=$pr" }
                    Button#sheet-close(style: Style.new().size(120, 36), on_click: || { ctx.dismiss() }) { "Close" }
                }
            }
        })

    let root = Route.layout("/")
        .view(|_| { ui { VStack#root(style: Style.new().fill()) { Outlet } } })
        .child(Route.index().title("Landing").view(|_| { ui { Text#landing { "LANDING" } } }))
        .child(tabs)
        .child(compose_sheet)

    let router = Router.from_routes(root)
    win.mount_router(router)
    win.mount_headless()

    // 1. Multi-stack Tabs: preserve per-tab stack & tap active tab to pop to root
    router.push("/app/feed")
    win.step(16.0)
    assert str.eq(router.active_tab(), "feed")
    assert str.eq(win.node_text("tab-status"), "TAB=feed|CNT=2|L0=Feed|H1=/app/search")

    // Scroll the Feed ScrollView before pushing detail, to verify scroll restoration on back()
    win.scroll_to("feed-scroll", 0.0, 220.0)
    assert router.scroll_y() > 200.0

    router.push("/app/feed/42")
    win.step(16.0)
    assert str.eq(win.node_text("feed-detail"), "POST=42|DEPTH=2")

    // Switch to Search tab, push deep search screen
    router.select_tab("search")
    win.step(16.0)
    assert str.eq(router.path(), "/app/search")
    assert str.eq(router.active_tab(), "search")
    router.push("/app/search/grace")
    win.step(16.0)
    assert str.eq(win.node_text("search-detail"), "QUERY=grace")

    // Switch back to Feed tab -> restores `/app/feed/42`!
    router.select_tab("feed")
    win.step(16.0)
    assert str.eq(router.path(), "/app/feed/42")
    assert str.eq(win.node_text("feed-detail"), "POST=42|DEPTH=2")

    // Select active Feed tab AGAIN -> pops to tab root `/app/feed`!
    router.select_tab("feed")
    win.step(16.0)
    assert str.eq(router.path(), "/app/feed")

    // 2. Modal / Sheet overlay renders ON TOP of background route & dismisses cleanly
    router.push("/app/feed/42")
    win.step(16.0)
    router.push("/compose")
    win.step(16.0)
    assert router.is_modal()
    assert str.eq(win.node_text("sheet-info"), "MODAL=1|PRES=sheet")
    // Background post stays mounted behind the sheet!
    assert str.eq(win.node_text("feed-detail"), "POST=42|DEPTH=2")
    assert win.click_id("sheet-close")
    win.step(16.0)
    assert !router.is_modal()
    assert str.eq(router.path(), "/app/feed/42")

    // 3. Per-history-entry scroll restoration on `back()`
    router.push("/app/feed")
    win.step(16.0)
    win.scroll_to("feed-scroll", 0.0, 240.0)
    router.push("/app/search")
    win.step(16.0)
    router.back()
    win.step(16.0)
    assert str.eq(router.path(), "/app/feed")
    assert router.scroll_y() >= 230.0

    // 4. Cold deep-link stack reconstruction: fresh router directly at `/app/feed/99` (`can_back == false`)
    let cold_router = Router.new("/app/feed/99")
    cold_router.set_root(root)
    assert !cold_router.can_back()
    assert cold_router.stack_depth() == 2
    cold_router.pop()
    assert str.eq(cold_router.path(), "/app/feed")
    assert cold_router.stack_depth() == 1

    // 5. Automatic SSG discovery from declarative Route tree (ZERO manual `router.route(...)` calls!)
    let ssg_dir = fs_temp_dir_create("grace_decl_ssg_")
    assert str.len(ssg_dir) > 0
    defer { assert fs.remove_all(ssg_dir) }
    let n_written = app.prerender(ssg_dir, "/grace_web.js", "/app.wasm")
    // Expect: /, /app/feed, /app/feed/alpha, /app/feed/beta, /app/search (sheet /compose excluded!)
    assert n_written == 5
    assert fs.exists(str.concat(ssg_dir, "/index.html"))
    assert fs.exists(str.concat(ssg_dir, "/app/feed/index.html"))
    assert fs.exists(str.concat(ssg_dir, "/app/feed/alpha/index.html"))
    assert fs.exists(str.concat(ssg_dir, "/app/feed/beta/index.html"))
    assert fs.exists(str.concat(ssg_dir, "/app/search/index.html"))
    assert !fs.exists(str.concat(ssg_dir, "/compose/index.html"))
    let alpha_html = fs.read_text(str.concat(ssg_dir, "/app/feed/alpha/index.html"))
    assert str.contains(alpha_html, "<title>Post alpha</title>")
    assert str.contains(alpha_html, "POST=alpha|DEPTH=2")
}

test "text wraps at the width its container grants and pushes siblings down" {
    let app = App.new("WrapTest")
    let win = app.window("WrapTest", 800, 600)
    win.render(|| {
        ui {
            VStack#root(style: Style.new().fill().p(10)) {
                VStack#col(gap: 0, style: Style.new().w(160)) {
                    Text#para(style: Style.new().font_size(20).line_height(1.5)) { "a paragraph long enough to need several lines" }
                    Box#after(style: Style.new().h(10))
                }
                HStack#row(gap: 0, style: Style.new().w(300)) {
                    Text#fixed(style: Style.new().font_size(14).shrink(0)) { "LABEL" }
                    Text#grow(style: Style.new().flex(1).font_size(20).line_height(1.0)) { "this one shares a row and must wrap too" }
                }
            }
        }
    })
    win.mount_headless()
    // One line is 30 px. The paragraph is clamped to its column and wraps.
    assert win.box_w("para") == 160.0
    assert win.box_h("para") >= 90.0
    assert win.box_y("after") == win.box_y("para") + win.box_h("para")
    assert win.box_h("grow") >= 40.0
    assert win.box_h("row") == win.box_h("grow")
    // A label which fits keeps its natural single-line width.
    assert win.box_w("fixed") == 42.0
}
