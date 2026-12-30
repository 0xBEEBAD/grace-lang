//! Browser UI platform. Grace owns the tree, style rules, reactive scheduler,
//! timers, route stack and callbacks. DOM nodes carry only layout indices.
//! The host uses the same HTML as SSR, so it can adopt existing elements.

use std.math
use std.str
use std.ui_pure.{render_web_parts}
use std.web_pure.{PureUiNode, escape_attr}
use std.rt_alloc.{grace_alloc, grace_free}
use std.rt_ui_core.*
use std.rt_ui_html.{render_base_css, render_css, ssr_widget}
use std.rt_ui_router.{
    NuiRouter, nui_active_router, nui_route_popstate, nui_route_scroll,
    grace_nui_router_preload, grace_nui_router_full_path, grace_nui_router_is_modal,
    grace_nui_router_scroll_x, grace_nui_router_scroll_y,
}

extern "C" {
    fn grace_js_viewport(axis: i64) -> f64
    fn grace_js_commit(css: str, body: str)
    fn grace_js_meta(title: str, description: str, dark: bool)
    fn grace_js_history(url: str, cursor: i64, traverse: bool, modal: bool, x: f64, y: f64)
    fn grace_js_focus(index: i64)
    fn grace_js_clipboard_set(text: str)
    fn grace_js_open_url(url: str) -> i64
    fn grace_js_webview_cmd(id: str, cmd: str, x: str, y: str)
}

static mut web_window: NuiWindow = 0
static mut web_scratch: StringBuilder = 0
static mut web_renders: i64 = -1
static mut web_paint: i64 = -1
static mut web_nav: i64 = -1
static mut web_focus: i64 = -1

pub fn grace_nui_default_backend() -> str { str.concat("", "web") }
pub fn grace_nui_app_backend(a: NuiApp) -> str {
    if a.headless { return str.concat("", "headless") }
    grace_nui_default_backend()
}
pub fn grace_nui_app_is_webview_available(a: NuiApp) -> bool { true }

// The browser only permits asynchronous clipboard reads. As with the
// headless backend, the synchronous getter returns our last write.
pub fn grace_nui_app_clipboard_get(a: NuiApp) -> str { a.clipboard.to_str() }

pub fn grace_nui_app_clipboard_set(mut a: NuiApp, text: str) {
    a.clipboard.clear()
    a.clipboard.push_str(text)
    if !a.headless { grace_js_clipboard_set(text) }
}

pub fn grace_nui_app_open_url(a: NuiApp, url: str) -> bool {
    grace_js_open_url(url) != 0
}

pub fn nui_webview_cmd(mut win: NuiWindow, id: str, cmd: str, x: str, y: str) {
    grace_js_webview_cmd(id, cmd, x, y)
}

// Browser file pickers never expose an OS path to a page. Report the same
// cancellation/failure as desktop backends without filesystem access.
pub fn grace_nui_window_open_file_dialog(mut win: NuiWindow, title: str, filters: str) -> str { "" }
pub fn grace_nui_window_save_file_dialog(mut win: NuiWindow, title: str, default_name: str) -> str { "" }
pub fn grace_nui_window_screenshot(mut win: NuiWindow, path: str) -> bool { false }

fn web_router(win: NuiWindow) -> NuiRouter of(win, static) {
    if __mem.ptr_of(win.router) != 0 { return win.router }
    if __mem.ptr_of(win.app.router) != 0 { return win.app.router }
    nui_active_router()
}

fn write_attributes(win: NuiWindow, node: PureUiNode, mut out: StringBuilder) {
    let i = win.layout.index_of(node)
    if i < 0 { return }
    var tag = node.tag()
    defer __rt.str_free(tag)
    let link = str.eq(tag, "Link")
    let click = node.has_fn_prop("on_click") || node.has_fn_prop("on_press") ||
        str.eq(tag, "Switch") || str.eq(tag, "Checkbox") ||
        (link && __mem.ptr_of(web_router(win)) != 0)
    let hover = node.has_fn_prop("on_hover") || link
    let scroll = node.has_fn_prop("on_scroll") || str.eq(tag, "ScrollView")
    let view = str.eq(tag, "WebView")
    let key = node.has_prop("key")
    let control = str.eq(tag, "Button") || str.eq(tag, "Input") || str.eq(tag, "TextArea") ||
        str.eq(tag, "Textarea") || str.eq(tag, "Slider") || node.has_fn_prop("on_key")
    if !click && !hover && !scroll && !view && !key && !control { return }
    out.push_str(" data-gr=\"")
    out.push_i64(i)
    out.push_byte(34)
    if click { out.push_str(" data-gr-click") }
    if hover { out.push_str(" data-gr-hover") }
    if scroll { out.push_str(" data-gr-scroll") }
    if view { out.push_str(" data-gr-view") }
    if link && node.has_prop("target") {
        var target = node.prop("target")
        out.push_str(" target=\"")
        out.push_str(escape_attr(target))
        out.push_byte(34)
        __rt.str_free(target)
    }
    if key {
        var value = node.prop("key")
        out.push_str(" data-gr-key=\"")
        out.push_str(escape_attr(value))
        out.push_byte(34)
        __rt.str_free(value)
    }
    if str.eq(tag, "Slider") && !node.has_prop("step") { out.push_str(" step=\"any\"") }
}

// html_node copies the result immediately. Reuse the same buffer for all
// attributes and special widgets throughout a frame. No pointer escapes to JS.
fn web_markup(win: NuiWindow, node: PureUiNode, widget: bool) -> str {
    var out = web_scratch
    out.clear()
    if widget {
        write_widget(win, node, mut out)
    } else {
        write_attributes(win, node, mut out)
    }
    if out.len() == 0 { return "" }
    out.push_byte(0)
    __mem.str_from_ptr(__mem.load_i64(__mem.ptr_of(out)))
}

fn write_widget(win: NuiWindow, node: PureUiNode, mut out: StringBuilder) {
    var tag = node.tag()
    defer __rt.str_free(tag)
    if str.eq(tag, "WebView") {
        var html = node.prop("html")
        defer __rt.str_free(html)
        // Editorial WebViews use SSR shadow markup. Explicit application
        // scripts get their own sandboxed document.
        if !str.contains(html, "data-grace-shadow") {
            let lower = str.to_lower(html)
            if str.contains(lower, "<script") {
                var id = node.id()
                out.push_str("<iframe id=\"")
                out.push_str(escape_attr(id))
                __rt.str_free(id)
                out.push_str("\" class=\"gr-ui gr-s")
                out.push_i64(node.style())
                out.push_byte(34)
                write_attributes(win, node, mut out)
                out.push_str(" data-gr-html=\"")
                out.push_str(escape_attr(html))
                out.push_str("\"></iframe>")
                return
            }
        }
    }
    var markup = ssr_widget(win, node)
    defer __rt.str_free(markup)
    let end = str.find(markup, ">")
    if end < 0 { out.push_str(markup); return }
    out.push_slice(markup, 0, end)
    write_attributes(win, node, mut out)
    out.push_slice(markup, end, str.len(markup))
}

fn web_widget(node: PureUiNode) -> str { web_markup(web_window, node, true) }
fn web_attributes(node: PureUiNode) -> str { web_markup(web_window, node, false) }

fn web_commit(win: NuiWindow) {
    var css = StringBuilder.with_capacity(4096)
    var body = StringBuilder.with_capacity(4096)
    if __mem.ptr_of(web_scratch) == 0 { web_scratch = StringBuilder.with_capacity(128) }
    render_web_parts(win.tree, mut css, mut body, web_widget, web_attributes)
    var rules = StringBuilder.with_capacity(css.len())
    render_base_css(mut rules, win)
    let raw = css.finish()
    // The CSS media query follows the system preference. An explicit window
    // or app theme takes precedence, just as it does in the layout engine.
    let dark = grace_nui_window_is_dark(win)
    if dark != win.app.dark && str.contains(raw, "prefers-color-scheme:") {
        let first = str.replace_all(raw, "@media (prefers-color-scheme:dark)",
            if dark { "@media all" } else { "@media not all" })
        let themed = str.replace_all(first, "@media (prefers-color-scheme:light)",
            if dark { "@media not all" } else { "@media all" })
        render_css(mut rules, themed)
    } else {
        render_css(mut rules, raw)
    }
    let style = rules.finish()
    let html = body.finish()
    grace_js_commit(style, html)
}

fn web_present(win: NuiWindow) {
    let renders = grace_nui_window_render_count(win)
    if web_renders != renders {
        web_renders = renders
        web_commit(win)
    }
    if web_paint != win.paint_revision {
        web_paint = win.paint_revision
        grace_js_meta(win.title, win.description, grace_nui_window_is_dark(win))
        let focus = win.layout.focus_index()
        if focus != web_focus {
            web_focus = focus
            grace_js_focus(focus)
        }
    }
    let r = web_router(win)
    if __mem.ptr_of(r) != 0 && web_nav != r.nav_gen {
        web_nav = r.nav_gen
        grace_js_history(grace_nui_router_full_path(r), r.cursor, r.traversing,
            grace_nui_router_is_modal(r), grace_nui_router_scroll_x(r), grace_nui_router_scroll_y(r))
    }
}

pub fn grace_nui_app_run(mut a: NuiApp) -> i64 {
    if a.quit { return 0 }
    var w = nui_first_window(a)
    while __mem.ptr_of(w) != 0 && w.closed { w = w.next }
    if __mem.ptr_of(w) == 0 { return 0 }
    web_window = (__mem.ptr_of(w) as NuiWindow)
    web_renders = -1
    web_paint = -1
    web_nav = -1
    web_focus = -1
    a.running = true
    grace_web_resize(grace_js_viewport(0) as i64, grace_js_viewport(1) as i64, grace_js_viewport(2))
    // Preserve the mounted tree and callbacks after the Wasm entry returns.
    // Subsequent frames arrive from requestAnimationFrame.
    let _ = grace_web_frame(0)
    0
}

fn mounted() -> bool {
    __mem.ptr_of(web_window) != 0 && !web_window.closed && !web_window.app.quit
}

fn valid_node(i: i64) -> bool {
    mounted() && i >= 0 && i < web_window.layout.node_count()
}

fn web_call(node: PureUiNode, name: str, value: i64) {
    let cb = node.fn_prop_closure(name)
    if cb == 0 { return }
    if node.fn_prop_arity(name) == 0 { let _ = __mem.call_closure0(cb) }
    else { let _ = __mem.call_closure1(cb, value) }
}

@export
pub fn grace_web_alloc(n: i64) -> i64 { grace_alloc(n) }

@export
pub fn grace_web_free(ptr: i64) { grace_free(ptr) }

@export
pub fn grace_web_frame(ms: i64) -> bool {
    if __mem.ptr_of(web_window) == 0 { return false }
    if !mounted() { web_window.app.running = false; return false }
    nui_frame(mut web_window.app, ms)
    if !mounted() {
        web_window.app.running = false
        return false
    }
    web_present(web_window)
    true
}

@export
pub fn grace_web_resize(width: i64, height: i64, scale: f64) {
    if !mounted() { return }
    if width > 0 { web_window.width = width }
    if height > 0 { web_window.height = height }
    if scale > 0.0 { web_window.scale = scale }
    web_window.dirty = true
}

@export
pub fn grace_web_theme_changed(dark: bool) {
    if !mounted() { return }
    web_window.app.dark = dark
    web_window.dirty = true
}

@export
pub fn grace_web_click(i: i64) -> bool {
    if !valid_node(i) { return false }
    nui_activate(mut web_window, i)
}

@export
pub fn grace_web_focus(i: i64) {
    if !mounted() || (i != -1 && !valid_node(i)) { return }
    web_focus = i
    var layout = web_window.layout
    layout.set_interaction(layout.hover_index(), i, layout.pressed_index())
}

@export
pub fn grace_web_hover(i: i64, entered: bool) {
    if !valid_node(i) { return }
    let node = web_window.layout.node_at(i)
    // A hover handler can synchronously replace the tree. Copy the target
    // before invoking it and never consult the borrowed node afterwards.
    let preload = entered && str.eq(node.tag(), "Link") && !node.has_prop("external") &&
        !node.has_prop("target") && !str.eq(node.prop("preload"), "off")
    var href = if preload { node.prop("href") } else { "" }
    web_call(node, "on_hover", if entered { 1 } else { 0 })
    if preload {
        defer __rt.str_free(href)
        var r = web_router(web_window)
        if __mem.ptr_of(r) != 0 && r.preload && r.has_root &&
            !str.contains(href, ":") && !str.starts_with(href, "//") {
            grace_nui_router_preload(mut r, href)
        }
    }
}

@export
pub fn grace_web_input(i: i64, value: str) {
    if valid_node(i) { let _ = nui_type_into_at(mut web_window, i, value) }
}

@export
pub fn grace_web_submit(i: i64) {
    if valid_node(i) { let _ = nui_submit_at(mut web_window, i) }
}

@export
pub fn grace_web_slide(i: i64, value: f64) {
    if !valid_node(i) { return }
    var node = web_window.layout.node_at(i)
    node.set_prop_f64("value", value)
    web_call(node, "on_slide", math.f64_to_bits(value))
}

@export
pub fn grace_web_webview_msg(i: i64, message: str) {
    if valid_node(i) { let _ = nui_webview_msg_at(mut web_window, i, message) }
}

@export
pub fn grace_web_key(key: str, text: str, mods: i64, down: bool) {
    if mounted() { nui_dispatch_key(mut web_window, key, text, mods, down) }
}

@export
pub fn grace_web_scroll(i: i64, x: f64, y: f64) {
    if !mounted() { return }
    var layout = web_window.layout
    if i == layout.primary_scroll() {
        var r = web_router(web_window)
        if __mem.ptr_of(r) != 0 { nui_route_scroll(mut r, x, y) }
    }
    if valid_node(i) {
        layout.set_scroll(i, x, y)
        web_call(layout.node_at(i), "on_scroll", math.f64_to_bits(y))
    }
}

@export
pub fn grace_web_popstate(url: str, cursor: i64) {
    if !mounted() { return }
    var r = web_router(web_window)
    if __mem.ptr_of(r) != 0 { nui_route_popstate(mut r, url, cursor) }
}
