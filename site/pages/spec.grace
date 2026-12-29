// site/pages/spec.grace — Nested `/spec` Tab Bar Layout & Specification Pane

use std.ui.{Style}
use std.web.{UiNode}
use theme.*
use content.*
use components.*

pub fn build_spec_layout(vw: f64, st: i64) -> UiNode {
    let wpx = calc_wrap_px(vw)
    ui {
        VStack(gap: 0, style: Style.new().flex(1).w_full().bg(c_bg())) {
            HStack(style: Style.new().w_full().h(58).bg(c_bg()).border_b(1, c_line()).justify("center").items("center").shrink(0)) {
                HStack(gap: 24, style: Style.new().w_full().max_w(1380).px(wpx).justify("between").items("center").wrap()) {
                    HStack(gap: 32, style: Style.new().items("center").wrap()) {
                        @underline_tab_link("spec-0", "ARCHITECTURE (DESIGN.MD)", "/spec",         st == 0, 13.0)
                        @underline_tab_link("spec-1", "GRAMMAR (GRACE.MD)",       "/spec/grammar", st == 1, 13.0)
                        @underline_tab_link("spec-2", "STDLIB (STDLIB.MD)",       "/spec/stdlib",  st == 2, 13.0)
                    }
                    Text(style: Style.new().mono().font_size(12.5).color(c_ink3())) {
                        "embedded via comptime include_str()"
                    }
                }
            }
            HStack(gap: 0, style: Style.new().flex(1).w_full().justify("center")) {
                HStack(gap: 0, style: Style.new().flex(1).w_full().max_w(1380).h_full().px(wpx)) {
                    Outlet
                }
            }
        }
    }
}

pub fn build_spec_article(st: i64, has_wv: bool, on_wv_msg: fn(str)) -> UiNode {
    let kicker = if st == 0 {
        "ARCHITECTURE & DESIGN (DESIGN.md)"
    } else if st == 1 {
        "FORMAL EBNF GRAMMAR (GRACE.md)"
    } else {
        "BENCHMARKS & OVERVIEW (STDLIB.md)"
    }
    let raw_md = spec_md(st)
    let html_doc = wrap_editorial_html("SPEC", kicker, raw_md, "", "", "", "")
    if has_wv {
        return ui {
            WebView#spec-webview(
                html: html_doc,
                style: Style.new().flex(1).h_full().bg(c_bg()),
                on_message: on_wv_msg
            )
        }
    }
    native_markdown_reader(kicker, raw_md)
}
