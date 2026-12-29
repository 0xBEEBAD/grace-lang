// site/pages/std_docs.grace — Unified Standard Library Reference (Rendered from `grace doc --format md`)

use std.str
use std.ui.{Color, Style, StrSignal}
use std.web.{UiNode}
use theme.*
use content.*
use components.*

pub const STD_COUNT: i64 = 36

pub fn std_slug(idx: i64) -> str {
    if idx == 0  { return "ann" }
    if idx == 1  { return "bits" }
    if idx == 2  { return "bytes" }
    if idx == 3  { return "cli" }
    if idx == 4  { return "collections" }
    if idx == 5  { return "crypto" }
    if idx == 6  { return "effects" }
    if idx == 7  { return "enc" }
    if idx == 8  { return "fs" }
    if idx == 9  { return "gguf" }
    if idx == 10 { return "h2" }
    if idx == 11 { return "hash" }
    if idx == 12 { return "hint" }
    if idx == 13 { return "http" }
    if idx == 14 { return "io" }
    if idx == 15 { return "json" }
    if idx == 16 { return "math" }
    if idx == 17 { return "mem" }
    if idx == 18 { return "net" }
    if idx == 19 { return "prelude" }
    if idx == 20 { return "rand" }
    if idx == 21 { return "regex" }
    if idx == 22 { return "simd" }
    if idx == 23 { return "sort" }
    if idx == 24 { return "sse" }
    if idx == 25 { return "str" }
    if idx == 26 { return "sync" }
    if idx == 27 { return "sys" }
    if idx == 28 { return "test" }
    if idx == 29 { return "time" }
    if idx == 30 { return "tls" }
    if idx == 31 { return "toml" }
    if idx == 32 { return "ui" }
    if idx == 33 { return "web" }
    if idx == 34 { return "ws" }
    "yaml"
}

pub fn std_name(idx: i64) -> str {
    str.concat("std.", std_slug(idx))
}

pub fn std_path(idx: i64) -> str {
    if idx < 0 { return "/std" }
    str.concat("/std/", std_slug(idx))
}

pub fn find_std_index(slug: str) -> i64 {
    var clean = slug
    if str.starts_with(clean, "std.") { clean = str.slice(clean, 4, clean.len()) }
    if str.ends_with(clean, ".html") { clean = str.slice(clean, 0, clean.len() - 5) }
    if str.ends_with(clean, ".md") { clean = str.slice(clean, 0, clean.len() - 3) }
    var i: i64 = 0
    while i < STD_COUNT {
        if str.eq(std_slug(i), clean) { return i }
        i += 1
    }
    -1
}

pub fn std_md(idx: i64) -> str {
    if idx == 0  { return include_str("docs/std/ann.md") }
    if idx == 1  { return include_str("docs/std/bits.md") }
    if idx == 2  { return include_str("docs/std/bytes.md") }
    if idx == 3  { return include_str("docs/std/cli.md") }
    if idx == 4  { return include_str("docs/std/collections.md") }
    if idx == 5  { return include_str("docs/std/crypto.md") }
    if idx == 6  { return include_str("docs/std/effects.md") }
    if idx == 7  { return include_str("docs/std/enc.md") }
    if idx == 8  { return include_str("docs/std/fs.md") }
    if idx == 9  { return include_str("docs/std/gguf.md") }
    if idx == 10 { return include_str("docs/std/h2.md") }
    if idx == 11 { return include_str("docs/std/hash.md") }
    if idx == 12 { return include_str("docs/std/hint.md") }
    if idx == 13 { return include_str("docs/std/http.md") }
    if idx == 14 { return include_str("docs/std/io.md") }
    if idx == 15 { return include_str("docs/std/json.md") }
    if idx == 16 { return include_str("docs/std/math.md") }
    if idx == 17 { return include_str("docs/std/mem.md") }
    if idx == 18 { return include_str("docs/std/net.md") }
    if idx == 19 { return include_str("docs/std/prelude.md") }
    if idx == 20 { return include_str("docs/std/rand.md") }
    if idx == 21 { return include_str("docs/std/regex.md") }
    if idx == 22 { return include_str("docs/std/simd.md") }
    if idx == 23 { return include_str("docs/std/sort.md") }
    if idx == 24 { return include_str("docs/std/sse.md") }
    if idx == 25 { return include_str("docs/std/str.md") }
    if idx == 26 { return include_str("docs/std/sync.md") }
    if idx == 27 { return include_str("docs/std/sys.md") }
    if idx == 28 { return include_str("docs/std/test.md") }
    if idx == 29 { return include_str("docs/std/time.md") }
    if idx == 30 { return include_str("docs/std/tls.md") }
    if idx == 31 { return include_str("docs/std/toml.md") }
    if idx == 32 { return include_str("docs/std/ui.md") }
    if idx == 33 { return include_str("docs/std/web.md") }
    if idx == 34 { return include_str("docs/std/ws.md") }
    include_str("docs/std/yaml.md")
}

fn std_sidebar_link(id: str, label: str, href: str, active: bool) -> UiNode {
    let base = Style.new().w_full().pl(12).pr(4).py(5).radius(0).justify("start").cursor_pointer()
    let st = if active {
        base.border_l(2, c_accent())
    } else {
        base.border_l(2, Color.transparent())
            .hover(Style.new().border_l(2, c_line2()))
    }
    let txt_st = if active {
        Style.new().w_full().mono().font_size(13.5).line_height(1.38).bold().color(c_ink())
    } else {
        Style.new().w_full().mono().font_size(13.5).line_height(1.38).color(c_ink2()).hover(Style.new().color(c_ink()))
    }
    ui {
        Link(id: id, href: href, style: st) {
            Text(style: txt_st) { { label } }
        }
    }
}

pub fn build_std_layout(vw: f64, cur: i64, filter_sig: StrSignal) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let q = filter_sig.get()
    let lq = str.to_lower(str.trim(q))
    ui {
        HStack(gap: 0, style: Style.new().flex(1).w_full().bg(c_bg()).justify("center")) {
            HStack(gap: 0, style: Style.new().flex(1).w_full().max_w(1380).h_full().px(wpx)) {
                ScrollView#std-sidebar(gap: 14, style: Style.new().w(240).h_full().grow(0).shrink(0).pt(32).pb(48).pr(20).bg(c_bg()).border_r(1, c_line())) {
                    Input#std-filter(
                        value: q,
                        placeholder: "Filter std modules...",
                        style: Style.new().w_full().h(36).px(10).radius(0).mono().font_size(12.5).bg(c_surface()).color(c_ink()).border(1, c_line2()).focus(Style.new().border_color(c_accent())),
                        on_change: |v| { filter_sig.set(v) }
                    )
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(6).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "STANDARD LIBRARY (36)" }
                        @std_sidebar_link("std-all", "Overview", "/std", cur < 0)
                        for i in 0..STD_COUNT {
                            let sl = std_slug(i)
                            let nm = std_name(i)
                            if lq.len() == 0 || str.contains(nm, lq) {
                                @std_sidebar_link("std-$sl", nm, std_path(i), cur == i)
                            }
                        }
                    }
                }

                // Right Content Pane filled by `/std` index or `/std/:mod` route
                Outlet
            }
        }
    }
}

fn rewrite_std_index_links(md: str) -> str {
    var out = md
    var i: i64 = 0
    while i < STD_COUNT {
        let sl = std_slug(i)
        out = str.replace_all(out, str.concat("](", str.concat(sl, ".md)")), str.concat("](/std/", str.concat(sl, ")")))
        i += 1
    }
    out
}

pub fn build_std_index_article(has_wv: bool, on_wv_msg: fn(str)) -> UiNode {
    let raw_md = rewrite_std_index_links(include_str("docs/std/INDEX.md"))
    let html_doc = wrap_editorial_html("STDLIB", "STANDARD LIBRARY · 36 MODULES", raw_md, "", "", std_path(0), std_name(0))
    if has_wv {
        return ui {
            WebView#std-webview(
                html: html_doc,
                style: Style.new().flex(1).h_full().bg(c_bg()),
                on_message: on_wv_msg
            )
        }
    }
    native_markdown_reader("STANDARD LIBRARY", raw_md)
}

pub fn build_std_module_article(idx: i64, has_wv: bool, on_wv_msg: fn(str)) -> UiNode {
    let nm = std_name(idx)
    let raw_md = std_md(idx)
    let prev_href  = if idx > 0 { std_path(idx - 1) } else { "/std" }
    let prev_label = if idx > 0 { std_name(idx - 1) } else { "All Modules" }
    let next_href  = if idx + 1 < STD_COUNT { std_path(idx + 1) } else { "" }
    let next_label = if idx + 1 < STD_COUNT { std_name(idx + 1) } else { "" }
    let html_doc = wrap_editorial_html("STDLIB", str.to_upper(nm), raw_md, prev_href, prev_label, next_href, next_label)
    if has_wv {
        return ui {
            WebView#std-webview(
                html: html_doc,
                style: Style.new().flex(1).h_full().bg(c_bg()),
                on_message: on_wv_msg
            )
        }
    }
    native_markdown_reader(nm, raw_md)
}
