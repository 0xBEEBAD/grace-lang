// site/site.grace — Official Grace Language Website (Minimalist Edition, inspired by Grace Ashcroft)
//
// Built 100% in pure Grace using Grace's first-class compile-time `html { ... }` View DSL.
// Zero Node.js, zero npm/Bun, zero wasm-ld, zero raw HTML tag strings.

use std.web
use std.fs
use std.str

fn corner_bar(show_home: bool) -> str {
    html {
        .wrap {
            header.corner-bar {
                if show_home {
                    a.corner-brand(href: "./index.html") { "← grace" }
                } else {
                    span.corner-brand { "grace 0.1.0" }
                }
                nav.corner-links {
                    a(href: "./stdlib.html") { "stdlib" }
                    a(href: "./spec.html") { "spec" }
                    a(href: "https://github.com/egoist/grace", target: "_blank", rel: "noopener") { "github" }
                    button#uv-toggle(type: "button") { "uv" }
                    button#snd-toggle(type: "button") { "sound" }
                }
            }
        }
    }
}

fn footer() -> str {
    html {
        .wrap {
            footer.colophon {
                span {
                    "grace 0.1 · inspired by Grace Ashcroft · built in pure grace ("
                    span.redacted { "wrenwood 204" }
                    ")"
                }
                .colophon-links {
                    a(href: "./stdlib.html") { "stdlib" }
                    a(href: "./spec.html") { "spec" }
                    a(href: "https://github.com/egoist/grace", target: "_blank", rel: "noopener") { "github" }
                    a(href: "./bench-stdlib.png") { "poster" }
                    a(href: "./llms.txt") { "llms.txt" }
                }
            }
        }
    }
}

fn ui_script_html() -> str {
    html {
        script(type: "module", src: "./grace-islands.js")
        script {
            @raw("const rt=document.documentElement,uvb=document.getElementById('uv-toggle'),sb=document.getElementById('snd-toggle');let ac=null,snd=false;const beep=(f,d,t='sine',g=0.03)=>{if(!snd)return;try{if(!ac)ac=new(window.AudioContext||window.webkitAudioContext)();const o=ac.createOscillator(),gn=ac.createGain();o.type=t;o.frequency.value=f;gn.gain.setValueAtTime(g,ac.currentTime);gn.gain.exponentialRampToValueAtTime(0.0001,ac.currentTime+d);o.connect(gn);gn.connect(ac.destination);o.start();o.stop(ac.currentTime+d);}catch{}};const setUv=on=>{rt.dataset.uv=on?'1':'0';if(uvb){uvb.textContent=on?'uv · on':'uv';uvb.classList.toggle('uv-on',on);}localStorage.setItem('gr-uv',on?'1':'0');window.dispatchEvent(new Event('grace:uv'));beep(on?580:260,0.08);};if(new URLSearchParams(location.search).get('uv')==='1'||localStorage.getItem('gr-uv')==='1')setUv(true);if(uvb)uvb.onclick=()=>setUv(rt.dataset.uv!=='1');if(sb)sb.onclick=()=>{snd=!snd;sb.textContent=snd?'sound · on':'sound';sb.classList.toggle('snd-on',snd);beep(480,0.05);};document.addEventListener('click',e=>{if(e.target.closest('button'))beep(320,0.02,'triangle',0.015);});const cmds={term:'mise use -g github:egoist/grace && grace new app && grace run',web:'grace web build site -o site/dist && grace web dev site',agent:'grace check --json && grace test --replay seed:42'};let cur=cmds.term;document.querySelectorAll('[data-cmd]').forEach(b=>b.onclick=()=>{const k=b.dataset.cmd;cur=cmds[k]||cmds.term;document.querySelectorAll('[data-cmd]').forEach(x=>x.classList.toggle('active',x.dataset.cmd===k));const el=document.getElementById('cmd-out');if(el)el.textContent=cur;});const cb=document.getElementById('cmd-btn'),cl=document.getElementById('cmd-copy');if(cb)cb.onclick=()=>{navigator.clipboard?.writeText(cur);if(cl){cl.textContent='copied';cl.classList.add('done');setTimeout(()=>{cl.textContent='copy';cl.classList.remove('done');},1200);}beep(680,0.06);};document.querySelectorAll('[data-tour]').forEach(b=>b.onclick=()=>{const k=b.dataset.tour;document.querySelectorAll('[data-tour]').forEach(x=>x.classList.toggle('active',x.dataset.tour===k));document.querySelectorAll('[data-pane]').forEach(p=>p.classList.toggle('active',p.dataset.pane===k));});")
        }
    }
}

fn build_home_body() -> str {
    html {
        // ── HERO (Monumental Wordmark over Quiet Wasm32 Flashlight Void) ────
        section.hero-shell {
            island.hero-island(
                name: "hero-flashlight",
                wasm: "./islands/hero_flashlight.wasm",
                trigger: "load",
            ) {
                canvas.hero-cv(width: 1280, height: 680, aria-hidden: "true")
                @corner_bar(false)
                .wrap {
                    .hero-content {
                        .lockup {
                            svg.lockup-mark(viewBox: "0 0 36 56", fill: "none", aria-hidden: "true") {
                                path(
                                    d: "M18 2L34 52H2L18 2Z",
                                    fill: "currentColor",
                                    fill-opacity: "0.16",
                                    stroke: "currentColor",
                                    stroke-width: "1.6",
                                )
                                circle(cx: 18, cy: 14, r: 3, fill: "currentColor")
                            }
                            h1.lockup-word { "GRACE" }
                        }

                        p.hero-lead {
                            "a "
                            a.stamp(href: "#faster") { "faster" }
                            " language that proves its own code."
                            br
                            a.stamp(href: "#arenas") { "memory-safe" }
                            " with "
                            a.stamp(href: "#effects") { "typed effects" }
                            " and "
                            a.stamp(href: "#proved") { "dbm verification" }
                            "."
                            br
                            "no garbage collector. native llvm and "
                            a.stamp(href: "#code") { "wasm32" }
                            "."
                        }

                        p.hero-note {
                            "named for "
                            strong { "Grace Ashcroft" }
                            " · 21 std modules · zero wasm-ld · "
                            span.redacted { "wrenwood 204" }
                        }

                        .start-tabs {
                            button.start-tab.active(type: "button", data-cmd: "term") { "terminal" }
                            button.start-tab(type: "button", data-cmd: "web") { "web" }
                            button.start-tab(type: "button", data-cmd: "agent") { "agent" }
                        }

                        button#cmd-btn.start-cmd(type: "button") {
                            span.start-cmd-txt {
                                span.p { "$" }
                                span#cmd-out { "mise use -g github:egoist/grace && grace new app && grace run" }
                            }
                            span#cmd-copy.start-copy { "copy" }
                        }
                    }
                }
            }
        }

        // ── BAND 1: faster. (Benchmarks vs Blood 0.0.25) ────────────────────
        section#faster.band {
            .wrap.band-grid {
                .rail {
                    h2 { "faster." }
                    p { "8/8 speed wins and 8/8 lower peak rss against Blood 0.0.25 across the standard library." }
                    p { "fastrange swisstable, ips4o+lsd radix sort, sha-ni, sse4.2 crc32c, avx2 base64, 8-byte flat-tape json." }
                }

                island(
                    name: "bench-explorer",
                    wasm: "./islands/bench_explorer.wasm",
                    trigger: "load",
                    props: "0",
                ) {
                    p.try {
                        "ryzen 7 9700x, abba median, exact checksums. "
                        span { "switch tabs" }
                    }
                    .tabs {
                        button.tab.active(type: "button", data-tab: 0, data-on-click: "set_tab", data-arg: 0) { "speed" }
                        button.tab(type: "button", data-tab: 1, data-on-click: "set_tab", data-arg: 1) { "memory" }
                        button.tab(type: "button", data-tab: 2, data-on-click: "set_tab", data-arg: 2) { "core" }
                    }
                    canvas.cv-bare(
                        width: 700,
                        height: 368,
                        style: "aspect-ratio:700/368",
                        aria-label: "Grace vs Blood benchmark bars",
                    )
                    p.band-foot {
                        "native --release · wait4() peak rss · "
                        a(href: "./bench-stdlib.png") { "1600×2000 poster" }
                    }
                }
            }
        }

        // ── BAND 2: proved. (DBM Static Bounds & Div0 Airlock) ──────────────
        section#proved.band {
            .wrap.band-grid {
                .rail {
                    h2 { "proved." }
                    p { "a built-in difference-bound matrix solver discharges slice bounds and division-by-zero in under 0.05 ms." }
                    p { "when proved, llvm elides the check. when violated, compilation stops." }
                }

                island(
                    name: "dbm-lab",
                    wasm: "./islands/dbm_lab.wasm",
                    trigger: "load",
                ) {
                    p.try {
                        code { "buf[i] / d" }
                        " verified at compile time. "
                        span { "step the corridor or drag i" }
                    }
                    .air-steps {
                        button.air-step.active(type: "button", data-step: 0, data-on-click: "preset", data-arg: 0) { "safe" }
                        button.air-step(type: "button", data-step: 1, data-on-click: "preset", data-arg: 1) { "edge" }
                        button.air-step(type: "button", data-step: 2, data-on-click: "preset", data-arg: 2) { "off-by-one" }
                        button.air-step(type: "button", data-step: 3, data-on-click: "preset", data-arg: 3) { "div zero" }
                        button.air-step(type: "button", data-step: 4, data-on-click: "preset", data-arg: 4) { "negative" }
                    }
                    .sliders-row {
                        label.slider-item {
                            "i "
                            strong#dbm-i-val { "5" }
                            input(type: "range", min: -2, max: 15, value: 5, data-on-input: "set_i")
                        }
                        label.slider-item {
                            "n "
                            strong#dbm-n-val { "11" }
                            input(type: "range", min: 1, max: 14, value: 11, data-on-input: "set_n")
                        }
                        label.slider-item {
                            "d "
                            strong#dbm-d-val { "4" }
                            input(type: "range", min: -2, max: 8, value: 4, data-on-input: "set_d")
                        }
                    }
                    canvas.cv-bare(
                        width: 700,
                        height: 166,
                        style: "aspect-ratio:700/166",
                        aria-label: "DBM slice bounds proof visualizer",
                    )
                    p#dbm-caption.caption-line {
                        "proved statically: 0 <= i < n and d != 0. llvm emits unchecked getelementptr inbounds."
                    }
                }
            }
        }

        // ── BAND 3: zero trace. (Scoped Arenas & NLL Drops) ─────────────────
        section#arenas.band {
            .wrap.band-grid {
                .rail {
                    h2 { "zero trace." }
                    p { "scoped arenas allocate with a 3-instruction pointer bump and vanish in O(1) at scope exit." }
                    p { "provenance stops references from escaping. non-lexical drops free dead buffers right after their last use." }
                }

                island(
                    name: "arena-sim",
                    wasm: "./islands/arena_sim.wasm",
                    trigger: "load",
                ) {
                    p.try {
                        "10.6M binary tree nodes, 4.0× faster than per-node heap. "
                        span { "exit the scope" }
                    }
                    .tabs {
                        button.tab(type: "button", data-on-click: "step_alloc", data-arg: 1) { "+ allocate" }
                        button.tab(type: "button", data-on-click: "reset_scope", data-arg: 1) { "exit scope" }
                        button#sim-auto-btn.tab(type: "button", data-on-click: "toggle_auto", data-arg: 1) { "pause" }
                    }
                    canvas.cv-bare(
                        width: 700,
                        height: 186,
                        style: "aspect-ratio:700/186",
                        aria-label: "Scoped arena vs scattered heap",
                    )
                }
            }
        }

        // ── BAND 4: contained. (Typed Algebraic Effects) ────────────────────
        section#effects.band {
            .wrap.band-grid {
                .rail {
                    h2 { "contained." }
                    p {
                        "every filesystem, clock, and network call lives in the function's "
                        code { "with" }
                        " row."
                    }
                    p {
                        "pure libraries carry zero ambient authority. swap real clocks for "
                        code { "task.deterministic(42)" }
                        " to replay races natively."
                    }
                }

                island(
                    name: "effect-firewall",
                    wasm: "./islands/effect_firewall.wasm",
                    trigger: "load",
                ) {
                    p.try {
                        "static capability checking across module boundaries. "
                        span { "toggle capabilities" }
                    }
                    .cap-toggles {
                        button.cap-btn.active(type: "button", data-cap: 0, data-on-click: "toggle_cap", data-arg: 0) { "fs.Read" }
                        button.cap-btn(type: "button", data-cap: 1, data-on-click: "toggle_cap", data-arg: 1) { "fs.Write" }
                        button.cap-btn.active(type: "button", data-cap: 2, data-on-click: "toggle_cap", data-arg: 2) { "net.Listen" }
                        button.cap-btn(type: "button", data-cap: 3, data-on-click: "toggle_cap", data-arg: 3) { "time.Clock" }
                    }
                    canvas.cv-bare(
                        width: 700,
                        height: 172,
                        style: "aspect-ratio:700/172",
                        aria-label: "Capability firewall graph",
                    )
                }
            }
        }

        // ── BAND 5: built in grace. (Unified Web + Native UI DSL & Showcase) ─
        section#code.band {
            .wrap.band-grid {
                .rail {
                    h2 { "built in grace." }
                    p {
                        "this entire website — compile-time folded "
                        code { "html { ... }" }
                        " dsl, syntax highlighting, markdown docs, and all 5 live wasm32 islands (12.7 KiB total) — compiles in under a second."
                    }
                    p {
                        "the same view dsl powers native "
                        code { "ui { ... }" }
                        " widget trees. no node. no bundler. no "
                        code { "wasm-ld" }
                        "."
                    }
                }

                div {
                    .tabs {
                        button.tab.active(type: "button", data-tour: "arenas") { "arenas & borrows" }
                        button.tab(type: "button", data-tour: "race") { "deterministic race" }
                        button.tab(type: "button", data-tour: "tail") { "musttail" }
                        button.tab(type: "button", data-tour: "web") { "html & ui dsl" }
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
                        @code("// Compile-time coalesced HTML + Wasm32 islands (auto-XSS escaped)\nfn page(user: str) -> str {\n    html {\n        section#hero.band {\n            h1 { \"hello, \" {user} }\n            island(name: \"bench\", wasm: \"./islands/bench.wasm\", trigger: \"load\") {\n                canvas.cv-bare(width: 700, height: 368)\n            }\n        }\n    }\n}\n\n// Same DSL builds retained, diffable native UI trees\nfn counter(n: i64) -> UiNode {\n    ui {\n        VStack#app.panel(gap: 12) {\n            Text.title { \"count: $$n\" }\n            Button.primary(on_click: \"inc\") { \"+\" }\n        }\n    }\n}")
                    }
                }
            }
        }

        @footer()
    }
}

fn build_doc_page(title: str, desc: str, md_path: str, css: str) -> str with fs.Read {
    let md = fs.read_text(md_path)
    let body = html {
        @corner_bar(true)
        main.wrap.doc-body {
            @raw(web.markdown_to_html(md))
        }
        @footer()
    }
    web.document(title, desc, css, body, ui_script_html())
}

fn build_404_page(css: str) -> str {
    let body = html {
        @corner_bar(true)
        main.wrap {
            div(style: "padding:120px 0 140px") {
                h1(style: "font-family:var(--sans);font-size:64px;font-weight:900;letter-spacing:-0.05em;margin-bottom:14px") { "404." }
                p(style: "color:var(--ink-2);margin-bottom:24px") { "nothing here. 0 kb js, 0 kb wasm." }
                a.stamp(href: "./index.html") { "return to grace" }
            }
        }
        @footer()
    }
    web.document("404 · grace", "Not found.", css, body, "")
}

pub fn main() -> i64 with fs.Read + fs.Write {
    let _ = fs.mkdir_all("site/dist")
    let css = fs.read_text("site/styles.css")

    assert fs.write_text(
        "site/dist/index.html",
        web.document(
            "grace — a faster language that proves its own code",
            "Grace (inspired by Grace Ashcroft): zero-GC systems language with DBM proofs, scoped arenas, typed effects, unified html & native ui view DSL, 21 stdlib modules, and pure-Rust Wasm32 web publishing.",
            css,
            build_home_body(),
            ui_script_html()
        )
    )
    assert fs.write_text("site/dist/stdlib.html", build_doc_page("stdlib · grace", "Grace 21-module standard library and benchmarks.", "STDLIB.md", css))
    assert fs.write_text("site/dist/spec.html", build_doc_page("spec · grace", "Grace language design and grammar.", "DESIGN.md", css))
    assert fs.write_text("site/dist/404.html", build_404_page(css))
    assert fs.write_text("site/dist/grace-islands.js", web.islands_runtime_js())
    let _ = fs.copy_file("bench/grace_vs_blood_stdlib.png", "site/dist/bench-stdlib.png")

    let llms = "# Grace v0.1.0 (inspired by Grace Ashcroft)\n\na faster language that proves its own code.\nmemory-safe with scoped arenas and typed effects. no garbage collector. native llvm and wasm32.\n\n- repository: https://github.com/egoist/grace\n- install: `mise use -g github:egoist/grace`\n- unified compile-time `html { ... }` and native `ui { ... }` view DSL\n- 8/8 stdlib speed and peak rss wins vs blood 0.0.25\n- 21 embedded std modules (vm + llvm parity)\n- built-in `grace web build` / `grace web dev` (zero node, zero wasm-ld)\n"
    assert fs.write_text("site/dist/llms.txt", llms)
    assert fs.write_text("site/dist/sitemap.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\"><url><loc>https://grace.egoist.dev/</loc></url><url><loc>https://grace.egoist.dev/stdlib.html</loc></url><url><loc>https://grace.egoist.dev/spec.html</loc></url></urlset>\n")

    println("built minimalist grace site -> site/dist")
    0
}
