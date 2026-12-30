// Desktop and server entry points. The target resolver selects a display host.
use std.fs
use std.str
use std.sys
use std.rt_ui_core.{NuiApp, NuiWindow}
use std.rt_ui_ssr.{grace_nui_app_prerender, grace_nui_app_serve, nui_ssr_finish}
use std.rt_ui_host.*

pub fn grace_nui_default_backend() -> str {
    let name = host_backend()
    str.slice(name, 0, str.len(name))
}

pub fn grace_nui_app_backend(a: NuiApp) -> str {
    if a.ssr || str.len(sys.env("GRACE_SSR_OUT")) > 0 { return str.slice("ssr", 0, 3) }
    if a.headless { return str.slice("headless", 0, 8) }
    grace_nui_default_backend()
}

// A headless test must not even initialize the system clipboard. The mode
// applies to the whole app, including when the second window mounts first.
fn local_clipboard(a: NuiApp) -> bool {
    if a.headless || a.ssr { return true }
    let output = sys.env("GRACE_SSR_OUT")
    str.len(output) > 0 || str.eq(host_backend(), "headless")
}

pub fn grace_nui_app_clipboard_get(a: NuiApp) -> str {
    if local_clipboard(a) { return a.clipboard.to_str() }
    host_clipboard_get()
}

pub fn grace_nui_app_clipboard_set(mut a: NuiApp, text: str) {
    if local_clipboard(a) {
        a.clipboard.clear()
        a.clipboard.push_str(text)
    } else { host_clipboard_set(text) }
}
pub fn grace_nui_app_open_url(a: NuiApp, url: str) -> bool { host_open_url(url) }
pub fn grace_nui_app_is_webview_available(a: NuiApp) -> bool { host_has_webview() }

pub fn grace_nui_window_open_file_dialog(mut win: NuiWindow, title: str, filters: str) -> str {
    host_dialog(mut win, false, title, filters)
}
pub fn grace_nui_window_save_file_dialog(mut win: NuiWindow, title: str, default_name: str) -> str {
    host_dialog(mut win, true, title, default_name)
}
pub fn grace_nui_window_screenshot(mut win: NuiWindow, path: str) -> bool { host_screenshot(mut win, path) }

pub fn nui_webview_cmd(mut win: NuiWindow, id: str, cmd: str, x: str, y: str) {
    host_webview_cmd(mut win, id, cmd, x, y)
}

fn env_or(key: str, fallback: str) -> str {
    // Explicitly empty asset URLs suppress external scripts for inline HTML.
    if sys.has_env(key) { return sys.env(key) }
    str.concat(fallback, "")
}

fn server_port(value: str) -> i64 {
    let port = str.parse_i64_or(value, 3000)
    if port <= 0 || port > 65535 { return 3000 }
    port
}

pub fn grace_nui_app_run(mut a: NuiApp) -> i64 with fs.Read + fs.Write {
    let output = sys.env("GRACE_SSR_OUT")
    if str.len(output) > 0 {
        let count = grace_nui_app_prerender(mut a, output, env_or("GRACE_SSR_JS", "/grace_web.js"), env_or("GRACE_SSR_WASM", "/app.wasm"))
        if str.len(sys.env("GRACE_SSR_REPORT")) > 0 { println("GRACE_SSR_PAGES=" + str.from_i64(count)) }
        if count > 0 { return 0 }
        return 1
    }
    let explicit_port = sys.env("GRACE_SERVER_PORT")
    if str.len(explicit_port) > 0 {
        return grace_nui_app_serve(mut a, server_port(explicit_port), env_or("GRACE_SERVER_STATIC", "public"))
    }
    let env_port = sys.env("PORT")
    let parent = fs.path_parent(sys.arg(0))
    var assets = fs.path_join(parent, "public")
    if str.len(parent) == 0 || !fs.is_file(fs.path_join(assets, "app.wasm")) {
        assets = ""
        if str.len(env_port) > 0 && fs.is_file("public/app.wasm") { assets = "public" }
    }
    if str.len(assets) > 0 {
        let port = server_port(env_port)
        println("serving Grace full-stack app on http://127.0.0.1:" + str.from_i64(port) + "/ (static: " + assets + ")")
        return grace_nui_app_serve(mut a, port, assets)
    }
    a.running = true
    let status = host_run(mut a)
    a.running = false
    nui_ssr_finish(mut a)
    status
}
