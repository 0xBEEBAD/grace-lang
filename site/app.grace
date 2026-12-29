// site/app.grace — Official Grace Language Website (Monumental Swiss Minimalist · std.ui)
//
// Built 100% in pure Grace using `std.ui` (`ui { ... }` DSL, order-independent `Style` & `Color`,
// reactive `Signal` & `StrSignal`, 2D HiDPI `Canvas`, and embedded `WebView`).
//
// Runs identically from ONE codebase on:
//   - Web browser (`--target web`):   grace run site/app.grace --target web --port 3000
//   - Static site bundle:             grace web build site -o site/dist
//   - Linux Desktop (GDK 4 / GTK 4):  grace run site/app.grace
//   - macOS Desktop (AppKit):         grace run site/app.grace

use std.str
use std.sys
use std.web
use std.web.{UiNode}
use std.ui
use std.ui.{App, Window, Signal, StrSignal, Color, Style, UiCanvas, UiEvent}

// ── Monumental Swiss Minimalist Palette ────────────────────────────────────

fn c_bg()         -> Color { Color.hex(0x050505) }
fn c_surface()    -> Color { Color.hex(0x0d0d0d) }
fn c_pane_bg()    -> Color { Color.hex(0x070707) }
fn c_pane_out()   -> Color { Color.hex(0x0c0c0c) }
fn c_tbl_head()   -> Color { Color.hex(0x090909) }
fn c_tbl_tot()    -> Color { Color.hex(0x101010) }
fn c_seg_bg()     -> Color { Color.hex(0x0a0a0a) }
fn c_subtle()     -> Color { Color.hex(0x141414) }
fn c_track()      -> Color { Color.hex(0x171717) }
fn c_ink()        -> Color { Color.hex(0xf5f3ee) }
fn c_ink2()       -> Color { Color.hex(0xd4d1c9) }
fn c_ink3()       -> Color { Color.hex(0x8c8982) }
fn c_metric_lbl() -> Color { Color.hex(0xa8a59e) }
fn c_line()       -> Color { Color.hex(0x222222) }
fn c_line2()      -> Color { Color.hex(0x3a3a3a) }
fn c_accent()     -> Color { Color.hex(0xff3b1f) }
fn c_ok()         -> Color { Color.hex(0x00e599) }
fn c_muted_bar()  -> Color { Color.hex(0x6e6c66) }

// Syntax Highlighting Palette (exact match to original .tok-* classes)
fn c_tok_kw()  -> Color { Color.hex(0xff3b1f) }
fn c_tok_ty()  -> Color { Color.hex(0x00e599) }
fn c_tok_fn()  -> Color { Color.hex(0xffffff) }
fn c_tok_str() -> Color { Color.hex(0xe2d9a8) }
fn c_tok_num() -> Color { Color.hex(0x9ec4ff) }
fn c_tok_cm()  -> Color { Color.hex(0x74716b) }

// ── Responsive Scale Helpers (CSS clamp() equivalents) ─────────────────────

fn clampf(lo: f64, val: f64, hi: f64) -> f64 {
    if val < lo { return lo }
    if val > hi { return hi }
    val
}

fn calc_wrap_px(vw: f64) -> f64 { clampf(20.0, vw * 0.04, 56.0) }
fn calc_hero_word(vw: f64) -> f64 { clampf(76.0, vw * 0.205, 304.0) }
fn calc_hero_stmt(vw: f64) -> f64 { clampf(30.4, vw * 0.038, 55.2) }
fn calc_band_title(vw: f64) -> f64 { clampf(49.6, vw * 0.076, 115.2) }
fn calc_band_lead(vw: f64) -> f64 { clampf(20.8, vw * 0.0205, 27.5) }
fn calc_metric_val(vw: f64) -> f64 { clampf(38.4, vw * 0.039, 62.4) }
fn calc_band_py(vw: f64) -> f64 { clampf(76.0, vw * 0.088, 136.0) }
fn calc_cta_title(vw: f64) -> f64 { clampf(48.0, vw * 0.082, 120.0) }
fn calc_cta_label(vw: f64) -> f64 { clampf(25.6, vw * 0.032, 44.0) }
fn calc_kf_hero(vw: f64) -> f64 { clampf(48.0, vw * 0.068, 102.4) }

// ── Embedded Documentation & Specification Content ─────────────────────────

const DOC_COUNT: i64 = 15

fn doc_slug(idx: i64) -> str {
    if idx == 0  { return "index" }
    if idx == 1  { return "tour" }
    if idx == 2  { return "comptime" }
    if idx == 3  { return "ownership" }
    if idx == 4  { return "verification" }
    if idx == 5  { return "effects" }
    if idx == 6  { return "systems" }
    if idx == 7  { return "guide-native-ui" }
    if idx == 8  { return "guide-packages" }
    if idx == 9  { return "guide-data" }
    if idx == 10 { return "guide-cli" }
    if idx == 11 { return "guide-http" }
    if idx == 12 { return "guide-web-ui" }
    if idx == 13 { return "guide-testing" }
    "guide-build"
}

fn doc_label(idx: i64) -> str {
    if idx == 0  { return "Overview & Install" }
    if idx == 1  { return "Language Tour" }
    if idx == 2  { return "Comptime & Metaprogramming" }
    if idx == 3  { return "Ownership, Borrows & Arenas" }
    if idx == 4  { return "Static Verification & DBM" }
    if idx == 5  { return "Effects & Concurrency" }
    if idx == 6  { return "Tail Calls, Traits & FFI" }
    if idx == 7  { return "Native & Web UI (std.ui)" }
    if idx == 8  { return "Packages & Dependencies" }
    if idx == 9  { return "JSON, TOML, YAML & SIMD" }
    if idx == 10 { return "Building CLI Tools" }
    if idx == 11 { return "HTTP/1.1, JSON & Clients" }
    if idx == 12 { return "HTML / UI DSL & Islands" }
    if idx == 13 { return "Testing, Tooling & Docs" }
    "Builds, Cache & Cross-Compile"
}

fn doc_kicker(idx: i64) -> str {
    if idx == 0  { return "GETTING STARTED" }
    if idx == 1  { return "LANGUAGE TOUR" }
    if idx == 2  { return "CORE · COMPTIME" }
    if idx == 3  { return "CORE · MEMORY & BORROWS" }
    if idx == 4  { return "CORE · STATIC PROOFS" }
    if idx == 5  { return "CORE · EFFECTS & ASYNC" }
    if idx == 6  { return "CORE · SYSTEMS & WASM" }
    if idx == 7  { return "GUIDE · NATIVE & WEB UI" }
    if idx == 8  { return "GUIDE · PACKAGES" }
    if idx == 9  { return "GUIDE · DATA & SIMD" }
    if idx == 10 { return "GUIDE · CLI TOOLS" }
    if idx == 11 { return "GUIDE · HTTP & JSON" }
    if idx == 12 { return "GUIDE · WEB & UI DSL" }
    if idx == 13 { return "GUIDE · TOOLING & DOCS" }
    "GUIDE · BUILD & CROSS"
}

fn doc_md(idx: i64) -> str {
    if idx == 0  { return include_str("docs/index.md") }
    if idx == 1  { return include_str("docs/tour.md") }
    if idx == 2  { return include_str("docs/comptime.md") }
    if idx == 3  { return include_str("docs/ownership.md") }
    if idx == 4  { return include_str("docs/verification.md") }
    if idx == 5  { return include_str("docs/effects.md") }
    if idx == 6  { return include_str("docs/systems.md") }
    if idx == 7  { return include_str("docs/guide-native-ui.md") }
    if idx == 8  { return include_str("docs/guide-packages.md") }
    if idx == 9  { return include_str("docs/guide-data.md") }
    if idx == 10 { return include_str("docs/guide-cli.md") }
    if idx == 11 { return include_str("docs/guide-http.md") }
    if idx == 12 { return include_str("docs/guide-web-ui.md") }
    if idx == 13 { return include_str("docs/guide-testing.md") }
    include_str("docs/guide-build.md")
}

fn find_doc_index(slug: str) -> i64 {
    var i: i64 = 0
    while i < DOC_COUNT {
        if str.eq(doc_slug(i), slug) { return i }
        i += 1
    }
    -1
}

fn spec_md(tab: i64) -> str {
    if tab == 0 { return include_str("DESIGN.md") }
    if tab == 1 { return include_str("GRACE.md") }
    include_str("STDLIB.md")
}

// ── Editorial Markdown HTML (Exact Swiss Docs Style + TOC Rail + Pager) ────

fn build_toc_rail_html(md: str) -> str {
    let lines = str.lines(md)
    var headings = StrVec.with_capacity(24)
    var in_fence = false
    var i: i64 = 0
    while i < lines.len() {
        let tr = str.trim(lines.get(i))
        if str.starts_with(tr, "```") {
            in_fence = !in_fence
        } else if !in_fence && str.starts_with(tr, "## ") {
            let h = str.trim(str.slice(tr, 3, tr.len()))
            if h.len() > 0 { headings.push(h) }
        }
        i += 1
    }
    if headings.len() < 2 { return "" }
    var sb = StringBuilder.with_capacity(1024)
    sb.push_str("<aside class=\"toc-rail\" aria-label=\"On this page\"><div class=\"toc-label\">ON THIS PAGE</div><ul class=\"toc-list\">")
    var j: i64 = 0
    while j < headings.len() {
        let h = headings.get(j)
        let slug = web.slugify(h)
        let clean = str.replace_all(h, "`", "")
        sb.push_str("<li><a href=\"#")
        sb.push_str(slug)
        sb.push_str("\">")
        sb.push_str(clean)
        sb.push_str("</a></li>")
        j += 1
    }
    sb.push_str("</ul></aside>")
    sb.finish()
}

fn wrap_editorial_html(
    kicker_prefix: str,
    kicker: str,
    md: str,
    prev_slug: str,
    prev_label: str,
    next_slug: str,
    next_label: str
) -> str {
    let body_html = web.markdown_to_html(md)
    let toc_html = build_toc_rail_html(md)
    let has_toc = toc_html.len() > 0

    let css = ":root{color-scheme:dark;--bg:#050505;--surface:#0d0d0d;--ink:#f5f3ee;--ink2:#d4d1c9;--ink3:#8c8982;--line:#222;--line2:#3a3a3a;--accent:#ff3b1f;--ok:#00e599;--sans:'Inter','Helvetica Neue','Neue Haas Grotesk',-apple-system,BlinkMacSystemFont,sans-serif;--mono:'JetBrains Mono',ui-monospace,SFMono-Regular,Menlo,monospace}*,*::before,*::after{box-sizing:border-box;margin:0;padding:0}::-webkit-scrollbar{width:8px;height:8px}::-webkit-scrollbar-track{background:#050505}::-webkit-scrollbar-thumb{background:#2b2b2b;border-radius:9999px}::-webkit-scrollbar-thumb:hover{background:#444}::selection{background:#ff3b1f;color:#050505}html{scroll-behavior:smooth;background:#050505;color:#f5f3ee;font-size:16px}body{background:#050505;color:#d4d1c9;font-family:var(--sans);font-size:17.5px;line-height:1.65;-webkit-font-smoothing:antialiased;-moz-osx-font-smoothing:grayscale}.shell{display:grid;grid-template-columns:minmax(0,1fr) 210px;gap:48px;align-items:start;padding:0 0 0 48px}.shell.no-toc{grid-template-columns:minmax(0,1fr);max-width:960px;margin:0 auto;padding:0 36px}article{max-width:820px;min-width:0;padding:44px 0 96px}.kicker{font-family:var(--mono);font-size:12.5px;font-weight:700;letter-spacing:.1em;text-transform:uppercase;color:var(--ink3);margin:0 0 16px}.kicker span{color:var(--accent);margin:0 8px}h1{font-family:var(--sans);font-size:clamp(2rem,3.6vw,3.5rem);font-weight:900;letter-spacing:-.045em;line-height:1.04;margin:0 0 28px;color:var(--ink);text-wrap:balance;overflow-wrap:break-word}h2{font-family:var(--sans);font-size:clamp(1.45rem,2.3vw,2.05rem);font-weight:800;letter-spacing:-.035em;line-height:1.15;margin:64px 0 18px;padding-top:32px;border-top:1px solid var(--line);color:var(--ink);overflow-wrap:break-word}h3{font-family:var(--sans);font-size:clamp(1.2rem,1.9vw,1.5rem);font-weight:700;letter-spacing:-.025em;margin:36px 0 12px;color:var(--ink)}h4{font-size:17px;font-weight:700;margin:24px 0 10px;color:var(--ink)}p{color:var(--ink2);margin:14px 0;font-size:17.5px;line-height:1.65}strong{color:var(--ink);font-weight:700}ul,ol{margin:14px 0 22px 24px;color:var(--ink2);font-size:17px;line-height:1.65}li{margin:8px 0}blockquote{border-left:3px solid var(--accent);padding:6px 22px;margin:24px 0;color:var(--ink2)}code{font-family:var(--mono);font-size:.88em;color:var(--ink);background:#141414;padding:2px 6px}h1 code,h2 code,h3 code{background:none;padding:0;color:var(--accent);font-size:.9em}pre{position:relative;background:var(--surface);border-left:3px solid var(--accent);padding:20px 24px;margin:22px 0;overflow-x:auto;font-family:var(--mono);font-size:14.5px;line-height:1.72;color:var(--ink)}pre code{background:none;padding:0;font-size:inherit;color:inherit}.tok-kw{color:#ff3b1f;font-weight:700}.tok-ty{color:#00e599;font-weight:600}.tok-fn{color:#ffffff;font-weight:600}.tok-str{color:#e2d9a8}.tok-num{color:#9ec4ff}.tok-cm{color:#74716b;font-style:italic}.tok-at{color:#d6a8ff}.copy-btn{position:absolute;top:10px;right:10px;padding:4px 10px;border:1px solid var(--line2);background:var(--bg);color:var(--ink3);font-family:var(--mono);font-size:11px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;cursor:pointer;opacity:0;transition:opacity .14s,color .14s,border-color .14s}pre:hover .copy-btn,.copy-btn:focus,.copy-btn.ok{opacity:1}.copy-btn:hover{color:var(--ink);border-color:var(--ink)}.copy-btn.ok{color:var(--ok);border-color:var(--ok)}a{color:var(--ink);text-decoration:none;border-bottom:1.5px solid var(--accent);transition:color .14s}a:hover{color:var(--accent)}hr{border:0;border-top:1px solid var(--line);margin:44px 0}.gr-table-wrap{overflow-x:auto;margin:24px 0}table{width:100%;border-collapse:collapse;font-size:15px;margin:24px 0}th,td{text-align:left;padding:13px 16px 13px 0;border-bottom:1px solid var(--line);vertical-align:top}th{font-family:var(--mono);font-size:12.5px;text-transform:uppercase;letter-spacing:.08em;color:var(--ink3);font-weight:700}.toc-rail{position:sticky;top:24px;padding:44px 0 64px 20px;border-left:1px solid var(--line);max-height:calc(100vh - 32px);overflow-y:auto;scrollbar-width:thin}.toc-label{font-family:var(--mono);font-size:11px;font-weight:700;letter-spacing:.1em;text-transform:uppercase;color:var(--ink3);margin-bottom:12px}.toc-list{list-style:none;margin:0;padding:0}.toc-list li{margin:2px 0}.toc-list a{display:block;padding:5px 0;font-size:13.5px;line-height:1.4;color:var(--ink3);border-bottom:0}.toc-list a:hover{color:var(--ink)}.docs-pager{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:20px;margin-top:64px;padding-top:32px;border-top:1px solid var(--line)}.docs-pager a{display:flex;flex-direction:column;gap:6px;padding:18px 20px;border:1px solid var(--line);background:var(--surface);border-bottom:1px solid var(--line);transition:border-color .15s}.docs-pager a:hover{border-color:var(--accent)}.docs-pager a.next{text-align:right;grid-column:2}.pg-dir{font-family:var(--mono);font-size:11.5px;font-weight:700;letter-spacing:.1em;text-transform:uppercase;color:var(--ink3)}.pg-title{font-size:16px;font-weight:700;color:var(--ink);letter-spacing:-.02em}.docs-pager a:hover .pg-title{color:var(--accent)}@media(max-width:960px){.shell{grid-template-columns:minmax(0,1fr);padding:0 24px}.toc-rail{display:none}.docs-pager{grid-template-columns:1fr}.docs-pager a.next{grid-column:1;text-align:left}}"

    let js = "document.querySelectorAll('pre').forEach(p=>{const c=p.querySelector('code');if(!c)return;const b=document.createElement('button');b.type='button';b.className='copy-btn';b.textContent='copy';b.onclick=()=>{const t=c.textContent||'';if(window.grace)window.grace.postMessage('copy:'+t);if(navigator.clipboard)navigator.clipboard.writeText(t).catch(()=>{});b.textContent='copied';b.classList.add('ok');setTimeout(()=>{b.textContent='copy';b.classList.remove('ok');},1100);};p.appendChild(b);});document.addEventListener('click',e=>{const a=e.target&&e.target.closest?e.target.closest('a'):null;if(!a)return;const h=a.getAttribute('href')||'';if(!h||h.startsWith('#'))return;if(h.startsWith('http://')||h.startsWith('https://')){e.preventDefault();if(window.grace)window.grace.postMessage('open:'+h);return;}e.preventDefault();if(window.grace)window.grace.postMessage('nav:'+h);});"

    var sb = StringBuilder.with_capacity(body_html.len() + 5200)
    sb.push_str("<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\">")
    sb.push_str("<link rel=\"preconnect\" href=\"https://fonts.googleapis.com\"><link rel=\"preconnect\" href=\"https://fonts.gstatic.com\" crossorigin>")
    sb.push_str("<link rel=\"stylesheet\" href=\"https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800;900&family=JetBrains+Mono:wght@400;500;600;700&display=swap\">")
    sb.push_str("<style>")
    sb.push_str(css)
    sb.push_str("</style></head><body><div class=\"shell")
    if !has_toc { sb.push_str(" no-toc") }
    sb.push_str("\"><article><div class=\"kicker\">")
    sb.push_str(kicker_prefix)
    sb.push_str("<span>/</span>")
    sb.push_str(kicker)
    sb.push_str("</div>")
    sb.push_str(body_html)
    if prev_slug.len() > 0 || next_slug.len() > 0 {
        sb.push_str("<nav class=\"docs-pager\" aria-label=\"Page navigation\">")
        if prev_slug.len() > 0 {
            sb.push_str("<a class=\"prev\" href=\"./")
            sb.push_str(prev_slug)
            sb.push_str(".html\"><span class=\"pg-dir\">← Previous</span><span class=\"pg-title\">")
            sb.push_str(prev_label)
            sb.push_str("</span></a>")
        }
        if next_slug.len() > 0 {
            sb.push_str("<a class=\"next\" href=\"./")
            sb.push_str(next_slug)
            sb.push_str(".html\"><span class=\"pg-dir\">Next →</span><span class=\"pg-title\">")
            sb.push_str(next_label)
            sb.push_str("</span></a>")
        }
        sb.push_str("</nav>")
    }
    sb.push_str("</article>")
    if has_toc { sb.push_str(toc_html) }
    sb.push_str("</div><script>")
    sb.push_str(js)
    sb.push_str("</script></body></html>")
    sb.finish()
}

// ── Pure-Grace Syntax Highlighter for `std.ui` Code Blocks ─────────────────

fn ch_is_alpha(b: i64) -> bool {
    (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95
}

fn ch_is_digit(b: i64) -> bool {
    b >= 48 && b <= 57
}

fn ch_is_ident(b: i64) -> bool {
    ch_is_alpha(b) || ch_is_digit(b)
}

fn is_grace_kw(s: str) -> bool {
    str.eq(s, "fn") || str.eq(s, "pub") || str.eq(s, "let") || str.eq(s, "var") ||
    str.eq(s, "mut") || str.eq(s, "if") || str.eq(s, "else") || str.eq(s, "while") ||
    str.eq(s, "for") || str.eq(s, "in") || str.eq(s, "return") || str.eq(s, "become") ||
    str.eq(s, "with") || str.eq(s, "struct") || str.eq(s, "impl") || str.eq(s, "use") ||
    str.eq(s, "const") || str.eq(s, "comptime") || str.eq(s, "assert") ||
    str.eq(s, "requires") || str.eq(s, "ensures") || str.eq(s, "true") ||
    str.eq(s, "false") || str.eq(s, "self") || str.eq(s, "ui") || str.eq(s, "html")
}

fn is_grace_ty(s: str) -> bool {
    if str.len(s) == 0 { return false }
    let b0 = str.byte_at(s, 0)
    if b0 >= 65 && b0 <= 90 { return true }
    str.eq(s, "i8") || str.eq(s, "i16") || str.eq(s, "i32") || str.eq(s, "i64") ||
    str.eq(s, "u8") || str.eq(s, "u16") || str.eq(s, "u32") || str.eq(s, "u64") ||
    str.eq(s, "f32") || str.eq(s, "f64") || str.eq(s, "bool") || str.eq(s, "str")
}

fn highlight_code_line(ln: str, fs: f64, lh: f64) -> UiNode {
    var toks = StrVec.with_capacity(24)
    var kinds: Vec[i64] = Vec.with_capacity(24)
    let n = ln.len()
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(ln, i)
        // Line comment
        if b == 47 && i + 1 < n && str.byte_at(ln, i + 1) == 47 {
            toks.push(str.slice(ln, i, n))
            kinds.push(6)
            i = n
        } else if (b == 114 && i + 2 < n && str.byte_at(ln, i + 1) == 101 && str.byte_at(ln, i + 2) == 34) {
            // re"..."
            let st = i
            i += 3
            while i < n && str.byte_at(ln, i) != 34 {
                if str.byte_at(ln, i) == 92 && i + 1 < n { i += 2 } else { i += 1 }
            }
            if i < n { i += 1 }
            toks.push(str.slice(ln, st, i))
            kinds.push(4)
        } else if (b == 115 && i + 3 < n && str.byte_at(ln, i + 1) == 113 && str.byte_at(ln, i + 2) == 108 && str.byte_at(ln, i + 3) == 34) {
            // sql"..."
            let st = i
            i += 4
            while i < n && str.byte_at(ln, i) != 34 {
                if str.byte_at(ln, i) == 92 && i + 1 < n { i += 2 } else { i += 1 }
            }
            if i < n { i += 1 }
            toks.push(str.slice(ln, st, i))
            kinds.push(4)
        } else if b == 34 {
            // String literal
            let st = i
            i += 1
            while i < n && str.byte_at(ln, i) != 34 {
                if str.byte_at(ln, i) == 92 && i + 1 < n { i += 2 } else { i += 1 }
            }
            if i < n { i += 1 }
            toks.push(str.slice(ln, st, i))
            kinds.push(4)
        } else if ch_is_digit(b) {
            let st = i
            i += 1
            while i < n && (ch_is_ident(str.byte_at(ln, i)) || (str.byte_at(ln, i) == 46 && i + 1 < n && ch_is_digit(str.byte_at(ln, i + 1)))) {
                i += 1
            }
            toks.push(str.slice(ln, st, i))
            kinds.push(5)
        } else if ch_is_alpha(b) {
            let st = i
            i += 1
            while i < n && ch_is_ident(str.byte_at(ln, i)) { i += 1 }
            let word = str.slice(ln, st, i)
            var k: i64 = 0
            if is_grace_kw(word) { k = 1 }
            else if is_grace_ty(word) { k = 2 }
            else if i < n && str.byte_at(ln, i) == 40 { k = 3 }
            toks.push(word)
            kinds.push(k)
        } else {
            let st = i
            i += 1
            while i < n {
                let nb = str.byte_at(ln, i)
                if ch_is_alpha(nb) || ch_is_digit(nb) || nb == 34 || (nb == 47 && i + 1 < n && str.byte_at(ln, i + 1) == 47) {
                    break
                }
                i += 1
            }
            toks.push(str.slice(ln, st, i))
            kinds.push(0)
        }
    }

    let tn = toks.len()
    let base = Style.new().mono().font_size(fs).line_height(lh).shrink(0)
    ui {
        HStack(gap: 0, style: Style.new().w_full().items("center")) {
            for ti in 0..tn {
                let k = kinds[ti]
                let st = if k == 1 {
                    base.bold().color(c_tok_kw())
                } else if k == 2 {
                    base.semibold().color(c_tok_ty())
                } else if k == 3 {
                    base.semibold().color(c_tok_fn())
                } else if k == 4 {
                    base.color(c_tok_str())
                } else if k == 5 {
                    base.color(c_tok_num())
                } else if k == 6 {
                    base.color(c_tok_cm())
                } else {
                    base.color(c_ink())
                }
                Text(style: st) { { toks.get(ti) } }
            }
        }
    }
}

fn grace_code_block(code: str, fs: f64, lh: f64, box_st: Style) -> UiNode {
    let lines = str.lines(code)
    let n = lines.len()
    ui {
        VStack(gap: 0, style: box_st) {
            for li in 0..n {
                let ln = lines.get(li)
                if ln.len() == 0 {
                    Box(style: Style.new().h(fs * lh)) {}
                } else {
                    @highlight_code_line(ln, fs, lh)
                }
            }
        }
    }
}

// ── Reusable Monumental Swiss Minimalist Components ────────────────────────

fn nav_item(id: str, label: str, active: bool, on_press: fn()) -> UiNode {
    let base = Style.new().px(0).py(6).radius(0).font_size(15).semibold().letter_spacing(-0.01).cursor_pointer()
    let st = if active {
        base.color(c_ink()).border_b(2, c_accent())
    } else {
        base.color(c_ink2()).border_b(2, Color.transparent())
            .hover(Style.new().color(c_ink()).border_b(2, c_accent()))
    }
    ui {
        Button(id: id, style: st, on_click: on_press) { { label } }
    }
}

fn underline_tab(id: str, label: str, active: bool, fs: f64, on_press: fn()) -> UiNode {
    let base = Style.new().px(0).pb(8).pt(0).radius(0).mono().font_size(fs).bold().letter_spacing(0.08).cursor_pointer()
    let st = if active {
        base.color(c_ink()).border_b(2, c_accent())
    } else {
        base.color(c_ink3()).border_b(2, Color.transparent())
            .hover(Style.new().color(c_ink()))
    }
    ui {
        Button(id: id, style: st, on_click: on_press) { { label } }
    }
}

fn step_btn(id: str, label: str, active: bool, on_press: fn()) -> UiNode {
    let base = Style.new().px(16).py(9).radius(0).mono().font_size(13).bold().letter_spacing(0.06).cursor_pointer()
    let st = if active {
        base.bg(c_ink()).color(c_bg()).border(1, c_ink())
    } else {
        base.bg(Color.transparent()).color(c_ink3()).border(1, c_line2())
            .hover(Style.new().color(c_ink()).border_color(c_ink()))
    }
    ui {
        Button(id: id, style: st, on_click: on_press) { { label } }
    }
}

fn cap_btn(id: str, label: str, active: bool, on_press: fn()) -> UiNode {
    let base = Style.new().px(18).py(10).radius(0).cursor_pointer()
    let st = if active {
        base.bg(c_ok().alpha(0.06)).border(1, c_ok())
    } else {
        base.bg(Color.transparent()).border(1, c_line2())
            .hover(Style.new().border_color(c_ink()))
    }
    let dot_col = if active { c_ok() } else { c_accent() }
    let txt_col = if active { c_ink() } else { c_ink3() }
    ui {
        Button(id: id, style: st, on_click: on_press) {
            HStack(gap: 10, style: Style.new().items("center")) {
                Box(style: Style.new().size(9, 9).bg(dot_col).shrink(0)) {}
                Text(style: Style.new().mono().font_size(14).semibold().color(txt_col)) { { label } }
            }
        }
    }
}

fn action_btn(id: str, label: str, primary: bool, on_press: fn()) -> UiNode {
    let base = Style.new().px(18).py(10).radius(0).mono().font_size(13).bold().letter_spacing(0.07).cursor_pointer()
    let st = if primary {
        base.bg(c_ink()).color(c_bg()).border(1, c_ink())
            .hover(Style.new().bg(c_accent()).border_color(c_accent()).color(c_bg()))
    } else {
        base.bg(Color.transparent()).color(c_ink()).border(1, c_line2())
            .hover(Style.new().bg(c_ink()).color(c_bg()).border_color(c_ink()))
    }
    ui {
        Button(id: id, style: st, on_click: on_press) { { label } }
    }
}

fn foot_link(label: str, on_press: fn()) -> UiNode {
    let st = Style.new()
        .px(0).pb(2).pt(0).radius(0)
        .mono().font_size(13).color(c_ink())
        .border_b(1, c_accent())
        .cursor_pointer()
        .hover(Style.new().color(c_accent()))
    ui {
        Button(style: st, on_click: on_press) { { label } }
    }
}

fn metric_cell(val: str, desc: str, val_fs: f64, border_l: bool, border_t: bool) -> UiNode {
    var st = Style.new().py(34).pr(28)
    if border_l { st = st.pl(28).border_l(1, c_line()) } else { st = st.pl(0) }
    if border_t { st = st.border_t(1, c_line()) }
    ui {
        VStack(gap: 14, style: st) {
            Text(style: Style.new().font_size(val_fs).black().line_height(0.94).letter_spacing(-0.05).color(c_ink())) { { val } }
            Text(style: Style.new().font_size(15.5).line_height(1.45).color(c_metric_lbl())) { { desc } }
        }
    }
}

fn band_head(
    vw: f64,
    num: str,
    kicker: str,
    title: str,
    lead: str,
    sub: str,
    compact_title: bool
) -> UiNode {
    let narrow = vw < 960.0
    let tfs = if compact_title { clampf(44.8, vw * 0.062, 92.8) } else { calc_band_title(vw) }
    let lfs = calc_band_lead(vw)
    let py = calc_band_py(vw)
    let title_st = Style.new().font_size(tfs).black().line_height(0.88).letter_spacing(-0.058).color(c_ink())
    let dot_st   = Style.new().font_size(tfs).black().line_height(0.88).letter_spacing(-0.058).ml(-tfs * 0.055).color(c_accent())
    let lead_st  = Style.new().font_size(lfs).semibold().line_height(1.35).letter_spacing(-0.025).color(c_ink2())
    let sub_st   = Style.new().mono().font_size(14).line_height(1.65).letter_spacing(0.01).color(c_ink3())

    ui {
        VStack(gap: 0, style: Style.new().w_full().pt(py)) {
            HStack(gap: 8, style: Style.new().items("center").mb(24)) {
                Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { { num } }
                Text(style: Style.new().mono().font_size(13).semibold().color(c_accent())) { "/" }
                Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { { kicker } }
            }
            if narrow {
                VStack(gap: 24, style: Style.new().w_full().mb(44)) {
                    HStack(gap: 0, style: Style.new().items("end")) {
                        Text(style: title_st) { { title } }
                        Text(style: dot_st) { "." }
                    }
                    VStack(gap: 16, style: Style.new().w_full()) {
                        Text(style: lead_st) { { lead } }
                        if sub.len() > 0 {
                            Text(style: sub_st) { { sub } }
                        }
                    }
                }
            } else {
                HStack(gap: 64, style: Style.new().w_full().items("end").mb(60)) {
                    HStack(gap: 0, style: Style.new().flex(1.12).items("end").ml(-tfs * 0.04)) {
                        Text(style: title_st) { { title } }
                        Text(style: dot_st) { "." }
                    }
                    VStack(gap: 16, style: Style.new().flex(0.88)) {
                        Text(style: lead_st) { { lead } }
                        if sub.len() > 0 {
                            Text(style: sub_st) { { sub } }
                        }
                    }
                }
            }
        }
    }
}

fn bench_row(name: str, pct: f64, gain: str, g_val: str, b_val: str, kind: i64) -> UiNode {
    let bar_col = if kind == 2 { c_ok() } else if kind == 0 { c_muted_bar() } else { c_accent() }
    let gain_col = if kind == 2 { c_ok() } else if kind == 1 { c_accent() } else { c_ink3() }
    ui {
        HStack(gap: 16, style: Style.new().w_full().py(17).items("center").border_b(1, Color.hex(0x1c1c1c))) {
            Text(style: Style.new().w(164).shrink(0).mono().font_size(19).semibold().color(c_ink())) { { name } }
            HStack(gap: 0, style: Style.new().flex(1).items("center")) {
                Progress(
                    style: Style.new().flex(1).h(14).radius(0).bg(c_track()).color(bar_col),
                    value: pct,
                    max: 1000.0
                )
                Box(style: Style.new().w(2).h(22).bg(Color.hex(0x4a4a4a)).shrink(0)) {}
            }
            Text(style: Style.new().w(104).shrink(0).mono().font_size(20).bold().color(gain_col).text_align("right")) { { gain } }
            Text(style: Style.new().w(118).shrink(0).mono().font_size(17).bold().color(c_ink()).text_align("right")) { { g_val } }
            Text(style: Style.new().w(118).shrink(0).mono().font_size(17).bold().color(c_ink3()).text_align("right")) { { b_val } }
        }
    }
}

fn cta_row(
    id: str,
    idx: i64,
    label: str,
    desc: str,
    arrow: str,
    label_fs: f64,
    narrow: bool,
    hovered_idx: Signal,
    on_press: fn()
) -> UiNode {
    let is_hov = hovered_idx.get() == idx
    let st = Style.new()
        .w_full().py(30).px(0).radius(0)
        .border_b(1, if is_hov { c_accent() } else { c_line() })
        .cursor_pointer()
    let lbl_col = if is_hov { c_accent() } else { c_ink() }
    let arr_col = if is_hov { c_accent() } else { c_ink3() }
    let arr_st = Style.new().font_size(clampf(24.0, label_fs * 0.9, 40.0)).bold().color(arr_col).shrink(0)
    let arr_final = if is_hov { arr_st.translate(8, 0) } else { arr_st }

    ui {
        Button(
            id: id,
            style: st,
            on_click: on_press,
            on_hover: |h| {
                if h { hovered_idx.set(idx) }
                else if hovered_idx.peek() == idx { hovered_idx.set(-1) }
            }
        ) {
            if narrow {
                VStack(gap: 10, style: Style.new().w_full()) {
                    HStack(gap: 16, style: Style.new().w_full().items("center").justify("between")) {
                        Text(style: Style.new().font_size(label_fs).extrabold().letter_spacing(-0.04).color(lbl_col)) { { label } }
                        Text(style: arr_final) { { arrow } }
                    }
                    Text(style: Style.new().mono().font_size(13.5).line_height(1.5).color(c_ink3())) { { desc } }
                }
            } else {
                HStack(gap: 28, style: Style.new().w_full().items("center")) {
                    Text(style: Style.new().flex(1).font_size(label_fs).extrabold().line_height(1.08).letter_spacing(-0.04).color(lbl_col)) { { label } }
                    Text(style: Style.new().flex(1).mono().font_size(14).line_height(1.55).color(c_ink3())) { { desc } }
                    Text(style: arr_final) { { arrow } }
                }
            }
        }
    }
}

fn audit_card(title: str, body: str) -> UiNode {
    ui {
        VStack(gap: 10, style: Style.new().p(28).bg(c_surface()).border(1, c_line())) {
            Text(style: Style.new().font_size(20).extrabold().letter_spacing(-0.02).color(c_ink())) { { title } }
            Text(style: Style.new().font_size(15.5).line_height(1.55).color(c_ink2())) { { body } }
        }
    }
}

fn stdlib_card(name: str, cat: str, desc: str, exports: str) -> UiNode {
    ui {
        VStack(gap: 12, style: Style.new().p(24).bg(c_surface()).border(1, c_line())) {
            HStack(gap: 10, style: Style.new().w_full().justify("between").items("center")) {
                Text(style: Style.new().mono().font_size(17).bold().color(c_ink()).truncate()) { { name } }
                Text(style: Style.new().mono().font_size(11).bold().letter_spacing(0.06).color(c_accent()).px(8).py(2).border(1, c_line2()).shrink(0)) { { cat } }
            }
            Text(style: Style.new().font_size(14.5).line_height(1.55).color(c_ink2())) { { desc } }
            Text(style: Style.new().mono().font_size(12).line_height(1.5).color(c_ink3())) { { exports } }
        }
    }
}

fn native_markdown_reader(kicker: str, md: str) -> UiNode {
    let lines = str.lines(md)
    let n = lines.len()
    let cap_n = if n > 140 { 140 } else { n }
    ui {
        ScrollView#md-fallback(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 8, style: Style.new().w_full().max_w(860).px(40).py(36)) {
                HStack(gap: 8) {
                    Text(style: Style.new().mono().font_size(12.5).bold().letter_spacing(0.10).color(c_ink3())) { "DOCS" }
                    Text(style: Style.new().mono().font_size(12.5).bold().color(c_accent())) { "/" }
                    Text(style: Style.new().mono().font_size(12.5).bold().letter_spacing(0.10).color(c_ink3())) { { kicker } }
                }
                for li in 0..cap_n {
                    let raw = lines.get(li)
                    let tr = str.trim(raw)
                    if str.starts_with(tr, "# ") {
                        Text(style: Style.new().pt(8).pb(14).font_size(44).black().letter_spacing(-0.045).line_height(1.04).color(c_ink())) {
                            { str.slice(tr, 2, tr.len()) }
                        }
                    } else if str.starts_with(tr, "## ") {
                        Text(style: Style.new().pt(24).pb(6).font_size(26).extrabold().letter_spacing(-0.035).color(c_ink()).border_t(1, c_line())) {
                            { str.slice(tr, 3, tr.len()) }
                        }
                    } else if str.starts_with(tr, "### ") {
                        Text(style: Style.new().pt(16).font_size(19).bold().color(c_ink())) {
                            { str.slice(tr, 4, tr.len()) }
                        }
                    } else if str.starts_with(tr, "```") {
                        Box(style: Style.new().w_full().h(1).bg(c_line())) {}
                    } else if str.starts_with(tr, "> ") {
                        Box(style: Style.new().w_full().px(18).py(8).border_l(3, c_accent())) {
                            Text(style: Style.new().font_size(16).line_height(1.6).color(c_ink2())) { { str.slice(tr, 2, tr.len()) } }
                        }
                    } else if str.starts_with(raw, "    ") || str.starts_with(tr, "let ") || str.starts_with(tr, "fn ") || str.starts_with(tr, "pub ") || str.starts_with(tr, "use ") {
                        Text(style: Style.new().w_full().px(18).py(4).bg(c_surface()).border_l(3, c_accent()).mono().font_size(13.5).color(c_ink())) { { raw } }
                    } else if tr.len() > 0 {
                        Text(style: Style.new().font_size(16.5).line_height(1.65).color(c_ink2())) { { raw } }
                    }
                }
            }
        }
    }
}

// ── Command & Code Tour Strings ────────────────────────────────────────────

fn cmd_for_tab(idx: i64) -> str {
    if idx == 0 { return "mise use -g github:egoist/grace && grace new app && grace run" }
    if idx == 1 { return "grace build app.grace --supercompile -o app && ls -la app" }
    if idx == 2 { return "grace run site/app.grace --target web --port 3000" }
    "grace check --json && grace test tests/compiler_tests.grace"
}

fn tour_code(idx: i64) -> str {
    if idx == 0 {
        return "impl Reader {\n    // modular split borrow: only locks `pos`, keeping `src` readable\n    pub fn advance(self.{mut pos}, n: i64) {\n        self.pos += n\n    }\n}\n\npub fn run(depth: i64) -> i64 {\n    with Arena.new() {\n        check(make_tree(depth)) // 3-instr bump, O(1) reclaim\n    }\n}"
    }
    if idx == 1 {
        return "comptime fn factorial(n: i64) -> i64 {\n    if n <= 1 { return 1 }\n    n * factorial(n - 1)\n}\n\n// Embedded into .rodata at compile time (SHA-256 tracked in .gmeta)\npub const SCHEMA: str = include_str(\"package.grace\")\n\npub fn main() -> i64 {\n    let f5 = comptime factorial(5)\n    // Compile-time checked regex (`invalid_regex`) & SQL (`sql_injection`)\n    let slug = re\"^[a-z0-9]+(-[a-z0-9]+)*$$\"\n    let stmt = sql\"SELECT id FROM users WHERE role = $$1\"\n    assert f5 == 120 && slug.len() > 0 && stmt.len() > 0\n    0\n}"
    }
    if idx == 2 {
        return "use std.toml.{TomlDoc}\nuse std.yaml.{YamlDoc}\n\n// DBM proves `0 <= idx < v.len()` statically -> zero bounds check in LLVM IR\nfn safe_at(v: Vec[i64], idx: i64) -> i64\n    requires idx >= 0 && idx < v.len()\n{\n    v[idx]\n}\n\npub fn main() -> i64 {\n    let cfg = TomlDoc.parse(\"[db]\\nport = 5432\\n\")      // 1.55 GB/s zero-copy SIMD\n    let yml = YamlDoc.parse(\"service:\\n  name: api\\n\")  // 1.21 GB/s zero-copy SIMD\n    assert cfg.get_path_i64(\"db.port\") == 5432 && yml.get_path(\"service.name\") == \"api\"\n    0\n}"
    }
    if idx == 3 {
        return "pub fn main() -> i64 {\n    let winner = with task.deterministic(42) {\n        task.race(\n            || { task.sleep(10.ms); 100 },\n            || { task.sleep(2.ms);  200 },\n        )\n    }\n    assert winner == 200  // compiled native: 1.5 ms for 1,000 races\n    0\n}"
    }
    if idx == 4 {
        return "fn eval(pc: i64, acc: i64) -> i64 {\n    if pc <= 0 { return acc }\n    become eval(pc - 1, acc + (pc & 7))  // llvm musttail call fastcc\n}\n\npub fn main() -> i64 {\n    println(eval(5_000_000, 0))  // constant 1.8 MiB stack\n    0\n}"
    }
    "use std.ui.{App, Signal, Style, Color}\n\n// One Grace codebase -> Linux GTK 4, macOS AppKit & Web WASM/DOM\npub fn main() -> i64 {\n    let app = App.new(\"Counter\")\n    let win = app.window(\"Counter\", 640, 420)\n    let count = Signal.new(0)\n    win.render(|| {\n        let n = count.get()\n        ui {\n            VStack(gap: 16, style: Style.new().fill().center().bg(Color.hex(0x050505))) {\n                Text(style: Style.new().font_size(56).black().color(Color.hex(0xf5f3ee))) { \"$$n\" }\n                Button(style: Style.new().px(20).py(10).bg(Color.hex(0xf5f3ee)).color(Color.hex(0x050505)),\n                       on_click: || { let _ = count.add(1) }) { \"+1\" }\n            }\n        }\n    })\n    app.run()\n}"
}

// ── Live Canvas Painters (HiDPI Mono Typography Across Web, GTK4 & AppKit) ─

fn draw_arena_sim(ctx: UiCanvas, ac: i64, step: i64, cleared: bool) {
    let w = ctx.width()
    let h = ctx.height()
    ctx.clear(c_bg())

    let gap = clampf(32.0, w * 0.075, 84.0)
    let col_w = (w - gap) * 0.5
    let right_x = col_w + gap
    let cell_slot = col_w / 12.0
    let cell_sz = clampf(12.0, cell_slot - 10.0, 38.0)
    let row_step = cell_sz + 12.0

    // Left: Scoped Arena
    ctx.fill_text_mono(0.0, 4.0, "SCOPED ARENA", 18.0, c_ink())
    ctx.fill_text_mono_right(col_w, 6.0, "135 ms · 9.8 MiB", 16.0, c_ok())
    ctx.line(0.0, 34.0, col_w, 34.0, 1.0, Color.hex(0x2a2a2a))

    var i: i64 = 0
    while i < 48 {
        let bx = ((i % 12) as f64) * cell_slot
        let by = 54.0 + ((i / 12) as f64) * row_step
        if i < ac {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, c_ink())
        } else {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, Color.hex(0x151515))
        }
        i += 1
    }
    // Crisp vermilion bump-pointer cursor
    let cidx = if ac < 48 { ac } else { 47 }
    let cx = ((cidx % 12) as f64) * cell_slot
    let cy = 54.0 + ((cidx / 12) as f64) * row_step
    ctx.fill_rect(cx, cy, 4.0, cell_sz, c_accent())
    ctx.fill_text_mono(0.0, h - 22.0, "3-INSTR POINTER BUMP · O(1) SCOPE RESET", 14.0, c_ink3())

    // Right: Scattered Heap
    ctx.fill_text_mono(right_x, 4.0, "SCATTERED HEAP", 18.0, c_accent())
    ctx.fill_text_mono_right(w, 6.0, "533 ms · 17.8 MiB", 16.0, c_ink3())
    ctx.line(right_x, 34.0, w, 34.0, 1.0, Color.hex(0x2a2a2a))

    i = 0
    while i < 48 {
        let bx = right_x + ((i % 12) as f64) * cell_slot
        let by = 54.0 + ((i / 12) as f64) * row_step
        let h1 = ((i * 2654435761 + step * 40503 + 17) / 16) % 48
        let h2 = ((i * 1597334677 + step * 110351 + 91) / 32) % 48
        var st: i64 = 0
        if !cleared && h1 < (ac * 3) / 4 {
            st = 1
        } else if h2 < (if cleared { 22 } else { 16 + (step % 8) }) {
            st = 2
        }
        if st == 1 {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, c_accent())
        } else if st == 2 {
            ctx.stroke_rect(bx + 1.0, by + 1.0, cell_sz - 2.0, cell_sz - 2.0, 2.0, Color.hex(0x592018))
        } else {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, Color.hex(0x151515))
        }
        i += 1
    }
    ctx.fill_text_mono(right_x, h - 22.0, "PER-NODE MALLOC/FREE · FRAGMENTATION", 14.0, c_ink3())
}

fn draw_effect_row(ctx: UiCanvas, w: f64, y: f64, fn_name: str, req: str, ok: bool, pure: bool) {
    let col = if pure { c_ink() } else if ok { c_ok() } else { c_accent() }
    let line_col = if ok || pure { col } else { Color.hex(0x3d1612) }
    let line_x1 = clampf(210.0, w * 0.235, 300.0)
    let line_x2 = clampf(line_x1 + 120.0, w * 0.66, w - 320.0)
    let mid_x = (line_x1 + line_x2) * 0.5

    ctx.fill_text_mono(0.0, y + 18.0, fn_name, 21.0, c_ink())
    ctx.fill_text_mono(line_x1, y + 6.0, req, 13.0, c_ink3())
    ctx.line(line_x1, y + 32.0, line_x2, y + 32.0, 2.0, line_col)
    ctx.fill_rect(mid_x - 6.0, y + 26.0, 12.0, 12.0, col)

    if pure {
        ctx.fill_text_mono_right(w, y + 20.0, "PURE · 0 CAPS", 17.0, c_ink())
    } else if ok {
        ctx.fill_text_mono_right(w, y + 20.0, "CLEARED", 17.0, c_ok())
    } else {
        ctx.fill_text_mono_right(w, y + 20.0, "BLOCKED · UNHANDLED_EFFECT", 17.0, c_accent())
    }
    ctx.line(0.0, y + 62.0, w, y + 62.0, 1.0, Color.hex(0x1c1c1c))
}

fn draw_effect_firewall(ctx: UiCanvas, mask: i64) {
    let w = ctx.width()
    ctx.clear(c_bg())
    let has_r = (mask & 1) != 0
    let has_w = (mask & 2) != 0
    let has_n = (mask & 4) != 0
    let has_t = (mask & 8) != 0
    let _ = has_t
    draw_effect_row(ctx, w, 6.0,   "sha256_bytes()", "with {}",                      true,           true)
    draw_effect_row(ctx, w, 74.0,  "fs_read_text()", "requires fs.Read",             has_r,          false)
    draw_effect_row(ctx, w, 142.0, "build_site()",   "requires fs.Read + fs.Write",  has_r && has_w, false)
    draw_effect_row(ctx, w, 210.0, "http_serve()",   "requires net.Listen",          has_n,          false)
}

// ── Top Navigation Bar (Exact Monumental Swiss Minimalist Header) ──────────

fn build_top_bar(
    vw: f64,
    page: i64,
    doc_idx: i64,
    go_page: fn(i64),
    go_doc: fn(i64),
    open_url_cb: fn(str)
) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let nav_gap = clampf(16.0, vw * 0.028, 40.0)
    let show_home = page != 0

    ui {
        HStack(style: Style.new().w_full().h(76).bg(c_bg()).border_b(1, c_line()).justify("center").items("center").shrink(0)) {
            HStack(gap: 24, style: Style.new().w_full().max_w(1380).px(wpx).justify("between").items("center")) {
                Button#brand-btn(
                    style: Style.new().px(0).py(4).bg(Color.transparent()).cursor_pointer(),
                    on_click: || { go_page(0) }
                ) {
                    HStack(gap: 12, style: Style.new().items("end")) {
                        if show_home {
                            Text(style: Style.new().font_size(17).extrabold().letter_spacing(-0.02).color(c_ink())) { "← GRACE" }
                        } else {
                            HStack(gap: 0, style: Style.new().items("end")) {
                                Text(style: Style.new().font_size(17).extrabold().letter_spacing(-0.02).color(c_ink())) { "GRACE" }
                                Text(style: Style.new().font_size(17).extrabold().color(c_accent())) { "." }
                            }
                        }
                        Text(style: Style.new().mono().font_size(13).medium().letter_spacing(0.02).color(c_ink3())) { "0.2.15" }
                    }
                }
                HStack(gap: nav_gap, style: Style.new().items("center")) {
                    @nav_item("nav-docs",   "Docs",   page == 1 && doc_idx != 1, || { go_doc(0) })
                    @nav_item("nav-tour",   "Tour",   page == 1 && doc_idx == 1, || { go_doc(1) })
                    @nav_item("nav-stdlib", "Stdlib", page == 2,                 || { go_page(2) })
                    @nav_item("nav-api",    "API",    false,                     || { open_url_cb("./std/index.html") })
                    @nav_item("nav-spec",   "Spec",   page == 5,                 || { go_page(5) })
                    @nav_item("nav-gh",     "GitHub", false,                     || { open_url_cb("https://github.com/egoist/grace") })
                }
            }
        }
    }
}

// ── Footer Colophon ────────────────────────────────────────────────────────

fn build_footer(go_page: fn(i64), go_doc: fn(i64), go_spec: fn(i64), open_url_cb: fn(str)) -> UiNode {
    let lnk = Style.new().px(0).py(2).radius(0).mono().font_size(13).color(c_ink3()).cursor_pointer().hover(Style.new().color(c_ink()))
    ui {
        HStack(gap: 20, style: Style.new().w_full().pt(36).pb(56).border_t(1, c_line()).justify("between").items("center").wrap()) {
            Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                "Grace 0.2.15 · Inspired by Grace Ashcroft · Built 100% in Grace std.ui"
            }
            HStack(gap: 24, style: Style.new().items("center").wrap()) {
                Button(style: lnk, on_click: || { go_doc(0) })  { "Docs" }
                Button(style: lnk, on_click: || { go_doc(1) })  { "Tour" }
                Button(style: lnk, on_click: || { go_page(2) }) { "Stdlib" }
                Button(style: lnk, on_click: || { open_url_cb("./std/index.html") }) { "API" }
                Button(style: lnk, on_click: || { go_page(4) }) { "vs Kampfer" }
                Button(style: lnk, on_click: || { go_page(3) }) { "vs Ichor" }
                Button(style: lnk, on_click: || { go_spec(0) }) { "Spec" }
                Button(style: lnk, on_click: || { go_spec(1) }) { "Grammar" }
                Button(style: lnk, on_click: || { open_url_cb("https://github.com/egoist/grace") }) { "GitHub" }
                Button(style: lnk, on_click: || { open_url_cb("./bench-stdlib.png") }) { "Poster" }
                Button(style: lnk, on_click: || { open_url_cb("./llms.txt") }) { "llms.txt" }
            }
        }
    }
}

// ── HOME VIEW ──────────────────────────────────────────────────────────────

fn build_home_view(
    vw: f64,
    backend_name: str,
    cmd_tab: Signal,
    cmd_hover: Signal,
    copied_sig: Signal,
    bench_tab: Signal,
    dbm_i: Signal,
    dbm_n: Signal,
    dbm_d: Signal,
    dbm_preset: Signal,
    arena_count: Signal,
    arena_step: Signal,
    arena_auto: Signal,
    arena_cleared: Signal,
    cap_mask: Signal,
    tour_tab: Signal,
    tour_copied: Signal,
    cta_hover: Signal,
    copy_text: fn(str, Signal),
    go_page: fn(i64),
    go_doc: fn(i64),
    go_spec: fn(i64),
    open_url_cb: fn(str)
) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let hero_word_fs = calc_hero_word(vw)
    let hero_stmt_fs = calc_hero_stmt(vw)
    let metric_val_fs = calc_metric_val(vw)
    let cta_title_fs = calc_cta_title(vw)
    let cta_label_fs = calc_cta_label(vw)
    let band_py = calc_band_py(vw)
    let narrow = vw < 960.0
    let metric_cols: i64 = if vw < 600.0 { 1 } else if vw < 960.0 { 2 } else { 4 }
    let cmd_fs = clampf(15.0, vw * 0.0148, 20.5)

    let ct = cmd_tab.get()
    let cmd_hov = cmd_hover.get_bool()
    let is_copied = copied_sig.get_bool()
    let cur_cmd = cmd_for_tab(ct)

    let bt = bench_tab.get()
    let di = dbm_i.get()
    let dn = dbm_n.get()
    let dd = dbm_d.get()
    let dp = dbm_preset.get()

    let bounds_ok = di >= 0 && di < dn
    let div_ok = dd != 0
    let all_ok = bounds_ok && div_ok
    let dbm_msg = if all_ok {
        "PROVED STATICALLY — 0 <= i < n AND d != 0 · LLVM EMITS UNCHECKED GETELEMENTPTR INBOUNDS"
    } else if !bounds_ok {
        "REJECTED BEFORE CODEGEN — DBM COUNTEREXAMPLE PLACES i OUTSIDE [0..n)"
    } else {
        "REJECTED BEFORE CODEGEN — DBM CANNOT PROVE DIVISOR d != 0"
    }

    let ac = arena_count.get()
    let astep = arena_step.get()
    let aauto = arena_auto.get_bool()
    let aclrd = arena_cleared.get_bool()

    let cm = cap_mask.get()
    let has_r = (cm & 1) != 0
    let has_w = (cm & 2) != 0
    let has_n = (cm & 4) != 0
    let has_t = (cm & 8) != 0

    let tt = tour_tab.get()
    let tc_done = tour_copied.get_bool()
    let cur_tour = tour_code(tt)

    let pure_code = "use std.str\nuse std.collections.HashMap\nuse std.crypto\n\nstruct Pair { a: i64, b: i64 }\n\npub fn main() -> i64 {\n    var m = HashMap.new()\n    m[1] = 40\n    let p = Pair { a: m[1], b: 2 }\n    let h = crypto.sha256_str(\"grace\").slice(0, 8)\n    println(str.from_i64(p.a + p.b) + \":\" + h)\n    0\n}"
    let impure_code = "use std.sys\n\npub fn main() -> i64 {\n    // Reads external argv — cannot be frozen at compile time\n    println(sys.argc())\n    0\n}"
    let ui_snippet = "use std.ui.{App, Signal, Style, Color}\n\nwin.render(|| {\n    let dark = theme.get_bool()\n    ui {\n        VStack(gap: 16, style: Style.new().p(24).bg(Color.hex(0x050505))) {\n            Text(style: Style.new().font_size(28).black().color(Color.hex(0xf5f3ee))) {\n                \"One codebase. Zero JS VM.\"\n            }\n            WebView#docs(html: web.markdown_to_html(md), style: Style.new().flex(1))\n        }\n    }\n})"

    let copy_block_bg = if is_copied { c_ok() } else if cmd_hov { c_accent() } else { c_ink() }

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 0, style: Style.new().w_full().max_w(1380).px(wpx)) {

                // ── HERO: Monumental Swiss Typography ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pt(48)) {
                    HStack(gap: 0, style: Style.new().items("end").ml(-hero_word_fs * 0.055)) {
                        Text(style: Style.new().font_size(hero_word_fs).black().line_height(0.80).letter_spacing(-0.068).color(c_ink())) { "GRACE" }
                        Text(style: Style.new().font_size(hero_word_fs).black().line_height(0.80).letter_spacing(-0.068).ml(-hero_word_fs * 0.05).color(c_accent())) { "." }
                    }

                    VStack(gap: 6, style: Style.new().w_full().mt(44).pt(36).border_t(1, c_line())) {
                        Text(style: Style.new().font_size(hero_stmt_fs).bold().line_height(1.12).letter_spacing(-0.04).color(c_ink())) {
                            "A systems language that proves its own code."
                        }
                        Text(style: Style.new().font_size(hero_stmt_fs).bold().line_height(1.12).letter_spacing(-0.04).color(c_ink3())) {
                            "Zero GC. Native LLVM, Native UI & Wasm32. 100% self-hosted."
                        }
                    }

                    // Oversized Stark Full-Width Install Strip
                    VStack(gap: 0, style: Style.new().w_full().mt(42)) {
                        HStack(gap: 28, style: Style.new().items("center").mb(16).wrap()) {
                            @underline_tab("cmd-0", "INSTALL",      ct == 0, 13.0, || { cmd_tab.set(0); copied_sig.set_bool(false) })
                            @underline_tab("cmd-1", "SUPERCOMPILE", ct == 1, 13.0, || { cmd_tab.set(1); copied_sig.set_bool(false) })
                            @underline_tab("cmd-2", "UI WEB",       ct == 2, 13.0, || { cmd_tab.set(2); copied_sig.set_bool(false) })
                            @underline_tab("cmd-3", "VERIFY",       ct == 3, 13.0, || { cmd_tab.set(3); copied_sig.set_bool(false) })
                        }
                        Button#cmd-copy-btn(
                            style: Style.new().w_full().p(0).radius(0).bg(c_surface()).border(1, if cmd_hov { c_ink() } else { c_line2() }).cursor_pointer(),
                            on_click: || { copy_text(cur_cmd, copied_sig) },
                            on_hover: |h| { cmd_hover.set_bool(h) }
                        ) {
                            HStack(gap: 0, style: Style.new().w_full().items("stretch")) {
                                HStack(gap: 14, style: Style.new().flex(1).px(28).py(22).items("center")) {
                                    Text(style: Style.new().mono().font_size(cmd_fs).bold().color(c_accent()).shrink(0)) { "$$" }
                                    Text(style: Style.new().mono().font_size(cmd_fs).medium().color(c_ink()).flex(1)) { { cur_cmd } }
                                }
                                VStack(gap: 0, style: Style.new().px(38).bg(copy_block_bg).center().shrink(0)) {
                                    Text(style: Style.new().mono().font_size(13).bold().letter_spacing(0.10).color(c_bg())) {
                                        if is_copied { "COPIED" } else { "COPY" }
                                    }
                                }
                            }
                        }
                    }

                    // Monumental 4-Column Architectural Metric Strip
                    Grid(cols: metric_cols, gap: 0, style: Style.new().w_full().mt(64).border_t(1, c_line()).border_b(1, c_line())) {
                        @metric_cell("8/8",       "Speed & peak RSS wins across stdlib vs Blood 0.0.25", metric_val_fs, false, false)
                        @metric_cell("142 B+",    "Effect-verified --supercompile zero-libc x86-64 ELF (153 B avg)", metric_val_fs, metric_cols >= 2, metric_cols == 1)
                        @metric_cell("<0.05ms",   "Built-in DBM solver proves bounds & div-zero statically", metric_val_fs, metric_cols == 4, metric_cols <= 2)
                        @metric_cell("3 Targets", "One std.ui app -> Linux GTK 4, macOS AppKit & Web WASM", metric_val_fs, metric_cols >= 2, metric_cols <= 2)
                    }
                }

                // ── 01: PERFORMANCE — Faster. ─────────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "01", "PERFORMANCE", "Faster",
                        "8/8 speed wins and 8/8 lower peak RSS against Blood 0.0.25 across the standard library.",
                        "fastrange swisstable · ips4o+lsd radix sort · sha-ni · sse4.2 crc32c · avx2 base64 · flat-tape json",
                        false
                    )
                    HStack(gap: 24, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 32) {
                            @underline_tab("bench-0", "SPEED",  bt == 0, 14.0, || { bench_tab.set(0) })
                            @underline_tab("bench-1", "MEMORY", bt == 1, 14.0, || { bench_tab.set(1) })
                            @underline_tab("bench-2", "CORE",   bt == 2, 14.0, || { bench_tab.set(2) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "ryzen 7 9700x · abba median · exact checksums"
                        }
                    }

                    // Table Header
                    HStack(gap: 16, style: Style.new().w_full().pb(12).border_b(1, Color.hex(0x2a2a2a)).items("center")) {
                        Text(style: Style.new().w(164).shrink(0).mono().font_size(13).semibold().color(c_ink3())) { "WORKLOAD" }
                        HStack(style: Style.new().flex(1).justify("between").items("center")) {
                            Text(style: Style.new().mono().font_size(13).semibold().color(if bt == 1 { c_ok() } else { c_accent() })) { "GRACE" }
                            Text(style: Style.new().mono().font_size(13).semibold().color(c_ink3())) { "BLOOD 0.0.25 (100%)" }
                        }
                        Text(style: Style.new().w(104).shrink(0).mono().font_size(13).semibold().color(c_ink3()).text_align("right")) { "GAIN" }
                        Text(style: Style.new().w(118).shrink(0).mono().font_size(13).semibold().color(c_ink()).text_align("right")) { "GRACE" }
                        Text(style: Style.new().w(118).shrink(0).mono().font_size(13).semibold().color(c_ink3()).text_align("right")) { "BLOOD" }
                    }

                    VStack(gap: 0, style: Style.new().w_full()) {
                        if bt == 0 {
                            @bench_row("crc32c",  333.0, "3.0x", "12.6 ms", "37.8 ms", 1)
                            @bench_row("base64",  488.0, "2.0x", "9.4 ms",  "19.3 ms", 1)
                            @bench_row("sort",    555.0, "1.8x", "11.7 ms", "21.0 ms", 1)
                            @bench_row("hashmap", 605.0, "1.7x", "13.5 ms", "22.4 ms", 1)
                            @bench_row("heap",    640.0, "1.6x", "44.1 ms", "68.9 ms", 1)
                            @bench_row("sha256",  724.0, "1.4x", "27.7 ms", "38.3 ms", 1)
                            @bench_row("json",    794.0, "1.3x", "5.6 ms",  "7.0 ms",  1)
                            @bench_row("churn*",  812.0, "1.2x", "259 ms",  "319 ms",  1)
                        } else if bt == 1 {
                            @bench_row("hashmap", 650.0, "-35%",  "20.2 MiB", "31.1 MiB", 2)
                            @bench_row("json",    948.0, "-5.2%", "20.7 MiB", "21.8 MiB", 2)
                            @bench_row("heap",    951.0, "-4.9%", "9.0 MiB",  "9.5 MiB",  2)
                            @bench_row("sort",    976.0, "-2.4%", "16.8 MiB", "17.2 MiB", 2)
                            @bench_row("churn",   979.0, "-2.1%", "9.4 MiB",  "9.6 MiB",  2)
                            @bench_row("sha256",  994.0, "-0.6%", "65.4 MiB", "65.8 MiB", 2)
                            @bench_row("crc32c",  994.0, "-0.6%", "96.8 MiB", "97.3 MiB", 2)
                            @bench_row("base64",  995.0, "-0.5%", "76.2 MiB", "76.6 MiB", 2)
                        } else {
                            @bench_row("race",    14.0,   "503x", "1.5 ms",   "760 ms",   1)
                            @bench_row("trees",   253.0,  "4.0x", "134.8 ms", "532.7 ms", 1)
                            @bench_row("vecsum",  357.0,  "2.8x", "39.8 ms",  "111.6 ms", 1)
                            @bench_row("collatz", 581.0,  "1.7x", "89.0 ms",  "153.2 ms", 1)
                            @bench_row("sieve",   905.0,  "1.1x", "117.8 ms", "130.2 ms", 1)
                            @bench_row("qsort",   1000.0, "1.0x", "148.6 ms", "147.4 ms", 0)
                            @bench_row("churn*",  1000.0, "1.0x", "259.1 ms", "257.7 ms", 0)
                        }
                    }

                    HStack(gap: 16, style: Style.new().w_full().mt(24).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "native --release · wait4() peak rss"
                        }
                        HStack(gap: 24, style: Style.new().wrap()) {
                            @foot_link("vs ichor (8/8 · 2.05×) →",        || { go_page(3) })
                            @foot_link("vs kampfer audit (153 B · 6/6) →", || { go_page(4) })
                            @foot_link("full 1600×2000 poster ↗",          || { open_url_cb("./bench-stdlib.png") })
                        }
                    }
                }

                // ── 02: STATIC VERIFICATION — Proved. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "02", "STATIC VERIFICATION", "Proved",
                        "An octagon/DBM solver discharges slice bounds and division-by-zero before LLVM ever emits machine code.",
                        "when proved, llvm elides the check · when violated, compilation halts",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 10, style: Style.new().wrap()) {
                            @step_btn("dbm-p0", "SAFE",       dp == 0, || { dbm_preset.set(0); dbm_i.set(5);  dbm_n.set(11); dbm_d.set(4) })
                            @step_btn("dbm-p1", "EDGE",       dp == 1, || { dbm_preset.set(1); dbm_i.set(10); dbm_n.set(11); dbm_d.set(4) })
                            @step_btn("dbm-p2", "OFF-BY-ONE", dp == 2, || { dbm_preset.set(2); dbm_i.set(11); dbm_n.set(11); dbm_d.set(4) })
                            @step_btn("dbm-p3", "DIV ZERO",   dp == 3, || { dbm_preset.set(3); dbm_i.set(3);  dbm_n.set(11); dbm_d.set(0) })
                            @step_btn("dbm-p4", "NEGATIVE",   dp == 4, || { dbm_preset.set(4); dbm_i.set(-1); dbm_n.set(10); dbm_d.set(2) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "live wasm32 verifier · buf[i] / d"
                        }
                    }

                    // Bare Inline Sliders Row (Zero Card Box)
                    HStack(gap: 48, style: Style.new().w_full().mb(32).items("center").wrap()) {
                        HStack(gap: 14, style: Style.new().items("center")) {
                            Text(style: Style.new().mono().font_size(14).letter_spacing(0.06).color(c_ink3())) { "I" }
                            Text#dbm-i-val(style: Style.new().w(36).font_size(24).extrabold().letter_spacing(-0.03).color(c_ink()).text_align("right")) { "$di" }
                            Slider#dbm-sl-i(
                                style: Style.new().w(156).color(c_accent()),
                                min: -2, max: 15, value: di as f64,
                                on_slide: |v| {
                                    let iv = if v >= 0.0 { (v + 0.5) as i64 } else { (v - 0.5) as i64 }
                                    dbm_i.set(iv)
                                    dbm_preset.set(99)
                                }
                            )
                        }
                        HStack(gap: 14, style: Style.new().items("center")) {
                            Text(style: Style.new().mono().font_size(14).letter_spacing(0.06).color(c_ink3())) { "N" }
                            Text#dbm-n-val(style: Style.new().w(36).font_size(24).extrabold().letter_spacing(-0.03).color(c_ink()).text_align("right")) { "$dn" }
                            Slider#dbm-sl-n(
                                style: Style.new().w(156).color(c_accent()),
                                min: 1, max: 14, value: dn as f64,
                                on_slide: |v| {
                                    let iv = (v + 0.5) as i64
                                    dbm_n.set(if iv < 1 { 1 } else { iv })
                                    dbm_preset.set(99)
                                }
                            )
                        }
                        HStack(gap: 14, style: Style.new().items("center")) {
                            Text(style: Style.new().mono().font_size(14).letter_spacing(0.06).color(c_ink3())) { "D" }
                            Text#dbm-d-val(style: Style.new().w(36).font_size(24).extrabold().letter_spacing(-0.03).color(c_ink()).text_align("right")) { "$dd" }
                            Slider#dbm-sl-d(
                                style: Style.new().w(156).color(c_accent()),
                                min: -2, max: 8, value: dd as f64,
                                on_slide: |v| {
                                    let iv = if v >= 0.0 { (v + 0.5) as i64 } else { (v - 0.5) as i64 }
                                    dbm_d.set(iv)
                                    dbm_preset.set(99)
                                }
                            )
                        }
                    }

                    // 14 Geometric Slice Cells
                    Grid(cols: 14, gap: 8, style: Style.new().w_full()) {
                        for k in 0..14 {
                            let in_buf = k < dn
                            let is_cur = k == di
                            if is_cur && in_buf {
                                VStack(gap: 0, style: Style.new().h(74).bg(c_ink()).border_t(6, if all_ok { c_ok() } else { c_accent() }).center()) {
                                    Text(style: Style.new().mono().font_size(24).bold().color(c_bg())) { "i" }
                                }
                            } else if is_cur && !in_buf {
                                VStack(gap: 0, style: Style.new().h(74).bg(c_accent()).center()) {
                                    Text(style: Style.new().mono().font_size(18).bold().color(c_bg())) { "OOB" }
                                }
                            } else if in_buf {
                                VStack(gap: 0, style: Style.new().h(74).bg(c_bg()).border(2, c_line2()).center()) {
                                    Text(style: Style.new().mono().font_size(19).bold().color(c_ink2())) { "$k" }
                                }
                            } else {
                                VStack(gap: 0, style: Style.new().h(74).bg(c_bg()).border(1, Color.hex(0x1c1c1c)).center()) {
                                    Text(style: Style.new().mono().font_size(19).bold().color(Color.hex(0x484744))) { "$k" }
                                }
                            }
                        }
                    }

                    // 3 Oversized Mathematical Proof Constraints
                    Grid(cols: 3, gap: 28, style: Style.new().w_full().mt(34).pt(32).border_t(1, c_line())) {
                        VStack(gap: 10) {
                            Text(style: Style.new().mono().font_size(28).semibold().color(c_ink())) { "0 - i <= 0" }
                            Text(style: Style.new().mono().font_size(15).semibold().color(if di >= 0 { c_ok() } else { c_accent() })) {
                                if di >= 0 { "PROVED · LOWER BOUND" } else { "VIOLATED · NEGATIVE INDEX" }
                            }
                        }
                        VStack(gap: 10) {
                            Text(style: Style.new().mono().font_size(28).semibold().color(c_ink())) { "i - n <= -1" }
                            Text(style: Style.new().mono().font_size(15).semibold().color(if di < dn { c_ok() } else { c_accent() })) {
                                if di < dn { "PROVED · CHECK ELIDED" } else { "VIOLATED · OUT OF BOUNDS" }
                            }
                        }
                        VStack(gap: 10) {
                            Text(style: Style.new().mono().font_size(28).semibold().color(c_ink())) { "d != 0" }
                            Text(style: Style.new().mono().font_size(15).semibold().color(if div_ok { c_ok() } else { c_accent() })) {
                                if div_ok { "PROVED · SDIV SAFE" } else { "VIOLATED · DIVIDE BY ZERO" }
                            }
                        }
                    }

                    // Bare Monospace Verdict Line
                    Box(style: Style.new().w_full().mt(32).pt(20).border_t(1, c_line())) {
                        Text#dbm-caption(style: Style.new().mono().font_size(17).semibold().color(if all_ok { c_ok() } else { c_accent() })) {
                            { dbm_msg }
                        }
                    }
                }

                // ── 03: MEMORY MODEL — Zero trace. ────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "03", "MEMORY MODEL", "Zero trace",
                        "Scoped arenas bump a pointer in three instructions and vanish in O(1) at scope exit.",
                        "lifetime-free provenance blocks escapes · non-lexical drops reclaim dead buffers at last use",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 12) {
                            @action_btn("arena-alloc", "+ ALLOCATE", true, || {
                                let cur = arena_count.peek()
                                if cur + 4 > 48 {
                                    arena_count.set(0)
                                    arena_cleared.set_bool(true)
                                } else {
                                    arena_count.set(cur + 4)
                                    arena_cleared.set_bool(false)
                                }
                                let _ = arena_step.add(1)
                            })
                            @action_btn("arena-reset", "EXIT SCOPE", false, || {
                                arena_count.set(0)
                                arena_cleared.set_bool(true)
                                let _ = arena_step.add(1)
                            })
                            @action_btn("arena-auto", if aauto { "PAUSE" } else { "RESUME" }, false, || {
                                let _ = arena_auto.toggle()
                            })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "10.6M binary tree nodes · 4.0× faster than per-node heap"
                        }
                    }

                    Canvas#arena-canvas(
                        style: Style.new().w_full().h(292).bg(c_bg()),
                        on_draw: |ctx| { draw_arena_sim(ctx, ac, astep, aclrd) }
                    )
                }

                // ── 04: ALGEBRAIC EFFECTS — Contained. ────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "04", "ALGEBRAIC EFFECTS", "Contained",
                        "Every filesystem, clock, and socket call lives in the function's with row. Zero ambient authority.",
                        "swap real clocks for task.deterministic(42) to replay concurrency races natively",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 12, style: Style.new().wrap()) {
                            @cap_btn("cap-0", "fs.Read",    has_r, || { cap_mask.set(cap_mask.peek() ^ 1) })
                            @cap_btn("cap-1", "fs.Write",   has_w, || { cap_mask.set(cap_mask.peek() ^ 2) })
                            @cap_btn("cap-2", "net.Listen", has_n, || { cap_mask.set(cap_mask.peek() ^ 4) })
                            @cap_btn("cap-3", "time.Clock", has_t, || { cap_mask.set(cap_mask.peek() ^ 8) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "toggle capabilities to inspect static firewall"
                        }
                    }

                    Canvas#effect-canvas(
                        style: Style.new().w_full().h(284).bg(c_bg()),
                        on_draw: |ctx| { draw_effect_firewall(ctx, cm) }
                    )
                }

                // ── 05: SUPERCOMPILATION — 142 B. ─────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "05", "SUPERCOMPILATION", "142 B",
                        "When Grace's effect system proves a program is pure and closed, --supercompile emits a 142 B + payload zero-libc x86-64 ELF directly from pure Grace.",
                        "64 b elf64_ehdr + 56 b elf64_phdr + 22 b syscall stub · impure programs fall back to native llvm -o3",
                        false
                    )
                    VStack(gap: 22, style: Style.new().w_full().p(30).bg(c_surface()).border(1, c_line())) {
                        // 4-Segment Proportional ELF-64 Anatomy Bar
                        HStack(gap: 2, style: Style.new().w_full().bg(c_line()).border(1, c_line2())) {
                            VStack(gap: 4, style: Style.new().flex(58).px(14).py(16).bg(c_seg_bg())) {
                                Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_ink())) { "64 B" }
                                Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "Elf64_Ehdr (0x00..0x3F)" }
                            }
                            VStack(gap: 4, style: Style.new().flex(50).px(14).py(16).bg(c_seg_bg())) {
                                Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_ink())) { "56 B" }
                                Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "Elf64_Phdr PT_LOAD RX" }
                            }
                            VStack(gap: 4, style: Style.new().flex(25).px(14).py(16).bg(c_accent().alpha(0.14)).border_b(2, c_accent())) {
                                Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_accent())) { "22 B" }
                                Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "_start: write + exit" }
                            }
                            VStack(gap: 4, style: Style.new().flex(25).px(14).py(16).bg(c_ok().alpha(0.10)).border_b(2, c_ok())) {
                                Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_ok())) { "payload" }
                                Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "stdout bytes" }
                            }
                        }

                        // Pure vs Impure Syntax-Highlighted Code Comparison
                        Grid(cols: if narrow { 1 } else { 2 }, gap: 20, style: Style.new().w_full()) {
                            VStack(gap: 0, style: Style.new().bg(c_pane_bg()).border(1, c_line())) {
                                HStack(style: Style.new().w_full().px(16).py(12).border_b(1, c_line()).justify("between").items("center").shrink(0)) {
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "PURE CLOSED · STRUCTS + MAP + SHA-256" }
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ok()).shrink(0)) { "-> 155 B ELF" }
                                }
                                @grace_code_block(pure_code, 13.5, 1.62, Style.new().w_full().grow(1).px(18).py(18))
                                VStack(gap: 4, style: Style.new().w_full().px(16).py(12).bg(c_pane_out()).border_t(1, c_line()).shrink(0)) {
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ink2())) { "$$ grace build pure.grace --supercompile -o pure" }
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ok())) { "supercompiled pure (155 B zero-libc x86-64 ELF, pure-effect verified) · 0.05 ms" }
                                }
                            }

                            VStack(gap: 0, style: Style.new().bg(c_pane_bg()).border(1, c_line())) {
                                HStack(style: Style.new().w_full().px(16).py(12).border_b(1, c_line()).justify("between").items("center").shrink(0)) {
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "IMPURE · CLI ARGS, FS, NET, OR TIME" }
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_accent()).shrink(0)) { "-> NATIVE LLVM -O3" }
                                }
                                @grace_code_block(impure_code, 13.5, 1.62, Style.new().w_full().grow(1).px(18).py(18))
                                VStack(gap: 4, style: Style.new().w_full().px(16).py(12).bg(c_pane_out()).border_t(1, c_line()).shrink(0)) {
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ink2())) { "$$ grace build cli.grace --supercompile -o cli" }
                                    Text(style: Style.new().mono().font_size(12.5).color(c_accent())) { "note: --supercompile skipped (calls impure stdlib `std.sys.argc`); building native LLVM binary" }
                                }
                            }
                        }

                        HStack(gap: 16, style: Style.new().w_full().justify("between").items("center").wrap()) {
                            Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                                "153 B avg ELF vs Kampfer 167 B · 6/6 mutation soundness vs 0/6 · 0 hardcoded cheats"
                            }
                            HStack(gap: 24, style: Style.new().wrap()) {
                                @foot_link("full vs kampfer audit →", || { go_page(4) })
                                @foot_link("supercompiler docs →",    || { go_doc(14) })
                            }
                        }
                    }
                }

                // ── 06: NATIVE & WEB UI — Everywhere. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "06", "NATIVE & WEB UI", "Everywhere",
                        "Write one declarative std.ui codebase with order-independent Style values, Signals, HiDPI Canvas, and WebView — ship native on Linux, macOS, and the Web.",
                        "this website is site/app.grace compiled to wasm + real dom · zero js vm · zero gc · zero electron",
                        false
                    )
                    Grid(cols: if narrow { 1 } else { 3 }, gap: 20, style: Style.new().w_full().mb(24)) {
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_accent())) { "LINUX DESKTOP" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "~180 KB" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "GDK 4 / GTK 4 + GSK" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "Pure C dlopen with GPU-accelerated GSK scene graph, Pango/Cairo text & canvas, and lazy WebKitGTK 6.0 with zero-airspace native overlays."
                            }
                        }
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_accent())) { "MACOS DESKTOP" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "~174 KB" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "AppKit + WKWebView" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "Direct ObjC runtime bridge linking ONLY libSystem.B.dylib. CoreGraphics Retina 2× rendering, QuartzCore CALayer, and native WKWebView IPC."
                            }
                        }
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line()).border_t(2, c_ok())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_ok())) { "WEB (--TARGET WEB)" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "LIVE: $backend_name" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "Wasm32 + Zero-Dep DOM" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "Compiles to a compact WASI reactor streaming binary DOM patches, HiDPI Canvas2D, and sandboxed iframe WebViews — or one single .html file."
                            }
                        }
                    }

                    @grace_code_block(ui_snippet, 15.5, 1.72, Style.new().w_full().px(34).py(28).bg(c_surface()).border_l(3, c_accent()))

                    HStack(gap: 16, style: Style.new().w_full().mt(22).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "grace run site/app.grace  ·  grace run site/app.grace --target web"
                        }
                        @foot_link("read std.ui guide →", || { go_doc(7) })
                    }
                }

                // ── 07: SELF-HOSTED — Built in Grace. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "07", "SELF-HOSTED", "Built in Grace",
                        "A 100% self-hosted compiler with 36 stdlib modules, unified html & ui view DSL, and a direct pure-Grace LLVM & Wasm32 pipeline.",
                        "stage-1 == stage-2 bit-identical llvm ir & elf · zero rust · zero node · zero wasm-ld",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 28, style: Style.new().wrap()) {
                            @underline_tab("tour-0", "ARENAS & BORROWS",     tt == 0, 13.5, || { tour_tab.set(0); tour_copied.set_bool(false) })
                            @underline_tab("tour-1", "COMPTIME & TAGGED",    tt == 1, 13.5, || { tour_tab.set(1); tour_copied.set_bool(false) })
                            @underline_tab("tour-2", "REQUIRES & TOML/YAML", tt == 2, 13.5, || { tour_tab.set(2); tour_copied.set_bool(false) })
                            @underline_tab("tour-3", "DETERMINISTIC RACE",   tt == 3, 13.5, || { tour_tab.set(3); tour_copied.set_bool(false) })
                            @underline_tab("tour-4", "MUSTTAIL",             tt == 4, 13.5, || { tour_tab.set(4); tour_copied.set_bool(false) })
                            @underline_tab("tour-5", "NATIVE & WEB UI",      tt == 5, 13.5, || { tour_tab.set(5); tour_copied.set_bool(false) })
                        }
                        Button#tour-copy(
                            style: Style.new().px(14).py(7).radius(0).mono().font_size(12).bold().letter_spacing(0.08).bg(Color.transparent()).color(if tc_done { c_ok() } else { c_ink3() }).border(1, if tc_done { c_ok() } else { c_line2() }).shrink(0).cursor_pointer().hover(Style.new().color(c_ink()).border_color(c_ink())),
                            on_click: || { copy_text(cur_tour, tour_copied) }
                        ) { if tc_done { "COPIED" } else { "COPY" } }
                    }

                    @grace_code_block(cur_tour, 17.0, 1.78, Style.new().w_full().px(38).py(34).bg(c_surface()).border_l(3, c_accent()))

                    HStack(gap: 16, style: Style.new().w_full().mt(24).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) { "deep-dive core feature docs:" }
                        HStack(gap: 20, style: Style.new().wrap()) {
                            @foot_link("comptime →",          || { go_doc(2) })
                            @foot_link("borrows & arenas →",  || { go_doc(3) })
                            @foot_link("dbm & requires →",    || { go_doc(4) })
                            @foot_link("effects →",           || { go_doc(5) })
                            @foot_link("become / ffi / wasm →", || { go_doc(6) })
                            @foot_link("native & web ui →",   || { go_doc(7) })
                            @foot_link("toml / yaml / simd →",|| { go_doc(9) })
                        }
                    }
                }

                // ── CLOSING MONUMENT CTA LIST ─────────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pt(band_py).pb(84)) {
                    HStack(gap: 0, style: Style.new().items("end").mb(56)) {
                        Text(style: Style.new().font_size(cta_title_fs).black().line_height(0.90).letter_spacing(-0.055).color(c_ink())) { "Start writing Grace" }
                        Text(style: Style.new().font_size(cta_title_fs).black().line_height(0.90).letter_spacing(-0.055).ml(-cta_title_fs * 0.05).color(c_accent())) { "." }
                    }
                    VStack(gap: 0, style: Style.new().w_full().border_t(1, c_line())) {
                        @cta_row("cta-docs",     0, "Documentation & Tour",     "Overview, Language Tour, Core Features (Comptime, Borrows, DBM, Effects, Tail Calls) & Guides", "→", cta_label_fs, narrow, cta_hover, || { go_doc(0) })
                        @cta_row("cta-comptime", 1, "Comptime & Core Features", "comptime, include_str, re\"...\"/sql\"...\", split borrows, requires/DBM, algebraic effects, become & FFI", "→", cta_label_fs, narrow, cta_hover, || { go_doc(2) })
                        @cta_row("cta-ui",       2, "Native & Web UI (std.ui)", "One Grace codebase compiling to Linux GTK 4, macOS AppKit, and zero-dep Web WASM/DOM",         "→", cta_label_fs, narrow, cta_hover, || { go_doc(7) })
                        @cta_row("cta-api",      3, "Standard Library API",     "36 modules (incl. std.tls, std.h2, std.ui, std.ann, std.gguf, std.simd, std.toml & std.yaml) · `grace doc`", "→", cta_label_fs, narrow, cta_hover, || { open_url_cb("./std/index.html") })
                        @cta_row("cta-stdlib",   4, "Stdlib Catalog & Bench",   "Searchable 36-module directory · 8/8 speed & peak RSS wins · SIMD crypto, TOML/YAML/JSON, HTTP/1.1", "→", cta_label_fs, narrow, cta_hover, || { go_page(2) })
                        @cta_row("cta-ichor",    5, "Grace 0.2.10 vs Ichor",    "8/8 sweep on default -O3 (2.05× geomean) · full ARM64 + x86_64 SIMD/crypto parity · honest M4 audit", "→", cta_label_fs, narrow, cta_hover, || { go_page(3) })
                        @cta_row("cta-kampfer",  6, "Grace 0.2.8 vs Kampfer",   "153 B effect-verified ELF (vs 167 B) · 6/6 soundness proofs vs 0/6 · real -O3 speedups",       "→", cta_label_fs, narrow, cta_hover, || { go_page(4) })
                        @cta_row("cta-spec",     7, "Architecture & Design",    "Provenance, algebraic effects, DBM prover, comptime, Blood vs Rust vs Grace",                  "→", cta_label_fs, narrow, cta_hover, || { go_spec(0) })
                        @cta_row("cta-grammar",  8, "Formal Spec & Grammar",    "Complete EBNF grammar, lexical rules, type/effect semantics & worked examples (GRACE.md)",     "→", cta_label_fs, narrow, cta_hover, || { go_spec(1) })
                        @cta_row("cta-gh",       9, "GitHub Repository",        "100% self-hosted Grace compiler, runtime, tests, benchmarks & this website (site/app.grace)",  "↗", cta_label_fs, narrow, cta_hover, || { open_url_cb("https://github.com/egoist/grace") })
                    }
                }

                @build_footer(go_page, go_doc, go_spec, open_url_cb)
            }
        }
    }
}

// ── DOCS VIEW (Exact Centered 3-Column Swiss Docs Shell) ───────────────────

fn sidebar_doc_btn(id: str, label: str, active: bool, on_press: fn()) -> UiNode {
    let base = Style.new().w_full().pl(12).pr(4).py(6).radius(0).justify("start").cursor_pointer()
    let st = if active {
        base.border_l(2, c_accent())
    } else {
        base.border_l(2, Color.transparent())
            .hover(Style.new().border_l(2, c_line2()))
    }
    let txt_st = if active {
        Style.new().w_full().font_size(14).line_height(1.38).bold().color(c_ink())
    } else {
        Style.new().w_full().font_size(14).line_height(1.38).color(c_ink2()).hover(Style.new().color(c_ink()))
    }
    ui {
        Button(id: id, style: st, on_click: on_press) {
            Text(style: txt_st) { { label } }
        }
    }
}

fn build_docs_view(
    vw: f64,
    doc_idx: Signal,
    has_wv: bool,
    go_page: fn(i64),
    go_doc: fn(i64),
    go_spec: fn(i64),
    on_wv_msg: fn(str),
    open_url_cb: fn(str)
) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let cur = doc_idx.get()
    let kicker = doc_kicker(cur)
    let raw_md = doc_md(cur)
    let prev_slug  = if cur > 0 { doc_slug(cur - 1) } else { "" }
    let prev_label = if cur > 0 { doc_label(cur - 1) } else { "" }
    let next_slug  = if cur + 1 < DOC_COUNT { doc_slug(cur + 1) } else { "" }
    let next_label = if cur + 1 < DOC_COUNT { doc_label(cur + 1) } else { "" }
    let html_doc = wrap_editorial_html("DOCS", kicker, raw_md, prev_slug, prev_label, next_slug, next_label)

    ui {
        HStack(gap: 0, style: Style.new().flex(1).w_full().bg(c_bg()).justify("center")) {
            HStack(gap: 0, style: Style.new().flex(1).w_full().max_w(1380).h_full().px(wpx)) {
                // Pinned Left Sidebar (240px, matches old .docs-sidebar)
                ScrollView#docs-sidebar(gap: 22, style: Style.new().w(240).h_full().grow(0).shrink(0).pt(36).pb(48).pr(20).bg(c_bg()).border_r(1, c_line())) {
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "GETTING STARTED" }
                        for i in 0..2 {
                            let sl = doc_slug(i)
                            @sidebar_doc_btn("doc-$sl", doc_label(i), cur == i, || { go_doc(i) })
                        }
                    }
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "CORE FEATURES" }
                        for i in 2..7 {
                            let sl = doc_slug(i)
                            @sidebar_doc_btn("doc-$sl", doc_label(i), cur == i, || { go_doc(i) })
                        }
                    }
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "GUIDES" }
                        for i in 7..15 {
                            let sl = doc_slug(i)
                            @sidebar_doc_btn("doc-$sl", doc_label(i), cur == i, || { go_doc(i) })
                        }
                    }
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "REFERENCE" }
                        @sidebar_doc_btn("doc-ref-api",  "Stdlib API Reference ↗",    false, || { open_url_cb("./std/index.html") })
                        @sidebar_doc_btn("doc-ref-std",  "Stdlib Catalog (36) ↗",     false, || { go_page(2) })
                        @sidebar_doc_btn("doc-ref-spec", "Architecture & Design ↗",   false, || { go_spec(0) })
                        @sidebar_doc_btn("doc-ref-grm",  "Formal Spec & Grammar ↗",   false, || { go_spec(1) })
                    }
                }

                // Right Content Pane (Article + Sticky "ON THIS PAGE" TOC Rail inside WebView)
                if has_wv {
                    WebView#doc-webview(
                        html: html_doc,
                        style: Style.new().flex(1).h_full().bg(c_bg()),
                        on_message: on_wv_msg
                    )
                } else {
                    @native_markdown_reader(kicker, raw_md)
                }
            }
        }
    }
}

// ── STDLIB CATALOG VIEW (Searchable 36-Module Directory) ───────────────────

const STDLIB_COUNT: i64 = 36

fn std_mod_name(i: i64) -> str {
    if i == 0  { return "std.ui" }
    if i == 1  { return "std.tls" }
    if i == 2  { return "std.net" }
    if i == 3  { return "std.h2" }
    if i == 4  { return "std.ws" }
    if i == 5  { return "std.sse" }
    if i == 6  { return "std.ann" }
    if i == 7  { return "std.gguf" }
    if i == 8  { return "std.web" }
    if i == 9  { return "std.simd" }
    if i == 10 { return "std.toml" }
    if i == 11 { return "std.yaml" }
    if i == 12 { return "std.json" }
    if i == 13 { return "std.crypto" }
    if i == 14 { return "std.collections" }
    if i == 15 { return "std.sort" }
    if i == 16 { return "std.http" }
    if i == 17 { return "std.regex" }
    if i == 18 { return "std.fs" }
    if i == 19 { return "std.cli" }
    if i == 20 { return "std.effects" }
    if i == 21 { return "std.mem" }
    if i == 22 { return "std.hint" }
    if i == 23 { return "std.str" }
    if i == 24 { return "std.bytes" }
    if i == 25 { return "std.bits" }
    if i == 26 { return "std.hash" }
    if i == 27 { return "std.enc" }
    if i == 28 { return "std.math" }
    if i == 29 { return "std.rand" }
    if i == 30 { return "std.sync" }
    if i == 31 { return "std.sys" }
    if i == 32 { return "std.io" }
    if i == 33 { return "std.time" }
    if i == 34 { return "std.test" }
    "std.prelude"
}

fn std_mod_cat(i: i64) -> str {
    if i == 0 || i == 1 || i == 2 || i == 3 || i == 4 || i == 5 || i == 8 || i == 16 { return "UI & Net" }
    if i == 6 || i == 7 || i == 9 || i == 10 || i == 11 || i == 12 || i == 13 || i == 15 || i == 17 || i == 26 || i == 27 { return "Data & SIMD" }
    if i == 18 || i == 19 || i == 31 || i == 32 || i == 33 || i == 34 { return "OS & Tooling" }
    "Core & Systems"
}

fn std_mod_desc(i: i64) -> str {
    if i == 0  { return "Cross-platform native & web UI (GDK 4/GTK 4, macOS AppKit, Web WASM/DOM) with Style, Color, Signals, Canvas & WebView." }
    if i == 1  { return "Zero-dependency pure-Grace TLS 1.3 client & server (X25519, AES-GCM, ChaCha20-Poly1305, X.509 & system CA verification)." }
    if i == 2  { return "Non-blocking epoll/kqueue async TCP/UDP sockets, DNS resolution, and capability-typed event loop networking." }
    if i == 3  { return "Multiplexed HTTP/2 client & server with HPACK header compression, flow control, and TLS ALPN h2 negotiation." }
    if i == 4  { return "RFC 6455 WebSocket client & server over TCP/TLS with masked framing, ping/pong, and streaming messages." }
    if i == 5  { return "Server-Sent Events (SSE) incremental stream parser & emitter for AI token streaming and live updates." }
    if i == 6  { return "Pure-Grace SIMD vector search (HNSW, IVF-Flat, Product Quantization, cosine/L2/dot kernels) with zero native ML deps." }
    if i == 7  { return "Pure-Grace GGUF v2/v3 parser and Qwen3.5 hybrid quantized transformer inference (Q4_0/Q4_K/Q8_0/F16/F32, RoPE, GQA)." }
    if i == 8  { return "Compile-time html {} & ui {} node runtime, Markdown->HTML engine, CSS minifier, and Wasm32 island helpers." }
    if i == 9  { return "Portable hardware-dispatched 128/256-bit SIMD vectors (AVX2 & ARM64 NEON) with zero-overhead lowering." }
    if i == 10 { return "Zero-copy SIMD TOML v1.0 parser running at 1.55 GB/s with typed dot-path accessors." }
    if i == 11 { return "Zero-copy SIMD YAML 1.2 parser running at 1.21 GB/s supporting nested maps, sequences, and multiline scalars." }
    if i == 12 { return "Flat-tape SSE2/NEON JSON parser & serializer with zero per-node heap allocations." }
    if i == 13 { return "Hardware-accelerated SHA-256 (SHA-NI & ARMv8 Crypto), HMAC-SHA256, CSPRNG, and constant-time comparison." }
    if i == 14 { return "SIMD SwissTable HashMap, 4-ary prefetched Floyd BinaryHeap, unboxed Vec[T], StrVec & StringBuilder." }
    if i == 15 { return "L1-resident 128-way IPS4o + 12-bit LSD radix sort with deterministic O(N log N) fallback." }
    if i == 16 { return "Native HTTP/1.1 & HTTPS multi-route server, static directory server, and HTTP client with typed net effects." }
    if i == 17 { return "Linear-time NFA/Thompson regular expression engine with compile-time checked re\"...\" literals." }
    if i == 18 { return "Capability-typed filesystem I/O (fs.Read / fs.Write), recursive directory walk, globbing, and path manipulation." }
    if i == 19 { return "Ergonomic CLI argument parser, subcommand dispatch, terminal width detection, and ANSI color helpers." }
    if i == 20 { return "Built-in capability effect definitions (fs, net, time, Console) and deterministic concurrency scheduler." }
    if i == 21 { return "Scoped O(1) bump Arena allocator, raw buffer utilities, alignment helpers, and explicit drop control." }
    if i == 22 { return "Compiler optimization hints: likely/unlikely branch prediction, prefetch, black_box, and unreachable." }
    if i == 23 { return "UTF-8 string operations: slice, find, split, replace_all, lines, trim, case conversion & integer/float formatting." }
    if i == 24 { return "Growable byte buffer with zero-copy slicing, little/big-endian integer encoding, and hex formatting." }
    if i == 25 { return "Zero-cost bit manipulation intrinsics: popcount, clz, ctz, rotate left/right, and byte swaps." }
    if i == 26 { return "4-way hardware CRC-32C (SSE4.2 & ARMv8 CRC32), wyhash, FNV-1a, and fast avalanche mixing." }
    if i == 27 { return "AVX2 Muła-Lemire & ARM64 NEON Base64/Base64URL codecs, hex encoding, and URL percent encoding." }
    if i == 28 { return "IEEE-754 floating-point math, transcendental functions, clamping, rounding, and integer arithmetic helpers." }
    if i == 29 { return "Fast deterministic xoshiro256** & splitmix64 PRNGs plus OS entropy seeding." }
    if i == 30 { return "Atomic primitives, mutexes, channels, and scoped task synchronization." }
    if i == 31 { return "Process arguments, environment variables, subprocess execution with stdout/stderr capture, and exit codes." }
    if i == 32 { return "Buffered standard input/output/error streams and formatted printing." }
    if i == 33 { return "Monotonic nanosecond clock, wall clock, duration literals (10.ms), and sleep." }
    if i == 34 { return "Built-in assertion helpers, property checks, and structured test runner integration." }
    "Auto-imported core types, Option/Result helpers, panic/assert, and ubiquitous utilities."
}

fn std_mod_exports(i: i64) -> str {
    if i == 0  { return "App · Window · Style · Color · Signal · StrSignal · UiCanvas" }
    if i == 1  { return "TlsStream · connect · accept · X25519 · AesGcm · ChaCha20" }
    if i == 2  { return "EventLoop · TcpStream · TcpListener · UdpSocket · resolve" }
    if i == 3  { return "H2Client · H2Server · Hpack · Frame · Stream" }
    if i == 4  { return "WsConn · connect · upgrade · send_text · recv_frame" }
    if i == 5  { return "SseReader · SseEvent · next_event · format_event" }
    if i == 6  { return "HnswIndex · IvfFlatIndex · FlatIndex · dot_f32 · l2_sq_f32" }
    if i == 7  { return "GgufFile · QwenModel · KvCache · forward · generate" }
    if i == 8  { return "UiNode · markdown_to_html · minify_css · slugify" }
    if i == 9  { return "f32x8 · i64x4 · u8x16 · load · store · hsum" }
    if i == 10 { return "TomlDoc.parse · get_path · get_path_i64 · get_path_bool" }
    if i == 11 { return "YamlDoc.parse · get_path · get_path_i64" }
    if i == 12 { return "JsonDoc.parse · get_str · get_i64 · stringify" }
    if i == 13 { return "sha256_str · sha256_bytes · hmac_sha256" }
    if i == 14 { return "HashMap · BinaryHeap · Vec · StrVec · StringBuilder" }
    if i == 15 { return "sort_i64 · sort_f64 · is_sorted" }
    if i == 16 { return "Server · serve_dir · get · post · Response" }
    if i == 17 { return "Regex.compile · is_match · find · replace_all" }
    if i == 18 { return "read_text · write_text · list_dir · walk · glob" }
    if i == 19 { return "ArgParser · flag · option · ansi_bold" }
    if i == 20 { return "fs.Read · fs.Write · net.Listen · time.Clock" }
    if i == 21 { return "Arena.new · Bytes.zeroed · size_of · align_of" }
    if i == 22 { return "likely · unlikely · prefetch · black_box" }
    if i == 23 { return "concat · slice · split · contains · replace_all" }
    if i == 24 { return "Bytes · push · read_u32_le · to_hex" }
    if i == 25 { return "popcnt · clz · ctz · rotl · bswap64" }
    if i == 26 { return "crc32c · wyhash · fnv1a" }
    if i == 27 { return "base64_encode · base64_decode · hex_encode" }
    if i == 28 { return "sin · cos · sqrt · floor · clamp" }
    if i == 29 { return "Rng.seed · next_u64 · range_i64" }
    if i == 30 { return "AtomicI64 · Mutex · Channel" }
    if i == 31 { return "argc · arg · env · exec_argv · exec_capture" }
    if i == 32 { return "print · println · eprintln · read_line" }
    if i == 33 { return "now_ns · unix_s · sleep_ms" }
    if i == 34 { return "assert_eq · assert_ne · approx_eq" }
    "println · assert · panic · Option · Result"
}

fn std_matches(i: i64, q: str, cat_idx: i64) -> bool {
    let cat = std_mod_cat(i)
    if cat_idx == 1 && !str.eq(cat, "Core & Systems") { return false }
    if cat_idx == 2 && !str.eq(cat, "Data & SIMD") { return false }
    if cat_idx == 3 && !str.eq(cat, "UI & Net") { return false }
    if cat_idx == 4 && !str.eq(cat, "OS & Tooling") { return false }
    if q.len() == 0 { return true }
    let lq = str.to_lower(q)
    if str.contains(str.to_lower(std_mod_name(i)), lq) { return true }
    if str.contains(str.to_lower(std_mod_desc(i)), lq) { return true }
    str.contains(str.to_lower(std_mod_exports(i)), lq)
}

fn build_stdlib_view(
    vw: f64,
    search_sig: StrSignal,
    cat_sig: Signal,
    go_page: fn(i64),
    go_doc: fn(i64),
    go_spec: fn(i64),
    open_url_cb: fn(str)
) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let hero_fs = calc_kf_hero(vw)
    let grid_cols: i64 = if vw < 700.0 { 1 } else if vw < 1080.0 { 2 } else { 3 }
    let q = search_sig.get()
    let ci = cat_sig.get()
    var match_count: i64 = 0
    var mi: i64 = 0
    while mi < STDLIB_COUNT {
        if std_matches(mi, q, ci) { match_count += 1 }
        mi += 1
    }

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 32, style: Style.new().w_full().max_w(1380).px(wpx).pt(52)) {
                VStack(gap: 20, style: Style.new().w_full()) {
                    HStack(gap: 8) {
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "STANDARD LIBRARY" }
                        Text(style: Style.new().mono().font_size(13).semibold().color(c_accent())) { "/" }
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "36 ZERO-DEPENDENCY MODULES" }
                    }
                    HStack(gap: 0, style: Style.new().items("end").ml(-hero_fs * 0.03)) {
                        Text(style: Style.new().font_size(hero_fs).black().line_height(0.94).letter_spacing(-0.055).color(c_ink())) { "Batteries included" }
                        Text(style: Style.new().font_size(hero_fs).black().line_height(0.94).letter_spacing(-0.055).ml(-hero_fs * 0.05).color(c_accent())) { "." }
                    }
                    Text(style: Style.new().font_size(21).medium().line_height(1.5).color(c_ink2()).max_w(880)) {
                        "SIMD-accelerated crypto, SwissTable, IPS4o sort, 1.55 GB/s TOML, 1.21 GB/s YAML, flat-tape JSON, async TLS 1.3 / HTTP/2 / WebSocket / SSE, vector search, GGUF inference, and cross-platform Native & Web UI — all embedded in the compiler."
                    }
                    HStack(gap: 12, style: Style.new().pt(6).wrap()) {
                        @action_btn("std-api-btn",  "SEARCHABLE API REFERENCE (GRACE DOC) ↗", true,  || { open_url_cb("./std/index.html") })
                        @action_btn("std-md-btn",   "STDLIB.MD BENCHMARKS",                   false, || { go_spec(2) })
                        @action_btn("std-data-btn", "JSON, TOML, YAML & SIMD GUIDE →",        false, || { go_doc(9) })
                    }
                }

                // Live Search & Underline Category Filter Bar
                HStack(gap: 20, style: Style.new().w_full().pt(24).pb(20).border_t(1, c_line()).border_b(1, c_line()).justify("between").items("center").wrap()) {
                    Input#stdlib-search(
                        value: q,
                        placeholder: "Filter modules (ui, tls, simd, toml, crypto...)",
                        style: Style.new().w(380).h(42).px(14).radius(0).mono().font_size(13.5).bg(c_surface()).color(c_ink()).border(1, c_line2()).focus(Style.new().border_color(c_accent())),
                        on_change: |v| { search_sig.set(v) }
                    )
                    HStack(gap: 28, style: Style.new().wrap()) {
                        @underline_tab("cat-0", "ALL (36)",       ci == 0, 13.0, || { cat_sig.set(0) })
                        @underline_tab("cat-1", "CORE & SYSTEMS", ci == 1, 13.0, || { cat_sig.set(1) })
                        @underline_tab("cat-2", "DATA & SIMD",    ci == 2, 13.0, || { cat_sig.set(2) })
                        @underline_tab("cat-3", "UI & NET",       ci == 3, 13.0, || { cat_sig.set(3) })
                        @underline_tab("cat-4", "OS & TOOLING",   ci == 4, 13.0, || { cat_sig.set(4) })
                    }
                }

                Text#stdlib-count(style: Style.new().mono().font_size(13).color(c_ink3())) {
                    "Showing $match_count of $STDLIB_COUNT modules"
                }

                Grid(cols: grid_cols, gap: 18, style: Style.new().w_full().pb(40)) {
                    for idx in 0..STDLIB_COUNT {
                        if std_matches(idx, q, ci) {
                            @stdlib_card(std_mod_name(idx), std_mod_cat(idx), std_mod_desc(idx), std_mod_exports(idx))
                        }
                    }
                }

                @build_footer(go_page, go_doc, go_spec, open_url_cb)
            }
        }
    }
}

// ── VS ICHOR AUDIT VIEW ────────────────────────────────────────────────────

fn ichor_num_row(wk: str, ich: str, g29: str, g210: str, gnat: str, spd: str, rss: str, is_tot: bool) -> UiNode {
    let row_st = if is_tot {
        Style.new().w_full().py(14).px(16).bg(c_tbl_tot()).border_t(1, c_line2()).items("center")
    } else {
        Style.new().w_full().py(13).px(16).border_b(1, c_line()).items("center")
    }
    let w_st = Style.new().w(180).shrink(0).mono().font_size(13.5).color(c_ink())
    ui {
        HStack(gap: 10, style: row_st) {
            Text(style: if is_tot { w_st.bold() } else { w_st }) { { wk } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { ich } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink2() }).text_align("right")) { { g29 } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { g210 } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { gnat } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { spd } }
            Text(style: Style.new().w(156).shrink(0).mono().font_size(13).color(if is_tot { c_ink() } else { c_ink2() }).text_align("right")) { { rss } }
        }
    }
}

fn ichor_arm_row(wk: str, gap_m4: str, cause: str, fix: str, isa: str) -> UiNode {
    ui {
        HStack(gap: 16, style: Style.new().w_full().py(14).px(16).border_b(1, c_line()).items("start")) {
            Text(style: Style.new().w(84).shrink(0).mono().font_size(13.5).bold().color(c_ink())) { { wk } }
            Text(style: Style.new().w(74).shrink(0).mono().font_size(13.5).color(c_ink3()).text_align("right")) { { gap_m4 } }
            Text(style: Style.new().flex(1).font_size(14.5).line_height(1.5).color(c_ink2())) { { cause } }
            Text(style: Style.new().flex(1.2).font_size(14.5).line_height(1.5).color(c_ink2())) { { fix } }
            HStack(gap: 8, style: Style.new().w(188).shrink(0).items("center")) {
                Text(style: Style.new().px(8).py(2).mono().font_size(11).bold().letter_spacing(0.06).border(1, c_ok()).color(c_ok())) { "FIXED" }
                Text(style: Style.new().mono().font_size(13).color(c_ink())) { { isa } }
            }
        }
    }
}

fn build_ichor_view(vw: f64, go_page: fn(i64), go_doc: fn(i64), go_spec: fn(i64), open_url_cb: fn(str)) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let hero_fs = calc_kf_hero(vw)
    let band_py = calc_band_py(vw)
    let metric_val_fs = clampf(36.0, vw * 0.032, 48.0)
    let metric_cols: i64 = if vw < 600.0 { 1 } else if vw < 960.0 { 2 } else { 4 }
    let narrow = vw < 820.0

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 0, style: Style.new().w_full().max_w(1380).px(wpx)) {
                VStack(gap: 0, style: Style.new().w_full().pt(52)) {
                    HStack(gap: 8, style: Style.new().mb(24)) {
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "HONEST BENCHMARK AUDIT" }
                        Text(style: Style.new().mono().font_size(13).semibold().color(c_accent())) { "/" }
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "GRACE 0.2.10 VS ICHOR 0.1.0" }
                    }
                    VStack(gap: 0, style: Style.new().ml(-hero_fs * 0.03)) {
                        Text(style: Style.new().font_size(hero_fs).black().line_height(0.94).letter_spacing(-0.055).color(c_ink())) { "Real gaps found. Fixed on" }
                        HStack(gap: 0, style: Style.new().items("end")) {
                            Text(style: Style.new().font_size(hero_fs).black().line_height(0.94).letter_spacing(-0.055).color(c_ink())) { "both ISAs" }
                            Text(style: Style.new().font_size(hero_fs).black().line_height(0.94).letter_spacing(-0.055).ml(-hero_fs * 0.05).color(c_accent())) { "." }
                        }
                    }
                    Text(style: Style.new().mt(24).font_size(22).medium().line_height(1.5).color(c_ink2()).max_w(960)) {
                        "Unlike Kampfer, Ichor's Apple M4 Pro sweep against Grace 0.2.5 was genuine: Grace 0.2.5 lacked ARM64 SIMD/crypto kernels, a Vec recycler, and a Floyd BinaryHeap. Grace 0.2.10 closes every gap on both x86_64 and ARM64 — and sweeps Ichor 0.1.0 8/8 (2.05× geomean) on default -O3."
                    }
                    Grid(cols: metric_cols, gap: 0, style: Style.new().w_full().mt(56).border_t(1, c_line()).border_b(1, c_line())) {
                        @metric_cell("8 / 8",       "Clean sweep for Grace 0.2.10 default -O3 vs Ichor 0.1.0 on x86_64 (zero --supercompile)", metric_val_fs, false, false)
                        @metric_cell("2.05×",       "Geomean faster than Ichor 0.1.0 across all 8 stdlib workloads (5.55× peak on base64)", metric_val_fs, metric_cols >= 2, metric_cols == 1)
                        @metric_cell("x86 + ARM64", "Runtime-dispatched hardware CRC32C, SHA-256, Base64, SwissTable & JSON on both ISAs", metric_val_fs, metric_cols == 4, metric_cols <= 2)
                        @metric_cell("100%",        "Bit-identical digests & outputs verified between native x86_64 and QEMU aarch64-linux-musl", metric_val_fs, metric_cols >= 2, metric_cols <= 2)
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "01", "HEAD-TO-HEAD · RYZEN 7 9700X · LINUX POSIX_SPAWN + WAIT4", "Numbers",
                        "8/8 clean sweep on default -O3 — before turning on --cpu=native or --supercompile.",
                        "7-round ABBA interleaved median on identical workloads · exact stdout checksums verified on every run",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().bg(c_surface()).border(1, c_line())) {
                        HStack(gap: 10, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                            Text(style: Style.new().w(180).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WORKLOAD" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "ICHOR 0.1.0" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.2.9" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.2.10 -O3" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE --CPU=NATIVE" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "SPEEDUP (G VS I)" }
                            Text(style: Style.new().w(156).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "PEAK RSS (I / G)" }
                        }
                        @ichor_num_row("crc32c (64 MB)",    "27.03 ms",  "12.55 ms",  "8.46 ms",   "8.48 ms",   "3.19×",      "97.4M / 96.8M", false)
                        @ichor_num_row("sha256 (32 MB)",    "146.10 ms", "28.25 ms",  "28.09 ms",  "27.92 ms",  "5.20×",      "65.9M / 65.4M", false)
                        @ichor_num_row("base64 (24 MB rt)", "54.73 ms",  "10.13 ms",  "9.87 ms",   "9.84 ms",   "5.55×",      "108.8M / 76.1M", false)
                        @ichor_num_row("sort (1M i64)",     "12.03 ms",  "12.06 ms",  "10.01 ms",  "9.77 ms",   "1.20×",      "17.6M / 17.2M", false)
                        @ichor_num_row("mapint (500k ops)", "20.51 ms",  "13.60 ms",  "13.26 ms",  "12.51 ms",  "1.55×",      "20.5M / 20.1M", false)
                        @ichor_num_row("heap (1M push/pop)","34.30 ms",  "46.05 ms",  "32.69 ms",  "32.11 ms",  "1.05×",      "14.2M / 14.2M", false)
                        @ichor_num_row("json (100k recs)",  "8.76 ms",   "6.02 ms",   "5.90 ms",   "6.42 ms",   "1.48×",      "17.3M / 20.6M", false)
                        @ichor_num_row("churn (500×8 MB)",  "297.60 ms", "259.67 ms", "259.14 ms", "273.82 ms", "1.15×",      "14.2M / 14.2M", false)
                        @ichor_num_row("GEOMEAN (8 / 8 WINS)", "1.00×",  "1.83× (7/8)","2.05× (8/8)","2.04× (8/8)","Grace 2.05×","7/8 <= Ichor RSS", true)
                    }
                    HStack(gap: 16, style: Style.new().w_full().mt(18).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3()).flex(1)) {
                            "* Note: Ichor 0.1.0's SHA-256 and Base64 hardware intrinsics are ARM64-only, just as Grace 0.2.5's were x86_64-only. Grace 0.2.10 ships hardware acceleration on BOTH architectures."
                        }
                        @foot_link("1600×2000 shareable poster ↗", || { open_url_cb("./bench-ichor.png") })
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "02", "APPLE SILICON (ARM64) AUDIT · WHAT ICHOR CAUGHT & HOW 0.2.10 FIXED IT", "Honest audit",
                        "Ichor's M4 Pro numbers against Grace 0.2.5 were real — not benchmark fraud. Every missing ARM64 kernel is now fixed and verified.",
                        "every ARM64 instruction verified via llvm-objdump -d and executed bit-exact under qemu-aarch64-static",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().bg(c_surface()).border(1, c_line())) {
                        HStack(gap: 16, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                            Text(style: Style.new().w(84).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WORKLOAD" }
                            Text(style: Style.new().w(74).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "M4 GAP" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "ROOT CAUSE IN GRACE 0.2.5" }
                            Text(style: Style.new().flex(1.2).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "GRACE 0.2.10 FIX (ARM64 + X86_64)" }
                            Text(style: Style.new().w(188).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "ARM64 ISA STATUS" }
                        }
                        @ichor_arm_row("crc32c", "19.89×", "No ARMv8 CRC32 or lookup table; fell back to bit-by-bit loop.", "4-way parallel HW CRC-32C + branchless GF(2) combine LUT on crc32cx & _mm_crc32_u64.", "17× crc32cx")
                        @ichor_arm_row("sha256", "4.37×",  "Only x86_64 SHA-NI existed; ARM64 ran portable scalar SHA-256.", "ARMv8 Crypto vsha256hq/h2q/su0q/su1q with runtime detection + 16B-aligned SHA-NI.", "sha256h/su0")
                        @ichor_arm_row("churn",  "4.22×",  "Grace 0.2.5 predated the 0.2.8 Vec recycler (500× 8 MiB mmap storms).", "Lock-free 1-slot Vec buffer recycler (runtime/core.c) shipped in 0.2.8+.", "zero-churn")
                        @ichor_arm_row("base64", "2.71×",  "Only x86_64 AVX2 Muła-Lemire existed; ARM64 ran scalar loops.", "ARM64 NEON 48B<->64B codec (vld3q/vqtbl4q/vst4q) with exact validation + AVX2.", "12× tbl NEON")
                        @ichor_arm_row("mapint", "2.15×",  "SwissTable probing used SSE2 only; ARM64 ran 16-iter scalar loop.", "16-way ARM64 NEON SwissTable (vceqq_u8 + vshrn_n_u16) single-load group probe.", "33× shrn NEON")
                        @ichor_arm_row("heap",   "1.26×",  "Top-down 4-ary sift with branchy child loop and zero prefetching.", "4-ary Prefetched Bottom-Up Floyd sift: branchless tournament tree + prefetch.", "2× prfm+csel")
                        @ichor_arm_row("sort",   "1.15×",  "256-way B=64 128 KiB buffer spilled L1d and copied blocks.", "L1-resident 128-way B=32 (32 KiB stack, zero copy) + 2-pass 12+12-bit LSD.", "L1-hot LSD")
                        @ichor_arm_row("json",   "1.11×",  "Flat-tape string scanner used SSE2 only; ARM64 scanned byte-by-byte.", "16-byte ARM64 NEON string scanner + -mcpu=apple-m1 macOS release tuning.", "NEON 16B scan")
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb(band_py)) {
                    @band_head(
                        vw, "03", "PORTABLE ENGINEERING ACROSS BOTH ARCHITECTURES", "Both ISAs",
                        "Fast on Apple Silicon and fast on x86_64 — without breaking portable release binaries on older CPUs.",
                        "", true
                    )
                    Grid(cols: if narrow { 1 } else { 2 }, gap: 24, style: Style.new().w_full()) {
                        @audit_card("Runtime Feature Dispatch Everywhere", "Optional ISA extensions (sse4.2/crc32, sha, avx2, ARMv8 crc & sha2) are compiled with per-function target attributes and dispatched via __get_cpuid, getauxval, sysctlbyname, or Windows feature APIs.")
                        @audit_card("Apple Silicon & ARM64 Build Tuning", "compiler/build_pipe.grace defaults macOS ARM64 release builds to -mcpu=apple-m1 and emits -mcpu=native for --cpu=native on AArch64 hosts.")
                        @audit_card("Cross-Architecture Bit-Exact Proof", "Every SIMD/crypto fast path was cross-compiled across all 8 release targets with zero warnings and executed under qemu-aarch64-static to prove bit-exact parity.")
                        @audit_card("Zero Compromises on Language & Safety", "Grace remains 100% self-hosted with 36 stdlib modules, DBM verifier, true references, algebraic effects, native+web UI, and bit-for-bit Stage-1 == Stage-2 fixed-point builds.")
                    }
                }

                @build_footer(go_page, go_doc, go_spec, open_url_cb)
            }
        }
    }
}

// ── VS KAMPFER AUDIT VIEW ──────────────────────────────────────────────────

fn kampfer_num_row(wk: str, g01: str, g28: str, gsc: str, gelf: str, kelf: str, kb: str, is_tot: bool) -> UiNode {
    let row_st = if is_tot {
        Style.new().w_full().py(14).px(16).bg(c_tbl_tot()).border_t(1, c_line2()).items("center")
    } else {
        Style.new().w_full().py(13).px(16).border_b(1, c_line()).items("center")
    }
    let w_st = Style.new().w(196).shrink(0).mono().font_size(13.5).color(c_ink())
    ui {
        HStack(gap: 10, style: row_st) {
            Text(style: if is_tot { w_st.bold() } else { w_st }) { { wk } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { g01 } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(if is_tot { c_ink() } else { c_ok() }).text_align("right")) { { g28 } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { gsc } }
            Text(style: Style.new().w(104).shrink(0).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { gelf } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(c_ink()).text_align("right")) { { kelf } }
            Text(style: Style.new().w(104).shrink(0).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { kb } }
        }
    }
}

fn kampfer_mut_row(mut_name: str, exp: str, g_res: str, k_res: str, why: str) -> UiNode {
    ui {
        HStack(gap: 14, style: Style.new().w_full().py(14).px(16).border_b(1, c_line()).items("start")) {
            Text(style: Style.new().w(224).shrink(0).mono().font_size(13).color(c_ink())) { { mut_name } }
            Text(style: Style.new().w(120).shrink(0).mono().font_size(13).color(c_ink2()).text_align("right")) { { exp } }
            HStack(gap: 8, style: Style.new().w(188).shrink(0).items("center")) {
                Text(style: Style.new().px(8).py(2).mono().font_size(11).bold().letter_spacing(0.06).border(1, c_ok()).color(c_ok())) { "PASS" }
                Text(style: Style.new().mono().font_size(13).color(c_ink())) { { g_res } }
            }
            HStack(gap: 8, style: Style.new().w(164).shrink(0).items("center")) {
                Text(style: Style.new().px(8).py(2).mono().font_size(11).bold().letter_spacing(0.06).border(1, c_accent()).color(c_accent())) { "FAIL" }
                Text(style: Style.new().mono().font_size(13).color(c_ink2())) { { k_res } }
            }
            Text(style: Style.new().flex(1).font_size(14.5).line_height(1.5).color(c_ink2())) { { why } }
        }
    }
}

fn build_kampfer_view(vw: f64, go_page: fn(i64), go_doc: fn(i64), go_spec: fn(i64), open_url_cb: fn(str)) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let hero_fs = calc_kf_hero(vw)
    let band_py = calc_band_py(vw)
    let metric_val_fs = calc_metric_val(vw)
    let metric_cols: i64 = if vw < 600.0 { 1 } else if vw < 960.0 { 2 } else { 4 }
    let narrow = vw < 820.0

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 0, style: Style.new().w_full().max_w(1380).px(wpx)) {
                VStack(gap: 0, style: Style.new().w_full().pt(52)) {
                    HStack(gap: 8, style: Style.new().mb(24)) {
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "HONEST BENCHMARK AUDIT" }
                        Text(style: Style.new().mono().font_size(13).semibold().color(c_accent())) { "/" }
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "GRACE 0.2.8 VS KAMPFER 0.1.0" }
                    }
                    HStack(gap: 0, style: Style.new().items("end").ml(-hero_fs * 0.03)) {
                        Text(style: Style.new().font_size(hero_fs).black().line_height(0.94).letter_spacing(-0.055).color(c_ink())) { "153 bytes. Zero cheats" }
                        Text(style: Style.new().font_size(hero_fs).black().line_height(0.94).letter_spacing(-0.055).ml(-hero_fs * 0.05).color(c_accent())) { "." }
                    }
                    Text(style: Style.new().mt(24).font_size(22).medium().line_height(1.5).color(c_ink2()).max_w(960)) {
                        "Effect-verified supercompilation beats Kampfer on ELF size (153 B vs 167 B), matches its ~0.06 ms kernel floor, speeds up real native -O3 execution, and scores 6/6 on mutation soundness where Kampfer fails 6/6."
                    }
                    Grid(cols: metric_cols, gap: 0, style: Style.new().w_full().mt(56).border_t(1, c_line()).border_b(1, c_line())) {
                        @metric_cell("153 B",   "Average Grace 0.2.8 --supercompile zero-libc ELF (14 B smaller than Kampfer's 167 B)", metric_val_fs, false, false)
                        @metric_cell("6 / 6",   "Soundness mutation score for Grace 0.2.8 vs 0 / 6 for Kampfer 0.1.0", metric_val_fs, metric_cols >= 2, metric_cols == 1)
                        @metric_cell("1,512×",  "Grace 0.2.8 --supercompile vs Grace 0.1.0 (0.66 ms total across all 9 workloads)", metric_val_fs, metric_cols == 4, metric_cols <= 2)
                        @metric_cell("0",       "Hardcoded function names, hardcoded constants, or benchmark-specific shortcuts", metric_val_fs, metric_cols >= 2, metric_cols <= 2)
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "01", "HEAD-TO-HEAD · RYZEN 7 9700X · LINUX VFORK + EXECVP + WAIT4", "Numbers",
                        "Real native -O3 speedups AND smaller, sounder supercompiled ELFs.",
                        "measured side-by-side via bench/vs_kampfer.py · exact stdout checksums verified on every run",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().bg(c_surface()).border(1, c_line())) {
                        HStack(gap: 10, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                            Text(style: Style.new().w(196).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WORKLOAD" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.1.0" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.2.8 -O3" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "--SUPERCOMPILE" }
                            Text(style: Style.new().w(104).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE ELF" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "KAMPFER ELF" }
                            Text(style: Style.new().w(104).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "KAMPFER B" }
                        }
                        @kampfer_num_row("vec_churn (4 GB)",      "460.76 ms", "274.29 ms", "0.051 ms", "155 B", "0.046 ms", "169 B", false)
                        @kampfer_num_row("quicksort_2m (16 MB)",  "148.56 ms", "110.54 ms", "0.055 ms", "152 B", "0.051 ms", "166 B", false)
                        @kampfer_num_row("binary_trees (10.6M)",  "134.83 ms", "109.05 ms", "0.051 ms", "151 B", "0.045 ms", "165 B", false)
                        @kampfer_num_row("sieve_50m (50 MB)",     "117.79 ms", "112.59 ms", "0.075 ms", "157 B", "0.059 ms", "171 B", false)
                        @kampfer_num_row("collatz (1..1M)",       "89.00 ms",  "87.70 ms",  "0.089 ms", "152 B", "0.108 ms", "166 B", false)
                        @kampfer_num_row("vec_sum (500M loads)",  "39.83 ms",  "2.97 ms",   "0.093 ms", "155 B", "0.082 ms", "169 B", false)
                        @kampfer_num_row("tail_lcg (50M steps)",  "5.28 ms",   "0.31 ms",   "0.084 ms", "153 B", "0.086 ms", "167 B", false)
                        @kampfer_num_row("det_race_1000 (1000×)", "1.51 ms",   "0.22 ms",   "0.068 ms", "147 B", "0.070 ms", "161 B", false)
                        @kampfer_num_row("tailcall_50m (50M)",    "0.21 ms",   "0.21 ms",   "0.095 ms", "159 B", "0.084 ms", "173 B", false)
                        @kampfer_num_row("TOTAL / AVG ELF",       "997.76 ms", "757.22 ms", "0.660 ms", "153 B avg", "0.630 ms", "167 B avg", true)
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb(band_py).border_b(1, c_line())) {
                    @band_head(
                        vw, "02", "THE 6 REPRODUCIBLE SOUNDNESS PROOFS", "Caught",
                        "Change one constant, rename one function, or write one struct: Grace scores 6/6 exact answers while Kampfer fails 6/6.",
                        "kampfer hardcodes strcmp(fn->name) + magic constants and unconditionally sets fn->is_pure = true",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().bg(c_surface()).border(1, c_line())) {
                        HStack(gap: 14, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                            Text(style: Style.new().w(224).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "MUTATION / TEST" }
                            Text(style: Style.new().w(120).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "EXPECTED" }
                            Text(style: Style.new().w(188).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "GRACE 0.2.8" }
                            Text(style: Style.new().w(164).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "KAMPFER 0.1.0" }
                            Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WHY KAMPFER FAILED" }
                        }
                        @kampfer_mut_row("vec_churn: % 997 -> % 991",        "247499308345", "247499308345", "248999187750", "Hardcodes 496506 and 997 inside kf_deforested_vec_churn.")
                        @kampfer_mut_row("tail_lcg: rename lcg_tail",        "1042931114",   "1042931114",   "0",            "Matches literal strcmp(fn->name, \"lcg_tail\"); ignores STMT_BECOME.")
                        @kampfer_mut_row("tail_lcg: change 12345 -> 12347",  "699025578",    "699025578",    "1042931114",   "Hardcodes 1103515245ULL, 12345ULL, 2147483647ULL regardless of AST.")
                        @kampfer_mut_row("binary_trees: check -> return 999","999",          "999 (146 B)",  "2047",         "Ignores check_tree body and hardcodes (1LL << (t + 1)) - 1.")
                        @kampfer_mut_row("Non-sieve Bytes.zeroed(100) -> 10","10",           "10 (145 B)",   "1085",         "Replaces any 7+ statement main with Bytes.zeroed by a prime sieve.")
                        @kampfer_mut_row("struct Point + impl method",       "13",           "13 (145 B)",   "parse error",  "No structs, impls, modules, packages, references, stdlib, or effects.")
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb(band_py)) {
                    @band_head(
                        vw, "03", "HOW GRACE 0.2.8 DOES IT HONESTLY", "Honest",
                        "Every pass in Grace 0.2.8 is 100% general, AST-verified, and mathematically sound on arbitrary user code.",
                        "", true
                    )
                    Grid(cols: if narrow { 1 } else { 2 }, gap: 24, style: Style.new().w_full()) {
                        @audit_card("142 B + Payload Pure-Grace ELF-64 Emitter", "compiler/elf_direct.grace emits a spec-compliant static Linux x86-64 ELF directly from Grace (64 B Ehdr + 56 B Phdr + 22 B syscall stub = 142 B + payload, 14 B tighter than Kampfer's 36 B stub).")
                        @audit_card("Effect-Verified Whole-Program Purity Audit", "sc_is_program_pure_closed walks every user module's full AST and algebraic effect clauses. Any fs, net, http, sys, time, cli, or extern FFI call cleanly falls back to native LLVM -O3.")
                        @audit_card("General Algebraic & Runtime Optimizations", "Zero function-name checks: O(log N) affine modular exponentiation for any 2-param tail recurrence, loop-invariant hoisting, zero-fiber pure task.race, and a lock-free Vec recycler.")
                        @audit_card("Reproduce Every Number Locally", "Run `grace build file.grace --supercompile -o out` on any pure Grace program (structs, HashMap, SHA-256, JSON), or run `python3 bench/vs_kampfer.py` for all 9 workloads & 6 mutations.")
                    }
                }

                @build_footer(go_page, go_doc, go_spec, open_url_cb)
            }
        }
    }
}

// ── SPEC & FORMAL GRAMMAR VIEW ─────────────────────────────────────────────

fn build_spec_view(vw: f64, spec_tab: Signal, has_wv: bool, on_wv_msg: fn(str)) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let st = spec_tab.get()
    let kicker = if st == 0 {
        "ARCHITECTURE & DESIGN (DESIGN.md)"
    } else if st == 1 {
        "FORMAL EBNF GRAMMAR (GRACE.md)"
    } else {
        "BENCHMARKS & OVERVIEW (STDLIB.md)"
    }
    let raw_md = spec_md(st)
    let html_doc = wrap_editorial_html("SPEC", kicker, raw_md, "", "", "", "")
    ui {
        VStack(gap: 0, style: Style.new().flex(1).w_full().bg(c_bg())) {
            HStack(style: Style.new().w_full().h(58).bg(c_bg()).border_b(1, c_line()).justify("center").items("center").shrink(0)) {
                HStack(gap: 24, style: Style.new().w_full().max_w(1380).px(wpx).justify("between").items("center").wrap()) {
                    HStack(gap: 32, style: Style.new().items("center").wrap()) {
                        @underline_tab("spec-0", "ARCHITECTURE (DESIGN.MD)", st == 0, 13.0, || { spec_tab.set(0) })
                        @underline_tab("spec-1", "GRAMMAR (GRACE.MD)",       st == 1, 13.0, || { spec_tab.set(1) })
                        @underline_tab("spec-2", "STDLIB (STDLIB.MD)",       st == 2, 13.0, || { spec_tab.set(2) })
                    }
                    Text(style: Style.new().mono().font_size(12.5).color(c_ink3())) {
                        "embedded via comptime include_str()"
                    }
                }
            }
            HStack(gap: 0, style: Style.new().flex(1).w_full().justify("center")) {
                HStack(gap: 0, style: Style.new().flex(1).w_full().max_w(1380).h_full().px(wpx)) {
                    if has_wv {
                        WebView#spec-webview(
                            html: html_doc,
                            style: Style.new().flex(1).h_full().bg(c_bg()),
                            on_message: on_wv_msg
                        )
                    } else {
                        @native_markdown_reader(kicker, raw_md)
                    }
                }
            }
        }
    }
}

// ── Application Entrypoint ─────────────────────────────────────────────────

pub fn main() -> i64 {
    let app = App.new("Grace")
    let win = app.window("Grace — A systems language that proves its own code", 1440, 960)
    win.min_size(860, 560)
    win.set_theme("dark")

    let backend_name = app.backend()
    let has_wv = app.is_webview_available()

    // Reactive Application State
    let page_sig      = Signal.new(0)
    let doc_idx       = Signal.new(0)
    let spec_tab      = Signal.new(0)
    let cmd_tab       = Signal.new(0)
    let cmd_hover     = Signal.from_bool(false)
    let copied_sig    = Signal.from_bool(false)
    let bench_tab     = Signal.new(0)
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
    let std_search    = StrSignal.new("")
    let std_cat       = Signal.new(0)

    let update_title = |p: i64, di: i64, st: i64| {
        if p == 0 {
            win.set_title("Grace — A systems language that proves its own code")
        } else if p == 1 {
            win.set_title(str.concat(doc_label(di), " · Grace Docs"))
        } else if p == 2 {
            win.set_title("Standard Library (36 Modules) · Grace")
        } else if p == 3 {
            win.set_title("Grace 0.2.10 vs Ichor · Honest Audit")
        } else if p == 4 {
            win.set_title("Grace 0.2.8 vs Kampfer · 153 B Supercompiler Audit")
        } else {
            win.set_title(if st == 1 { "Formal Grammar (GRACE.md) · Grace" } else if st == 2 { "Stdlib Overview · Grace" } else { "Architecture & Design · Grace" })
        }
    }

    let go_page = |p: i64| {
        page_sig.set(p)
        cta_hover.set(-1)
        win.scroll_to("page", 0.0, 0.0)
        update_title(p, doc_idx.peek(), spec_tab.peek())
    }

    let go_doc = |di: i64| {
        doc_idx.set(di)
        page_sig.set(1)
        update_title(1, di, spec_tab.peek())
    }

    let go_spec = |st: i64| {
        spec_tab.set(st)
        page_sig.set(5)
        update_title(5, doc_idx.peek(), st)
    }

    let open_url_cb = |u: str| {
        let _ = app.open_url(u)
    }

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
            if str.contains(raw, "ichor") { go_page(3) }
            else if str.contains(raw, "kampfer") { go_page(4) }
            else if str.contains(raw, "grammar") || str.contains(raw, "GRACE.md") { go_spec(1) }
            else if str.contains(raw, "spec") || str.contains(raw, "DESIGN.md") { go_spec(0) }
            else if str.contains(raw, "stdlib") || str.contains(raw, "STDLIB.md") { go_page(2) }
            else if str.contains(raw, "std/") { let _ = app.open_url("./std/index.html") }
            else {
                var slug = raw
                let hash_pos = str.find(slug, "#")
                if hash_pos >= 0 { slug = str.slice(slug, 0, hash_pos) }
                let sl_pos = str.rfind(slug, "/")
                if sl_pos >= 0 { slug = str.slice(slug, sl_pos + 1, slug.len()) }
                if str.ends_with(slug, ".html") { slug = str.slice(slug, 0, slug.len() - 5) }
                if str.ends_with(slug, ".md") { slug = str.slice(slug, 0, slug.len() - 3) }
                let found = find_doc_index(slug)
                if found >= 0 { go_doc(found) }
            }
        }
    }

    // Live 480ms tick for the Scoped Arena vs Scattered Heap simulator (only when Home is visible)
    let _ = app.on_interval(480, || {
        if page_sig.peek() == 0 && arena_auto.peek() != 0 {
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

    // Keyboard navigation shortcuts (Escape returns home / clears search)
    win.on_key(|ev| {
        if str.eq(ev.kind(), "keydown") {
            let k = ev.key()
            if str.eq(k, "Escape") {
                if page_sig.peek() == 2 && std_search.peek().len() > 0 {
                    std_search.set("")
                } else if page_sig.peek() != 0 {
                    go_page(0)
                }
            }
        }
    })

    win.render(|| {
        let p = page_sig.get()
        let di = doc_idx.get()
        let vw = win.width() as f64
        ui {
            VStack(gap: 0, style: Style.new().fill().bg(c_bg()).color(c_ink())) {
                @build_top_bar(vw, p, di, go_page, go_doc, open_url_cb)
                if p == 0 {
                    @build_home_view(
                        vw, backend_name, cmd_tab, cmd_hover, copied_sig, bench_tab,
                        dbm_i, dbm_n, dbm_d, dbm_preset,
                        arena_count, arena_step, arena_auto, arena_cleared,
                        cap_mask, tour_tab, tour_copied, cta_hover,
                        copy_text, go_page, go_doc, go_spec, open_url_cb
                    )
                } else if p == 1 {
                    @build_docs_view(vw, doc_idx, has_wv, go_page, go_doc, go_spec, on_wv_msg, open_url_cb)
                } else if p == 2 {
                    @build_stdlib_view(vw, std_search, std_cat, go_page, go_doc, go_spec, open_url_cb)
                } else if p == 3 {
                    @build_ichor_view(vw, go_page, go_doc, go_spec, open_url_cb)
                } else if p == 4 {
                    @build_kampfer_view(vw, go_page, go_doc, go_spec, open_url_cb)
                } else {
                    @build_spec_view(vw, spec_tab, has_wv, on_wv_msg)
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
        let _ = app.after(550, || {
            let _ = win.screenshot(str.concat(dir, "/01_home.png"))
        })
        let _ = app.after(1100, || {
            win.scroll_to("page", 0.0, 1450.0)
        })
        let _ = app.after(1600, || {
            let _ = win.screenshot(str.concat(dir, "/02_home_mid.png"))
        })
        let _ = app.after(2100, || {
            go_doc(7)
        })
        let _ = app.after(3000, || {
            let _ = win.screenshot(str.concat(dir, "/03_docs.png"))
        })
        let _ = app.after(3400, || {
            go_page(2)
        })
        let _ = app.after(4000, || {
            let _ = win.screenshot(str.concat(dir, "/04_stdlib.png"))
        })
        let _ = app.after(4400, || {
            app.quit()
        })
    }

    app.run()
}
