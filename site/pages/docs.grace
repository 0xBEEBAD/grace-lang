// site/pages/docs.grace — Nested `/docs` Sidebar Layout & Editorial Article Pane

use std.ui.{Color, Style}
use std.web.{UiNode}
use theme.*
use content.*
use components.*

fn sidebar_doc_btn(id: str, label: str, href: str, active: bool, is_external: bool) -> UiNode {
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
    if is_external {
        return ui {
            Link(id: id, href: href, external: true, style: st) {
                Text(style: txt_st) { { label } }
            }
        }
    }
    ui {
        Link(id: id, href: href, style: st) {
            Text(style: txt_st) { { label } }
        }
    }
}

pub fn build_docs_layout(vw: f64, cur: i64) -> UiNode {
    let wpx = calc_wrap_px(vw)
    ui {
        HStack(gap: 0, style: Style.new().flex(1).w_full().bg(c_bg()).justify("center")) {
            HStack(gap: 0, style: Style.new().flex(1).w_full().max_w(1380).h_full().px(wpx)) {
                ScrollView#docs-sidebar(gap: 22, style: Style.new().w(240).h_full().grow(0).shrink(0).pt(36).pb(48).pr(20).bg(c_bg()).border_r(1, c_line())) {
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "GETTING STARTED" }
                        for i in 0..2 {
                            let sl = doc_slug(i)
                            @sidebar_doc_btn("doc-$sl", doc_label(i), doc_path(i), cur == i, false)
                        }
                    }
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "CORE FEATURES" }
                        for i in 2..7 {
                            let sl = doc_slug(i)
                            @sidebar_doc_btn("doc-$sl", doc_label(i), doc_path(i), cur == i, false)
                        }
                    }
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "GUIDES" }
                        for i in 7..15 {
                            let sl = doc_slug(i)
                            @sidebar_doc_btn("doc-$sl", doc_label(i), doc_path(i), cur == i, false)
                        }
                    }
                    VStack(gap: 2, style: Style.new().w_full()) {
                        Text(style: Style.new().pb(8).mono().font_size(11.5).bold().letter_spacing(0.10).color(c_ink3())) { "REFERENCE" }
                        @sidebar_doc_btn("doc-ref-std",  "Standard Library (36)",     "/std",          false, false)
                        @sidebar_doc_btn("doc-ref-spec", "Architecture & Design",     "/spec",         false, false)
                        @sidebar_doc_btn("doc-ref-grm",  "Formal Spec & Grammar",     "/spec/grammar", false, false)
                    }
                }

                // Right Content Pane filled by nested `/docs` index or `/docs/:slug` route
                Outlet
            }
        }
    }
}

pub fn build_doc_article(cur: i64, has_wv: bool, on_wv_msg: fn(str)) -> UiNode {
    let kicker = doc_kicker(cur)
    let raw_md = doc_md(cur)
    let prev_href  = if cur > 0 { doc_path(cur - 1) } else { "" }
    let prev_label = if cur > 0 { doc_label(cur - 1) } else { "" }
    let next_href  = if cur + 1 < DOC_COUNT { doc_path(cur + 1) } else { "" }
    let next_label = if cur + 1 < DOC_COUNT { doc_label(cur + 1) } else { "" }
    let html_doc = wrap_editorial_html("DOCS", kicker, raw_md, prev_href, prev_label, next_href, next_label)

    if has_wv {
        return ui {
            WebView#doc-webview(
                html: html_doc,
                style: Style.new().flex(1).h_full().bg(c_bg()),
                on_message: on_wv_msg
            )
        }
    }
    native_markdown_reader(kicker, raw_md)
}
