// site/pages/not_found.grace — 404 Not Found Page

use std.ui.{Style}
use std.web.{UiNode}
use theme.*
use components.*

pub fn build_not_found_view(vw: f64, bad_path: str) -> UiNode {
    let _ = vw
    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 32, style: Style.new().w_full().max_w(1380).px_clamp(20.0, 4.0, 56.0).pt(72).pb(96)) {
                HStack(gap: 0, style: Style.new().items("end")) {
                    Text(style: Style.new().font_size_clamp(76.0, 20.5, 304.0).black().line_height(0.82).letter_spacing(-0.065).ml_em(-0.04).color(c_ink())) { "404" }
                    Text(style: Style.new().font_size_clamp(76.0, 20.5, 304.0).black().line_height(0.82).letter_spacing(-0.065).ml_em(-0.04).color(c_accent())) { "." }
                }
                Text(style: Style.new().font_size_clamp(18.0, 2.2, 26.0).medium().letter_spacing(-0.02).color(c_ink2())) {
                    "No route matched \"$bad_path\"."
                }
                HStack(gap: 16, style: Style.new().wrap()) {
                    @action_link("nf-home", "RETURN TO GRACE", "/", true, false)
                    @action_link("nf-docs", "BROWSE DOCS", "/docs", false, false)
                }
                @build_footer()
            }
        }
    }
}
