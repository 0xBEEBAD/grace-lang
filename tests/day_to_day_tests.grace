// tests/day_to_day_tests.grace — Exhaustive Day-to-Day Language & Stdlib Integration Tests.
//
// Verifies every ergonomic feature needed for real CLI tools and web servers:
// - Native `str` operators & rich methods, `??` coalesce
// - First-class `f64` arithmetic, comparisons, casts, interpolation & formatting
// - String `match`, OR patterns, range patterns, `is` operator
// - `for item in collection` (`Vec`, `StrVec`, `Bytes`, `str`) + inside `html {}` & `ui {}`
// - Real `defer` and `errdefer` LIFO execution across exit, return, break, and throw
// - First-class function pointers & inline closures (`|x| ...` and `{ x => ... }`)
// - `Dict`, `JsonBuilder`, `JsonDoc.get_path`, `std.time`, `Regex`, `std.fs`, `std.sys`, `Cli`, ANSI
// - Live multi-route POSIX HTTP/1.1 Server + Client integration test over loopback TCP

use std.str
use std.fs
use std.sys
use std.time
use std.json
use std.http
use std.cli
use std.regex
use std.web

// ---------- Helper functions for defer/errdefer, fn pointers, and HTTP handlers ----------

static mut g_log: str = ""
static mut g_coal_calls: i64 = 0

fn bump_coal_fallback() -> str {
    g_coal_calls += 1
    "fallback"
}

fn defer_normal_return(early: bool) -> i64 {
    g_log = ""
    defer { g_log += "1" }
    defer { g_log += "2" }
    errdefer { g_log += "E" }
    if early {
        defer { g_log += "I" }
        return 77
    }
    defer { g_log += "3" }
    42
}

fn defer_throwing(should_fail: bool) -> i64 throws i64 {
    g_log = ""
    defer { g_log += "A" }
    errdefer { g_log += "E1" }
    defer { g_log += "B" }
    errdefer { g_log += "E2" }
    if should_fail {
        throw 99
    }
    10
}

fn triple(x: i64) -> i64 { x * 3 }

fn apply_twice(f: fn(i64) -> i64, x: i64) -> i64 {
    f(f(x))
}

fn apply_bin(f: fn(i64, i64) -> i64, a: i64, b: i64) -> i64 {
    f(a, b)
}

fn handle_user(req: Request) -> Response {
    let uid = req.param("id")
    let role = req.query_or("role", "guest")
    let limit = req.query_i64("limit", 10)
    let tok = req.header("x-token")
    let sid = req.cookie("sid")

    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_str("id", uid)
    jb.kv_str("role", role)
    jb.kv_i64("limit", limit)
    jb.kv_str("token", tok)
    jb.kv_str("sid", sid)
    jb.kv_str("method", req.method())
    jb.kv_str("path", req.path())
    jb.end_obj()

    Response.json(200, jb.finish())
        .header("X-Handler", "handle_user")
        .cookie("seen", uid)
}

fn handle_echo(req: Request) -> Response {
    let doc = req.json()
    if !doc.is_valid() {
        return Response.json(400, "{\"error\":\"invalid json\"}")
    }
    let name = doc.get_str("name")
    let count = doc.get_i64("count")
    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_bool("ok", true)
    jb.kv_str("echo", "hello, " + name)
    jb.kv_i64("doubled", count * 2)
    jb.end_obj()
    Response.json(201, jb.finish())
}

// ---------- Tests ----------

test "native str operators, rich str methods, and coalesce ??" {
    let a = "grace"
    let b = "lang"
    let joined = a + "-" + b
    assert(joined == "grace-lang")
    assert(joined != "rust-lang")
    assert("apple" < "banana")
    assert("apple" <= "apple")
    assert("zebra" > "alpha")
    assert("zebra" >= "zebra")

    var acc: str = "hi"
    acc += " "
    acc += "world"
    assert(acc == "hi world")

    // Rich direct str methods
    assert("  Grace Lang \n".trim() == "Grace Lang")
    assert("Grace".to_lower() == "grace")
    assert("Grace".to_upper() == "GRACE")
    assert("hello world".contains("world"))
    assert(!"hello world".contains("xyz"))
    assert("foo-bar-baz".replace("-", "_") == "foo_bar_baz")
    assert("prefix_value_suffix".strip_prefix("prefix_").strip_suffix("_suffix") == "value")
    assert("ab".repeat(3) == "ababab")
    assert("abcdef".slice(1, 4) == "bcd")
    assert("abcabc".find("bc") == 1)
    assert("abcabc".rfind("bc") == 4)
    assert("42".parse_i64() == 42)
    assert("bad".parse_i64_or(99) == 99)

    let parts = "one,two,three".split(",")
    assert(parts.len() == 3)
    assert(parts.get(0) == "one")
    assert(parts.get(1) == "two")
    assert(parts.get(2) == "three")
    assert(parts.join("|") == "one|two|three")

    let ls = "line1\r\nline2\nline3\n".lines()
    assert(ls.len() == 3)
    assert(ls.get(0) == "line1")
    assert(ls.get(2) == "line3")

    assert(str_pad_left("7", 3, "0") == "007")
    assert(str_pad_right("ok", 5, ".") == "ok...")
    assert(str_is_empty(""))
    assert(!str_is_empty("x"))

    // Coalesce `??` (short-circuits RHS when LHS is non-empty / non-zero)
    g_coal_calls = 0
    let s1 = "present" ?? bump_coal_fallback()
    assert(s1 == "present")
    assert(g_coal_calls == 0)

    let empty: str = ""
    let s2 = empty ?? bump_coal_fallback()
    assert(s2 == "fallback")
    assert(g_coal_calls == 1)

    let n1 = 0 ?? 42
    let n2 = 7 ?? 42
    assert(n1 == 42)
    assert(n2 == 7)
}

test "first-class f64 arithmetic, comparisons, casts, interpolation, and parsing" {
    let pi: f64 = 3.14159
    let r: f64 = 2.0
    let area = pi * r * r
    assert(area > 12.56 && area < 12.57)
    assert(f64_to_str(area, 2) == "12.57")

    let neg = -r
    assert(neg < 0.0)
    assert(neg + 2.0 == 0.0)
    assert(10.0 / 4.0 == 2.5)
    assert(2.5 * 4 == 10.0)

    var total: f64 = 1.5
    total += 2.25
    total -= 0.75
    assert(total == 3.0)

    // Casts i64 <-> f64
    let i_val: i64 = 7
    let f_val = (i_val as f64) / 2.0
    assert(f_val == 3.5)
    assert((f_val as i64) == 3)

    // String interpolation & parsing
    let msg = "half=$f_val ok=${true}"
    assert(msg == "half=3.5 ok=true")
    let parsed = parse_f64_or("6.25", 0.0)
    assert(parsed == 6.25)
    assert("1.5".parse_f64() == 1.5)
    assert(parse_f64_or("nope", -1.5) == -1.5)
}

test "string match, OR patterns, range patterns, and `is` operator" {
    let verb = "HEAD"
    let kind = match verb {
        "GET" | "HEAD" => "read",
        "POST" | "PUT" | "PATCH" => "write",
        "DELETE" => "delete",
        _ => "other",
    }
    assert(kind == "read")

    let status: i64 = 201
    let bucket = match status {
        200..=299 => "2xx",
        300..=399 => "3xx",
        400..=499 => "4xx",
        500..=599 => "5xx",
        _ => "other",
    }
    assert(bucket == "2xx")

    assert(status is 200..=299)
    assert(!(status is 400..=499))
    assert(verb is "GET" | "HEAD")
    assert(!(verb is "POST" | "DELETE"))
}

test "for item in collection (Vec, StrVec, Bytes, str) and inside html/ui View DSL" {
    var nums = Vec.new()
    nums.push(10)
    nums.push(20)
    nums.push(30)
    var sum: i64 = 0
    for x in nums {
        sum += x
    }
    assert(sum == 60)

    var words = StrVec.new()
    words.push("alpha")
    words.push("beta")
    words.push("gamma")
    var csv: str = ""
    for w in words {
        if !csv.is_empty() { csv += "," }
        csv += w
    }
    assert(csv == "alpha,beta,gamma")

    // Temporary collection expression (`s.split(",")`) with break & continue
    var picked: str = ""
    for p in "a,skip,b,stop,c".split(",") {
        if p == "skip" { continue }
        if p == "stop" { break }
        picked += p
    }
    assert(picked == "ab")

    // Bytes & str byte iteration
    var bs = Bytes.new()
    bs.push_str("ABC")
    var bsum: i64 = 0
    for b in bs { bsum += b }
    assert(bsum == 65 + 66 + 67)

    var ssum: i64 = 0
    for ch in "123" { ssum += ch - 48 }
    assert(ssum == 6)

    // `for item in collection` inside `html { ... }` AND `ui { ... }`
    let page = html {
        ul.items {
            for w in words {
                li { { w } }
            }
        }
    }
    assert(page == "<ul class=\"items\"><li>alpha</li><li>beta</li><li>gamma</li></ul>")

    let tree = ui {
        VStack {
            for w in words {
                Text { { w } }
            }
        }
    }
    assert(tree.child_count() == 3)
    assert(tree.child(1).text() == "beta")
}

test "real defer and errdefer LIFO execution on exit, return, break, and throw" {
    let r1 = defer_normal_return(false)
    assert(r1 == 42)
    assert(g_log == "321")

    let r2 = defer_normal_return(true)
    assert(r2 == 77)
    assert(g_log == "I21")

    let r3 = defer_throwing(false) catch e { e }
    assert(r3 == 10)
    assert(g_log == "BA")

    let r4 = defer_throwing(true) catch e { e }
    assert(r4 == 99)
    assert(g_log == "E2BE1A")

    // Defer inside loop with break
    var trace: str = ""
    for i in 0..5 {
        defer { trace += i64_to_str(i) }
        if i == 2 { break }
    }
    assert(trace == "012")
}

test "first-class function pointers and inline non-capturing closures" {
    let f = triple
    assert(f(7) == 21)
    assert(apply_twice(triple, 2) == 18)
    assert(apply_twice(|x: i64| x + 5, 10) == 20)
    assert(apply_twice({ x: i64 => x * 2 }, 3) == 12)
    assert(apply_bin(|a: i64, b: i64| a * 10 + b, 4, 2) == 42)
}

test "Dict, JsonBuilder, JsonDoc.get_path, and std.time" {
    var d = Dict.new()
    d.set("host", "127.0.0.1")
    d.set("port", "8080")
    d.set("env", "prod")
    assert(d.len() == 3)
    assert(d.contains("host"))
    assert(d.get("host") == "127.0.0.1")
    assert(d.get_or("missing", "def") == "def")
    let ks = d.keys()
    assert(ks.len() == 3)
    assert(ks.get(0) == "env")
    assert(d.remove("env"))
    assert(d.len() == 2)

    // JsonBuilder with nested objects, arrays, escapes, floats, bools, nulls
    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_str("msg", "hello \"grace\"\nline2")
    jb.kv_i64("code", 200)
    jb.kv_f64("score", 9.5)
    jb.kv_bool("active", true)
    jb.kv_null("err")
    jb.key("user")
    jb.begin_obj()
    jb.kv_str("name", "Ashcroft")
    jb.key("tags")
    jb.begin_arr()
    jb.push_str("fast")
    jb.push_str("safe")
    jb.end_arr()
    jb.end_obj()
    jb.end_obj()

    let payload = jb.finish()
    assert(json_validate(payload))
    let doc = json_parse(payload)
    assert(doc.is_valid())
    assert(doc.has_key("user"))
    assert(!doc.has_key("nope"))
    assert(doc.get_str("msg") == "hello \"grace\"\nline2")
    assert(doc.get_path("user.name") == "Ashcroft")
    assert(doc.get_path("user.tags.1") == "safe")
    assert(doc.get_path_i64("code") == 200)

    // Wall-clock time & formatting
    let now_s = unix_now_sec()
    let now_ms = unix_now_ms()
    assert(now_s > 1_700_000_000)
    assert(now_ms >= now_s * 1000)
    assert(format_iso8601_utc(0) == "1970-01-01T00:00:00Z")
    assert(format_http_date(0) == "Thu, 01 Jan 1970 00:00:00 GMT")
    sleep_ms(1)
}

test "Regex, extended std.fs (walk/glob/lines/append), and std.sys" {
    let re = Regex.compile("([a-z]+)=([0-9]+)")
    assert(re.is_valid())
    assert(re.is_match("port=8080"))
    assert(!re.is_match("port=abc"))
    assert(re.find("x=1 y=22") == "x=1")
    assert(re.find_start("  k=99") == 2)
    assert(re.find_end("  k=99") == 6)
    assert(re.group("port=8080", 1) == "port")
    assert(re.group("port=8080", 2) == "8080")
    let all = re.find_all("a=1 b=22 c=333")
    assert(all.len() == 3)
    assert(all.get(2) == "c=333")
    assert(re.replace_all("a=1 b=2", "X") == "X X")
    assert(regex_is_match("^grace-[0-9]+$", "grace-42"))
    assert(regex_replace_all("[0-9]+", "v1.2.3", "#") == "v#.#.#")

    // Glob matching
    assert(fs_glob_match("*.grace", "main.grace"))
    assert(!fs_glob_match("*.grace", "dir/main.grace"))
    assert(fs_glob_match("**/*.grace", "compiler/ast.grace"))
    assert(fs_glob_match("test_?.txt", "test_1.txt"))
    assert(fs_glob_match("file[0-9].log", "file7.log"))

    // Temp directory walk, append, read_lines, abs_path
    let base = path_join(sys_temp_dir(), "grace_d2d_test_" + i64_to_str(sys_pid()))
    defer { let _ = fs_remove_all(base) }
    assert(fs_mkdir_all(path_join(base, "sub")))
    let f1 = path_join(base, "a.txt")
    let f2 = path_join(path_join(base, "sub"), "b.grace")
    assert(fs_write_text(f1, "line1\n"))
    assert(fs_append_text(f1, "line2\n"))
    assert(fs_write_text(f2, "fn main() {}\n"))

    let lines = fs_read_lines(f1)
    assert(lines.len() == 2)
    assert(lines.get(0) == "line1")
    assert(lines.get(1) == "line2")

    let walked = fs_walk_dir(base)
    assert(walked.len() == 2)
    assert(walked.get(0).ends_with("a.txt"))
    assert(walked.get(1).ends_with("sub/b.grace"))
    assert(fs_abs_path(f1).starts_with("/"))

    // Env mutation
    assert(sys_set_env("GRACE_TEST_KEY", "ok123"))
    assert(sys_env("GRACE_TEST_KEY") == "ok123")
    assert(sys_unset_env("GRACE_TEST_KEY"))
    assert(!sys_has_env("GRACE_TEST_KEY"))
}

test "Cli argument parser and ANSI terminal helpers" {
    var cli = Cli.new("demo", "0.2.1", "Demo CLI utility")
    cli.flag("verbose", "v", "Enable verbose logs")
    cli.flag("json", "j", "Output JSON")
    cli.opt("port", "p", "3000", "Listen port")
    cli.opt("host", "H", "127.0.0.1", "Bind address")

    var args = StrVec.new()
    args.push("serve")
    args.push("-vj")
    args.push("--port=9090")
    args.push("-H")
    args.push("0.0.0.0")
    args.push("--")
    args.push("--literal-file")

    assert(cli.parse_args(args))
    assert(cli.subcommand() == "serve")
    assert(cli.has("verbose"))
    assert(cli.has("json"))
    assert(cli.get("port") == "9090")
    assert(cli.get_i64("port", 0) == 9090)
    assert(cli.get("host") == "0.0.0.0")
    assert(cli.pos_count() == 2)
    assert(cli.pos(1) == "--literal-file")
    assert(!cli.wants_help())
    assert(!cli.wants_version())
    assert(cli.help_text().contains("--port <VAL>"))

    // ANSI strip & NO_COLOR / FORCE_COLOR
    assert(sys_set_env("FORCE_COLOR", "1"))
    let _ = sys_unset_env("NO_COLOR")
    let colored = ansi_red("boom")
    assert(colored.contains("boom"))
    assert(ansi_strip(colored) == "boom")
    assert(sys_set_env("NO_COLOR", "1"))
    assert(ansi_bold("plain") == "plain")
    let _ = sys_unset_env("NO_COLOR")
    let _ = sys_unset_env("FORCE_COLOR")
}

test "live POSIX HTTP/1.1 multi-route server + client over loopback TCP" {
    assert(url_encode("hello world&a=1") == "hello%20world%26a%3D1")
    assert(url_decode("hello+world%26a%3D1") == "hello world&a=1")

    var app = HttpServer.new()
    app.cors("*")
    app.get("/health", |req| Response.json("{\"status\":\"ok\"}"))
    app.get("/users/:id", handle_user)
    app.post("/echo", handle_echo)
    app.get("/files/*rest", |req| Response.text(req.param("rest")))
    app.delete("/items/:id", |req| Response.empty(204).header("X-Deleted", req.param("id")))
    app.get("/go", |req| Response.redirect("/health", 302))
    app.get("/ssr", |req| {
        let who = req.query_or("who", "Grace")
        let page = html {
            main#app {
                h1 { "Hello, $who" }
                ul {
                    for x in "one,two".split(",") {
                        li { { x } }
                    }
                }
            }
        }
        Response.html(page)
    })

    let port = app.start_bg(0)
    assert(port > 0)
    defer { app.stop() }
    let base = "http://127.0.0.1:" + i64_to_str(port)

    // 1. GET /health (inline closure)
    let r1 = http_get(base + "/health")
    assert(r1.ok())
    assert(r1.status() == 200)
    assert(r1.body() == "{\"status\":\"ok\"}")
    assert(r1.header("Access-Control-Allow-Origin") == "*")

    // 2. GET /users/:id with query, custom header, and Cookie
    let r2 = http_request(
        "GET",
        base + "/users/42?role=admin&limit=25",
        "",
        "",
        "X-Token: secret-xyz\r\nCookie: foo=1; sid=abc999"
    )
    assert(r2.status() == 200)
    assert(r2.header("X-Handler") == "handle_user")
    assert(r2.header("Set-Cookie").contains("seen=42"))
    let udoc = r2.json()
    assert(udoc.is_valid())
    assert(udoc.get_str("id") == "42")
    assert(udoc.get_str("role") == "admin")
    assert(udoc.get_i64("limit") == 25)
    assert(udoc.get_str("token") == "secret-xyz")
    assert(udoc.get_str("sid") == "abc999")

    // 3. POST /echo with JSON body
    let r3 = http_post_json(base + "/echo", "{\"name\":\"Grace\",\"count\":21}")
    assert(r3.status() == 201)
    let edoc = r3.json()
    assert(edoc.get_bool("ok"))
    assert(edoc.get_str("echo") == "hello, Grace")
    assert(edoc.get_i64("doubled") == 42)

    // 4. Wildcard route /files/*rest
    let r4 = http_get(base + "/files/docs/2026/readme.md")
    assert(r4.status() == 200)
    assert(r4.body() == "docs/2026/readme.md")

    // 5. SSR View DSL route
    let r5 = http_get(base + "/ssr?who=Ashcroft")
    assert(r5.status() == 200)
    assert(r5.header("Content-Type").contains("text/html"))
    assert(r5.body() == "<main id=\"app\"><h1>Hello, Ashcroft</h1><ul><li>one</li><li>two</li></ul></main>")

    // 6. DELETE -> 204 No Content + custom header
    let r6 = http_request("DELETE", base + "/items/7", "", "", "")
    assert(r6.status() == 204)
    assert(r6.header("X-Deleted") == "7")

    // 7. Redirect 302
    let r7 = http_get(base + "/go")
    assert(r7.status() == 302)
    assert(r7.header("Location") == "/health")

    // 8. OPTIONS CORS preflight
    let r8 = http_request("OPTIONS", base + "/echo", "", "", "")
    assert(r8.status() == 204)
    assert(r8.header("Access-Control-Allow-Origin") == "*")

    // 9. 404 Not Found
    let r9 = http_get(base + "/does-not-exist")
    assert(r9.status() == 404)
}

test "multi-file error diagnostics report exact imported filename and line" {
    let base = path_join(sys_temp_dir(), "grace_mf_diag_" + i64_to_str(sys_pid()))
    defer { let _ = fs_remove_all(base) }
    assert(fs_mkdir_all(base))
    let lib_f = path_join(base, "bad_mod.grace")
    let main_f = path_join(base, "entry.grace")
    assert(fs_write_text(lib_f, "pub fn bad() -> i64 {\n    let x: i64 = 1\n    x = 2\n    x\n}\n"))
    assert(fs_write_text(main_f, "use bad_mod\nfn main() -> i64 { bad() }\n"))

    let grace_bin = sys_env("GRACE_TEST_BIN") ?? "./build/grace"
    var argv = StrVec.new()
    argv.push(grace_bin)
    argv.push("check")
    argv.push(main_f)
    let rc = sys_exec_capture(argv)
    assert(rc != 0)
    let err = sys_last_stderr()
    assert(err.contains("cannot_mutate_immutable"))
    assert(err.contains("bad_mod.grace:3:"))
}

