# Guide: HTTP/1.1 Servers, JSON & Clients

Grace ships a zero-dependency, multi-threaded HTTP/1.1 server and client in [std.http](../std/http.html) paired with a flat-tape JSON parser and streaming builder in [std.json](../std/json.html) — working natively on Linux, macOS, and Windows (POSIX sockets & Winsock2).

## Building a REST JSON + SSR Server

Import `HttpServer`, `Request`, and `Response` from `std.http` and `JsonDoc` / `JsonBuilder` from `std.json`. Route handlers can be either named functions or capturing closures:

```grace
use std.str
use std.json.{JsonBuilder}
use std.http.{HttpServer, Request, Response}
use std.sync.{AtomicI64}

fn handle_user(req: Request) -> Response {
    let id = req.param("id")
    let role = req.query_or("role", "member")
    let limit = req.query_i64("limit", 20)

    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_str("id", id)
    jb.kv_str("role", role)
    jb.kv_i64("limit", limit)
    jb.end_obj()

    Response.json(200, jb.finish())
        .header("X-Service", "grace-api")
        .cookie("seen", id)
}

fn handle_echo(req: Request) -> Response {
    let doc = req.json()
    if !doc.is_valid() {
        return Response.json(400, "{\"error\":\"invalid json\"}")
    }
    let name = doc.get_str("name")
    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_bool("ok", true)
    jb.kv_str("greeting", "hello, $name")
    jb.end_obj()
    Response.json(201, jb.finish())
}

fn main() -> i64 {
    let hits = AtomicI64.new(0)
    var app = HttpServer.new()
    app.cors("*")
    app.logger(true)

    // Capturing closure route sharing thread-safe AtomicI64 state
    app.get("/health", |req| {
        let n = hits.fetch_add(1) + 1
        Response.json(200, "{\"ok\":true,\"hits\":$n}")
    })

    // Named params (`:id`), wildcard tails (`*rest`), and SSR HTML
    app.get("/users/:id", handle_user)
    app.post("/echo", handle_echo)
    app.get("/files/*rest", |req| Response.text(req.param("rest")))
    app.get("/", |req| {
        let page = html {
            main#app {
                h1 { "Grace API" }
                p { "Zero dependencies. Native HTTP/1.1." }
            }
        }
        Response.html(page)
    })

    let _ = app.listen_host("127.0.0.1", 8080)
    0
}
```

## Request & Response Cheatsheet

### Reading Incoming `Request`s

- `req.method()`, `req.path()`, `req.raw_query()`, `req.body()`, `req.remote_addr()`
- `req.param("id")` — extracts `:id` or `*rest` route parameters
- `req.query("k")`, `req.query_or("k", "default")`, `req.query_i64("limit", 20)`
- `req.header("Authorization")` — case-insensitive header lookup
- `req.cookie("sid")` — parsed cookie value
- `req.json()` — parses request body into a `JsonDoc`

### Building `Response`s Fluently

- `Response.json(200, body)` or `Response.json(body)` (defaults to `200`)
- `Response.html(body)` / `Response.html(200, body)`
- `Response.text(body)` / `Response.text(200, body)`
- `Response.empty(204)` / `Response.redirect("/login", 302)`
- Chain `.status(code)`, `.header("Name", "Value")`, and `.cookie("k", "v; Path=/; HttpOnly")`

## Working With JSON (`std.json`)

- **Parsing**: `let doc = JsonDoc.parse(raw)` builds a flat structural tape. Query keys with `doc.is_valid()`, `doc.has_key("k")`, `doc.get_str("k")`, `doc.get_i64("k")`, `doc.get_bool("k")`, or nested dotted paths with `doc.get_path("user.profile.name")` and `doc.get_path_i64("items.0.id")`.
- **Building**: `JsonBuilder.new()` auto-escapes all strings and tracks commas cleanly across nested `begin_obj()`/`end_obj()` and `begin_arr()`/`end_arr()`.

## Integration-Testing Your Server Over Loopback TCP

Use `app.start_bg(0)` (ephemeral OS port) + `defer { app.stop() }` + `http.get` / `http.post_json` / `http.request` to write fast, reliable end-to-end HTTP tests that never collide on ports:

```grace
use std.str
use std.http
use std.http.{HttpServer, Request, Response}

test "loopback HTTP server and client round-trip" {
    var app = HttpServer.new()
    app.get("/hello/:name", |req| Response.json(200, "{\"hi\":\"${req.param("name")}\"}"))

    let port = app.start_bg(0)
    assert port > 0
    defer { app.stop() }

    let res = http.get("http://127.0.0.1:" + str.from_i64(port) + "/hello/Grace")
    assert res.ok()
    assert res.status() == 200
    assert res.json().get_str("hi") == "Grace"
}
```

See the full production-style example in [examples/web_api_server.grace](https://github.com/egoist/grace/blob/master/examples/web_api_server.grace).
