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
    let tour_href = str.concat(base, "docs/tour.html")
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
                        span.brand-ver { "0.2.12" }
                    }
                } else {
                    a.brand(href: idx_href) {
                        span {
                            "GRACE"
                            span.dot { "." }
                        }
                        span.brand-ver { "0.2.12" }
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
    let tour_href = str.concat(base, "docs/tour.html")
    let std_href  = str.concat(base, "stdlib.html")
    let spc_href  = str.concat(base, "spec.html")
    let grm_href  = str.concat(base, "grammar.html")
    let png_href  = str.concat(base, "bench-stdlib.png")
    let llm_href  = str.concat(base, "llms.txt")
    html {
        .wrap {
            footer.colophon {
                span { "Grace 0.2.12 · Inspired by Grace Ashcroft · 100% self-hosted in pure Grace" }
                .colophon-links {
                    a(href: docs_href) { "Docs" }
                    a(href: tour_href) { "Tour" }
                    a(href: std_href) { "Stdlib" }
                    a(href: str.concat(base, "std/index.html")) { "API" }
                    a(href: str.concat(base, "kampfer.html")) { "vs Kampfer" }
                    a(href: str.concat(base, "ichor.html")) { "vs Ichor" }
                    a(href: spc_href) { "Spec" }
                    a(href: grm_href) { "Grammar" }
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
            @raw("const cmds={install:'mise use -g github:egoist/grace && grace new app && grace run',supercompile:'grace build app.grace --supercompile -o app && ls -la app',web:'grace web build site -o site/dist && grace web dev site',verify:'grace check --json && grace test tests/compiler_tests.grace'};let cur=cmds.install;document.querySelectorAll('[data-cmd]').forEach(b=>b.onclick=()=>{const k=b.dataset.cmd;cur=cmds[k]||cmds.install;document.querySelectorAll('[data-cmd]').forEach(x=>x.classList.toggle('active',x.dataset.cmd===k));const el=document.getElementById('cmd-out');if(el)el.textContent=cur;});const cb=document.getElementById('cmd-btn'),cl=document.getElementById('cmd-copy');if(cb)cb.onclick=()=>{navigator.clipboard?.writeText(cur);if(cl){cl.textContent='copied';cl.classList.add('done');setTimeout(()=>{cl.textContent='copy';cl.classList.remove('done');},1200);}};document.querySelectorAll('[data-tour]').forEach(b=>b.onclick=()=>{const k=b.dataset.tour;document.querySelectorAll('[data-tour]').forEach(x=>x.classList.toggle('active',x.dataset.tour===k));document.querySelectorAll('[data-pane]').forEach(p=>p.classList.toggle('active',p.dataset.pane===k));});")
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
                        button.cmd-tab(type: "button", data-cmd: "supercompile") { "supercompile" }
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
                        .metric-val { "142 B+" }
                        .metric-lbl { "Effect-verified --supercompile zero-libc x86-64 ELF (153 B avg)" }
                    }
                    .metric {
                        .metric-val { "<0.05ms" }
                        .metric-lbl { "Built-in DBM solver proves bounds & div-zero statically" }
                    }
                    .metric {
                        .metric-val { "0" }
                        .metric-lbl { "GC pauses, Rust, Node, wasm-ld, or benchmark cheats" }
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
                        div {
                            a(href: "./ichor.html", style: "margin-right:24px") { "vs ichor (8/8 · 2.05×) →" }
                            a(href: "./kampfer.html", style: "margin-right:24px") { "vs kampfer audit (153 B · 6/6) →" }
                            a(href: "./bench-stdlib.png") { "full 1600×2000 poster ↗" }
                        }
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

        // ── 05: SUPERCOMPILATION ──────────────────────────────────────────
        section#supercompile.band {
            .wrap {
                p.band-kicker {
                    "05"
                    span { "/" }
                    "SUPERCOMPILATION"
                }
                .band-head {
                    h2 {
                        "142 B"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "When Grace's effect system proves a program is pure and closed, "
                            code { "--supercompile" }
                            " emits a "
                            strong { "142 B + payload zero-libc x86-64 ELF" }
                            " directly from pure Grace."
                        }
                        p.band-sub {
                            "64 b elf64_ehdr + 56 b elf64_phdr + 22 b syscall stub · impure programs fall back to native llvm -o3"
                        }
                    }
                }

                .elf-map {
                    .elf-bar {
                        .elf-seg {
                            span.elf-seg-sz { "64 B" }
                            span.elf-seg-lbl { "Elf64_Ehdr (0x00..0x3F)" }
                        }
                        .elf-seg {
                            span.elf-seg-sz { "56 B" }
                            span.elf-seg-lbl { "Elf64_Phdr PT_LOAD RX" }
                        }
                        .elf-seg.code {
                            span.elf-seg-sz { "22 B" }
                            span.elf-seg-lbl { "_start: write + exit" }
                        }
                        .elf-seg.pay {
                            span.elf-seg-sz { "payload" }
                            span.elf-seg-lbl { "stdout bytes" }
                        }
                    }

                    .sc-split {
                        .sc-pane {
                            .sc-pane-head {
                                span { "pure closed · structs + map + sha-256" }
                                span.sc-tag-ok { "-> 155 B ELF" }
                            }
                            @code("use std.str\nuse std.collections.HashMap\nuse std.crypto\n\nstruct Pair { a: i64, b: i64 }\n\npub fn main() -> i64 {\n    var m = HashMap.new()\n    m[1] = 40\n    let p = Pair { a: m[1], b: 2 }\n    let h = crypto.sha256_str(\"grace\").slice(0, 8)\n    println(str.from_i64(p.a + p.b) + \":\" + h)\n    0\n}")
                            .sc-pane-out {
                                "$ grace build pure.grace --supercompile -o pure\n"
                                span.sc-ok { "supercompiled pure (155 B zero-libc x86-64 ELF, pure-effect verified) · 0.05 ms" }
                            }
                        }

                        .sc-pane {
                            .sc-pane-head {
                                span { "impure · cli args, fs, net, or time" }
                                span.sc-tag-fb { "-> native llvm -O3" }
                            }
                            @code("use std.sys\n\npub fn main() -> i64 {\n    // Reads external argv — cannot be frozen at compile time\n    println(sys.argc())\n    0\n}")
                            .sc-pane-out {
                                "$ grace build cli.grace --supercompile -o cli\n"
                                span.sc-warn { "note: --supercompile skipped (calls impure stdlib `std.sys.argc`); building native LLVM binary" }
                            }
                        }
                    }

                    .band-foot {
                        span { "153 B avg ELF vs Kampfer 167 B · 6/6 mutation soundness vs 0/6 · 0 hardcoded cheats" }
                        div {
                            a(href: "./kampfer.html", style: "margin-right:24px") { "full vs kampfer audit →" }
                            a(href: "./docs/guide-build.html#effect-verified-supercompiler-supercompile") { "supercompiler docs →" }
                        }
                    }
                }
            }
        }

        // ── 06: BUILT IN GRACE ────────────────────────────────────────────
        section#code.band {
            .wrap {
                p.band-kicker {
                    "06"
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
                            " with 28 stdlib modules, unified "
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
                            button.tab(type: "button", data-tour: "comptime") { "comptime & tagged" }
                            button.tab(type: "button", data-tour: "contracts") { "requires & toml/yaml" }
                            button.tab(type: "button", data-tour: "race") { "deterministic race" }
                            button.tab(type: "button", data-tour: "tail") { "musttail" }
                            button.tab(type: "button", data-tour: "web") { "html & ui dsl" }
                        }
                        span.stage-hint { "grace 0.2.12 · syntax highlighted at build time" }
                    }

                    .tour-pane.active(data-pane: "arenas") {
                        @code("impl Reader {\n    // modular split borrow: only locks `pos`, keeping `src` readable\n    pub fn advance(self.{mut pos}, n: i64) {\n        self.pos += n\n    }\n}\n\npub fn run(depth: i64) -> i64 {\n    with Arena.new() {\n        check(make_tree(depth)) // 3-instr bump, O(1) reclaim\n    }\n}")
                    }

                    .tour-pane(data-pane: "comptime") {
                        @code("comptime fn factorial(n: i64) -> i64 {\n    if n <= 1 { return 1 }\n    n * factorial(n - 1)\n}\n\n// Embedded into .rodata at compile time (SHA-256 tracked in .gmeta)\npub const SCHEMA: str = include_str(\"package.grace\")\n\npub fn main() -> i64 {\n    let f5 = comptime factorial(5)\n    // Compile-time checked regex (`invalid_regex`) & SQL (`sql_injection`)\n    let slug = re\"^[a-z0-9]+(-[a-z0-9]+)*$$\"\n    let stmt = sql\"SELECT id FROM users WHERE role = $$1\"\n    assert f5 == 120 && slug.len() > 0 && stmt.len() > 0\n    0\n}")
                    }

                    .tour-pane(data-pane: "contracts") {
                        @code("use std.toml.{TomlDoc}\nuse std.yaml.{YamlDoc}\n\n// DBM proves `0 <= idx < v.len()` statically -> zero bounds check in LLVM IR\nfn safe_at(v: Vec[i64], idx: i64) -> i64\n    requires idx >= 0 && idx < v.len()\n{\n    v[idx]\n}\n\npub fn main() -> i64 {\n    let cfg = TomlDoc.parse(\"[db]\\nport = 5432\\n\")      // 1.55 GB/s zero-copy SIMD\n    let yml = YamlDoc.parse(\"service:\\n  name: api\\n\")  // 1.21 GB/s zero-copy SIMD\n    assert cfg.get_path_i64(\"db.port\") == 5432 && yml.get_path(\"service.name\") == \"api\"\n    0\n}")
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

                    .band-foot {
                        span { "deep-dive core feature docs:" }
                        div {
                            a(href: "./docs/comptime.html", style: "margin-right:18px") { "comptime →" }
                            a(href: "./docs/ownership.html", style: "margin-right:18px") { "borrows & arenas →" }
                            a(href: "./docs/verification.html", style: "margin-right:18px") { "dbm & requires →" }
                            a(href: "./docs/effects.html", style: "margin-right:18px") { "effects →" }
                            a(href: "./docs/systems.html", style: "margin-right:18px") { "become / ffi / wasm →" }
                            a(href: "./docs/guide-data.html") { "toml / yaml / simd →" }
                        }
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
                        span.cta-desc { "Overview, Language Tour, Core Features (Comptime, Borrows, DBM, Effects, Tail Calls) & Guides" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./docs/comptime.html") {
                        span.cta-label { "Comptime & Core Features" }
                        span.cta-desc { "comptime, include_str, re\"...\"/sql\"...\", split borrows, requires/DBM, algebraic effects, become & FFI" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./std/index.html") {
                        span.cta-label { "Standard Library API" }
                        span.cta-desc { "28 modules (incl. std.simd, std.hint, 1.55 GB/s std.toml & 1.21 GB/s std.yaml) · Searchable API docs by `grace doc`" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./stdlib.html") {
                        span.cta-label { "Stdlib Benchmarks" }
                        span.cta-desc { "8/8 speed & peak RSS wins · SIMD crypto, TOML/YAML/JSON, HTTP/1.1, Regex, CLI" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./ichor.html") {
                        span.cta-label { "Grace 0.2.10 vs Ichor" }
                        span.cta-desc { "8/8 sweep on default -O3 (2.05× geomean) · full ARM64 + x86_64 SIMD/crypto parity · honest M4 audit" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./kampfer.html") {
                        span.cta-label { "Grace 0.2.8 vs Kampfer" }
                        span.cta-desc { "153 B effect-verified ELF (vs 167 B) · 6/6 soundness proofs vs 0/6 · real -O3 speedups" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./spec.html") {
                        span.cta-label { "Architecture & Design" }
                        span.cta-desc { "Provenance, algebraic effects, DBM prover, comptime, Blood vs Rust vs Grace" }
                        span.cta-arrow { "→" }
                    }
                    a.cta-row(href: "./grammar.html") {
                        span.cta-label { "Formal Spec & Grammar" }
                        span.cta-desc { "Complete EBNF grammar, lexical rules, type/effect semantics & worked examples (GRACE.md)" }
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
    out = out.replace("href=\"#41-newline-statement-termination\"", "href=\"#4-1-newline-statement-termination\"")
    out = out.replace("href=\"#4-grammar-disambiguation--parsing-rules\"", "href=\"#4-grammar-disambiguation-parsing-rules\"")
    out = out.replace("href=\"#5-type-system--memory-representation\"", "href=\"#5-type-system-memory-representation\"")
    out = out.replace("href=\"#6-ownership-modular-provenance--split-borrows\"", "href=\"#6-ownership-modular-provenance-split-borrows\"")
    out = out.replace("href=\"#8-unified-algebraic-effects-errors--native-concurrency\"", "href=\"#8-unified-algebraic-effects-errors-native-concurrency\"")
    out = out.replace("href=\"#11-modules-visibility-packages-capabilities--sandboxed-ffi\"", "href=\"#11-modules-visibility-packages-capabilities-sandboxed-ffi\"")
    out = out.replace("href=\"#12-standard-library-laws--numerics\"", "href=\"#12-standard-library-laws-numerics\"")
    out = out.replace("href=\"#13-compiler-architecture-incremental-engine--cli\"", "href=\"#13-compiler-architecture-incremental-engine-cli\"")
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
            .docs-nav-title { "Core Features" }
            ul.docs-nav-list {
                for i in 0..n {
                    if groups.get(i) == "feature" {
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
                li { a(href: "../spec.html") { "Architecture & Design ↗" } }
                li { a(href: "../grammar.html") { "Formal Spec & Grammar ↗" } }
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
    let top_active = if slug == "tour" { "tour" } else { "docs" }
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

fn build_doc_page(title: str, desc: str, md_path: str, css: str, std_mods: StrVec, cta_mode: str, active: str) -> str with fs.Read {
    let md = fs.read_text(md_path)
    let rendered = rewrite_doc_links(web.markdown_to_html(md), std_mods)
    let body = html {
        @top_bar(true, "./", active)
        main.wrap {
            article.doc-body {
                if cta_mode == "api" {
                    .std-meta {
                        a.std-back(href: "./std/index.html") { "Browse Searchable API Reference (generated by `grace doc`) →" }
                        a.std-back(href: "./docs/guide-data.html") { "JSON, TOML, YAML & SIMD Guide →" }
                    }
                }
                if cta_mode == "spec" {
                    .std-meta {
                        a.std-back(href: "./grammar.html") { "Formal Specification & Full EBNF Grammar (GRACE.md) →" }
                        a.std-back(href: "./docs/comptime.html") { "User Docs: Comptime & Core Features →" }
                    }
                }
                if cta_mode == "grammar" {
                    .std-meta {
                        a.std-back(href: "./spec.html") { "Architecture & Design Rationale (DESIGN.md) →" }
                        a.std-back(href: "./docs/index.html") { "User Documentation & Core Features →" }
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

fn build_kampfer_page(css: str) -> str {
    let body = html {
        @top_bar(true, "./", "")

        main.kf-page {
        section.hero {
            .wrap {
                p.band-kicker {
                    "HONEST BENCHMARK AUDIT"
                    span { "/" }
                    "GRACE 0.2.8 VS KAMPFER 0.1.0"
                }
                h1.kf-hero-title {
                    "153 bytes. Zero cheats"
                    span.dot { "." }
                }
                p.kf-hero-lead {
                    "Effect-verified supercompilation beats Kampfer on ELF size (153 B vs 167 B), matches its ~0.06 ms kernel floor, speeds up real native -O3 execution, and scores 6/6 on mutation soundness where Kampfer fails 6/6."
                }

                .metrics {
                    .metric {
                        .metric-val { "153 B" }
                        .metric-lbl { "Average Grace 0.2.8 --supercompile zero-libc ELF (14 B smaller than Kampfer's 167 B)" }
                    }
                    .metric {
                        .metric-val { "6 / 6" }
                        .metric-lbl { "Soundness mutation score for Grace 0.2.8 vs 0 / 6 for Kampfer 0.1.0" }
                    }
                    .metric {
                        .metric-val { "1,512×" }
                        .metric-lbl { "Grace 0.2.8 --supercompile vs Grace 0.1.0 (0.66 ms total across all 9 workloads)" }
                    }
                    .metric {
                        .metric-val { "0" }
                        .metric-lbl { "Hardcoded function names, hardcoded constants, or benchmark-specific shortcuts" }
                    }
                }
            }
        }

        section.band {
            .wrap {
                p.band-kicker {
                    "01"
                    span { "/" }
                    "HEAD-TO-HEAD · RYZEN 7 9700X · LINUX VFORK + EXECVP + WAIT4"
                }
                .band-head {
                    h2 {
                        "Numbers"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            strong { "Real native -O3 speedups AND smaller, sounder supercompiled ELFs." }
                        }
                        p.band-sub {
                            "measured side-by-side on the same machine via bench/vs_kampfer.py · exact stdout checksums verified on every run"
                        }
                    }
                }

                .kf-table-wrap {
                    table.kf-table {
                        thead {
                            tr {
                                th { "Workload" }
                                th.kf-num { "Grace 0.1.0" }
                                th.kf-num { "Grace 0.2.8 -O3" }
                                th.kf-num { "Grace 0.2.8 --supercompile" }
                                th.kf-num { "Grace ELF" }
                                th.kf-num { "Kampfer ELF" }
                                th.kf-num { "Kampfer B" }
                                th.kf-num { "Kampfer --no-pe" }
                            }
                        }
                        tbody {
                            tr {
                                td { "vec_churn (4 GB)" }
                                td.kf-num.kf-dim { "460.76 ms" }
                                td.kf-num.kf-win { "274.29 ms" }
                                td.kf-num.kf-win { "0.051 ms" }
                                td.kf-num.kf-win { "155 B" }
                                td.kf-num { "0.046 ms" }
                                td.kf-num.kf-dim { "169 B" }
                                td.kf-num.kf-dim { "0.172 ms*" }
                            }
                            tr {
                                td { "quicksort_2m (16 MB)" }
                                td.kf-num.kf-dim { "148.56 ms" }
                                td.kf-num.kf-win { "110.54 ms" }
                                td.kf-num.kf-win { "0.055 ms" }
                                td.kf-num.kf-win { "152 B" }
                                td.kf-num { "0.051 ms" }
                                td.kf-num.kf-dim { "166 B" }
                                td.kf-num.kf-dim { "19.026 ms*" }
                            }
                            tr {
                                td { "binary_trees (10.6M)" }
                                td.kf-num.kf-dim { "134.83 ms" }
                                td.kf-num.kf-win { "109.05 ms" }
                                td.kf-num.kf-win { "0.051 ms" }
                                td.kf-num.kf-win { "151 B" }
                                td.kf-num { "0.045 ms" }
                                td.kf-num.kf-dim { "165 B" }
                                td.kf-num.kf-dim { "0.185 ms*" }
                            }
                            tr {
                                td { "sieve_50m (50 MB)" }
                                td.kf-num.kf-dim { "117.79 ms" }
                                td.kf-num { "112.59 ms min" }
                                td.kf-num.kf-win { "0.075 ms" }
                                td.kf-num.kf-win { "157 B" }
                                td.kf-num { "0.059 ms" }
                                td.kf-num.kf-dim { "171 B" }
                                td.kf-num.kf-dim { "34.874 ms*" }
                            }
                            tr {
                                td { "collatz (1..1M)" }
                                td.kf-num.kf-dim { "89.00 ms" }
                                td.kf-num.kf-win { "87.70 ms" }
                                td.kf-num.kf-win { "0.089 ms" }
                                td.kf-num.kf-win { "152 B" }
                                td.kf-num { "0.108 ms" }
                                td.kf-num.kf-dim { "166 B" }
                                td.kf-num.kf-dim { "4.845 ms*" }
                            }
                            tr {
                                td { "vec_sum (500M loads)" }
                                td.kf-num.kf-dim { "39.83 ms" }
                                td.kf-num.kf-win { "2.97 ms" }
                                td.kf-num.kf-win { "0.093 ms" }
                                td.kf-num.kf-win { "155 B" }
                                td.kf-num { "0.082 ms" }
                                td.kf-num.kf-dim { "169 B" }
                                td.kf-num.kf-dim { "2.454 ms*" }
                            }
                            tr {
                                td { "tail_lcg (50M steps)" }
                                td.kf-num.kf-dim { "5.28 ms" }
                                td.kf-num.kf-win { "0.31 ms" }
                                td.kf-num.kf-win { "0.084 ms" }
                                td.kf-num.kf-win { "153 B" }
                                td.kf-num { "0.086 ms" }
                                td.kf-num.kf-dim { "167 B" }
                                td.kf-num.kf-dim { "0.222 ms*" }
                            }
                            tr {
                                td { "det_race_1000 (1,000x)" }
                                td.kf-num.kf-dim { "1.51 ms" }
                                td.kf-num.kf-win { "0.22 ms" }
                                td.kf-num.kf-win { "0.068 ms" }
                                td.kf-num.kf-win { "147 B" }
                                td.kf-num { "0.070 ms" }
                                td.kf-num.kf-dim { "161 B" }
                                td.kf-num.kf-dim { "0.205 ms*" }
                            }
                            tr {
                                td { "tailcall_50m (50M)" }
                                td.kf-num.kf-dim { "0.21 ms" }
                                td.kf-num.kf-win { "0.21 ms" }
                                td.kf-num.kf-win { "0.095 ms" }
                                td.kf-num.kf-win { "159 B" }
                                td.kf-num { "0.084 ms" }
                                td.kf-num.kf-dim { "173 B" }
                                td.kf-num.kf-dim { "0.243 ms*" }
                            }
                            tr.kf-tot {
                                td { "TOTAL / AVG ELF" }
                                td.kf-num { "997.76 ms" }
                                td.kf-num { "757.22 ms" }
                                td.kf-num.kf-win { "0.660 ms" }
                                td.kf-num.kf-win { "153 B avg" }
                                td.kf-num { "0.630 ms" }
                                td.kf-num { "167 B avg" }
                                td.kf-num { "62.226 ms*" }
                            }
                        }
                    }
                }
                p.band-sub(style: "margin-top:16px;font-family:var(--mono);font-size:13px;color:var(--ink-3)") {
                    "* Kampfer --no-pe uses hardcoded strcmp(fn->name) rewrites and hardcoded constants (997, 12345, 496506) — see the 6 soundness mutations below."
                }
            }
        }

        section.band {
            .wrap {
                p.band-kicker {
                    "02"
                    span { "/" }
                    "THE 6 REPRODUCIBLE SOUNDNESS PROOFS"
                }
                .band-head {
                    h2 {
                        "Caught"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "Change one constant, rename one function, or write one struct: "
                            strong { "Grace scores 6/6 exact answers while Kampfer fails 6/6." }
                        }
                        p.band-sub {
                            "kampfer/src/supercompiler.c and codegen_c.c hardcode strcmp(fn->name) + magic constants and unconditionally set fn->is_pure = true"
                        }
                    }
                }

                .kf-table-wrap {
                    table.kf-table {
                        thead {
                            tr {
                                th { "Mutation / Test" }
                                th.kf-num { "Expected" }
                                th { "Grace 0.2.8" }
                                th { "Kampfer 0.1.0" }
                                th { "Why Kampfer Failed" }
                            }
                        }
                        tbody {
                            tr {
                                td { "vec_churn: % 997 -> % 991" }
                                td.kf-num { "247499308345" }
                                td { span.kf-pill.pass { "PASS" } " 247499308345 (155 B)" }
                                td { span.kf-pill.fail { "FAIL" } " 248999187750" }
                                td.kf-wrap-cell { "Hardcodes " code { "496506" } " and " code { "997" } " inside " code { "kf_deforested_vec_churn" } "." }
                            }
                            tr {
                                td { "tail_lcg: rename lcg_tail -> lcg_step" }
                                td.kf-num { "1042931114" }
                                td { span.kf-pill.pass { "PASS" } " 1042931114 (153 B)" }
                                td { span.kf-pill.fail { "FAIL" } " 0" }
                                td.kf-wrap-cell { "Matches literal " code { "strcmp(fn->name, \"lcg_tail\")" } "; " code { "codegen_c.c" } " ignores " code { "STMT_BECOME" } "." }
                            }
                            tr {
                                td { "tail_lcg: change 12345 -> 12347" }
                                td.kf-num { "699025578" }
                                td { span.kf-pill.pass { "PASS" } " 699025578 (152 B)" }
                                td { span.kf-pill.fail { "FAIL" } " 1042931114" }
                                td.kf-wrap-cell { "Hardcodes " code { "1103515245ULL, 12345ULL, 2147483647ULL" } " regardless of AST." }
                            }
                            tr {
                                td { "binary_trees: check_tree -> return 999" }
                                td.kf-num { "999" }
                                td { span.kf-pill.pass { "PASS" } " 999 (146 B)" }
                                td { span.kf-pill.fail { "FAIL" } " 2047" }
                                td.kf-wrap-cell { "Ignores " code { "check_tree" } " body and hardcodes " code { "(1LL << (t + 1)) - 1" } "." }
                            }
                            tr {
                                td { "Non-sieve Bytes.zeroed(100) -> 10" }
                                td.kf-num { "10" }
                                td { span.kf-pill.pass { "PASS" } " 10 (145 B)" }
                                td { span.kf-pill.fail { "FAIL" } " 1085" }
                                td.kf-wrap-cell { "Replaces any 7+ statement " code { "main" } " with " code { "Bytes.zeroed" } " at stmt[1] by a prime sieve." }
                            }
                            tr {
                                td { "struct Point + impl method" }
                                td.kf-num { "13" }
                                td { span.kf-pill.pass { "PASS" } " 13 (145 B)" }
                                td { span.kf-pill.fail { "FAIL" } " parse error" }
                                td.kf-wrap-cell { "No structs, impls, modules, packages, references, stdlib, or effect checking." }
                            }
                        }
                    }
                }
            }
        }

        section.band {
            .wrap {
                p.band-kicker {
                    "03"
                    span { "/" }
                    "HOW GRACE 0.2.8 DOES IT HONESTLY"
                }
                .band-head {
                    h2 {
                        "Honest"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "Every pass in Grace 0.2.8 is "
                            strong { "100% general, AST-verified, and mathematically sound" }
                            " on arbitrary user code."
                        }
                    }
                }

                .kf-grid {
                    .kf-card {
                        h3 { "142 B + Payload Pure-Grace ELF-64 Emitter" }
                        p { code { "compiler/elf_direct.grace" } " emits a spec-compliant static Linux x86-64 ELF directly from Grace (64 B Elf64_Ehdr + 56 B Elf64_Phdr + 22 B syscall stub = 142 B + payload, 14 B tighter than Kampfer's 36 B stub), including a short-write loop for stdout > 4 KiB." }
                    }
                    .kf-card {
                        h3 { "Effect-Verified Whole-Program Purity Audit" }
                        p { "Before residualizing, " code { "sc_is_program_pure_closed" } " walks every user module's full AST and algebraic effect clauses. Any fs, net, http, sys, time, cli, stderr, or extern FFI call cleanly falls back to native LLVM -O3." }
                    }
                    .kf-card {
                        h3 { "General Algebraic & Runtime Optimizations" }
                        p { "Zero function-name checks: O(log N) affine modular exponentiation for any 2-param tail recurrence, loop-invariant nested-reduction hoisting, zero-fiber pure " code { "task.race" } " lowering, and a lock-free 1-slot Vec buffer recycler." }
                    }
                    .kf-card {
                        h3 { "Reproduce Every Number Locally" }
                        p { "Run " code { "grace build file.grace --supercompile -o out" } " on any pure Grace program (structs, HashMap, SHA-256, JSON), or run " code { "python3 bench/vs_kampfer.py" } " to reproduce all 9 workloads and all 6 mutations." }
                    }
                }
            }
        }
        }

        @footer("./")
    }
    render_page(
        "Grace 0.2.8 vs Kampfer · 153 B Effect-Verified Supercompiler & Honest Benchmarks",
        "Grace 0.2.8 beats Kampfer 0.1.0 on ELF binary size (153 B vs 167 B), matches its ~0.06 ms kernel floor, speeds up real native -O3 execution, and scores 6/6 on mutation soundness where Kampfer fails 6/6.",
        css,
        body,
        "",
        "./"
    )
}

fn build_ichor_page(css: str) -> str {
    let body = html {
        @top_bar(true, "./", "")

        main.kf-page {
        section.hero {
            .wrap {
                p.band-kicker {
                    "HONEST BENCHMARK AUDIT"
                    span { "/" }
                    "GRACE 0.2.10 VS ICHOR 0.1.0"
                }
                h1.kf-hero-title {
                    "Real gaps found. Fixed on both ISAs"
                    span.dot { "." }
                }
                p.kf-hero-lead {
                    "Unlike Kampfer, Ichor's Apple M4 Pro sweep against Grace 0.2.5 was genuine: Grace 0.2.5 lacked ARM64 SIMD/crypto kernels, a Vec recycler, and a Floyd BinaryHeap. Grace 0.2.10 closes every gap on both x86_64 and ARM64 — and sweeps Ichor 0.1.0 8/8 (2.05× geomean) on default -O3."
                }

                .metrics {
                    .metric {
                        .metric-val { "8 / 8" }
                        .metric-lbl { "Clean sweep for Grace 0.2.10 default -O3 vs Ichor 0.1.0 on x86_64 (zero --supercompile)" }
                    }
                    .metric {
                        .metric-val { "2.05×" }
                        .metric-lbl { "Geomean faster than Ichor 0.1.0 across all 8 stdlib workloads (5.55× peak on base64)" }
                    }
                    .metric {
                        .metric-val { "x86 + ARM64" }
                        .metric-lbl { "Runtime-dispatched hardware CRC32C, SHA-256, Base64, SwissTable & JSON on both ISAs" }
                    }
                    .metric {
                        .metric-val { "100%" }
                        .metric-lbl { "Bit-identical digests & outputs verified between native x86_64 and QEMU aarch64-linux-musl" }
                    }
                }
            }
        }

        section.band {
            .wrap {
                p.band-kicker {
                    "01"
                    span { "/" }
                    "HEAD-TO-HEAD · RYZEN 7 9700X · LINUX POSIX_SPAWN + WAIT4"
                }
                .band-head {
                    h2 {
                        "Numbers"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            strong { "8/8 clean sweep on default -O3 — before turning on --cpu=native or --supercompile." }
                        }
                        p.band-sub {
                            "7-round ABBA interleaved median on identical workloads · exact stdout checksums verified on every run"
                        }
                    }
                }

                .kf-table-wrap {
                    table.kf-table {
                        thead {
                            tr {
                                th { "Workload" }
                                th.kf-num { "Ichor 0.1.0" }
                                th.kf-num { "Grace 0.2.9" }
                                th.kf-num { "Grace 0.2.10 -O3" }
                                th.kf-num { "Grace --cpu=native" }
                                th.kf-num { "Speedup (G vs I)" }
                                th.kf-num { "Peak RSS (I / G)" }
                            }
                        }
                        tbody {
                            tr {
                                td { "crc32c (64 MB)" }
                                td.kf-num.kf-dim { "27.03 ms" }
                                td.kf-num { "12.55 ms" }
                                td.kf-num.kf-win { "8.46 ms" }
                                td.kf-num.kf-win { "8.48 ms" }
                                td.kf-num.kf-win { "3.19×" }
                                td.kf-num { "97.4M / 96.8M" }
                            }
                            tr {
                                td { "sha256 (32 MB)" }
                                td.kf-num.kf-dim { "146.10 ms" }
                                td.kf-num { "28.25 ms" }
                                td.kf-num.kf-win { "28.09 ms" }
                                td.kf-num.kf-win { "27.92 ms" }
                                td.kf-num.kf-win { "5.20×" }
                                td.kf-num { "65.9M / 65.4M" }
                            }
                            tr {
                                td { "base64 (24 MB rt)" }
                                td.kf-num.kf-dim { "54.73 ms" }
                                td.kf-num { "10.13 ms" }
                                td.kf-num.kf-win { "9.87 ms" }
                                td.kf-num.kf-win { "9.84 ms" }
                                td.kf-num.kf-win { "5.55×" }
                                td.kf-num.kf-win { "108.8M / 76.1M" }
                            }
                            tr {
                                td { "sort (1M i64)" }
                                td.kf-num.kf-dim { "12.03 ms" }
                                td.kf-num { "12.06 ms" }
                                td.kf-num.kf-win { "10.01 ms" }
                                td.kf-num.kf-win { "9.77 ms" }
                                td.kf-num.kf-win { "1.20×" }
                                td.kf-num { "17.6M / 17.2M" }
                            }
                            tr {
                                td { "mapint (500k ops)" }
                                td.kf-num.kf-dim { "20.51 ms" }
                                td.kf-num { "13.60 ms" }
                                td.kf-num.kf-win { "13.26 ms" }
                                td.kf-num.kf-win { "12.51 ms" }
                                td.kf-num.kf-win { "1.55×" }
                                td.kf-num { "20.5M / 20.1M" }
                            }
                            tr {
                                td { "heap (1M push/pop)" }
                                td.kf-num { "34.30 ms" }
                                td.kf-num.kf-dim { "46.05 ms" }
                                td.kf-num.kf-win { "32.69 ms" }
                                td.kf-num.kf-win { "32.11 ms" }
                                td.kf-num.kf-win { "1.05×" }
                                td.kf-num { "14.2M / 14.2M" }
                            }
                            tr {
                                td { "json (100k recs)" }
                                td.kf-num.kf-dim { "8.76 ms" }
                                td.kf-num { "6.02 ms" }
                                td.kf-num.kf-win { "5.90 ms" }
                                td.kf-num { "6.42 ms" }
                                td.kf-num.kf-win { "1.48×" }
                                td.kf-num { "17.3M / 20.6M" }
                            }
                            tr {
                                td { "churn (500×8 MB)" }
                                td.kf-num.kf-dim { "297.60 ms" }
                                td.kf-num { "259.67 ms" }
                                td.kf-num.kf-win { "259.14 ms" }
                                td.kf-num { "273.82 ms" }
                                td.kf-num.kf-win { "1.15×" }
                                td.kf-num { "14.2M / 14.2M" }
                            }
                            tr.kf-tot {
                                td { "GEOMEAN (8 / 8 WINS)" }
                                td.kf-num { "1.00×" }
                                td.kf-num { "1.83× (7/8)" }
                                td.kf-num.kf-win { "2.05× (8/8)" }
                                td.kf-num.kf-win { "2.04× (8/8)" }
                                td.kf-num.kf-win { "Grace 2.05×" }
                                td.kf-num { "7/8 <= Ichor RSS" }
                            }
                        }
                    }
                }
                p.band-sub(style: "margin-top:16px;font-family:var(--mono);font-size:13px;color:var(--ink-3)") {
                    "* Note: Ichor 0.1.0's SHA-256 and Base64 hardware intrinsics are ARM64-only (falling back to scalar on x86_64), just as Grace 0.2.5's were x86_64-only. Grace 0.2.10 now ships full hardware acceleration on BOTH architectures. "
                    a(href: "./bench-ichor.png", style: "color:var(--ink);text-decoration:underline;margin-left:6px") { "1600×2000 shareable poster ↗" }
                }
            }
        }

        section.band {
            .wrap {
                p.band-kicker {
                    "02"
                    span { "/" }
                    "APPLE SILICON (ARM64) AUDIT · WHAT ICHOR CAUGHT & HOW 0.2.10 FIXED IT"
                }
                .band-head {
                    h2 {
                        "Honest audit"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            strong { "Ichor's M4 Pro numbers against Grace 0.2.5 were real — not benchmark fraud." }
                            " We audited every single discrepancy, fixed every missing ARM64 kernel and cross-arch bottleneck, and verified the emitted ARM64 machine code and execution output."
                        }
                        p.band-sub {
                            "every ARM64 instruction below was verified via llvm-objdump -d on aarch64-apple-darwin & aarch64-unknown-linux-gnu and executed bit-exact under qemu-aarch64-static"
                        }
                    }
                }

                .kf-table-wrap {
                    table.kf-table {
                        thead {
                            tr {
                                th { "Workload" }
                                th.kf-num { "Ichor vs 0.2.5 (M4)" }
                                th { "Root Cause in Grace 0.2.5" }
                                th { "Grace 0.2.10 Fix (ARM64 + x86_64)" }
                                th { "ARM64 ISA Status" }
                            }
                        }
                        tbody {
                            tr {
                                td { "crc32c" }
                                td.kf-num.kf-dim { "19.89×" }
                                td.kf-wrap-cell { "No ARMv8 CRC32 and no lookup table; fell back to bit-by-bit loop on ARM64 and single-lane on x86_64." }
                                td.kf-wrap-cell { "4-way parallel HW CRC-32C + branchless 4×256 GF(2) combine LUT on both " code { "crc32cx" } " and " code { "_mm_crc32_u64" } " + LUT fallback." }
                                td { span.kf-pill.pass { "FIXED" } " 17× crc32cx" }
                            }
                            tr {
                                td { "sha256" }
                                td.kf-num.kf-dim { "4.37×" }
                                td.kf-wrap-cell { "Only x86_64 SHA-NI existed; ARM64 ran portable scalar SHA-256." }
                                td.kf-wrap-cell { "ARMv8 Crypto " code { "vsha256hq/h2q/su0q/su1q" } " with runtime detection + 16B-aligned x86_64 SHA-NI." }
                                td { span.kf-pill.pass { "FIXED" } " sha256h/h2/su0/su1" }
                            }
                            tr {
                                td { "churn" }
                                td.kf-num.kf-dim { "4.22×" }
                                td.kf-wrap-cell { "Grace 0.2.5 predated the 0.2.8 Vec recycler (500× 8 MiB mmap/munmap page-fault storms)." }
                                td.kf-wrap-cell { "Lock-free 1-slot Vec buffer recycler (" code { "runtime/core.c" } ") already shipped in 0.2.8+." }
                                td { span.kf-pill.pass { "FIXED" } " zero-churn reuse" }
                            }
                            tr {
                                td { "base64" }
                                td.kf-num.kf-dim { "2.71×" }
                                td.kf-wrap-cell { "Only x86_64 AVX2 Muła-Lemire existed; ARM64 ran scalar 3B->4B loops." }
                                td.kf-wrap-cell { "ARM64 NEON 48B<->64B codec (" code { "vld3q/vqtbl4q/vst4q" } ") with exact 256B bit-6 validation + runtime AVX2." }
                                td { span.kf-pill.pass { "FIXED" } " 12× tbl + ld3/st4" }
                            }
                            tr {
                                td { "mapint" }
                                td.kf-num.kf-dim { "2.15×" }
                                td.kf-wrap-cell { "SwissTable probing used SSE2 only; ARM64 ran a 16-iter scalar loop per group." }
                                td.kf-wrap-cell { "16-way ARM64 NEON SwissTable (" code { "vceqq_u8 + vshrn_n_u16" } "), single-load group probe & tombstone-free fast path." }
                                td { span.kf-pill.pass { "FIXED" } " 33× shrn NEON" }
                            }
                            tr {
                                td { "heap" }
                                td.kf-num.kf-dim { "1.26×" }
                                td.kf-wrap-cell { "Top-down 4-ary sift with branchy child loop and zero prefetching (also lost 1.36× on x86_64)." }
                                td.kf-wrap-cell { "4-ary Prefetched Bottom-Up Floyd sift: branchless tournament tree + 2-level grandchild " code { "__builtin_prefetch" } "." }
                                td { span.kf-pill.pass { "FIXED" } " 2× prfm + csel" }
                            }
                            tr {
                                td { "sort" }
                                td.kf-num.kf-dim { "1.15×" }
                                td.kf-wrap-cell { "256-way B=64 128 KiB buffer spilled L1d, copied blocks via rtmp, and finished with 3-pass 8-bit LSD." }
                                td.kf-wrap-cell { "L1-resident 128-way B=32 (32 KiB stack, zero rtmp copy) + 2-pass 12+12-bit / 11+11-bit LSD finish." }
                                td { span.kf-pill.pass { "FIXED" } " L1-hot 12+12 LSD" }
                            }
                            tr {
                                td { "json" }
                                td.kf-num.kf-dim { "1.11×" }
                                td.kf-wrap-cell { "Flat-tape string scanner used SSE2 only; ARM64 scanned strings byte-by-byte." }
                                td.kf-wrap-cell { "16-byte ARM64 NEON string scanner (" code { "vceqq_u8 + vcltq_u8 + vshrn_n_u16" } ") + " code { "-mcpu=apple-m1" } " macOS codegen." }
                                td { span.kf-pill.pass { "FIXED" } " NEON 16B scan" }
                            }
                        }
                    }
                }
            }
        }

        section.band {
            .wrap {
                p.band-kicker {
                    "03"
                    span { "/" }
                    "PORTABLE ENGINEERING ACROSS BOTH ARCHITECTURES"
                }
                .band-head {
                    h2 {
                        "Both ISAs"
                        span.dot { "." }
                    }
                    .band-copy {
                        p {
                            "Fast on Apple Silicon "
                            strong { "and" }
                            " fast on x86_64 — without breaking portable release binaries on older CPUs."
                        }
                    }
                }

                .kf-grid {
                    .kf-card {
                        h3 { "Runtime Feature Dispatch Everywhere" }
                        p { "Optional ISA extensions (" code { "sse4.2,crc32" } ", " code { "sha" } ", " code { "avx2" } ", ARMv8 " code { "crc" } " & " code { "sha2" } ") are compiled with per-function " code { "__attribute__((target(...)))" } " and dispatched via " code { "__get_cpuid" } ", " code { "getauxval" } ", " code { "sysctlbyname" } ", or " code { "IsProcessorFeaturePresent" } "." }
                    }
                    .kf-card {
                        h3 { "Apple Silicon & ARM64 Build Tuning" }
                        p { code { "compiler/build_pipe.grace" } " now defaults macOS ARM64 release builds to " code { "-mcpu=apple-m1" } " and emits " code { "-mcpu=native" } " for " code { "--cpu=native" } " on AArch64 hosts (fixing Apple Clang's rejection of " code { "-march=native" } ")." }
                    }
                    .kf-card {
                        h3 { "Cross-Architecture Bit-Exact Proof" }
                        p { "Every SIMD/crypto fast path was cross-compiled across all 8 release targets (Linux glibc/musl, macOS, Windows on x86_64 & ARM64) with zero warnings, and executed under " code { "qemu-aarch64-static" } " to prove bit-exact parity with x86_64 and NIST/RFC vectors." }
                    }
                    .kf-card {
                        h3 { "Zero Compromises on Language & Safety" }
                        p { "Grace stays a full 100% self-hosted language — 24 stdlib modules, DBM verifier, true references, algebraic effects, package manager, Wasm32 islands, and 8-target cross-compilation — with bit-for-bit Stage-1 == Stage-2 fixed-point verification." }
                    }
                }
            }
        }
        }

        @footer("./")
    }
    render_page(
        "Grace 0.2.10 vs Ichor · 8/8 Sweep & Full ARM64 + x86_64 SIMD Parity",
        "Honest audit of ichorlang.org's Apple M4 Pro claims against Grace 0.2.5, every ARM64 and x86_64 fix shipped in Grace 0.2.10, and verified 8/8 (2.05× geomean) head-to-head results.",
        css,
        body,
        "",
        "./"
    )
}

pub fn main() -> i64 with fs.Read + fs.Write {
    var out_dir: str = "site/dist"
    if sys.has_env("GRACE_WEB_OUT") {
        let env_out = sys.env("GRACE_WEB_OUT")
        if str.len(env_out) > 0 { out_dir = env_out }
    }
    let std_out  = fs.path_join(out_dir, "std")
    let docs_out = fs.path_join(out_dir, "docs")
    let _ = fs.remove_all(docs_out)
    let _ = fs.mkdir_all(out_dir)
    let _ = fs.mkdir_all(std_out)
    let _ = fs.mkdir_all(docs_out)
    let css = fs.read_text("site/styles.css")

    // Collect all std/*.grace modules in sorted order
    let std_files = fs.list_dir("std")
    var std_mods = StrVec.with_capacity(32)
    var fi: i64 = 0
    while fi < std_files.len() {
        let fname = std_files.get(fi)
        if str.ends_with(fname, ".grace") {
            std_mods.push(fs.path_stem(fname))
        }
        fi += 1
    }

    // Generate full rendered API documentation for all 26 `std/*.grace` modules using `grace doc`!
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
            "Grace 0.2.12: 100% self-hosted, zero-GC systems and web language with Zero-Ceiling Systems Core (@packed C-ABI structs, unboxed Vec[T], portable AVX2/NEON std.simd, std.hint), effect-verified 142 B+ direct x86-64 ELF supercompilation, true references, package manager (`package.grace` + `grace.lock`), DBM static verification, scoped arenas, typed algebraic effects, 28 stdlib modules (including 1.55 GB/s SIMD TOML & YAML), cross-compilation (Linux/macOS/Windows), built-in `grace doc`, and direct LLVM & Wasm32 compilation.",
            css,
            build_home_body(),
            ui_script_html(),
            "./"
        )
    )
    assert fs.write_text(fs.path_join(out_dir, "stdlib.html"), build_doc_page("Stdlib · Grace", "Grace 26-module standard library and benchmarks.", "STDLIB.md", css, std_mods, "api", "stdlib"))
    assert fs.write_text(fs.path_join(out_dir, "spec.html"), build_doc_page("Spec · Grace", "Grace language design, provenance, effects, comptime, and architecture.", "DESIGN.md", css, std_mods, "spec", "spec"))
    assert fs.write_text(fs.path_join(out_dir, "grammar.html"), build_doc_page("Grammar & Formal Spec · Grace", "Complete formal EBNF grammar, lexical structure, ownership, effects, DBM verification, and comptime specification (GRACE.md).", "GRACE.md", css, std_mods, "grammar", "spec"))
    assert fs.write_text(fs.path_join(out_dir, "kampfer.html"), build_kampfer_page(css))
    assert fs.write_text(fs.path_join(out_dir, "ichor.html"), build_ichor_page(css))
    assert fs.write_text(fs.path_join(out_dir, "404.html"), build_404_page(css))
    assert fs.write_text(fs.path_join(out_dir, "grace-islands.js"), web.islands_runtime_js())
    let _ = fs.copy_file("bench/grace_vs_blood_stdlib.png", fs.path_join(out_dir, "bench-stdlib.png"))
    let _ = fs.copy_file("bench/grace_vs_ichor.png", fs.path_join(out_dir, "bench-ichor.png"))

    // Build all 14 user documentation pages (2 Getting Started, 5 Core Features, 7 Guides)
    var d_slugs   = StrVec.with_capacity(16)
    var d_labels  = StrVec.with_capacity(16)
    var d_groups  = StrVec.with_capacity(16)
    var d_kickers = StrVec.with_capacity(16)
    var d_descs   = StrVec.with_capacity(16)

    d_slugs.push("index");          d_labels.push("Overview & Install");            d_groups.push("start");   d_kickers.push("GETTING STARTED");          d_descs.push("Install Grace via mise, prebuilt binaries, or zero-Rust bootstrap and explore every major feature at a glance.")
    d_slugs.push("tour");           d_labels.push("Language Tour");                 d_groups.push("start");   d_kickers.push("LANGUAGE TOUR");            d_descs.push("Complete single-page tour of Grace: types, literals, comptime, true references & split borrows, arenas, DBM proofs, effects, tail calls, data formats, and modules.")
    d_slugs.push("comptime");       d_labels.push("Comptime & Metaprogramming");    d_groups.push("feature"); d_kickers.push("CORE · COMPTIME");          d_descs.push("Compile-time functions & blocks, const folding, include_str file embedding, compile-time checked re\"...\" and sql\"...\" tagged literals, static html folding, --supercompile, and staged reflection.")
    d_slugs.push("ownership");      d_labels.push("Ownership, Borrows & Arenas");   d_groups.push("feature"); d_kickers.push("CORE · MEMORY & BORROWS");  d_descs.push("Lifetime-free references (&r), modular provenance (of(...)), split-borrow projections (self.{mut ...}), NLL UAF protection, copy/Drop/must tiers, and O(1) scoped bump arenas.")
    d_slugs.push("verification");   d_labels.push("Static Verification & DBM");     d_groups.push("feature"); d_kickers.push("CORE · STATIC PROOFS");     d_descs.push("Zero-SMT Octagon/DBM static relational verifier: requires/ensures contracts, check fact injection, LLVM bounds & div-by-zero elision, sound flow-sensitive invalidation, and --checked-arith.")
    d_slugs.push("effects");        d_labels.push("Effects & Concurrency");         d_groups.push("feature"); d_kickers.push("CORE · EFFECTS & ASYNC");   d_descs.push("Pure-by-default capability firewall (with fs.Read, Clock, net.Listen), custom abort/sync/ctl effects, typed throws/defer/errdefer, native task.deterministic(seed), and grace audit.")
    d_slugs.push("systems");        d_labels.push("Tail Calls, Traits & FFI");      d_groups.push("feature"); d_kickers.push("CORE · SYSTEMS & WASM");    d_descs.push("Guaranteed O(1)-stack become tail calls (LLVM musttail), traits & impls, raw/block/byte/C literals, extern \"C\" & sandboxed FFI, and zero-toolchain --target wasm32.")
    d_slugs.push("guide-packages"); d_labels.push("Packages & Dependencies");       d_groups.push("guide");   d_kickers.push("GUIDE · PACKAGES");         d_descs.push("Manage packages with package.grace, grace.lock, local path dependencies, third-party Git/GitHub packages, and grace add/install.")
    d_slugs.push("guide-data");     d_labels.push("JSON, TOML, YAML & SIMD");       d_groups.push("guide");   d_kickers.push("GUIDE · DATA & SIMD");      d_descs.push("Zero-copy SIMD std.toml (1.55 GB/s), std.yaml (1.21 GB/s), flat-tape std.json, and hardware-accelerated x86_64 + ARM64 crypto, hash, sort, and SwissTable.")
    d_slugs.push("guide-cli");      d_labels.push("Building CLI Tools");            d_groups.push("guide");   d_kickers.push("GUIDE · CLI TOOLS");        d_descs.push("Build fast native CLIs with std.cli, std.regex, std.fs walk/glob, ANSI colors, and unit tests.")
    d_slugs.push("guide-http");     d_labels.push("HTTP/1.1, JSON & Clients");      d_groups.push("guide");   d_kickers.push("GUIDE · HTTP & JSON");      d_descs.push("Build multi-route REST APIs and SSR web apps with std.http, std.json, capturing closures, and loopback tests.")
    d_slugs.push("guide-web-ui");   d_labels.push("HTML / UI DSL & Islands");       d_groups.push("guide");   d_kickers.push("GUIDE · WEB & UI DSL");     d_descs.push("Compile-time html {} SSR markup, retained native ui {} UiNode trees, and zero-Node Wasm32 islands.")
    d_slugs.push("guide-testing");  d_labels.push("Testing, Tooling & Docs");       d_groups.push("guide");   d_kickers.push("GUIDE · TOOLING & DOCS");   d_descs.push("Run native grace test suites, generate searchable API docs with grace doc, and use fmt, lint, audit, and lsp.")
    d_slugs.push("guide-build");    d_labels.push("Builds, Cache & Cross-Compile"); d_groups.push("guide");   d_kickers.push("GUIDE · BUILD & CROSS");    d_descs.push("Effect-verified 142 B+ --supercompile, separate compilation with .gmeta + .o early-cutoff caching, and cross-compiling to Linux, macOS, Windows, and Wasm32.")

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
    sitemap.push_str("<url><loc>https://grace.egoist.dev/kampfer.html</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/ichor.html</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/std/index.html</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/spec.html</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/grammar.html</loc></url>")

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

    let llms = "# Grace v0.2.12 (100% self-hosted)\n\nA systems language that proves its own code.\nZero GC. Native LLVM & Wasm32. 100% self-hosted in pure Grace.\n\n- repository: https://github.com/egoist/grace\n- install: `mise use -g github:egoist/grace`\n- docs & language tour: https://grace.egoist.dev/docs/\n  - getting started & major features overview: https://grace.egoist.dev/docs/index.html\n  - language tour (single page): https://grace.egoist.dev/docs/tour.html\n  - core: comptime, include_str & tagged literals (re\"...\", sql\"...\"): https://grace.egoist.dev/docs/comptime.html\n  - core: ownership, references, split borrows, arenas & must: https://grace.egoist.dev/docs/ownership.html\n  - core: static verification, Octagon/DBM prover & requires contracts: https://grace.egoist.dev/docs/verification.html\n  - core: algebraic effects (abort/sync/ctl), errors & deterministic concurrency: https://grace.egoist.dev/docs/effects.html\n  - core: guaranteed tail calls (become), traits, C FFI & standalone Wasm32: https://grace.egoist.dev/docs/systems.html\n  - guide (packages & third-party deps): https://grace.egoist.dev/docs/guide-packages.html\n  - guide (JSON, TOML, YAML & SIMD stdlib): https://grace.egoist.dev/docs/guide-data.html\n  - guide (CLI tools): https://grace.egoist.dev/docs/guide-cli.html\n  - guide (HTTP/1.1 & JSON): https://grace.egoist.dev/docs/guide-http.html\n  - guide (HTML/UI DSL & Wasm32 islands): https://grace.egoist.dev/docs/guide-web-ui.html\n  - guide (testing, tooling & grace doc): https://grace.egoist.dev/docs/guide-testing.html\n  - guide (builds, caching, --supercompile & cross-compilation): https://grace.egoist.dev/docs/guide-build.html\n- architecture & design (DESIGN.md): https://grace.egoist.dev/spec.html\n- formal specification & EBNF grammar (GRACE.md): https://grace.egoist.dev/grammar.html\n- vs Kampfer honest benchmark & 153 B supercompiler audit: https://grace.egoist.dev/kampfer.html\n- vs Ichor honest ARM64/x86_64 audit & 8/8 (2.05x) sweep: https://grace.egoist.dev/ichor.html\n- searchable stdlib API reference (28 modules incl. std.simd, std.hint, std.toml & std.yaml): https://grace.egoist.dev/std/\n"
    assert fs.write_text(fs.path_join(out_dir, "llms.txt"), llms)

    println(str.concat("built grace site -> ", str.concat(out_dir, str.concat(" (", str.concat(str.from_i64(d_slugs.len()), str.concat(" user doc pages + ", str.concat(str.from_i64(std_mods.len()), " stdlib API doc pages)")))))))
    0
}
