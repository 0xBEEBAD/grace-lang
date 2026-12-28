// site/site.grace — Official Grace Language Website (Bold Minimal Edition)
//
// Built 100% in pure Grace using Grace's first-class compile-time `html { ... }` View DSL.
// Zero Rust, zero Node.js, zero npm/Bun, zero wasm-ld, zero raw HTML tag strings.

use std.web
use std.fs
use std.str
use std.sys

fn render_page(title: str, desc: str, css: str, body: str, scripts: str, base: str) -> str {
    let min_css = web.minify_css(css)
    let fav = str.concat(base, "favicon.svg")
    html {
        @raw("<!DOCTYPE html>")
        html(lang: "en") {
            head {
                meta(charset: "utf-8")
                meta(name: "viewport", content: "width=device-width,initial-scale=1")
                meta(name: "theme-color", content: "#050505")
                link(rel: "icon", type: "image/svg+xml", href: fav)
                title { {title} }
                meta(name: "description", content: desc)
                meta(property: "og:title", content: title)
                meta(property: "og:description", content: desc)
                meta(property: "og:type", content: "website")
                meta(name: "twitter:card", content: "summary_large_image")
                style { @raw(min_css) }
            }
            body {
                @raw(body)
                @raw(scripts)
            }
        }
    }
}

fn top_bar(show_home: bool, base: str) -> str {
    let idx_href = str.concat(base, "index.html")
    let std_href = str.concat(base, "stdlib.html")
    let spc_href = str.concat(base, "spec.html")
    html {
        header.top-bar {
            .wrap.top-inner {
                if show_home {
                    a.brand(href: idx_href) {
                        span { "← GRACE" }
                        span.brand-ver { "0.2.4" }
                    }
                } else {
                    a.brand(href: idx_href) {
                        span {
                            "GRACE"
                            span.dot { "." }
                        }
                        span.brand-ver { "0.2.4" }
                    }
                }
                nav.nav-links {
                    a(href: std_href) { "Stdlib" }
                    a(href: spc_href) { "Spec" }
                    a(href: "https://github.com/egoist/grace", target: "_blank", rel: "noopener") { "GitHub" }
                }
            }
        }
    }
}

fn footer(base: str) -> str {
    let std_href = str.concat(base, "stdlib.html")
    let spc_href = str.concat(base, "spec.html")
    let png_href = str.concat(base, "bench-stdlib.png")
    let llm_href = str.concat(base, "llms.txt")
    html {
        .wrap {
            footer.colophon {
                span { "Grace 0.2.4 · Inspired by Grace Ashcroft · 100% self-hosted in pure Grace" }
                .colophon-links {
                    a(href: std_href) { "Stdlib" }
                    a(href: spc_href) { "Spec" }
                    a(href: "https://github.com/egoist/grace", target: "_blank", rel: "noopener") { "GitHub" }
                    a(href: png_href) { "Poster" }
                    a(href: llm_href) { "llms.txt" }
                }
            }
        }
    }
}

fn ui_script_html() -> str {
    html {
        script(type: "module", src: "./grace-islands.js")
        script {
            @raw("const cmds={install:'mise use -g github:egoist/grace && grace new app && grace run',web:'grace web build site -o site/dist && grace web dev site',verify:'grace check --json && grace test tests/compiler_tests.grace'};let cur=cmds.install;document.querySelectorAll('[data-cmd]').forEach(b=>b.onclick=()=>{const k=b.dataset.cmd;cur=cmds[k]||cmds.install;document.querySelectorAll('[data-cmd]').forEach(x=>x.classList.toggle('active',x.dataset.cmd===k));const el=document.getElementById('cmd-out');if(el)el.textContent=cur;});const cb=document.getElementById('cmd-btn'),cl=document.getElementById('cmd-copy');if(cb)cb.onclick=()=>{navigator.clipboard?.writeText(cur);if(cl){cl.textContent='copied';cl.classList.add('done');setTimeout(()=>{cl.textContent='copy';cl.classList.remove('done');},1200);}};document.querySelectorAll('[data-tour]').forEach(b=>b.onclick=()=>{const k=b.dataset.tour;document.querySelectorAll('[data-tour]').forEach(x=>x.classList.toggle('active',x.dataset.tour===k));document.querySelectorAll('[data-pane]').forEach(p=>p.classList.toggle('active',p.dataset.pane===k));});")
        }
    }
}

fn build_home_body() -> str {
    html {
        @top_bar(false, "./")

        // ── HERO: Monumental Typography ───────────────────────────────────
        section.hero {
            .wrap {
                h1.hero-word {
                    "GRACE"
                    span.dot { "." }
                }

                .hero-statement-row {
                    p.hero-statement {
                        "A systems language that proves its own code."
                        span.hero-sub { "Zero GC. Native LLVM & Wasm32. 100% self-hosted." }
                    }
                }

                .install-block {
                    .cmd-tabs {
                        button.cmd-tab.active(type: "button", data-cmd: "install") { "install" }
                        button.cmd-tab(type: "button", data-cmd: "web") { "web" }
                        button.cmd-tab(type: "button", data-cmd: "verify") { "verify" }
                    }

                    button#cmd-btn.cmd-bar(type: "button") {
                        span.cmd-txt {
                            span.cmd-prompt { "$" }
                            span#cmd-out { "mise use -g github:egoist/grace && grace new app && grace run" }
                        }
                        span#cmd-copy.cmd-copy { "copy" }
                    }
                }

                .metrics {
                    .metric {
                        .metric-val { "8/8" }
                        .metric-lbl { "Speed & peak RSS wins across stdlib vs Blood 0.0.25" }
                    }
                    .metric {
                        .metric-val { "<0.05ms" }
                        .metric-lbl { "Built-in DBM solver proves bounds & div-zero statically" }
                    }
                    .metric {
                        .metric-val { "0" }
                        .metric-lbl { "Garbage collector pauses, Rust, Node, or wasm-ld deps" }
                    }
                    .metric {
                        .metric-val { "<5ms" }
                        .metric-lbl { "Warm compile for this full site & 4 Wasm32 islands" }
                    }
                }
            }
        }

        // ── 01: FASTER ────────────────────────────────────────────────────
        section#faster.band {
            .wrap {
                p.band-kicker {
                    "01"
                    span { "/" }
                    "PERFORMANCE"
                }
                .band-head {
                    h2 {
                        "Faster"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            strong { "8/8 speed wins and 8/8 lower peak RSS" }
                            " against Blood 0.0.25 across the standard library."
                        }
                        p.band-sub {
                            "fastrange swisstable · ips4o+lsd radix sort · sha-ni · sse4.2 crc32c · avx2 base64 · flat-tape json"
                        }
                    }
                }

                island.stage(
                    name: "bench-explorer",
                    wasm: "./islands/bench_explorer.wasm",
                    trigger: "load",
                    props: "0",
                ) {
                    .controls-bar {
                        .tabs {
                            button.tab.active(type: "button", data-tab: 0, data-on-click: "set_tab", data-arg: 0) { "speed" }
                            button.tab(type: "button", data-tab: 1, data-on-click: "set_tab", data-arg: 1) { "memory" }
                            button.tab(type: "button", data-tab: 2, data-on-click: "set_tab", data-arg: 2) { "core" }
                        }
                        span.stage-hint { "ryzen 7 9700x · abba median · exact checksums" }
                    }
                    canvas.cv-bare(
                        width: 1120,
                        height: 536,
                        style: "aspect-ratio:1120/536",
                        aria-label: "Grace vs Blood benchmark bars",
                    )
                    .band-foot {
                        span { "native --release · wait4() peak rss" }
                        a(href: "./bench-stdlib.png") { "full 1600×2000 poster ↗" }
                    }
                }
            }
        }

        // ── 02: PROVED ────────────────────────────────────────────────────
        section#proved.band {
            .wrap {
                p.band-kicker {
                    "02"
                    span { "/" }
                    "STATIC VERIFICATION"
                }
                .band-head {
                    h2 {
                        "Proved"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "An octagon/DBM solver discharges slice bounds and division-by-zero "
                            strong { "before LLVM ever emits machine code." }
                        }
                        p.band-sub {
                            "when proved, llvm elides the check · when violated, compilation halts"
                        }
                    }
                }

                island.stage(
                    name: "dbm-lab",
                    wasm: "./islands/dbm_lab.wasm",
                    trigger: "load",
                ) {
                    .controls-bar {
                        .air-steps {
                            button.air-step.active(type: "button", data-step: 0, data-on-click: "preset", data-arg: 0) { "safe" }
                            button.air-step(type: "button", data-step: 1, data-on-click: "preset", data-arg: 1) { "edge" }
                            button.air-step(type: "button", data-step: 2, data-on-click: "preset", data-arg: 2) { "off-by-one" }
                            button.air-step(type: "button", data-step: 3, data-on-click: "preset", data-arg: 3) { "div zero" }
                            button.air-step(type: "button", data-step: 4, data-on-click: "preset", data-arg: 4) { "negative" }
                        }
                        span.stage-hint { "live wasm32 verifier · buf[i] / d" }
                    }
                    .sliders-row {
                        label.slider-item {
                            "i"
                            strong#dbm-i-val { "5" }
                            input(type: "range", min: -2, max: 15, value: 5, data-on-input: "set_i")
                        }
                        label.slider-item {
                            "n"
                            strong#dbm-n-val { "11" }
                            input(type: "range", min: 1, max: 14, value: 11, data-on-input: "set_n")
                        }
                        label.slider-item {
                            "d"
                            strong#dbm-d-val { "4" }
                            input(type: "range", min: -2, max: 8, value: 4, data-on-input: "set_d")
                        }
                    }
                    canvas.cv-bare(
                        width: 1120,
                        height: 256,
                        style: "aspect-ratio:1120/256",
                        aria-label: "DBM slice bounds proof visualizer",
                    )
                    p#dbm-caption.caption-line {
                        "PROVED STATICALLY — 0 <= i < n AND d != 0 · LLVM EMITS UNCHECKED GETELEMENTPTR INBOUNDS"
                    }
                }
            }
        }

        // ── 03: ZERO TRACE ────────────────────────────────────────────────
        section#arenas.band {
            .wrap {
                p.band-kicker {
                    "03"
                    span { "/" }
                    "MEMORY MODEL"
                }
                .band-head {
                    h2 {
                        "Zero trace"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "Scoped arenas bump a pointer in "
                            strong { "three instructions" }
                            " and vanish in O(1) at scope exit."
                        }
                        p.band-sub {
                            "lifetime-free provenance blocks escapes · non-lexical drops reclaim dead buffers at last use"
                        }
                    }
                }

                island.stage(
                    name: "arena-sim",
                    wasm: "./islands/arena_sim.wasm",
                    trigger: "load",
                ) {
                    .controls-bar {
                        .action-strip {
                            button.act-btn.primary(type: "button", data-on-click: "step_alloc", data-arg: 1) { "+ allocate" }
                            button.act-btn(type: "button", data-on-click: "reset_scope", data-arg: 1) { "exit scope" }
                            button#sim-auto-btn.act-btn(type: "button", data-on-click: "toggle_auto", data-arg: 1) { "pause" }
                        }
                        span.stage-hint { "10.6M binary tree nodes · 4.0× faster than per-node heap" }
                    }
                    canvas.cv-bare(
                        width: 1120,
                        height: 292,
                        style: "aspect-ratio:1120/292",
                        aria-label: "Scoped arena vs scattered heap",
                    )
                }
            }
        }

        // ── 04: CONTAINED ─────────────────────────────────────────────────
        section#effects.band {
            .wrap {
                p.band-kicker {
                    "04"
                    span { "/" }
                    "ALGEBRAIC EFFECTS"
                }
                .band-head {
                    h2 {
                        "Contained"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "Every filesystem, clock, and socket call lives in the function's "
                            code { "with" }
                            " row. "
                            strong { "Zero ambient authority." }
                        }
                        p.band-sub {
                            "swap real clocks for task.deterministic(42) to replay concurrency races natively"
                        }
                    }
                }

                island.stage(
                    name: "effect-firewall",
                    wasm: "./islands/effect_firewall.wasm",
                    trigger: "load",
                ) {
                    .controls-bar {
                        .cap-toggles {
                            button.cap-btn.active(type: "button", data-cap: 0, data-on-click: "toggle_cap", data-arg: 0) { "fs.Read" }
                            button.cap-btn(type: "button", data-cap: 1, data-on-click: "toggle_cap", data-arg: 1) { "fs.Write" }
                            button.cap-btn.active(type: "button", data-cap: 2, data-on-click: "toggle_cap", data-arg: 2) { "net.Listen" }
                            button.cap-btn(type: "button", data-cap: 3, data-on-click: "toggle_cap", data-arg: 3) { "time.Clock" }
                        }
                        span.stage-hint { "toggle capabilities to inspect static firewall" }
                    }
                    canvas.cv-bare(
                        width: 1120,
                        height: 284,
                        style: "aspect-ratio:1120/284",
                        aria-label: "Capability firewall graph",
                    )
                }
            }
        }

        // ── 05: BUILT IN GRACE ────────────────────────────────────────────
        section#code.band {
            .wrap {
                p.band-kicker {
                    "05"
                    span { "/" }
                    "SELF-HOSTED"
                }
                .band-head {
                    h2 {
                        "Built in Grace"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "A "
                            strong { "100% self-hosted compiler" }
                            " with 24 stdlib modules, unified "
                            code { "html" }
                            " & "
                            code { "ui" }
                            " view DSL, and a direct pure-Grace Wasm32 emitter."
                        }
                        p.band-sub {
                            "this website and all 4 live wasm32 islands compile in ~4 ms · zero rust · zero node · zero wasm-ld"
                        }
                    }
                }

                .stage {
                    .controls-bar {
                        .tabs {
                            button.tab.active(type: "button", data-tour: "arenas") { "arenas & borrows" }
                            button.tab(type: "button", data-tour: "race") { "deterministic race" }
                            button.tab(type: "button", data-tour: "tail") { "musttail" }
                            button.tab(type: "button", data-tour: "web") { "html & ui dsl" }
                        }
                        span.stage-hint { "grace 0.2.4 · syntax highlighted at build time" }
                    }

                    .tour-pane.active(data-pane: "arenas") {
                        @code("impl Reader {\n    // modular split borrow: only locks `pos`, keeping `src` readable\n    pub fn advance(mut self.{pos}, n: i64) {\n        self.pos += n\n    }\n}\n\npub fn run(depth: i64) -> i64 {\n    with Arena.new() {\n        check(make_tree(depth)) // 3-instr bump, O(1) reclaim\n    }\n}")
                    }

                    .tour-pane(data-pane: "race") {
                        @code("pub fn main() -> i64 {\n    let winner = with task.deterministic(42) {\n        task.race(\n            || { task.sleep(10.ms); 100 },\n            || { task.sleep(2.ms);  200 },\n        )\n    }\n    assert winner == 200  // compiled native: 1.5 ms for 1,000 races\n    0\n}")
                    }

                    .tour-pane(data-pane: "tail") {
                        @code("fn eval(pc: i64, acc: i64) -> i64 {\n    if pc <= 0 { return acc }\n    become eval(pc - 1, acc + (pc & 7))  // llvm musttail call fastcc\n}\n\npub fn main() -> i64 {\n    println(eval(5_000_000, 0))  // constant 1.8 MiB stack\n    0\n}")
                    }

                    .tour-pane(data-pane: "web") {
                        @code("// Compile-time coalesced HTML + Wasm32 islands (auto-XSS escaped)\nfn page(user: str) -> str {\n    html {\n        section#hero.band {\n            h1 { \"hello, \" {user} }\n            island(name: \"bench\", wasm: \"./islands/bench.wasm\", trigger: \"load\") {\n                canvas.cv-bare(width: 1120, height: 536)\n            }\n        }\n    }\n}\n\n// Same DSL builds retained, diffable native UI trees\nfn counter(n: i64) -> UiNode {\n    ui {\n        VStack#app.panel(gap: 12) {\n            Text.title { \"count: $$n\" }\n            Button.primary(on_click: \"inc\") { \"+\" }\n        }\n    }\n}")
                    }
                }
            }
        }

        // ── CLOSING MONUMENT ──────────────────────────────────────────────
        section.cta-band {
            .wrap {
                h2.cta-title {
                    "Start writing Grace"
                    span.dot { "." }
                }
                .cta-list {
                    a.cta-row(href: "./stdlib.html") {
                        span.cta-label { "Standard Library" }
                        span.cta-desc { "24 modules · SIMD crypto, HTTP/1.1, JSON, Regex, CLI, UI" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./spec.html") {
                        span.cta-label { "Architecture & Spec" }
                        span.cta-desc { "Provenance, algebraic effects, DBM prover, Blood vs Rust vs Grace" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "https://github.com/egoist/grace", target: "_blank", rel: "noopener") {
                        span.cta-label { "GitHub Repository" }
                        span.cta-desc { "100% self-hosted Grace compiler, runtime, tests & benchmarks" }
                        span.cta-arrow { "↗" }
                    }
                }
            }
        }

        @footer("./")
    }
}

fn rewrite_doc_links(rendered: str, std_mods: StrVec) -> str {
    var out = rendered
    var i: i64 = 0
    while i < std_mods.len() {
        let m = std_mods.get(i)
        let old_href = str.concat("href=\"std/", str.concat(m, ".grace\""))
        let new_href = str.concat("href=\"./std/", str.concat(m, ".html\""))
        out = out.replace(old_href, new_href)
        i += 1
    }
    out = out.replace("href=\"examples/\"", "href=\"https://github.com/egoist/grace/tree/master/examples\"")
    out
}

fn build_doc_page(title: str, desc: str, md_path: str, css: str, std_mods: StrVec) -> str with fs.Read {
    let md = fs.read_text(md_path)
    let rendered = rewrite_doc_links(web.markdown_to_html(md), std_mods)
    let body = html {
        @top_bar(true, "./")
        main.wrap {
            article.doc-body {
                @raw(rendered)
            }
        }
        @footer("./")
    }
    render_page(title, desc, css, body, "", "./")
}

fn build_std_module_page(name: str, src: str, prev_name: str, next_name: str, css: str) -> str {
    let mod_title = str.concat("std.", name)
    let page_title = str.concat(mod_title, " · Grace Stdlib")
    let desc = str.concat("Grace standard library module ", str.concat(mod_title, " source and API definitions."))
    let raw_href = str.concat("./", str.concat(name, ".grace"))
    let gh_href = str.concat("https://github.com/egoist/grace/blob/master/std/", str.concat(name, ".grace"))
    let import_line = str.concat("use std.", name)
    let prev_href = str.concat("./", str.concat(prev_name, ".html"))
    let prev_lbl = str.concat("← std.", prev_name)
    let next_href = str.concat("./", str.concat(next_name, ".html"))
    let next_lbl = str.concat("std.", str.concat(next_name, " →"))
    let body = html {
        @top_bar(true, "../")
        main.wrap {
            article.doc-body.std-page {
                .std-meta {
                    a.std-back(href: "../stdlib.html") { "← Stdlib Overview" }
                    .std-actions {
                        a(href: raw_href) { "Raw .grace" }
                        a(href: gh_href, target: "_blank", rel: "noopener") { "GitHub ↗" }
                    }
                }
                h1 {
                    "std."
                    {name}
                    span.dot { "." }
                }
                p.std-import {
                    code { {import_line} }
                }
                .std-src {
                    @code(src)
                }
                nav.std-pager {
                    if str.len(prev_name) > 0 {
                        a.std-pager-link(href: prev_href) { {prev_lbl} }
                    } else {
                        span {}
                    }
                    if str.len(next_name) > 0 {
                        a.std-pager-link(href: next_href) { {next_lbl} }
                    } else {
                        span {}
                    }
                }
            }
        }
        @footer("../")
    }
    render_page(page_title, desc, css, body, "", "../")
}

fn build_404_page(css: str) -> str {
    let body = html {
        @top_bar(true, "./")
        main.wrap {
            section.not-found {
                h1 {
                    "404"
                    span.dot { "." }
                }
                p { "Nothing here. 0 KB JS, 0 KB Wasm." }
                a(href: "./index.html") { "Return to Grace" }
            }
        }
        @footer("./")
    }
    render_page("404 · Grace", "Not found.", css, body, "", "./")
}

pub fn main() -> i64 with fs.Read + fs.Write {
    var out_dir: str = "site/dist"
    if sys.has_env("GRACE_WEB_OUT") {
        let env_out = sys.env("GRACE_WEB_OUT")
        if str.len(env_out) > 0 { out_dir = env_out }
    }
    let std_out = fs.path_join(out_dir, "std")
    let _ = fs.mkdir_all(out_dir)
    let _ = fs.mkdir_all(std_out)
    let css = fs.read_text("site/styles.css")

    // Collect all std/*.grace modules in sorted order
    let std_files = fs.list_dir("std")
    var std_mods = StrVec.with_capacity(24)
    var fi: i64 = 0
    while fi < std_files.len() {
        let fname = std_files.get(fi)
        if str.ends_with(fname, ".grace") {
            std_mods.push(fs.path_stem(fname))
        }
        fi += 1
    }

    assert fs.write_text(
        fs.path_join(out_dir, "index.html"),
        render_page(
            "Grace — A systems language that proves its own code",
            "Grace 0.2.4: 100% self-hosted, zero-GC systems and web language with DBM static verification, scoped arenas, typed algebraic effects, 24 stdlib modules, cross-compilation (Linux/macOS/Windows), and direct LLVM & Wasm32 compilation.",
            css,
            build_home_body(),
            ui_script_html(),
            "./"
        )
    )
    assert fs.write_text(fs.path_join(out_dir, "stdlib.html"), build_doc_page("Stdlib · Grace", "Grace 24-module standard library and benchmarks.", "STDLIB.md", css, std_mods))
    assert fs.write_text(fs.path_join(out_dir, "spec.html"), build_doc_page("Spec · Grace", "Grace language design, provenance, effects, and architecture.", "DESIGN.md", css, std_mods))
    assert fs.write_text(fs.path_join(out_dir, "404.html"), build_404_page(css))
    assert fs.write_text(fs.path_join(out_dir, "grace-islands.js"), web.islands_runtime_js())
    let _ = fs.copy_file("bench/grace_vs_blood_stdlib.png", fs.path_join(out_dir, "bench-stdlib.png"))

    // Emit syntax-highlighted HTML pages AND raw `.grace` source files for all 24 stdlib modules!
    var sitemap = StringBuilder.with_capacity(2048)
    sitemap.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/stdlib.html</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/spec.html</loc></url>")

    var mi: i64 = 0
    while mi < std_mods.len() {
        let mname = std_mods.get(mi)
        let src_path = str.concat("std/", str.concat(mname, ".grace"))
        let msrc = fs.read_text(src_path)
        var prev_m: str = ""
        var next_m: str = ""
        if mi > 0 { prev_m = std_mods.get(mi - 1) }
        if mi + 1 < std_mods.len() { next_m = std_mods.get(mi + 1) }

        let html_dest = fs.path_join(std_out, str.concat(mname, ".html"))
        let raw_dest = fs.path_join(std_out, str.concat(mname, ".grace"))
        assert fs.write_text(html_dest, build_std_module_page(mname, msrc, prev_m, next_m, css))
        assert fs.write_text(raw_dest, msrc)

        sitemap.push_str("<url><loc>https://grace.egoist.dev/std/")
        sitemap.push_str(mname)
        sitemap.push_str(".html</loc></url>")
        mi += 1
    }
    sitemap.push_str("</urlset>\n")
    assert fs.write_text(fs.path_join(out_dir, "sitemap.xml"), sitemap.finish())

    let llms = "# Grace v0.2.4 (100% self-hosted)\n\nA systems language that proves its own code.\nZero GC. Native LLVM & Wasm32. 100% self-hosted in pure Grace.\n\n- repository: https://github.com/egoist/grace\n- install: `mise use -g github:egoist/grace`\n- unified compile-time `html { ... }` and native `ui { ... }` view DSL\n- per-module `.gmeta` + `.o` caching with early-cutoff ABI hashing & parallel compilation\n- first-class cross-compilation (`--target linux-x64|linux-arm64|linux-*-musl|macos-arm64|macos-x64|windows-x64|windows-arm64|wasm32`)\n- 8/8 stdlib speed and peak RSS wins vs Blood 0.0.25\n- 24 embedded stdlib modules (real namespaced modules, closures, tuples, HTTP/1.1, Regex, CLI)\n- built-in `grace web build` / `grace web dev` (zero Rust, zero Node, zero wasm-ld)\n"
    assert fs.write_text(fs.path_join(out_dir, "llms.txt"), llms)

    println(str.concat("built grace site -> ", str.concat(out_dir, str.concat(" (", str.concat(str.from_i64(std_mods.len()), " stdlib pages)")))))
    0
}
