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

fn top_bar(show_home: bool, base: str, active: str) -> str {
    let idx_href  = str.concat(base, "index.html")
    let docs_href = str.concat(base, "docs/index.html")
    let tour_href = str.concat(base, "docs/tour-basics.html")
    let std_href  = str.concat(base, "stdlib.html")
    let api_href  = str.concat(base, "std/index.html")
    let spc_href  = str.concat(base, "spec.html")
    let docs_cls = if active == "docs" { "active" } else { "" }
    let tour_cls = if active == "tour" { "active" } else { "" }
    let std_cls  = if active == "stdlib" { "active" } else { "" }
    let spc_cls  = if active == "spec" { "active" } else { "" }
    html {
        header.top-bar {
            .wrap.top-inner {
                if show_home {
                    a.brand(href: idx_href) {
                        span { "← GRACE" }
                        span.brand-ver { "0.2.6" }
                    }
                } else {
                    a.brand(href: idx_href) {
                        span {
                            "GRACE"
                            span.dot { "." }
                        }
                        span.brand-ver { "0.2.6" }
                    }
                }
                nav.nav-links {
                    a(href: docs_href, class: docs_cls) { "Docs" }
                    a(href: tour_href, class: tour_cls) { "Tour" }
                    a(href: std_href, class: std_cls) { "Stdlib" }
                    a(href: api_href) { "API" }
                    a(href: spc_href, class: spc_cls) { "Spec" }
                    a(href: "https://github.com/egoist/grace", target: "_blank", rel: "noopener") { "GitHub" }
                }
            }
        }
    }
}

fn footer(base: str) -> str {
    let docs_href = str.concat(base, "docs/index.html")
    let tour_href = str.concat(base, "docs/tour-basics.html")
    let std_href  = str.concat(base, "stdlib.html")
    let spc_href  = str.concat(base, "spec.html")
    let png_href  = str.concat(base, "bench-stdlib.png")
    let llm_href  = str.concat(base, "llms.txt")
    html {
        .wrap {
            footer.colophon {
                span { "Grace 0.2.6 · Inspired by Grace Ashcroft · 100% self-hosted in pure Grace" }
                .colophon-links {
                    a(href: docs_href) { "Docs" }
                    a(href: tour_href) { "Tour" }
                    a(href: std_href) { "Stdlib" }
                    a(href: str.concat(base, "std/index.html")) { "API" }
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
        @top_bar(false, "./", "")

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
                        span.stage-hint { "grace 0.2.6 · syntax highlighted at build time" }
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
                        @code("use std.web.{UiNode}\n\n// Compile-time coalesced HTML + Wasm32 islands (auto-XSS escaped)\nfn page(user: str) -> str {\n    html {\n        section#hero.band {\n            h1 { \"hello, \" {user} }\n            island(name: \"bench\", wasm: \"./islands/bench.wasm\", trigger: \"load\") {\n                canvas.cv-bare(width: 1120, height: 536)\n            }\n        }\n    }\n}\n\n// Same DSL builds retained, diffable native UI trees\nfn counter(n: i64) -> UiNode {\n    ui {\n        VStack#app.panel(gap: 12) {\n            Text.title { \"count: $$n\" }\n            Button.primary(on_click: \"inc\") { \"+\" }\n        }\n    }\n}")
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
                    a.cta-row(href: "./docs/index.html") {
                        span.cta-label { "Documentation & Tour" }
                        span.cta-desc { "Installation, 5-part Language Tour, CLI / HTTP / UI / Build guides" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./std/index.html") {
                        span.cta-label { "Standard Library API" }
                        span.cta-desc { "24 modules · Searchable API docs generated by `grace doc`" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./stdlib.html") {
                        span.cta-label { "Stdlib Benchmarks" }
                        span.cta-desc { "8/8 speed & peak RSS wins · SIMD crypto, HTTP/1.1, JSON, Regex, CLI" }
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

fn docs_copy_script() -> str {
    html {
        script {
            @raw("document.querySelectorAll('.docs-article pre').forEach(p=>{const c=p.querySelector('code');if(!c)return;const b=document.createElement('button');b.type='button';b.className='code-copy-btn';b.textContent='copy';b.onclick=()=>{navigator.clipboard?.writeText(c.textContent||'');b.textContent='copied';b.classList.add('done');setTimeout(()=>{b.textContent='copy';b.classList.remove('done');},1100);};p.appendChild(b);});")
        }
    }
}

fn docs_sidebar_groups(
    active_slug: str,
    slugs: StrVec,
    labels: StrVec,
    groups: StrVec
) -> str {
    let n = slugs.len()
    html {
        .docs-nav-group {
            .docs-nav-title { "Getting Started" }
            ul.docs-nav-list {
                for i in 0..n {
                    if groups.get(i) == "start" {
                        let sl = slugs.get(i)
                        let cls = if sl == active_slug { "active" } else { "" }
                        li { a(href: str.concat("./", str.concat(sl, ".html")), class: cls) { { labels.get(i) } } }
                    }
                }
            }
        }
        .docs-nav-group {
            .docs-nav-title { "Language Tour" }
            ul.docs-nav-list {
                for i in 0..n {
                    if groups.get(i) == "tour" {
                        let sl = slugs.get(i)
                        let cls = if sl == active_slug { "active" } else { "" }
                        li { a(href: str.concat("./", str.concat(sl, ".html")), class: cls) { { labels.get(i) } } }
                    }
                }
            }
        }
        .docs-nav-group {
            .docs-nav-title { "Guides" }
            ul.docs-nav-list {
                for i in 0..n {
                    if groups.get(i) == "guide" {
                        let sl = slugs.get(i)
                        let cls = if sl == active_slug { "active" } else { "" }
                        li { a(href: str.concat("./", str.concat(sl, ".html")), class: cls) { { labels.get(i) } } }
                    }
                }
            }
        }
        .docs-nav-group {
            .docs-nav-title { "Reference" }
            ul.docs-nav-list {
                li { a(href: "../std/index.html") { "Stdlib API Reference ↗" } }
                li { a(href: "../stdlib.html") { "Stdlib Benchmarks ↗" } }
                li { a(href: "../spec.html") { "Architecture & Spec ↗" } }
            }
        }
    }
}

fn docs_toc_html(md: str) -> str {
    let lines = md.lines()
    var headings = StrVec.with_capacity(16)
    var in_fence = false
    for ln in lines {
        let tr = ln.trim()
        if tr.starts_with("```") {
            in_fence = !in_fence
        } else if !in_fence && tr.starts_with("## ") {
            let h = tr.slice(3, tr.len()).trim()
            if h.len() > 0 { headings.push(h) }
        }
    }
    if headings.len() < 2 { return "" }
    let n = headings.len()
    html {
        aside.docs-toc-rail(aria-label: "On this page") {
            .docs-toc-label { "On this page" }
            ul.docs-toc-list {
                for i in 0..n {
                    let h = headings.get(i)
                    let id = web.slugify(h)
                    let clean = h.replace("`", "")
                    li { a(href: str.concat("#", id)) { { clean } } }
                }
            }
        }
    }
}

fn build_user_doc_page(
    idx: i64,
    slugs: StrVec,
    labels: StrVec,
    groups: StrVec,
    kickers: StrVec,
    descs: StrVec,
    css: str
) -> str with fs.Read {
    let slug = slugs.get(idx)
    let label = labels.get(idx)
    let grp = groups.get(idx)
    let kicker = kickers.get(idx)
    let desc = descs.get(idx)
    let md_path = str.concat("docs/", str.concat(slug, ".md"))
    let md = fs.read_text(md_path)
    let rendered = web.markdown_to_html(md)
    let toc = docs_toc_html(md)
    let nav_inner = docs_sidebar_groups(slug, slugs, labels, groups)
    let top_active = if grp == "tour" { "tour" } else { "docs" }
    let has_prev = idx > 0
    let has_next = idx + 1 < slugs.len()
    let prev_href = if has_prev { str.concat("./", str.concat(slugs.get(idx - 1), ".html")) } else { "" }
    let prev_lbl  = if has_prev { labels.get(idx - 1) } else { "" }
    let next_href = if has_next { str.concat("./", str.concat(slugs.get(idx + 1), ".html")) } else { "" }
    let next_lbl  = if has_next { labels.get(idx + 1) } else { "" }

    let body = html {
        @top_bar(true, "../", top_active)
        .wrap {
            details.docs-mobile-nav {
                summary { "Docs · " { label } }
                .docs-mobile-nav-body { @raw(nav_inner) }
            }
            .docs-shell {
                aside.docs-sidebar(aria-label: "Documentation") {
                    @raw(nav_inner)
                }
                main.docs-main {
                    article.doc-body.docs-article {
                        p.docs-kicker {
                            "DOCS"
                            span { "/" }
                            { kicker }
                        }
                        @raw(rendered)
                        if has_prev || has_next {
                            nav.docs-pager(aria-label: "Page navigation") {
                                if has_prev {
                                    a.prev(href: prev_href) {
                                        span.pg-dir { "← Previous" }
                                        span.pg-title { { prev_lbl } }
                                    }
                                }
                                if has_next {
                                    a.next(href: next_href) {
                                        span.pg-dir { "Next →" }
                                        span.pg-title { { next_lbl } }
                                    }
                                }
                            }
                        }
                    }
                }
                @raw(toc)
            }
        }
        @footer("../")
    }
    render_page(str.concat(label, " · Grace Docs"), desc, css, body, docs_copy_script(), "../")
}

fn build_doc_page(title: str, desc: str, md_path: str, css: str, std_mods: StrVec, show_api_cta: bool, active: str) -> str with fs.Read {
    let md = fs.read_text(md_path)
    let rendered = rewrite_doc_links(web.markdown_to_html(md), std_mods)
    let body = html {
        @top_bar(true, "./", active)
        main.wrap {
            article.doc-body {
                if show_api_cta {
                    .std-meta {
                        a.std-back(href: "./std/index.html") { "Browse Searchable API Reference (generated by `grace doc`) →" }
                    }
                }
                @raw(rendered)
            }
        }
        @footer("./")
    }
    render_page(title, desc, css, body, "", "./")
}

fn build_404_page(css: str) -> str {
    let body = html {
        @top_bar(true, "./", "")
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
    let std_out  = fs.path_join(out_dir, "std")
    let docs_out = fs.path_join(out_dir, "docs")
    let _ = fs.mkdir_all(out_dir)
    let _ = fs.mkdir_all(std_out)
    let _ = fs.mkdir_all(docs_out)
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

    // Generate full rendered API documentation for all 24 `std/*.grace` modules using `grace doc`!
    var grace_bin: str = ""
    if sys.has_env("GRACE_BIN") { grace_bin = sys.env("GRACE_BIN") }
    if str.len(grace_bin) == 0 && fs.is_file("./build/grace") { grace_bin = "./build/grace" }
    if str.len(grace_bin) == 0 { grace_bin = "grace" }

    var doc_argv = StrVec.with_capacity(16)
    doc_argv.push(grace_bin)
    doc_argv.push("doc")
    doc_argv.push("std")
    doc_argv.push("-o")
    doc_argv.push(std_out)
    doc_argv.push("--prefix")
    doc_argv.push("std.")
    doc_argv.push("--title")
    doc_argv.push("Grace Standard Library")
    doc_argv.push("--repo")
    doc_argv.push("https://github.com/egoist/grace/blob/master/std")
    doc_argv.push("--site-home")
    doc_argv.push("../index.html")
    doc_argv.push("--site-back")
    doc_argv.push("../stdlib.html")
    let doc_rc = sys.exec_capture(doc_argv)
    if doc_rc != 0 {
        eprintln(str.concat("error: grace doc failed:\n", sys.last_stderr()))
        return 1
    }

    assert fs.write_text(
        fs.path_join(out_dir, "index.html"),
        render_page(
            "Grace — A systems language that proves its own code",
            "Grace 0.2.6: 100% self-hosted, zero-GC systems and web language with DBM static verification, scoped arenas, typed algebraic effects, 24 stdlib modules, cross-compilation (Linux/macOS/Windows), built-in `grace doc`, and direct LLVM & Wasm32 compilation.",
            css,
            build_home_body(),
            ui_script_html(),
            "./"
        )
    )
    assert fs.write_text(fs.path_join(out_dir, "stdlib.html"), build_doc_page("Stdlib · Grace", "Grace 24-module standard library and benchmarks.", "STDLIB.md", css, std_mods, true, "stdlib"))
    assert fs.write_text(fs.path_join(out_dir, "spec.html"), build_doc_page("Spec · Grace", "Grace language design, provenance, effects, and architecture.", "DESIGN.md", css, std_mods, false, "spec"))
    assert fs.write_text(fs.path_join(out_dir, "404.html"), build_404_page(css))
    assert fs.write_text(fs.path_join(out_dir, "grace-islands.js"), web.islands_runtime_js())
    let _ = fs.copy_file("bench/grace_vs_blood_stdlib.png", fs.path_join(out_dir, "bench-stdlib.png"))

    // Build all 11 user documentation pages (Getting Started, 5-part Language Tour, 5 Guides)
    var d_slugs   = StrVec.with_capacity(12)
    var d_labels  = StrVec.with_capacity(12)
    var d_groups  = StrVec.with_capacity(12)
    var d_kickers = StrVec.with_capacity(12)
    var d_descs   = StrVec.with_capacity(12)

    d_slugs.push("index");         d_labels.push("Overview & Install");        d_groups.push("start"); d_kickers.push("GETTING STARTED");       d_descs.push("Install Grace via mise, prebuilt binaries, or zero-Rust bootstrap and run your first native program.")
    d_slugs.push("tour-basics");   d_labels.push("1. Values, Types & Flow");   d_groups.push("tour");  d_kickers.push("LANGUAGE TOUR · 01/05");   d_descs.push("Bindings, primitive types, strings, loops, match, tuples, closures, and guaranteed become tail calls.")
    d_slugs.push("tour-types");    d_labels.push("2. Structs, Enums & Errors");d_groups.push("tour");  d_kickers.push("LANGUAGE TOUR · 02/05");   d_descs.push("Structs, impl methods, niche-optimized enums, typed throws/catch error handling, and defer/errdefer.")
    d_slugs.push("tour-memory");   d_labels.push("3. Ownership, Arenas & Proofs"); d_groups.push("tour"); d_kickers.push("LANGUAGE TOUR · 03/05"); d_descs.push("Zero-GC RAII, mut/take borrows, lifetime-free provenance, scoped arenas, and the DBM static prover.")
    d_slugs.push("tour-effects");  d_labels.push("4. Effects & Capabilities"); d_groups.push("tour");  d_kickers.push("LANGUAGE TOUR · 04/05");   d_descs.push("Typed algebraic effect rows, zero ambient authority, deterministic virtual-time races, and grace audit.")
    d_slugs.push("tour-modules");  d_labels.push("5. Modules, Imports & Prelude"); d_groups.push("tour"); d_kickers.push("LANGUAGE TOUR · 05/05"); d_descs.push("File-based modules, pub visibility, selective/aliased/qualified imports, prelude, and include_str.")
    d_slugs.push("guide-cli");     d_labels.push("Building CLI Tools");        d_groups.push("guide"); d_kickers.push("GUIDE · CLI TOOLS");       d_descs.push("Build fast native CLIs with std.cli, std.regex, std.fs walk/glob, ANSI colors, and unit tests.")
    d_slugs.push("guide-http");    d_labels.push("HTTP/1.1, JSON & Clients");  d_groups.push("guide"); d_kickers.push("GUIDE · HTTP & JSON");     d_descs.push("Build multi-route REST APIs and SSR web apps with std.http, std.json, capturing closures, and loopback tests.")
    d_slugs.push("guide-web-ui");  d_labels.push("HTML / UI DSL & Islands");   d_groups.push("guide"); d_kickers.push("GUIDE · WEB & UI DSL");    d_descs.push("Compile-time html {} SSR markup, retained native ui {} UiNode trees, and zero-Node Wasm32 islands.")
    d_slugs.push("guide-testing"); d_labels.push("Testing, Tooling & Docs");   d_groups.push("guide"); d_kickers.push("GUIDE · TOOLING & DOCS");  d_descs.push("Run native grace test suites, generate searchable API docs with grace doc, and use fmt, lint, audit, and lsp.")
    d_slugs.push("guide-build");   d_labels.push("Builds, Cache & Cross-Compile"); d_groups.push("guide"); d_kickers.push("GUIDE · BUILD & CROSS"); d_descs.push("Separate compilation with .gmeta + .o early-cutoff caching and cross-compiling to Linux, macOS, Windows, and Wasm32.")

    var di: i64 = 0
    while di < d_slugs.len() {
        let dslug = d_slugs.get(di)
        let dhtml = build_user_doc_page(di, d_slugs, d_labels, d_groups, d_kickers, d_descs, css)
        assert fs.write_text(fs.path_join(docs_out, str.concat(dslug, ".html")), dhtml)
        di += 1
    }

    var sitemap = StringBuilder.with_capacity(4096)
    sitemap.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/</loc></url>")
    di = 0
    while di < d_slugs.len() {
        sitemap.push_str("<url><loc>https://grace.egoist.dev/docs/")
        sitemap.push_str(d_slugs.get(di))
        sitemap.push_str(".html</loc></url>")
        di += 1
    }
    sitemap.push_str("<url><loc>https://grace.egoist.dev/stdlib.html</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/std/index.html</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/spec.html</loc></url>")

    var mi: i64 = 0
    while mi < std_mods.len() {
        let mname = std_mods.get(mi)
        sitemap.push_str("<url><loc>https://grace.egoist.dev/std/")
        sitemap.push_str(mname)
        sitemap.push_str(".html</loc></url>")
        mi += 1
    }
    sitemap.push_str("</urlset>\n")
    assert fs.write_text(fs.path_join(out_dir, "sitemap.xml"), sitemap.finish())

    let llms = "# Grace v0.2.6 (100% self-hosted)\n\nA systems language that proves its own code.\nZero GC. Native LLVM & Wasm32. 100% self-hosted in pure Grace.\n\n- repository: https://github.com/egoist/grace\n- install: `mise use -g github:egoist/grace`\n- docs & language tour: https://grace.egoist.dev/docs/\n  - getting started: https://grace.egoist.dev/docs/index.html\n  - tour 1 (basics): https://grace.egoist.dev/docs/tour-basics.html\n  - tour 2 (structs, enums, errors): https://grace.egoist.dev/docs/tour-types.html\n  - tour 3 (ownership, arenas, DBM proofs): https://grace.egoist.dev/docs/tour-memory.html\n  - tour 4 (algebraic effects): https://grace.egoist.dev/docs/tour-effects.html\n  - tour 5 (modules & imports): https://grace.egoist.dev/docs/tour-modules.html\n  - guide (CLI tools): https://grace.egoist.dev/docs/guide-cli.html\n  - guide (HTTP/1.1 & JSON): https://grace.egoist.dev/docs/guide-http.html\n  - guide (HTML/UI DSL & Wasm32 islands): https://grace.egoist.dev/docs/guide-web-ui.html\n  - guide (testing, tooling & grace doc): https://grace.egoist.dev/docs/guide-testing.html\n  - guide (builds, caching & cross-compilation): https://grace.egoist.dev/docs/guide-build.html\n- searchable stdlib API reference: https://grace.egoist.dev/std/\n"
    assert fs.write_text(fs.path_join(out_dir, "llms.txt"), llms)

    println(str.concat("built grace site -> ", str.concat(out_dir, str.concat(" (", str.concat(str.from_i64(d_slugs.len()), str.concat(" user doc pages + ", str.concat(str.from_i64(std_mods.len()), " stdlib API doc pages)")))))))
    0
}
