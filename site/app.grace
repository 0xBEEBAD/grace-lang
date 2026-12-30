// site/app.grace — Official Grace Language Website (Monumental Swiss Minimalist · std.ui)
//
// Runs identically from ONE modular Grace codebase on:
//   - Web browser (`--target web`):   grace run site/app.grace --target web --port 3000
//   - Prerendered static pages:       grace web build site -o site/dist
//   - Linux Desktop (GDK 4 / GTK 4):  grace run site/app.grace
//   - macOS Desktop (AppKit):         grace run site/app.grace
//
// Module layout:
//   theme.grace       — Color palette & responsive clamp() scale helpers
//   content.grace     — Embedded Markdown docs/specs, TOC rail & editorial HTML wrapper
//   syntax.grace      — Pure-Grace syntax highlighter & code block widget
//   canvas.grace      — HiDPI 2D Canvas painters (Arena simulator & Effect firewall)
//   components.grace  — Reusable Monumental Swiss UI primitives, top bar & footer
//   pages/*.grace     — Individual route screens & nested layouts

use std.str
use std.sys
use std.ui.{App, Router, Route, Signal, StrSignal, Style}
use theme.{c_bg, c_ink}
use content
use components
use pages.home
use pages.docs
use pages.std_docs
use pages.vs_ichor
use pages.vs_kampfer
use pages.spec
use pages.not_found

// ── Nav Highlight Helpers for Shared Layouts ───────────────────────────────

fn active_nav_page(p: str) -> i64 {
    if str.eq(p, "/") { return 0 }
    if str.eq(p, "/docs") || str.starts_with(p, "/docs/") { return 1 }
    if str.eq(p, "/std") || str.starts_with(p, "/std/") { return 2 }
    if str.eq(p, "/vs-ichor") { return 3 }
    if str.eq(p, "/vs-kampfer") { return 4 }
    if str.eq(p, "/spec") || str.starts_with(p, "/spec/") { return 5 }
    404
}

fn active_doc_from_path(p: str) -> i64 {
    if str.starts_with(p, "/docs/") {
        let idx = content.find_doc_index(str.slice(p, 6, p.len()))
        if idx >= 0 { return idx }
    }
    0
}

fn active_std_from_path(p: str) -> i64 {
    if str.starts_with(p, "/std/") {
        return std_docs.find_std_index(str.slice(p, 5, p.len()))
    }
    -1
}

fn active_spec_from_path(p: str) -> i64 {
    if str.eq(p, "/spec/grammar") { return 1 }
    if str.eq(p, "/spec/stdlib") { return 2 }
    0
}

// ── Application Entrypoint ─────────────────────────────────────────────────

pub fn main() -> i64 {
    let app = App.new("Grace")
    let win = app.window("Grace — A systems language that proves its own code", 1440, 960)
    win.min_size(360, 520)
    win.set_theme("dark")

    let backend_name = app.backend()
    // Prerender the full article as shadow DOM even on a headless build host.
    // The browser hydrates this same view without a desktop WebView library.
    let has_wv = backend_name == "ssr" || app.is_webview_available()

    // Reactive Interactive State
    let cmd_tab       = Signal.new(0)
    let cmd_hover     = Signal.from_bool(false)
    let copied_sig    = Signal.from_bool(false)
    let bench_tab     = Signal.new(0)
    let library_tab   = Signal.new(0)
    let dbm_i         = Signal.new(5)
    let dbm_n         = Signal.new(11)
    let dbm_d         = Signal.new(4)
    let dbm_preset    = Signal.new(0)
    let arena_count   = Signal.new(18)
    let arena_step    = Signal.new(1)
    let arena_auto    = Signal.from_bool(true)
    let arena_cleared = Signal.from_bool(false)
    let cap_mask      = Signal.new(5)
    let tour_tab      = Signal.new(0)
    let tour_copied   = Signal.from_bool(false)
    let cta_hover     = Signal.new(-1)
    let std_filter    = StrSignal.new("")
    let mobile_nav    = Signal.from_bool(false)

    let router = Router.new("/")

    let copy_text = |txt: str, flag: Signal| {
        app.clipboard_set(txt)
        flag.set_bool(true)
        let _ = app.after(1200, || { flag.set_bool(false) })
    }

    // Route internal links & copy buttons clicked inside embedded Markdown WebViews
    let on_wv_msg = |msg: str| {
        if str.starts_with(msg, "copy:") {
            app.clipboard_set(str.slice(msg, 5, msg.len()))
        } else if str.starts_with(msg, "open:") {
            let _ = app.open_url(str.slice(msg, 5, msg.len()))
        } else if str.starts_with(msg, "nav:") {
            let raw = str.slice(msg, 4, msg.len())
            if str.eq(raw, "/std") || str.eq(raw, "/std/") || str.eq(raw, "/std/index.html") {
                router.push("/std")
            } else if str.starts_with(raw, "/std/") {
                let sidx = std_docs.find_std_index(str.slice(raw, 5, raw.len()))
                if sidx >= 0 { router.push(std_docs.std_path(sidx)) } else { router.push("/std") }
            } else if str.starts_with(raw, "/") {
                router.push(raw)
            } else if str.contains(raw, "ichor") {
                router.push("/vs-ichor")
            } else if str.contains(raw, "kampfer") {
                router.push("/vs-kampfer")
            } else if str.contains(raw, "grammar") || str.contains(raw, "GRACE.md") {
                router.push("/spec/grammar")
            } else if str.contains(raw, "spec") || str.contains(raw, "DESIGN.md") {
                router.push("/spec")
            } else if str.contains(raw, "STDLIB.md") {
                router.push("/spec/stdlib")
            } else if str.contains(raw, "stdlib") {
                router.push("/std")
            } else {
                var slug = raw
                let hash_pos = str.find(slug, "#")
                if hash_pos >= 0 { slug = str.slice(slug, 0, hash_pos) }
                let sl_pos = str.rfind(slug, "/")
                if sl_pos >= 0 { slug = str.slice(slug, sl_pos + 1, slug.len()) }
                if str.ends_with(slug, ".html") { slug = str.slice(slug, 0, slug.len() - 5) }
                if str.ends_with(slug, ".md") { slug = str.slice(slug, 0, slug.len() - 3) }
                let sidx = std_docs.find_std_index(slug)
                if sidx >= 0 && (str.eq(router.peek_path(), "/std") || str.starts_with(router.peek_path(), "/std/")) {
                    router.push(std_docs.std_path(sidx))
                } else {
                    let found = content.find_doc_index(slug)
                    if found >= 0 { router.push(content.doc_path(found)) }
                    else if sidx >= 0 { router.push(std_docs.std_path(sidx)) }
                }
            }
        }
    }

    // ── Declarative Nested Route Tree ────
    let doc_slug_route = Route.screen("/:slug")
        .title_fn(|ctx| {
            let di = content.find_doc_index(ctx.param("slug"))
            if di >= 0 { return str.concat(content.doc_label(di), " · Grace Docs") }
            "404 · Grace"
        })
        .description_fn(|ctx| {
            let di = content.find_doc_index(ctx.param("slug"))
            if di >= 0 { return str.concat(content.doc_label(di), " — Grace programming language documentation and guides.") }
            "Page not found."
        })
        .view(|ctx| {
            let di = content.find_doc_index(ctx.param("slug"))
            if di < 0 {
                ctx.set_status(404)
                return not_found.build_not_found_view(win.width() as f64, ctx.path())
            }
            docs.build_doc_article(di, has_wv, on_wv_msg)
        })

    var ri: i64 = 1
    while ri < content.DOC_COUNT {
        let _ = doc_slug_route.prerender_param(content.doc_slug(ri))
        ri += 1
    }

    let docs_layout = Route.layout("/docs")
        .view(|ctx| { docs.build_docs_layout(win.width() as f64, active_doc_from_path(ctx.path()), mobile_nav) })
        .child(
            Route.index()
                .title(str.concat(content.doc_label(0), " · Grace Docs"))
                .description(str.concat(content.doc_label(0), " — Grace programming language documentation and guides."))
                .view(|_| { docs.build_doc_article(0, has_wv, on_wv_msg) })
        )
        .child(doc_slug_route)

    let std_mod_route = Route.screen("/:mod")
        .title_fn(|ctx| {
            let si = std_docs.find_std_index(ctx.param("mod"))
            if si >= 0 { return str.concat(std_docs.std_name(si), " · Grace Stdlib") }
            "404 · Grace"
        })
        .description_fn(|ctx| {
            let si = std_docs.find_std_index(ctx.param("mod"))
            if si >= 0 { return str.concat(std_docs.std_name(si), " — Grace standard library API documentation.") }
            "Module not found."
        })
        .view(|ctx| {
            let si = std_docs.find_std_index(ctx.param("mod"))
            if si < 0 {
                ctx.set_status(404)
                return not_found.build_not_found_view(win.width() as f64, ctx.path())
            }
            std_docs.build_std_module_article(si, has_wv, on_wv_msg)
        })

    var si_p: i64 = 0
    while si_p < content.STD_COUNT {
        let _ = std_mod_route.prerender_param(content.std_slug(si_p))
        si_p += 1
    }

    let std_layout = Route.layout("/std")
        .view(|ctx| { std_docs.build_std_layout(win.width() as f64, active_std_from_path(ctx.path()), std_filter, mobile_nav) })
        .child(
            Route.index()
                .title("Standard Library · Grace")
                .description("Browse Grace standard library modules, types and functions generated by grace doc.")
                .view(|_| { std_docs.build_std_index_article(has_wv, on_wv_msg) })
        )
        .child(std_mod_route)

    let spec_layout = Route.layout("/spec")
        .view(|ctx| { spec.build_spec_layout(win.width() as f64, active_spec_from_path(ctx.path())) })
        .child(
            Route.index()
                .title("Architecture & Design · Grace")
                .description("Grace language design and architecture rationale: provenance, algebraic effects, DBM prover, and comptime.")
                .view(|_| { spec.build_spec_article(0, has_wv, on_wv_msg) })
        )
        .child(
            Route.screen("/grammar")
                .title("Formal Grammar (GRACE.md) · Grace")
                .description("Complete formal EBNF grammar, lexical rules, type/effect semantics, and worked examples for Grace.")
                .view(|_| { spec.build_spec_article(1, has_wv, on_wv_msg) })
        )
        .child(
            Route.screen("/stdlib")
                .title("Standard Library Overview · Grace")
                .description("Grace standard library modules, example programs and platform support.")
                .view(|_| { spec.build_spec_article(2, has_wv, on_wv_msg) })
        )

    let root = Route.layout("/")
        .view(|ctx| {
            let p = ctx.path()
            let top_bar = components.build_top_bar(win.width() as f64, active_nav_page(p), active_doc_from_path(p))
            ui {
                VStack(gap: 0, style: Style.new().fill().bg(c_bg()).color(c_ink())) {
                    @top_bar
                    Outlet
                }
            }
        })
        .not_found(|ctx| {
            ctx.set_title("404 · Grace")
            ctx.set_description("Page not found.")
            not_found.build_not_found_view(win.width() as f64, ctx.path())
        })
        .child(
            Route.index()
                .title("Grace — A systems language that proves its own code")
                .description("Grace is a self-hosted language for systems and web applications with static verification, algebraic effects, native x86-64 and ARM64 code generation, and WebAssembly.")
                .view(|_| {
                    home.build_home_view(
                        win.width() as f64, backend_name, cmd_tab, cmd_hover, copied_sig, bench_tab, library_tab,
                        dbm_i, dbm_n, dbm_d, dbm_preset,
                        arena_count, arena_step, arena_auto, arena_cleared,
                        cap_mask, tour_tab, tour_copied, cta_hover,
                        copy_text
                    )
                })
        )
        .child(docs_layout)
        .child(std_layout)
        .child(
            Route.screen("/vs-ichor")
                .title("Grace 0.3.6 vs Ichor 0.4.1 · Benchmarks")
                .description("Head-to-head zero-LLVM native benchmarks comparing Grace 0.3.6 and Ichor 0.4.1 across 17 stdlib and codegen workloads plus compiler build speed.")
                .view(|_| { vs_ichor.build_ichor_view(win.width() as f64) })
        )
        .child(
            Route.screen("/vs-kampfer")
                .title("Grace 0.2.8 vs Kampfer · Archive")
                .description("Historical supercompilation measurements for Grace 0.2.8 and Kampfer.")
                .view(|_| { vs_kampfer.build_kampfer_view(win.width() as f64) })
        )
        .child(spec_layout)

    router.set_root(root)
    win.mount_router(router)

    let last_path = StrSignal.new(router.peek_path())
    router.on_change(|_| {
        let cur_p = router.peek_path()
        if !str.eq(last_path.peek(), cur_p) {
            last_path.set(cur_p)
            cta_hover.set(-1)
            mobile_nav.set_bool(false)
        }
    })

    // Live 480ms tick for the Scoped Arena vs Scattered Heap simulator (only when Home is visible)
    let _ = app.on_interval(480, || {
        if str.eq(router.peek_path(), "/") && arena_auto.peek() != 0 {
            let cur = arena_count.peek()
            if cur + 4 > 48 {
                arena_count.set(0)
                arena_cleared.set_bool(true)
            } else {
                arena_count.set(cur + 4)
                arena_cleared.set_bool(false)
            }
            let _ = arena_step.add(1)
        }
    })

    // Keyboard navigation shortcuts (Escape returns home / clears search; Alt+Left/Right navigates history)
    win.on_key(|ev| {
        if str.eq(ev.kind(), "keydown") {
            let k = ev.key()
            if ev.alt() && str.eq(k, "ArrowLeft") {
                router.back()
            } else if ev.alt() && str.eq(k, "ArrowRight") {
                router.forward()
            } else if str.eq(k, "Escape") {
                if !str.eq(router.peek_path(), "/") {
                    router.push("/")
                }
            }
        }
    })

    // Optional automated screenshot mode for desktop visual verification (`--screenshot-dir <dir>`)
    var shot_dir: str = ""
    let argc = sys.argc()
    var ai: i64 = 1
    while ai < argc {
        if str.eq(sys.arg(ai), "--screenshot-dir") && ai + 1 < argc {
            shot_dir = sys.arg(ai + 1)
        }
        ai += 1
    }
    if shot_dir.len() > 0 {
        let dir = shot_dir
        let _ = app.after(550, || { let _ = win.screenshot(str.concat(dir, "/01_home.png")) })
        let _ = app.after(1100, || { win.scroll_to("page", 0.0, 1450.0) })
        let _ = app.after(1600, || { let _ = win.screenshot(str.concat(dir, "/02_home_mid.png")) })
        let _ = app.after(2100, || { router.push("/docs/guide-native-ui") })
        let _ = app.after(3000, || { let _ = win.screenshot(str.concat(dir, "/03_docs.png")) })
        let _ = app.after(3400, || { router.push("/spec") })
        let _ = app.after(4000, || { let _ = win.screenshot(str.concat(dir, "/04_spec.png")) })
        let _ = app.after(4400, || { app.quit() })
    }

    app.run()
}
