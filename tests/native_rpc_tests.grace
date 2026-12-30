// Native RPC uses the same JSON envelope locally and over HTTP.
use std.str
use std.http.{HttpServer, Response}
use std.json_pure.{PureJsonDoc}
use std.rt_ui_rpc.{nui_rpc_dispatch, nui_rpc_status, nui_rpc_set_base, nui_rpc_set_fetch}
use native_rpc_module as remote
use native_rpc_module.{offset as imported_offset}

static mut hits: i64 = 0
static mut calls: i64 = 0

@server
fn echo(value: str) -> str { str.concat(value, "") }

@server
fn format_message(author: str, message: str) -> str {
    str.concat(author, str.concat(": ", message))
}

@server
fn scale(n: i64, factor: f64, negate: bool) -> f64 {
    let result = (n as f64) * factor
    if negate { -result } else { result }
}

@server
fn positive(value: i64) -> bool { value > 0 }

@server
fn count() -> i64 { hits }

@server
fn bump(delta: i64) { hits += delta }

@server
fn checked(n: i64) -> f64 throws str {
    if n < 0 { throw "negative \"n\"\n" }
    (n as f64) * 0.5
}

fn save_count(value: i64) { hits = value }

test "nested local callbacks preserve scalar types, escaped strings and captured values" {
    let msg = "hello \"world\"\n\t\\雪"
    calls = 0
    echo.rpc(msg, |text| {
        assert text == msg
        scale.rpc_with_status(7, 1.25, true, |status, x| {
            assert status == 200 && x + 1.0 == -7.75
            calls += 1
        })
    })
    format_message.rpc(str.concat("al", "ice"), msg, |text| {
        assert text == str.concat("alice: ", msg)
        calls += 1
    })
    scale.rpc(2, 3.0, false, |x| {
        assert x == 6.0
        calls += 1
    })
    positive.rpc(-5, |yes| {
        assert !yes
        calls += 1
    })
    positive.rpc_with_status(5, |status, yes| {
        assert status == 200 && yes
        calls += 1
    })
    assert calls == 5
}

test "void RPCs, no-argument calls, module aliases and named callbacks" {
    hits = 0
    calls = 0
    bump.rpc(4)
    bump.rpc(5, || { calls += 1 })
    bump.rpc_with_status(2, |status| {
        assert status == 200
        calls += 1
    })
    count.rpc_with_status(|status, n| {
        assert status == 200 && n == 11
        calls += 1
    })
    remote.offset.rpc(7, save_count)
    assert hits == 18
    imported_offset.rpc(9007199254740994, |value| {
        assert value == 9007199254741005
        calls += 1
    })
    assert calls == 4
}

test "dispatch validates input before execution and catches thrown values" {
    hits = 0
    assert nui_rpc_status("missing") == 404
    assert nui_rpc_status("save_count") == 404
    assert nui_rpc_status("bump") == 200
    assert nui_rpc_dispatch("missing", "[]").contains("unknown rpc function")
    assert nui_rpc_dispatch("", "[]").contains("missing rpc function name")
    assert nui_rpc_dispatch("bump", "[3,4]").contains("invalid rpc arguments")
    assert nui_rpc_dispatch("bump", "[true]").contains("invalid rpc arguments")
    assert nui_rpc_dispatch("bump", "[3").contains("invalid rpc arguments")
    assert hits == 0
    assert nui_rpc_dispatch("bump", "[23]") == "{\"ok\":true,\"data\":null}"
    assert hits == 23
    assert nui_rpc_dispatch("count", "") == "{\"ok\":true,\"data\":23}"
    let error = PureJsonDoc.parse(nui_rpc_dispatch("checked", "[-1]"))
    assert !error.get_bool("ok") && error.get_str("error") == "negative \"n\"\n"
    assert nui_rpc_dispatch("checked", "[43]") == "{\"ok\":true,\"data\":21.5}"
}

test "network RPC POSTs to the configured base and forwards HTTP status and data" {
    var server = HttpServer.new()
    server.post("/api/_rpc/echo", |req| {
        if req.header("Content-Type") != "application/json" {
            return Response.text(415, "expected JSON")
        }
        Response.json(201, nui_rpc_dispatch("echo", req.body()))
    })
    server.post("/api/_rpc/count", |_| Response.text(503, "unavailable"))
    let port = server.start_bg(0)
    assert port > 0
    defer { server.stop() }
    nui_rpc_set_base("http://127.0.0.1:" + str.from_i64(port) + "/api/")
    calls = 0
    let original = "two\nlines \"café\" \\"
    echo.rpc_with_status(original, |status, text| {
        assert status == 201 && text == original
        calls += 1
    })
    count.rpc_with_status(|status, value| {
        assert status == 503 && value == 0
        calls += 1
    })
    nui_rpc_set_base("")
    assert calls == 2
}

test "an installed UI transport can deliver a typed response after the caller returns" {
    var pending = Vec[i64].new()
    nui_rpc_set_fetch(|path: str, body: str, cb: i64| {
        assert path == "/_rpc/scale"
        assert body == "[2,1.5,false]"
        pending.push(cb)
    })
    calls = 0
    scale.rpc_with_status(2, 1.5, false, |status, x| {
        assert status == 202 && x == 7.25
        calls += 1
    })
    assert calls == 0 && pending.len() == 1
    let complete = pending[0] as fn(i64, str)
    complete(202, "{\"ok\":true,\"data\":7.25}")
    assert calls == 1
    nui_rpc_set_base("")
}
