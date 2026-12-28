// site/site.grace — Official Grace Language Website (Minimalist Edition, inspired by Grace Ashcroft)
//
// Built 100% in pure Grace via `grace web build site -o site/dist` (~870 ms).
// Zero Node.js, zero npm/Bun, zero wasm-ld, zero card clutter.

use std.web
use std.fs
use std.str

fn corner_bar_html(show_home: bool) -> str {
    var h = Html.with_capacity(768)
    h.open("div", "wrap")
    h.open("header", "corner-bar")
    if show_home {
        h.raw("<a class=\"corner-brand\" href=\"./index.html\">← grace</a>")
    } else {
        h.raw("<span class=\"corner-brand\">grace 0.1.0</span>")
    }
    h.open("nav", "corner-links")
    h.link("", "./stdlib.html", "stdlib")
    h.link("", "./spec.html", "spec")
    h.raw("<a href=\"https://github.com/egoist/grace\" target=\"_blank\" rel=\"noopener\">github</a>")
    h.raw("<button id=\"uv-toggle\" type=\"button\">uv</button>")
    h.raw("<button id=\"snd-toggle\" type=\"button\">sound</button>")
    h.close("nav")
    h.close("header")
    h.close("div")
    h.finish()
}

fn footer_html() -> str {
    var h = Html.with_capacity(512)
    h.open("div", "wrap")
    h.open("footer", "colophon")
    h.raw("<span>grace 0.1 · inspired by Grace Ashcroft · built in pure grace (<span class=\"redacted\">wrenwood 204</span>)</span>")
    h.open("div", "colophon-links")
    h.link("", "./stdlib.html", "stdlib")
    h.link("", "./spec.html", "spec")
    h.raw("<a href=\"https://github.com/egoist/grace\" target=\"_blank\" rel=\"noopener\">github</a>")
    h.link("", "./bench-stdlib.png", "poster")
    h.link("", "./llms.txt", "llms.txt")
    h.close("div")
    h.close("footer")
    h.close("div")
    h.finish()
}

fn ui_script_html() -> str {
    "<script type=\"module\" src=\"./grace-islands.js\"></script>\n<script>const rt=document.documentElement,uvb=document.getElementById('uv-toggle'),sb=document.getElementById('snd-toggle');let ac=null,snd=false;const beep=(f,d,t='sine',g=0.03)=>{if(!snd)return;try{if(!ac)ac=new(window.AudioContext||window.webkitAudioContext)();const o=ac.createOscillator(),gn=ac.createGain();o.type=t;o.frequency.value=f;gn.gain.setValueAtTime(g,ac.currentTime);gn.gain.exponentialRampToValueAtTime(0.0001,ac.currentTime+d);o.connect(gn);gn.connect(ac.destination);o.start();o.stop(ac.currentTime+d);}catch{}};const setUv=on=>{rt.dataset.uv=on?'1':'0';if(uvb){uvb.textContent=on?'uv · on':'uv';uvb.classList.toggle('uv-on',on);}localStorage.setItem('gr-uv',on?'1':'0');window.dispatchEvent(new Event('grace:uv'));beep(on?580:260,0.08);};if(new URLSearchParams(location.search).get('uv')==='1'||localStorage.getItem('gr-uv')==='1')setUv(true);if(uvb)uvb.onclick=()=>setUv(rt.dataset.uv!=='1');if(sb)sb.onclick=()=>{snd=!snd;sb.textContent=snd?'sound · on':'sound';sb.classList.toggle('snd-on',snd);beep(480,0.05);};document.addEventListener('click',e=>{if(e.target.closest('button'))beep(320,0.02,'triangle',0.015);});const cmds={term:'grace new app && grace check && grace build --release',web:'grace web build site -o site/dist && grace web dev site',agent:'grace check --json && grace test --replay seed:42'};let cur=cmds.term;document.querySelectorAll('[data-cmd]').forEach(b=>b.onclick=()=>{const k=b.dataset.cmd;cur=cmds[k]||cmds.term;document.querySelectorAll('[data-cmd]').forEach(x=>x.classList.toggle('active',x.dataset.cmd===k));const el=document.getElementById('cmd-out');if(el)el.textContent=cur;});const cb=document.getElementById('cmd-btn'),cl=document.getElementById('cmd-copy');if(cb)cb.onclick=()=>{navigator.clipboard?.writeText(cur);if(cl){cl.textContent='copied';cl.classList.add('done');setTimeout(()=>{cl.textContent='copy';cl.classList.remove('done');},1200);}beep(680,0.06);};document.querySelectorAll('[data-tour]').forEach(b=>b.onclick=()=>{const k=b.dataset.tour;document.querySelectorAll('[data-tour]').forEach(x=>x.classList.toggle('active',x.dataset.tour===k));document.querySelectorAll('[data-pane]').forEach(p=>p.classList.toggle('active',p.dataset.pane===k));});</script>"
}

fn build_home_body() -> str {
    var h = Html.with_capacity(28672)

    // ── HERO (Monumental Wordmark over Quiet Wasm32 Flashlight Void) ───────
    h.open("section", "hero-shell")
    var hero_ssr = Html.with_capacity(4096)
    hero_ssr.raw("<canvas class=\"hero-cv\" width=\"1280\" height=\"680\" aria-hidden=\"true\"></canvas>")
    hero_ssr.raw(corner_bar_html(false))
    hero_ssr.open("div", "wrap")
    hero_ssr.open("div", "hero-content")

    // Minimal geometric Grace flashlight-cone emblem + stark GRACE wordmark
    hero_ssr.raw("<div class=\"lockup\"><svg class=\"lockup-mark\" viewBox=\"0 0 36 56\" fill=\"none\" aria-hidden=\"true\"><path d=\"M18 2L34 52H2L18 2Z\" fill=\"currentColor\" fill-opacity=\"0.16\" stroke=\"currentColor\" stroke-width=\"1.6\"/><circle cx=\"18\" cy=\"14\" r=\"3\" fill=\"currentColor\"/></svg><h1 class=\"lockup-word\">GRACE</h1></div>")

    // Blood-inspired quiet 3-line thesis with inline clickable ink stamps
    hero_ssr.raw("<p class=\"hero-lead\">a <a class=\"stamp\" href=\"#faster\">faster</a> language that proves its own code.<br><a class=\"stamp\" href=\"#arenas\">memory-safe</a> with <a class=\"stamp\" href=\"#effects\">typed effects</a> and <a class=\"stamp\" href=\"#proved\">dbm verification</a>.<br>no garbage collector. native llvm and <a class=\"stamp\" href=\"#code\">wasm32</a>.</p>")

    hero_ssr.raw("<p class=\"hero-note\">named for <strong>Grace Ashcroft</strong> · 21 std modules · zero wasm-ld · <span class=\"redacted\">wrenwood 204</span></p>")

    // Minimal inline command strip
    hero_ssr.raw("<div class=\"start-tabs\"><button class=\"start-tab active\" type=\"button\" data-cmd=\"term\">terminal</button><button class=\"start-tab\" type=\"button\" data-cmd=\"web\">web</button><button class=\"start-tab\" type=\"button\" data-cmd=\"agent\">agent</button></div>")
    hero_ssr.raw("<button class=\"start-cmd\" id=\"cmd-btn\" type=\"button\"><span class=\"start-cmd-txt\"><span class=\"p\">$</span><span id=\"cmd-out\">grace new app &amp;&amp; grace check &amp;&amp; grace build --release</span></span><span class=\"start-copy\" id=\"cmd-copy\">copy</span></button>")

    hero_ssr.close("div")
    hero_ssr.close("div")
    h.raw("<grace-island class=\"hero-island\" data-island=\"hero-flashlight\" data-wasm=\"./islands/hero_flashlight.wasm\" data-trigger=\"load\">")
    h.raw(hero_ssr.finish())
    h.raw("</grace-island>")
    h.close("section")

    // ── BAND 1: faster. (Benchmarks vs Blood 0.0.25) ───────────────────────
    h.open_id("section", "faster", "band")
    h.open("div", "wrap band-grid")
    h.open("div", "rail")
    h.elem("h2", "", "faster.")
    h.raw("<p>8/8 speed wins and 8/8 lower peak rss against Blood 0.0.25 across the standard library.</p>")
    h.raw("<p>fastrange swisstable, ips4o+lsd radix sort, sha-ni, sse4.2 crc32c, avx2 base64, 8-byte flat-tape json.</p>")
    h.close("div")

    var bench_ssr = Html.with_capacity(2048)
    bench_ssr.raw("<p class=\"try\">ryzen 7 9700x, abba median, exact checksums. <span>switch tabs</span></p>")
    bench_ssr.raw("<div class=\"tabs\"><button class=\"tab active\" type=\"button\" data-tab=\"0\" data-on-click=\"set_tab\" data-arg=\"0\">speed</button><button class=\"tab\" type=\"button\" data-tab=\"1\" data-on-click=\"set_tab\" data-arg=\"1\">memory</button><button class=\"tab\" type=\"button\" data-tab=\"2\" data-on-click=\"set_tab\" data-arg=\"2\">core</button></div>")
    bench_ssr.raw("<canvas class=\"cv-bare\" width=\"700\" height=\"368\" style=\"aspect-ratio:700/368\" aria-label=\"Grace vs Blood benchmark bars\"></canvas>")
    bench_ssr.raw("<p class=\"band-foot\">native --release · wait4() peak rss · <a href=\"./bench-stdlib.png\">1600×2000 poster</a></p>")
    h.island("bench-explorer", "./islands/bench_explorer.wasm", "load", "0", bench_ssr.finish())
    h.close("div")
    h.close("section")

    // ── BAND 2: proved. (DBM Static Bounds & Div0 Airlock) ─────────────────
    h.open_id("section", "proved", "band")
    h.open("div", "wrap band-grid")
    h.open("div", "rail")
    h.elem("h2", "", "proved.")
    h.raw("<p>a built-in difference-bound matrix solver discharges slice bounds and division-by-zero in under 0.05 ms.</p>")
    h.raw("<p>when proved, llvm elides the check. when violated, compilation stops.</p>")
    h.close("div")

    var dbm_ssr = Html.with_capacity(2048)
    dbm_ssr.raw("<p class=\"try\"><code>buf[i] / d</code> verified at compile time. <span>step the corridor or drag i</span></p>")
    dbm_ssr.raw("<div class=\"air-steps\"><button class=\"air-step active\" type=\"button\" data-step=\"0\" data-on-click=\"preset\" data-arg=\"0\">safe</button><button class=\"air-step\" type=\"button\" data-step=\"1\" data-on-click=\"preset\" data-arg=\"1\">edge</button><button class=\"air-step\" type=\"button\" data-step=\"2\" data-on-click=\"preset\" data-arg=\"2\">off-by-one</button><button class=\"air-step\" type=\"button\" data-step=\"3\" data-on-click=\"preset\" data-arg=\"3\">div zero</button><button class=\"air-step\" type=\"button\" data-step=\"4\" data-on-click=\"preset\" data-arg=\"4\">negative</button></div>")
    dbm_ssr.raw("<div class=\"sliders-row\"><label class=\"slider-item\">i <strong id=\"dbm-i-val\">5</strong><input type=\"range\" min=\"-2\" max=\"15\" value=\"5\" data-on-input=\"set_i\"></label><label class=\"slider-item\">n <strong id=\"dbm-n-val\">11</strong><input type=\"range\" min=\"1\" max=\"14\" value=\"11\" data-on-input=\"set_n\"></label><label class=\"slider-item\">d <strong id=\"dbm-d-val\">4</strong><input type=\"range\" min=\"-2\" max=\"8\" value=\"4\" data-on-input=\"set_d\"></label></div>")
    dbm_ssr.raw("<canvas class=\"cv-bare\" width=\"700\" height=\"166\" style=\"aspect-ratio:700/166\" aria-label=\"DBM slice bounds proof visualizer\"></canvas>")
    dbm_ssr.raw("<p class=\"caption-line\" id=\"dbm-caption\">proved statically: 0 &lt;= i &lt; n and d != 0. llvm emits unchecked getelementptr inbounds.</p>")
    h.island("dbm-lab", "./islands/dbm_lab.wasm", "load", "", dbm_ssr.finish())
    h.close("div")
    h.close("section")

    // ── BAND 3: zero trace. (Scoped Arenas & NLL Drops) ────────────────────
    h.open_id("section", "arenas", "band")
    h.open("div", "wrap band-grid")
    h.open("div", "rail")
    h.elem("h2", "", "zero trace.")
    h.raw("<p>scoped arenas allocate with a 3-instruction pointer bump and vanish in O(1) at scope exit.</p>")
    h.raw("<p>provenance stops references from escaping. non-lexical drops free dead buffers right after their last use.</p>")
    h.close("div")

    var sim_ssr = Html.with_capacity(2048)
    sim_ssr.raw("<p class=\"try\">10.6M binary tree nodes, 4.0× faster than per-node heap. <span>exit the scope</span></p>")
    sim_ssr.raw("<div class=\"tabs\"><button class=\"tab\" type=\"button\" data-on-click=\"step_alloc\" data-arg=\"1\">+ allocate</button><button class=\"tab\" type=\"button\" data-on-click=\"reset_scope\" data-arg=\"1\">exit scope</button><button class=\"tab\" id=\"sim-auto-btn\" type=\"button\" data-on-click=\"toggle_auto\" data-arg=\"1\">pause</button></div>")
    sim_ssr.raw("<canvas class=\"cv-bare\" width=\"700\" height=\"186\" style=\"aspect-ratio:700/186\" aria-label=\"Scoped arena vs scattered heap\"></canvas>")
    h.island("arena-sim", "./islands/arena_sim.wasm", "load", "", sim_ssr.finish())
    h.close("div")
    h.close("section")

    // ── BAND 4: contained. (Typed Algebraic Effects) ───────────────────────
    h.open_id("section", "effects", "band")
    h.open("div", "wrap band-grid")
    h.open("div", "rail")
    h.elem("h2", "", "contained.")
    h.raw("<p>every filesystem, clock, and network call lives in the function's <code>with</code> row.</p>")
    h.raw("<p>pure libraries carry zero ambient authority. swap real clocks for <code>task.deterministic(42)</code> to replay races natively.</p>")
    h.close("div")

    var ef_ssr = Html.with_capacity(2048)
    ef_ssr.raw("<p class=\"try\">static capability checking across module boundaries. <span>toggle capabilities</span></p>")
    ef_ssr.raw("<div class=\"cap-toggles\"><button class=\"cap-btn active\" type=\"button\" data-cap=\"0\" data-on-click=\"toggle_cap\" data-arg=\"0\">fs.Read</button><button class=\"cap-btn\" type=\"button\" data-cap=\"1\" data-on-click=\"toggle_cap\" data-arg=\"1\">fs.Write</button><button class=\"cap-btn active\" type=\"button\" data-cap=\"2\" data-on-click=\"toggle_cap\" data-arg=\"2\">net.Listen</button><button class=\"cap-btn\" type=\"button\" data-cap=\"3\" data-on-click=\"toggle_cap\" data-arg=\"3\">time.Clock</button></div>")
    ef_ssr.raw("<canvas class=\"cv-bare\" width=\"700\" height=\"172\" style=\"aspect-ratio:700/172\" aria-label=\"Capability firewall graph\"></canvas>")
    h.island("effect-firewall", "./islands/effect_firewall.wasm", "load", "", ef_ssr.finish())
    h.close("div")
    h.close("section")

    // ── BAND 5: code. (Clean Frameless Snippets + Pure-Grace Web Story) ────
    h.open_id("section", "code", "band")
    h.open("div", "wrap band-grid")
    h.open("div", "rail")
    h.elem("h2", "", "built in grace.")
    h.raw("<p>this entire website — ssr html, syntax highlighting, markdown docs, and all 5 live wasm32 islands (12.7 KiB total) — compiles in under a second with <code>grace web build</code>.</p>")
    h.raw("<p>no node. no bundler. no <code>wasm-ld</code>.</p>")
    h.close("div")

    h.open("div", "")
    h.raw("<div class=\"tabs\"><button class=\"tab active\" type=\"button\" data-tour=\"arenas\">arenas &amp; borrows</button><button class=\"tab\" type=\"button\" data-tour=\"race\">deterministic race</button><button class=\"tab\" type=\"button\" data-tour=\"tail\">musttail</button><button class=\"tab\" type=\"button\" data-tour=\"web\">web &amp; wasm</button></div>")

    h.raw("<div class=\"tour-pane active\" data-pane=\"arenas\">")
    h.code_grace("impl Reader {\n    // modular split borrow: only locks `pos`, keeping `src` readable\n    pub fn advance(mut self.{pos}, n: i64) {\n        self.pos += n\n    }\n}\n\npub fn run(depth: i64) -> i64 {\n    with Arena.new() {\n        check(make_tree(depth)) // 3-instr bump, O(1) reclaim\n    }\n}")
    h.raw("</div>")

    h.raw("<div class=\"tour-pane\" data-pane=\"race\">")
    h.code_grace("pub fn main() -> i64 {\n    let winner = with task.deterministic(42) {\n        task.race(\n            || { task.sleep(10.ms); 100 },\n            || { task.sleep(2.ms);  200 },\n        )\n    }\n    assert winner == 200  // compiled native: 1.5 ms for 1,000 races\n    0\n}")
    h.raw("</div>")

    h.raw("<div class=\"tour-pane\" data-pane=\"tail\">")
    h.code_grace("fn eval(pc: i64, acc: i64) -> i64 {\n    if pc <= 0 { return acc }\n    become eval(pc - 1, acc + (pc & 7))  // llvm musttail call fastcc\n}\n\npub fn main() -> i64 {\n    println(eval(5_000_000, 0))  // constant 1.8 MiB stack\n    0\n}")
    h.raw("</div>")

    h.raw("<div class=\"tour-pane\" data-pane=\"web\">")
    h.code_grace("use std.web\nuse std.fs\n\npub fn main() -> i64 with fs.Write {\n    var h = Html.new()\n    h.elem(\"h1\", \"word\", \"GRACE\")\n    h.island(\"bench\", \"./islands/bench.wasm\", \"load\", \"\", \"<canvas></canvas>\")\n    fs_write_text(\"site/dist/index.html\", web_document(\"Grace\", \"\", css, h.finish(), js))\n    0\n}")
    h.raw("</div>")
    h.close("div")
    h.close("div")
    h.close("section")

    h.raw(footer_html())
    h.finish()
}

fn build_doc_page(title: str, desc: str, md_path: str, css: str) -> str with fs.Read {
    let md = fs_read_text(md_path)
    var h = Html.with_capacity(65536)
    h.raw(corner_bar_html(true))
    h.open("main", "wrap doc-body")
    h.raw(web_markdown_to_html(md))
    h.close("main")
    h.raw(footer_html())
    web_document(title, desc, css, h.finish(), ui_script_html())
}

fn build_404_page(css: str) -> str {
    var h = Html.with_capacity(1024)
    h.raw(corner_bar_html(true))
    h.open("main", "wrap")
    h.raw("<div style=\"padding:120px 0 140px\"><h1 style=\"font-family:var(--sans);font-size:64px;font-weight:900;letter-spacing:-0.05em;margin-bottom:14px\">404.</h1><p style=\"color:var(--ink-2);margin-bottom:24px\">nothing here. 0 kb js, 0 kb wasm.</p><a class=\"stamp\" href=\"./index.html\">return to grace</a></div>")
    h.close("main")
    h.raw(footer_html())
    web_document("404 · grace", "Not found.", css, h.finish(), "")
}

pub fn main() -> i64 with fs.Read + fs.Write {
    let _ = fs_mkdir_all("site/dist")
    let css = fs_read_text("site/styles.css")

    assert fs_write_text(
        "site/dist/index.html",
        web_document(
            "grace — a faster language that proves its own code",
            "Grace (inspired by Grace Ashcroft): zero-GC systems language with DBM proofs, scoped arenas, typed effects, 21 stdlib modules, and pure-Rust Wasm32 web publishing.",
            css,
            build_home_body(),
            ui_script_html()
        )
    )
    assert fs_write_text("site/dist/stdlib.html", build_doc_page("stdlib · grace", "Grace 21-module standard library and benchmarks.", "STDLIB.md", css))
    assert fs_write_text("site/dist/spec.html", build_doc_page("spec · grace", "Grace language design and grammar.", "DESIGN.md", css))
    assert fs_write_text("site/dist/404.html", build_404_page(css))
    assert fs_write_text("site/dist/grace-islands.js", web_islands_runtime_js())
    let _ = fs_copy_file("bench/grace_vs_blood_stdlib.png", "site/dist/bench-stdlib.png")

    let llms = "# Grace v0.1.0 (inspired by Grace Ashcroft)\n\na faster language that proves its own code.\nmemory-safe with scoped arenas and typed effects. no garbage collector. native llvm and wasm32.\n\n- repository: https://github.com/egoist/grace\n- install: `mise use -g github:egoist/grace`\n- 8/8 stdlib speed and peak rss wins vs blood 0.0.25\n- 21 embedded std modules (vm + llvm parity)\n- built-in `grace web build` / `grace web dev` (zero node, zero wasm-ld)\n"
    assert fs_write_text("site/dist/llms.txt", llms)
    assert fs_write_text("site/dist/sitemap.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\"><url><loc>https://grace.egoist.dev/</loc></url><url><loc>https://grace.egoist.dev/stdlib.html</loc></url><url><loc>https://grace.egoist.dev/spec.html</loc></url></urlset>\n")

    println("built minimalist grace site -> site/dist")
    0
}
