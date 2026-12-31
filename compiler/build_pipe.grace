// Target normalization, cache location and browser packaging.
use std.str
use std.fs
use std.sys
use std.enc
use compiler.embedded.*

static mut g_bp_err: str = ""
pub fn bp_last_error() -> str { g_bp_err }

pub fn bp_host_triple() -> str {
    let arch = sys.arch()
    let os = sys.os()
    if str.eq(os, "linux") {
        if str.eq(arch, "aarch64") { return "aarch64-unknown-linux-gnu" }
        return "x86_64-unknown-linux-gnu"
    }
    if str.eq(os, "macos") {
        if str.eq(arch, "aarch64") { return "aarch64-apple-darwin" }
        return "x86_64-apple-darwin"
    }
    if str.eq(os, "windows") {
        if str.eq(arch, "aarch64") { return "aarch64-pc-windows-gnu" }
        return "x86_64-pc-windows-gnu"
    }
    if str.eq(os, "ios") {
        return "aarch64-apple-ios"
    }
    if str.eq(os, "android") {
        return "aarch64-linux-android"
    }
    str.concat(arch, str.concat("-unknown-", os))
}

/// Normalizes short target aliases (`windows-x64`, `linux-arm64-musl`, `macos-arm64`, ...)
/// or full target triples into a canonical triple. Returns `""` on unrecognized short names.
pub fn bp_normalize_target(raw: str) -> str {
    let t = str.to_lower(str.trim(raw))
    if str.len(t) == 0 || str.eq(t, "native") || str.eq(t, "host") { return "native" }
    if str.eq(t, "wasm32") || str.eq(t, "wasm") { return "wasm32" }
    if str.eq(t, "web") || str.eq(t, "browser") || str.eq(t, "wasm32-wasi") || str.eq(t, "wasm-web") { return "web" }

    if str.eq(t, "linux-x64") || str.eq(t, "linux-x86_64") || str.eq(t, "linux-amd64") ||
        str.eq(t, "x86_64-linux") || str.eq(t, "x86_64-linux-gnu") ||
        str.eq(t, "x86_64-unknown-linux-gnu") || str.eq(t, "x86_64-pc-linux-gnu")
    {
        return "x86_64-unknown-linux-gnu"
    }
    if str.eq(t, "linux-x64-musl") || str.eq(t, "linux-x86_64-musl") || str.eq(t, "linux-amd64-musl") ||
        str.eq(t, "x86_64-linux-musl") || str.eq(t, "x86_64-unknown-linux-musl")
    {
        return "x86_64-unknown-linux-musl"
    }
    if str.eq(t, "linux-arm64") || str.eq(t, "linux-aarch64") ||
        str.eq(t, "aarch64-linux") || str.eq(t, "aarch64-linux-gnu") ||
        str.eq(t, "aarch64-unknown-linux-gnu")
    {
        return "aarch64-unknown-linux-gnu"
    }
    if str.eq(t, "linux-arm64-musl") || str.eq(t, "linux-aarch64-musl") ||
        str.eq(t, "aarch64-linux-musl") || str.eq(t, "aarch64-unknown-linux-musl")
    {
        return "aarch64-unknown-linux-musl"
    }
    if str.eq(t, "macos-arm64") || str.eq(t, "macos-aarch64") || str.eq(t, "darwin-arm64") ||
        str.eq(t, "arm64-apple-darwin") || str.eq(t, "aarch64-apple-darwin") || str.eq(t, "aarch64-macos")
    {
        return "aarch64-apple-darwin"
    }
    if str.eq(t, "macos-x64") || str.eq(t, "macos-x86_64") || str.eq(t, "macos-amd64") ||
        str.eq(t, "darwin-x64") || str.eq(t, "x86_64-apple-darwin") || str.eq(t, "x86_64-macos")
    {
        return "x86_64-apple-darwin"
    }
    if str.eq(t, "windows-x64") || str.eq(t, "windows-x86_64") || str.eq(t, "windows-amd64") ||
        str.eq(t, "win-x64") || str.eq(t, "win64") || str.eq(t, "windows") ||
        str.eq(t, "x86_64-windows-gnu") || str.eq(t, "x86_64-pc-windows-gnu") || str.eq(t, "x86_64-w64-mingw32")
    {
        return "x86_64-pc-windows-gnu"
    }
    if str.eq(t, "windows-x64-msvc") || str.eq(t, "x86_64-windows-msvc") || str.eq(t, "x86_64-pc-windows-msvc") {
        return "x86_64-pc-windows-msvc"
    }
    if str.eq(t, "windows-arm64") || str.eq(t, "windows-aarch64") || str.eq(t, "win-arm64") ||
        str.eq(t, "aarch64-windows-gnu") || str.eq(t, "aarch64-pc-windows-gnu") || str.eq(t, "aarch64-w64-mingw32")
    {
        return "aarch64-pc-windows-gnu"
    }
    if str.eq(t, "windows-arm64-msvc") || str.eq(t, "aarch64-windows-msvc") || str.eq(t, "aarch64-pc-windows-msvc") {
        return "aarch64-pc-windows-msvc"
    }
    if str.eq(t, "ios-arm64") || str.eq(t, "ios-aarch64") || str.eq(t, "ios") ||
        str.eq(t, "arm64-apple-ios") || str.eq(t, "aarch64-apple-ios") ||
        str.eq(t, "arm64-ios") || str.eq(t, "aarch64-ios")
    {
        return "aarch64-apple-ios"
    }
    if str.eq(t, "ios-sim") || str.eq(t, "ios-simulator") ||
        str.eq(t, "ios-sim-arm64") || str.eq(t, "ios-sim-aarch64") ||
        str.eq(t, "ios-simulator-arm64") || str.eq(t, "ios-simulator-aarch64") ||
        str.eq(t, "arm64-apple-ios-simulator") || str.eq(t, "aarch64-apple-ios-simulator") ||
        str.eq(t, "arm64-apple-ios-sim") || str.eq(t, "aarch64-apple-ios-sim")
    {
        return "aarch64-apple-ios-simulator"
    }
    if str.eq(t, "android-arm64") || str.eq(t, "android-aarch64") || str.eq(t, "android") ||
        str.eq(t, "aarch64-linux-android") || str.eq(t, "arm64-linux-android") ||
        str.eq(t, "aarch64-unknown-linux-android") || str.eq(t, "aarch64-android") || str.eq(t, "arm64-android")
    {
        return "aarch64-linux-android"
    }

    ""
}

pub fn bp_target_is_ios(triple: str) -> bool {
    if str.eq(triple, "native") || str.len(triple) == 0 {
        return str.eq(sys.os(), "ios")
    }
    str.contains(triple, "-ios")
}

pub fn bp_target_is_android(triple: str) -> bool {
    if str.eq(triple, "native") || str.len(triple) == 0 {
        return str.eq(sys.os(), "android")
    }
    str.contains(triple, "android")
}

pub fn bp_target_is_windows(triple: str) -> bool {
    if str.eq(triple, "native") || str.len(triple) == 0 {
        return str.eq(sys.os(), "windows")
    }
    str.contains(triple, "windows") || str.contains(triple, "mingw")
}

pub fn bp_target_is_macos(triple: str) -> bool {
    if str.eq(triple, "native") || str.len(triple) == 0 {
        return str.eq(sys.os(), "macos")
    }
    str.contains(triple, "darwin") || str.contains(triple, "macos")
}

pub fn bp_target_is_msvc(triple: str) -> bool {
    str.contains(triple, "msvc")
}

pub fn bp_target_is_web(triple: str) -> bool {
    str.eq(triple, "web") || str.eq(triple, "wasm32-unknown-wasi")
}

pub fn bp_target_arch(triple: str) -> str {
    if str.eq(triple, "native") || str.len(triple) == 0 { return sys.arch() }
    if str.starts_with(triple, "aarch64") || str.starts_with(triple, "arm64") { return "aarch64" }
    if str.starts_with(triple, "x86_64") { return "x86_64" }
    let dash = str.find(triple, "-")
    if dash > 0 { return str.slice(triple, 0, dash) }
    str.concat(triple, "")
}

pub fn bp_cache_dir() -> str with fs.Read + fs.Write {
    if sys.has_env("GRACE_CACHE_DIR") {
        let d = sys.env("GRACE_CACHE_DIR")
        if str.len(d) > 0 && fs.mkdir_all(d) { return d }
    }
    if sys.has_env("XDG_CACHE_HOME") {
        let xdg = sys.env("XDG_CACHE_HOME")
        if str.len(xdg) > 0 {
            let d = fs.path_join(xdg, "grace")
            if fs.mkdir_all(d) { return d }
        }
    }
    if sys.has_env("HOME") {
        let home = sys.env("HOME")
        if str.len(home) > 0 {
            let d = fs.path_join(fs.path_join(home, ".cache"), "grace")
            if fs.mkdir_all(d) { return d }
        }
    }
    if sys.has_env("LOCALAPPDATA") {
        let lap = sys.env("LOCALAPPDATA")
        if str.len(lap) > 0 {
            let d = fs.path_join(lap, "grace")
            if fs.mkdir_all(d) { return d }
        }
    }
    if sys.has_env("USERPROFILE") {
        let up = sys.env("USERPROFILE")
        if str.len(up) > 0 {
            let d = fs.path_join(fs.path_join(up, ".cache"), "grace")
            if fs.mkdir_all(d) { return d }
        }
    }
    let fb = fs.path_join(sys.temp_dir(), "grace-cache")
    let _ = fs.mkdir_all(fb)
    fb
}

fn bp_web_html_shell(title: str, inline_js: bool, wasm_b64: str) -> str {
    var sb = StringBuilder.with_capacity(16384 + str.len(wasm_b64))
    sb.push_str("<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n")
    sb.push_str("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n")
    sb.push_str("<meta name=\"theme-color\" content=\"#050505\">\n")
    sb.push_str("<link rel=\"icon\" type=\"image/svg+xml\" href=\"/favicon.svg\">\n")
    sb.push_str("<link rel=\"preconnect\" href=\"https://fonts.googleapis.com\">\n")
    sb.push_str("<link rel=\"preconnect\" href=\"https://fonts.gstatic.com\" crossorigin>\n")
    sb.push_str("<link rel=\"stylesheet\" href=\"https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800;900&family=JetBrains+Mono:wght@400;500;600;700&display=swap\">\n")
    sb.push_str("<title>")
    sb.push_str(title)
    sb.push_str("</title>\n<style>\n")
    sb.push_str(":root{color-scheme:dark}\n")
    sb.push_str("*,*::before,*::after{box-sizing:border-box}\n")
    sb.push_str("html,body{margin:0;padding:0;min-height:100%;width:100%;overflow-x:clip;background:#050505;")
    sb.push_str("font-family:'Inter','Helvetica Neue','Neue Haas Grotesk',-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;")
    sb.push_str("-webkit-font-smoothing:antialiased;-moz-osx-font-smoothing:grayscale}\n")
    sb.push_str("::selection{background:#ff3b1f;color:#050505}\n")
    sb.push_str("</style>\n</head>\n<body>\n<div id=\"grace-root\"></div>\n")
    if inline_js {
        sb.push_str("<script>\n")
        sb.push_str(embedded_ui_web_host_js())
        sb.push_str("\nwindow.__graceBootWeb({wasmBase64:\"")
        sb.push_str(wasm_b64)
        sb.push_str("\"});\n</script>\n")
    } else {
        sb.push_str("<script src=\"/grace_web.js\"></script>\n")
        sb.push_str("<script>window.__graceBootWeb({wasmUrl:\"/app.wasm\"});</script>\n")
    }
    sb.push_str("</body>\n</html>\n")
    sb.finish()
}

/// Writes a deployable browser bundle from `cached_wasm`:
/// - If `out_path` ends with `.html`: writes a single self-contained standalone `.html` (inline WASM + JS).
/// - Otherwise: writes directory `out_path/` containing `index.html`, `grace_web.js`, and `app.wasm`.
pub fn bp_write_web_bundle(cached_wasm: str, out_path: str, title: str) -> bool with fs.Read + fs.Write {
    if str.ends_with(out_path, ".html") || str.ends_with(out_path, ".htm") {
        let parent = fs.path_parent(out_path)
        if str.len(parent) > 0 { let _ = fs.mkdir_all(parent) }
        let wbytes = fs.read_bytes(cached_wasm)
        let b64 = enc.base64_encode_bytes(wbytes)
        let html = bp_web_html_shell(title, true, b64)
        if !fs.write_text(out_path, html) {
            g_bp_err = str.concat("failed to write standalone HTML ", out_path)
            return false
        }
        return true
    }
    if !fs.mkdir_all(out_path) {
        g_bp_err = str.concat("failed to create web output directory ", out_path)
        return false
    }
    let wasm_dest = fs.path_join(out_path, "app.wasm")
    let js_dest = fs.path_join(out_path, "grace_web.js")
    let html_dest = fs.path_join(out_path, "index.html")
    if !fs.copy_file(cached_wasm, wasm_dest) {
        g_bp_err = str.concat("failed to copy wasm to ", wasm_dest)
        return false
    }
    if !fs.write_text(js_dest, embedded_ui_web_host_js()) {
        g_bp_err = str.concat("failed to write ", js_dest)
        return false
    }
    if !fs.write_text(html_dest, bp_web_html_shell(title, false, "")) {
        g_bp_err = str.concat("failed to write ", html_dest)
        return false
    }
    true
}

/// Injects inline `grace_web.js` + base64-encoded `cached_wasm` into a prerendered SSR HTML file,
/// producing a single self-contained standalone `.html` file with both instant SSR and WASM hydration.
pub fn bp_inject_inline_web_into_ssr(ssr_html: str, cached_wasm: str, out_path: str) -> bool with fs.Read + fs.Write {
    let parent = fs.path_parent(out_path)
    if str.len(parent) > 0 { let _ = fs.mkdir_all(parent) }
    let wbytes = fs.read_bytes(cached_wasm)
    let b64 = enc.base64_encode_bytes(wbytes)
    var boot = StringBuilder.with_capacity(16384 + str.len(b64))
    boot.push_str("<script>\n")
    boot.push_str(embedded_ui_web_host_js())
    boot.push_str("\nwindow.__graceBootWeb({wasmBase64:\"")
    boot.push_str(b64)
    boot.push_str("\"});\n</script>\n")
    let boot_str = boot.finish()
    let pos = str.rfind(ssr_html, "</body>")
    var final_html: str = ""
    if pos >= 0 {
        final_html = str.concat(str.slice(ssr_html, 0, pos), str.concat(boot_str, str.slice(ssr_html, pos, str.len(ssr_html))))
    } else {
        final_html = str.concat(ssr_html, boot_str)
    }
    if !fs.write_text(out_path, final_html) {
        g_bp_err = str.concat("failed to write standalone SSR HTML ", out_path)
        return false
    }
    true
}

/// Returns a cache directory ready to serve a live web app via `grace run --target web`.
pub fn bp_web_dev_bundle_dir(cached_wasm: str, title: str) -> str with fs.Read + fs.Write {
    let cache_dir = bp_cache_dir()
    let dev_dir = fs.path_join(cache_dir, "web_dev")
    let _ = fs.remove_all(dev_dir)
    let _ = fs.mkdir_all(dev_dir)
    if !bp_write_web_bundle(cached_wasm, dev_dir, title) { return "" }
    dev_dir
}
