//! HTML shared by native prerendering, live HTTP responses and the browser.
//! std.ui_pure emits standard elements and collects the stylesheet. Native
//! canvas drawings and embedded WebViews need their own HTML representation.

use std.str
use std.json.{JsonBuilder}
use std.json_pure.{PureJsonDoc}
use std.ui_pure
use std.web_pure
use std.web_pure.{PureUiNode}
use std.rt_ui_core.{NuiApp, NuiWindow, nui_render, nui_canvas_svg, grace_nui_window_is_dark}
use std.rt_ui_router.{NuiRouter, nui_route_state}

// Escape after JSON serialization, for both object keys and values. An HTML
// parser recognizes a closing script tag even inside a quoted JSON string.
fn script_json(s: str) -> str {
    let escaped = str.replace_all(s, "</", "<\\/")
    str.replace_all(escaped, "<!--", "\\u003c!--")
}

fn hydration(mut out: StringBuilder, mut a: NuiApp, r: NuiRouter, js: str, wasm: str) {
    if __mem.ptr_of(r) != 0 && r.has_root {
        let route_json = nui_route_state(r)
        let state = PureJsonDoc.parse(route_json)
        let fields = state.keys()
        for i in 0..fields.len() {
            let key = fields.get(i)
            if !a.ssr_data.contains(key) { a.ssr_data.set(key, state.get_str(key)) }
        }
    }
    if a.ssr_data.len() > 0 {
        var json = JsonBuilder.new()
        json.begin_obj()
        let keys = a.ssr_data.keys()
        for i in 0..keys.len() {
            let key = keys.get(i)
            let value = a.ssr_data.get(key)
            json.kv_str(key, value)
        }
        json.end_obj()
        out.push_str("<script id=\"__grace-state\" type=\"application/json\">")
        let serialized = json.finish()
        out.push_str(script_json(serialized))
        out.push_str("</script>\n")
    }
    if !str.is_empty(js) && !str.is_empty(wasm) {
        var url = JsonBuilder.new()
        url.push_str(wasm)
        out.push_str("<script src=\"")
        out.push_str(web_pure.escape_attr(js))
        out.push_str("\"></script>\n<script>window.__graceBootWeb({wasmUrl:")
        let encoded = url.finish()
        out.push_str(script_json(encoded))
        out.push_str("});</script>\n")
    }
}

fn widget_attrs(mut attrs: StringBuilder, node: PureUiNode) {
    if node.has_prop("id") {
        var id = node.id()
        attrs.push_str(" id=\"")
        attrs.push_str(web_pure.escape_attr(id))
        attrs.push_byte(34)
        __rt.str_free(id)
    }
    attrs.push_str(" class=\"gr-ui")
    if node.style() > 0 {
        attrs.push_str(" gr-s")
        attrs.push_i64(node.style())
    }
    if node.has_prop("class") {
        var cls = node.class()
        attrs.push_byte(32)
        attrs.push_str(web_pure.escape_attr(cls))
        __rt.str_free(cls)
    }
    attrs.push_byte(34)
}

fn push_range(mut out: StringBuilder, s: str, start0: i64, end0: i64) {
    let n = str.len(s)
    let start = if start0 < 0 { 0 } else { start0 }
    let end = if end0 > n { n } else { end0 }
    if end <= start { return }
    let p = __mem.ptr_of(s)
    var i = start
    while i < end {
        out.push_byte(__mem.load_u8(p, i))
        i += 1
    }
}

// Scope document selectors to the declarative shadow tree. Match complete
// identifiers so classes such as .body-copy and variables remain intact.
fn shadow_css(mut out: StringBuilder, css: str) {
    let n = str.len(css)
    let p = __mem.ptr_of(css)
    var i = 0
    while i < n {
        let prev = if i == 0 { 0 } else { __mem.load_u8(p, i - 1) }
        if i + 4 <= n && (prev <= 32 || prev == 125 || prev == 44 || prev == 123 || prev == 59) {
            let next = if i + 4 < n { __mem.load_u8(p, i + 4) } else { 0 }
            if next == 123 || next == 44 || next <= 32 || next == 46 || next == 58 || next == 62 {
                let c0 = __mem.load_u8(p, i)
                if (c0 == 104 && __mem.load_u8(p, i + 1) == 116 && __mem.load_u8(p, i + 2) == 109 && __mem.load_u8(p, i + 3) == 108) ||
                   (c0 == 98 && __mem.load_u8(p, i + 1) == 111 && __mem.load_u8(p, i + 2) == 100 && __mem.load_u8(p, i + 3) == 121) {
                    out.push_str(".grace-wv-body")
                    i += 4
                    continue
                }
            }
        }
        if __mem.load_u8(p, i) == 58 && i + 5 <= n && __mem.load_u8(p, i + 1) == 114 && __mem.load_u8(p, i + 2) == 111 && __mem.load_u8(p, i + 3) == 111 && __mem.load_u8(p, i + 4) == 116 {
            let next = if i + 5 < n { __mem.load_u8(p, i + 5) } else { 0 }
            if !(next == 45 || next == 95 || (next >= 48 && next <= 57) ||
                 (next >= 65 && next <= 90) || (next >= 97 && next <= 122)) {
                out.push_str(":host")
                i += 5
                continue
            }
        }
        out.push_byte(__mem.load_u8(p, i))
        i += 1
    }
}

fn find_tag(lower: str, prefix: str, start: i64) -> i64 {
    var at = str.find_from(lower, prefix, start)
    while at >= 0 {
        let next = at + str.len(prefix)
        if next == str.len(lower) || lower[next] <= 32 || lower[next] == 62 || lower[next] == 47 { return at }
        at = str.find_from(lower, prefix, next)
    }
    -1
}

// WebView HTML is app-provided markup. Keep its static body and styles,
// omitting script blocks even for a fragment with no explicit body.
fn shadow_content(mut out: StringBuilder, html: str) {
    let lower = str.to_lower(html)
    var body = StringBuilder.with_capacity(str.len(html))
    var css = StringBuilder.new()
    var pos = 0
    while pos < str.len(html) {
        let script = find_tag(lower, "<script", pos)
        let style = find_tag(lower, "<style", pos)
        let is_style = style >= 0 && (script < 0 || style < script)
        let tag = if is_style { style } else { script }
        if tag < 0 {
            push_range(mut body, html, pos, str.len(html))
            break
        }
        push_range(mut body, html, pos, tag)
        let gt = str.find_from(lower, ">", tag)
        if gt < 0 { break }
        let end = find_tag(lower, if is_style { "</style" } else { "</script" }, gt + 1)
        if end < 0 { break }
        if is_style {
            let rules = str.slice(html, gt + 1, end)
            shadow_css(mut css, rules)
        }
        let close = str.find_from(lower, ">", end)
        if close < 0 { break }
        pos = close + 1
    }
    let stripped = body.finish()
    let tags = str.to_lower(stripped)
    let open = find_tag(tags, "<body", 0)
    let start = if open < 0 { 0 } else { str.find_from(tags, ">", open) + 1 }
    let close = find_tag(tags, "</body", start)
    out.push_str("<template shadowrootmode=\"open\"><style>:host{display:block;overflow-y:auto;min-height:0;box-sizing:border-box;}")
    let rules = css.finish()
    out.push_str(rules)
    out.push_str("</style><div class=\"grace-wv-body\">")
    push_range(mut out, stripped, start, if close < 0 { str.len(stripped) } else { close })
    out.push_str("</div></template>")
}

pub fn ssr_widget(win: NuiWindow, node: PureUiNode) -> str {
    var out = StringBuilder.with_capacity(256)
    var tag = node.tag()
    defer __rt.str_free(tag)
    if str.eq(tag, "Canvas") {
        var svg = nui_canvas_svg(win, node)
        out.push_str("<svg")
        widget_attrs(mut out, node)
        if str.starts_with(svg, "<svg") { out.push_slice(svg, 4, str.len(svg)) }
        else { out.push_str("></svg>") }
        if !str.is_empty(svg) { __rt.str_free(svg) }
        return out.finish()
    }
    var html = node.prop("html")
    var url = node.prop("url")
    defer __rt.str_free(html)
    defer __rt.str_free(url)
    if str.is_empty(html) && !str.is_empty(url) {
        let scheme = str.to_lower(str.trim(url))
        if str.starts_with(scheme, "https://") || str.starts_with(scheme, "http://") || !str.contains(url, ":") {
            out.push_str("<iframe")
            widget_attrs(mut out, node)
            out.push_str(" src=\"")
            out.push_str(web_pure.escape_attr(url))
            out.push_str("\"></iframe>")
            return out.finish()
        }
    }
    out.push_str("<div")
    widget_attrs(mut out, node)
    out.push_byte(62)
    shadow_content(mut out, html)
    out.push_str("</div>")
    out.finish()
}

fn page_background(mut out: StringBuilder, win: NuiWindow) {
    if win.layout.node_count() > 0 {
        let color = win.layout.style_at(0).bg
        if (color & 255) >= 128 {
            ui_pure.color_push_css(mut out, color)
            return
        }
    }
    out.push_str(if grace_nui_window_is_dark(win) { "#050505" } else { "#fafafa" })
}

fn document_head(mut out: StringBuilder, win: NuiWindow) {
    let title = if str.is_empty(win.title) { "Grace" } else { win.title }
    out.push_str("<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n")
    out.push_str("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n")
    out.push_str("<meta name=\"theme-color\" content=\"")
    page_background(mut out, win)
    out.push_str("\">\n<link rel=\"icon\" type=\"image/svg+xml\" href=\"/favicon.svg\">\n")
    out.push_str("<link rel=\"preconnect\" href=\"https://fonts.googleapis.com\">\n")
    out.push_str("<link rel=\"preconnect\" href=\"https://fonts.gstatic.com\" crossorigin>\n")
    out.push_str("<link rel=\"stylesheet\" href=\"https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800;900&family=JetBrains+Mono:wght@400;500;600;700&display=swap\">\n<title>")
    out.push_str(web_pure.escape_html(title))
    out.push_str("</title>\n")
    if !str.is_empty(win.description) {
        out.push_str("<meta name=\"description\" content=\"")
        out.push_str(web_pure.escape_attr(win.description))
        out.push_str("\">\n")
    }
    out.push_str("<style id=\"grace-ssr-css\">")
    render_base_css(mut out, win)
}

/// The browser and server use the same viewport, typography and widget defaults.
pub fn render_base_css(mut out: StringBuilder, win: NuiWindow) {
    out.push_str(":root{color-scheme:")
    out.push_str(if grace_nui_window_is_dark(win) { "dark" } else { "light" })
    out.push_str(";--g-sans:'Inter','Helvetica Neue','Neue Haas Grotesk',-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;--g-mono:'JetBrains Mono',ui-monospace,'SFMono-Regular',Menlo,Consolas,monospace}")
    out.push_str("*,*::before,*::after{box-sizing:border-box}html,body{margin:0;padding:0;min-height:100%;width:100%;overflow-x:clip;font-family:var(--g-sans);-webkit-font-smoothing:antialiased;-moz-osx-font-smoothing:grayscale;background:")
    page_background(mut out, win)
    out.push_str("}::selection{background:#ff3b1f;color:#050505}")
    out.push_str("#grace-root{position:relative;width:100%;min-height:100vh;display:flex;flex-direction:column}")
    out.push_str("#grace-root>.gr-ui{flex:1 0 auto;height:auto;min-height:100vh}")
    out.push_str(":where(.gr-col,.gr-scroll)>:where(.gr-ui){flex-shrink:0}")
    out.push_str(":where(.gr-ui){font:inherit;color:inherit;margin:0;padding:0;border:0;text-decoration:none}")
    out.push_str(":where(button.gr-ui){appearance:none;-webkit-appearance:none;display:flex;flex-direction:row;justify-content:center;align-items:center;flex-shrink:0;background:transparent;text-align:inherit;outline:none;cursor:pointer}")
    out.push_str(":where(a.gr-ui){display:flex;flex-direction:row;justify-content:flex-start;align-items:center;flex-shrink:0}")
    out.push_str(":where(.gr-ui:disabled){cursor:default}")
    out.push_str(":where(input.gr-ui,textarea.gr-ui,progress.gr-ui){accent-color:currentColor}")
    out.push_str("@media(max-width:859px){#docs-sidebar,#std-sidebar{display:none!important}}")
}

// During hydration an element may have inline values for the current
// style. Give each interactive declaration priority over those base values.
pub fn render_css(mut out: StringBuilder, css: str) {
    let n = str.len(css)
    let p = __mem.ptr_of(css)
    var state = false
    var start = 0
    var i = 0
    while i < n {
        let c = __mem.load_u8(p, i)
        if c == 123 && i >= 6 {
            state = false
            if __mem.load_u8(p, i - 6) == 58 {
                let c1 = __mem.load_u8(p, i - 5)
                state = (c1 == 104 && __mem.load_u8(p, i - 4) == 111 && __mem.load_u8(p, i - 3) == 118 && __mem.load_u8(p, i - 2) == 101 && __mem.load_u8(p, i - 1) == 114) ||
                        (c1 == 102 && __mem.load_u8(p, i - 4) == 111 && __mem.load_u8(p, i - 3) == 99 && __mem.load_u8(p, i - 2) == 117 && __mem.load_u8(p, i - 1) == 115)
            } else if i >= 7 && __mem.load_u8(p, i - 7) == 58 {
                state = __mem.load_u8(p, i - 6) == 97 && __mem.load_u8(p, i - 5) == 99 && __mem.load_u8(p, i - 4) == 116 && __mem.load_u8(p, i - 3) == 105 && __mem.load_u8(p, i - 2) == 118 && __mem.load_u8(p, i - 1) == 101
            }
        } else if c == 125 { state = false }
        else if state && c == 59 {
            push_range(mut out, css, start, i)
            out.push_str("!important")
            start = i
        }
        i += 1
    }
    push_range(mut out, css, start, n)
}

// render_ssr_parts borrows a widget's markup only until it has copied that
// element into the body. Keep at most one such string alive per render.
struct WidgetMarkup { value: str }

pub fn render_html(mut win: NuiWindow, document: bool, js: str, wasm: str) -> str {
    nui_render(mut win)
    var css = StringBuilder.with_capacity(1024)
    var body = StringBuilder.with_capacity(4096)
    var widget = WidgetMarkup { value: "" }
    ui_pure.render_ssr_parts(win.tree, mut css, mut body, |node: PureUiNode| {
        if !str.is_empty(widget.value) { __rt.str_free(widget.value) }
        widget.value = ssr_widget(win, node)
        widget.value
    })
    if !str.is_empty(widget.value) { __rt.str_free(widget.value) }
    var out = StringBuilder.with_capacity(css.len() + body.len() + 1536)
    if document { document_head(mut out, win) }
    else { out.push_str("<style>") }
    let rules = css.finish()
    render_css(mut out, rules)
    out.push_str("</style>")
    if document { out.push_str("\n</head>\n<body>\n<div id=\"grace-root\" data-grace-ssr=\"1\">") }
    let markup = body.finish()
    out.push_str(markup)
    if document {
        out.push_str("</div>\n")
        hydration(mut out, mut win.app, win.router, js, wasm)
        out.push_str("</body>\n</html>\n")
    }
    out.finish()
}
