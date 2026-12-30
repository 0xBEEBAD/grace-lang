// Native SSR integration tests. All network traffic stays on loopback.
use std.fs
use std.http
use std.http.{HttpServer, Request, Response}
use std.json
use std.rt_fs_sys_time.{fs_temp_dir_create}
use std.str
use std.ui.{App, Window, Router, Signal, StrSignal}
use std.web.{UiNode}

fn loopback(port: i64) -> str {
    "http://127.0.0.1:" + str.from_i64(port)
}

test "direct SSR escapes state, metadata, script URLs and embedded documents" {
    let app = App.new("State")
    let win = app.window("<Home> & friends", 640, 400)
    win.set_description("say \"hi\" & go")
    app.set_ssr_data("", "ignored")
    assert !app.has_ssr_data("")
    app.set_ssr_data("empty", "")
    assert app.has_ssr_data("empty")
    assert app.get_ssr_data("absent") == ""
    let key = "key</ScRiPt>"
    let value = "a\"b\n</script><!--<script>é"
    app.set_ssr_data(key, "old")
    app.set_ssr_data(key, value)
    assert app.get_ssr_data(key) == value
    let markup = "<STYLE>:root{--fg:#fff}body{color:var(--fg)}.body-copy{padding:0}</STYLE><BODY><p>Article</p><ScRiPt>omitMe()</sCrIpT ></BODY>"
    win.render(|| {
        let phase = if app.is_ssr() { "server" } else { "client" }
        ui {
            VStack {
                Text { "$phase" }
                WebView#article(html: markup)
                WebView#remote(url: "https://example.org/?a=1&b=2")
            }
        }
    })
    let doc = win.render_ssr_document("/boot.js?v=1&x=2", "/a\"</script>.wasm")
    assert !app.is_ssr()
    assert doc.contains("<title>&lt;Home&gt; &amp; friends</title>")
    assert doc.contains("content=\"say &quot;hi&quot; &amp; go\"")
    assert doc.contains("src=\"/boot.js?v=1&amp;x=2\"")
    assert doc.contains("wasmUrl:\"/a\\\"<\\/script>.wasm\"")
    assert doc.contains(">server</span>")
    assert doc.contains(":host{--fg:#fff}.grace-wv-body{color:var(--fg)}.body-copy{padding:0}")
    assert doc.contains("<p>Article</p>")
    assert !doc.contains("omitMe")
    assert doc.contains("<iframe id=\"remote\"")
    assert doc.contains("src=\"https://example.org/?a=1&amp;b=2\"")
    let marker = "<script id=\"__grace-state\" type=\"application/json\">"
    let start = str.find(doc, marker) + str.len(marker)
    let end = str.find_from(doc, "</script>", start)
    let state = json.parse(str.slice(doc, start, end))
    assert state.is_valid() && state.get_str(key) == value
    assert state.has_key("empty") && state.len() == 2
    app.clear_ssr_data()
    assert !app.has_ssr_data(key)
    let static_html = win.render_ssr_document("/boot.js", "")
    assert !static_html.contains("__grace-state")
    assert !static_html.contains("__graceBootWeb")
}

test "SSG renders nested filenames, refreshes per-request data and handles missing windows" {
    let dir = fs_temp_dir_create("grace_ui_ssg_")
    assert !str.is_empty(dir)
    let app = App.new("Static")
    assert app.prerender(dir, "", "") == -1
    let win = app.window("Static", 640, 400)
    assert app.prerender("", "", "") == -1
    let router = Router.new("/")
    router.route("/")
    router.route("/news/latest.html")
    router.route("/archive")
    win.set_router(router)
    let calls = Signal.new(0)
    app.on_ssr(|url| {
        assert app.is_ssr()
        assert !app.has_ssr_data("request")
        app.set_ssr_data("request", url)
        let _ = calls.add(1)
    })
    win.render(|| {
        let path = router.path()
        let request = app.get_ssr_data("request")
        ui { Text { "$path|$request" } }
    })
    assert app.prerender(dir, "", "") == 3
    assert calls.get() == 3 && !app.is_ssr()
    assert fs.read_text(dir + "/index.html").contains("/|/")
    assert fs.read_text(dir + "/news/latest.html").contains("/news/latest.html|/news/latest.html")
    assert fs.read_text(dir + "/archive/index.html").contains("/archive|/archive")
    assert fs.remove_all(dir)
}

test "SSG defaults to one page and follows the active router used by a render closure" {
    let dir = fs_temp_dir_create("grace_ui_default_")
    assert !str.is_empty(dir)
    let app = App.new("Default")
    let win = app.window("Default", 320, 200)
    win.render(|| { ui { Text { "Root page" } } })
    assert app.prerender(dir, "", "") == 1
    assert fs.read_text(dir + "/index.html").contains("Root page")

    let router = Router.new("/")
    router.route("/one")
    router.route("/two")
    win.render(|| {
        let page = router.path()
        ui { Text { "Current route $page" } }
    })
    assert app.prerender(dir, "", "") == 2
    assert fs.read_text(dir + "/one/index.html").contains("Current route /one")
    assert fs.read_text(dir + "/two/index.html").contains("Current route /two")
    assert fs.remove_all(dir)
}

@server
fn ssr_echo(s: str) -> str { "echo:" + s }

test "live SSR uses raw query, isolates state, dispatches RPC and serves exact assets across restarts" {
    let dir = fs_temp_dir_create("grace_ui_live_")
    assert !str.is_empty(dir)
    assert fs.write_text(dir + "/index.html", "static index")
    assert fs.write_text(dir + "/boot.js", "window.boot = true")
    assert fs.write_text(dir + "/post.html", "static post")
    var wasm = Bytes.new()
    wasm.push(0)
    wasm.push_str("asm")
    assert fs.write_bytes(dir + "/app.wasm", wasm)
    let app = App.new("Live")
    let win = app.window("Live", 640, 400)
    let router = Router.new("/")
    win.set_router(router)
    app.on_ssr(|url| {
        assert app.is_ssr() && !app.has_ssr_data("url")
        app.set_ssr_data("url", url)
    })
    win.render(|| {
        if router.path() == "/gone" { win.set_status(410) }
        let url = app.get_ssr_data("url")
        ui { Text { "URL=$url" } }
    })
    let port = app.start_server_bg(0, dir)
    assert port > 0
    let base = loopback(port)
    app.set_api_base(base + "///")
    let js = http.get(base + "/boot.js")
    assert js.status() == 200 && js.body() == "window.boot = true"
    let binary = http.get(base + "/app.wasm")
    assert binary.status() == 200 && binary.header("Content-Type") == "application/wasm"
    assert binary.header("Content-Length") == "4"
    let home = http.get(base + "/")
    assert home.body().contains("URL=/") && !home.body().contains("static index")
    assert home.header("Cache-Control") == "no-store"
    let answer = StrSignal.new("")
    app.fetch_get("post?q=x%20y&n=1", |status, body| {
        assert status == 200
        answer.set(body)
    })
    assert answer.get().contains("URL=/post?q=x%20y&amp;n=1")
    assert !answer.get().contains("static post")
    assert http.get(base + "/gone").status() == 410
    assert http.get(base + "/").status() == 200
    app.fetch_post("/_rpc/ssr_echo", "[\"hello\"]", |status, body| {
        assert status == 200
        answer.set(json.parse(body).get_str("data"))
    })
    assert answer.get() == "echo:hello"
    assert http.get(base + "/_rpc/ssr_echo").status() == 405
    assert http.request("OPTIONS", base + "/_rpc/ssr_echo", "", "", "").status() == 204
    assert http.post_json(base + "/_rpc/unknown", "[]").status() == 404
    let second = app.start_server_bg(0, "")
    assert second > 0
    app.fetch_get(loopback(second) + "/boot.js", |status, body| {
        assert status == 200
        answer.set(body)
    })
    assert answer.get().contains("URL=/boot.js")
    app.stop_server()
    app.stop_server()
    app.set_api_base("")
    app.fetch_post("/_rpc/ssr_echo", "[\"local\"]", |status, body| {
        assert status == 200
        answer.set(json.parse(body).get_str("data"))
    })
    assert answer.get() == "echo:local"
    assert fs.remove_all(dir)
}

test "fetch carries custom HTTP method, content type and body over TCP" {
    var service = HttpServer.new()
    service.patch("/v1/item", |req| {
        Response.text(202, req.method() + "|" + req.header("Content-Type") + "|" + req.body())
    })
    let port = service.start_bg(0)
    assert port > 0
    let app = App.new("Client")
    app.set_api_base(loopback(port) + "/v1/")
    let result = StrSignal.new("")
    app.fetch("PATCH", "item", "delta", "text/plain", |status, body| {
        assert status == 202
        result.set(body)
    })
    assert result.get() == "PATCH|text/plain|delta"
    service.stop()
}
