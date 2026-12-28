// examples/web_api_server.grace — Production-Style Grace REST JSON API + SSR Dashboard.
//
// Demonstrates day-to-day web development in Grace:
// - Declarative CLI flags (`--port`, `--host`, `--self-test`) via `std.cli`
// - Dynamic routing with `:id` params, JSON bodies, `JsonBuilder`, CORS, and logging
// - Unified `html { ... }` View DSL with `for item in collection` loops & auto-XSS escaping
// - Run live:      `grace run examples/web_api_server.grace -- --port 8080`
// - Run self-test: `grace run examples/web_api_server.grace -- --self-test`

use std.str
use std.time
use std.json
use std.http
use std.cli
use std.web

// In-memory task store (`id -> title`)
static mut g_tasks: Dict = 0
static mut g_next_id: i64 = 1

fn init_store() {
    g_tasks = Dict.new()
    g_tasks.set("1", "Ship self-hosted Grace compiler")
    g_tasks.set("2", "Build native POSIX HTTP/1.1 server & client")
    g_tasks.set("3", "Write zero-dependency CLI tools")
    g_next_id = 4
}

fn render_dashboard(req: Request) -> Response {
    let filter = req.query("q").to_lower()
    let keys = g_tasks.keys()
    let now_str = format_iso8601_utc(unix_now_sec())

    let body = html {
        main.wrap {
            header.top {
                h1 { "Grace Task API" }
                p.meta { "UTC: $now_str · ${g_tasks.len()} tasks" }
            }
            ul#tasks {
                for id in keys {
                    let title = g_tasks.get(id)
                    if filter.is_empty() || title.to_lower().contains(filter) {
                        li.task(data-id: id) {
                            span.tid { "#$id " }
                            span.title { { title } }
                        }
                    }
                }
            }
        }
    }
    let css = "body{font-family:system-ui,sans-serif;max-width:680px;margin:40px auto;padding:0 16px;background:#faf8f4;color:#111}li{padding:8px 0;border-bottom:1px solid #e5e1d8}.tid{font-weight:700;color:#c23b22}"
    Response.html(web_document("Grace Task API", "REST + SSR Demo", css, body, ""))
}

fn api_list_tasks(req: Request) -> Response {
    let keys = g_tasks.keys()
    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_i64("count", keys.len())
    jb.key("tasks")
    jb.begin_arr()
    for id in keys {
        jb.begin_obj()
        jb.kv_str("id", id)
        jb.kv_str("title", g_tasks.get(id))
        jb.end_obj()
    }
    jb.end_arr()
    jb.end_obj()
    Response.json(jb.finish())
}

fn api_get_task(req: Request) -> Response {
    let id = req.param("id")
    if !g_tasks.contains(id) {
        return Response.json(404, "{\"error\":\"task not found\"}")
    }
    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_str("id", id)
    jb.kv_str("title", g_tasks.get(id))
    jb.end_obj()
    Response.json(jb.finish())
}

fn api_create_task(req: Request) -> Response {
    let doc = req.json()
    if !doc.is_valid() {
        return Response.json(400, "{\"error\":\"invalid JSON body\"}")
    }
    let title = doc.get_str("title").trim()
    if title.is_empty() {
        return Response.json(422, "{\"error\":\"title is required\"}")
    }
    let id = i64_to_str(g_next_id)
    g_next_id += 1
    g_tasks.set(id, title)
    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_str("id", id)
    jb.kv_str("title", title)
    jb.end_obj()
    Response.json(201, jb.finish())
}

fn api_delete_task(req: Request) -> Response {
    let id = req.param("id")
    if !g_tasks.remove(id) {
        return Response.json(404, "{\"error\":\"task not found\"}")
    }
    Response.empty(204)
}

fn build_app() -> HttpServer {
    var app = HttpServer.new()
    app.cors("*")
    app.get("/", render_dashboard)
    app.get("/health", |req| Response.json("{\"status\":\"ok\",\"service\":\"grace-tasks\"}"))
    app.get("/api/tasks", api_list_tasks)
    app.get("/api/tasks/:id", api_get_task)
    app.post("/api/tasks", api_create_task)
    app.delete("/api/tasks/:id", api_delete_task)
    app
}

fn run_self_test() -> i64 {
    var app = build_app()
    let port = app.start_bg(0)
    assert(port > 0)
    defer { app.stop() }
    let base = "http://127.0.0.1:" + i64_to_str(port)

    let h = http_get(base + "/health")
    assert(h.status() == 200)
    assert(h.json().get_str("status") == "ok")

    let list1 = http_get(base + "/api/tasks")
    assert(list1.status() == 200)
    assert(list1.json().get_i64("count") == 3)

    let created = http_post_json(base + "/api/tasks", "{\"title\":\"Benchmark web latency\"}")
    assert(created.status() == 201)
    let new_id = created.json().get_str("id")
    assert(new_id == "4")

    let fetched = http_get(base + "/api/tasks/" + new_id)
    assert(fetched.status() == 200)
    assert(fetched.json().get_str("title") == "Benchmark web latency")

    let dash = http_get(base + "/?q=Benchmark")
    assert(dash.status() == 200)
    assert(dash.body().contains("Benchmark web latency"))
    assert(!dash.body().contains("Ship self-hosted"))

    let del = http_request("DELETE", base + "/api/tasks/" + new_id, "", "", "")
    assert(del.status() == 204)

    let gone = http_get(base + "/api/tasks/" + new_id)
    assert(gone.status() == 404)

    println("web_api_server self-test passed (7/7 endpoints verified on port $port)")
    0
}

fn main() -> i64 {
    init_store()

    var cli = Cli.new("grace-tasks", "0.2.1", "Zero-dependency REST JSON + SSR Task API in Grace")
    cli.opt("host", "H", "127.0.0.1", "Bind host address")
    cli.opt("port", "p", "8080", "Listen TCP port")
    cli.flag("quiet", "q", "Disable HTTP request logs")
    cli.flag("self-test", "t", "Boot on an ephemeral port, run CRUD HTTP checks, and exit")
    let _ = cli.parse()

    if cli.wants_help() {
        print(cli.help_text())
        return 0
    }
    if cli.wants_version() {
        println("grace-tasks 0.2.1")
        return 0
    }
    if cli.has("self-test") {
        return run_self_test()
    }

    let host = cli.get("host")
    let port = cli.get_i64("port", 8080)
    var app = build_app()
    if !cli.has("quiet") { app.logger(true) }
    app.listen_host(host, port)
}
