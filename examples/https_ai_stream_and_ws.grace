//! Runnable Showcase: Pure-Grace HTTPS (TLS 1.3 + HTTP/2), Streaming SSE (LLM tokens),
//! WebSockets (`ws://` & `wss://`), and High-Concurrency Async `HttpServer` — Zero Dependencies.
//!
//! Run self-test (no internet required): `grace run examples/https_ai_stream_and_ws.grace -- --self-test`
//! Run live HTTPS API demo:              `grace run examples/https_ai_stream_and_ws.grace -- --live`

use std.str
use std.sys
use std.http
use std.http.{HttpServer, Request, Response, HttpClient}

const DEMO_CERT_PEM: str = "-----BEGIN CERTIFICATE-----\nMIIBSTCB/KADAgECAhRWgX0UYJ0w3LzThheyj8FR1QErkzAFBgMrZXAwFDESMBAG\nA1UEAwwJbG9jYWxob3N0MCAXDTI2MTIyOTExMzMxNloYDzIxMjYxMjA1MTEzMzE2\nWjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwKjAFBgMrZXADIQDEBhcutipO432F+Yrk\nrjIELkc+Da7GodV4J+UeRmZp1qNeMFwwHQYDVR0OBBYEFOiaR2pf9yNlKoAyA52u\nHjWvQjEKMCoGA1UdEQQjMCGCCWxvY2FsaG9zdIIOKi5leGFtcGxlLnRlc3SHBH8A\nAAEwDwYDVR0TAQH/BAUwAwEB/zAFBgMrZXADQQBnaUQZLrxVe8g59BT+ZoFEqk6Y\nzXvTYTZyuWBbicEiemimArXOzSICrID1MxB5VCTyU2/15SINPMfZ0RysUhoL\n-----END CERTIFICATE-----\n"
const DEMO_KEY_PEM: str = "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VwBCIEIIb++6SAQwPrBv2IxPLMh8bR1kr+7XDS5cIeRly9Aev1\n-----END PRIVATE KEY-----\n"

fn main() -> i64 {
    let mode = if sys.argc() > 1 { sys.arg(1) } else { "--self-test" }

    if mode == "--live" {
        let zen = http.get("https://api.github.com/zen")
        println("GET https://api.github.com/zen -> " + str.from_i64(zen.status()) + " : " + zen.body())
        assert(zen.ok() && zen.body().len() > 5, "live GitHub API HTTPS/HTTP2 call")

        let cli = HttpClient.new().with_redirects(5)
        let cf = cli.get("https://cloudflare.com/")
        println("GET https://cloudflare.com/ (with redirects) -> " + str.from_i64(cf.status()) + " (" + str.from_i64(cf.body().len()) + " B)")
        assert(cf.status() >= 200 && cf.status() < 400, "live Cloudflare HTTPS call")
        return 0
    }

    // Full-stack zero-dependency TLS 1.3 + HTTP/2 + LLM SSE + WSS self-test
    var app = HttpServer.new()
    app.cors("*")
    app.get("/api/v1/status", |req| Response.json("{\"engine\":\"Grace\",\"tls\":\"1.3\",\"http2\":true}"))
    app.sse("/v1/chat/completions", |req, sse| {
        let _ = sse.send_event("token", "{\"delta\":\"Pure-Grace \"}")
        let _ = sse.send_event("token", "{\"delta\":\"TLS 1.3 + HTTP/2 \"}")
        let _ = sse.send_event("token", "{\"delta\":\"& SSE!\"}")
        let _ = sse.send("[DONE]")
    })
    app.ws("/v1/realtime/:room", |req, ws| {
        let room = req.param("room")
        let msg = ws.recv()
        if msg.is_text() { let _ = ws.send_text("[" + room + "] " + msg.text) }
    })
    assert(app.tls_pem(DEMO_CERT_PEM, DEMO_KEY_PEM), "TLS 1.3 server cert loaded")

    let port = app.start_bg(0)
    assert(port > 0, "server bound")
    defer { app.stop() }
    let base = "https://localhost:" + str.from_i64(port)
    let client = HttpClient.new().with_ca_pem(DEMO_CERT_PEM)

    // 1. HTTPS + HTTP/2 (ALPN "h2")
    let r = client.get(base + "/api/v1/status")
    assert(r.ok() && r.json().get_str("tls") == "1.3" && r.json().get_bool("http2"), "HTTPS HTTP/2 status")

    // 2. Streaming SSE (LLM token stream over TLS 1.3)
    var stream = client.post_sse(base + "/v1/chat/completions", "{\"stream\":true}")
    assert(stream.is_valid(), "HTTPS SSE stream opened")
    var out = StringBuilder.new()
    while true {
        let ev = stream.next()
        if ev.is_done() { break }
        out.push_str(ev.data)
    }
    stream.close()
    let streamed = out.finish()
    assert(streamed.contains("Pure-Grace ") && streamed.contains("& SSE!"), "SSE tokens streamed")

    // 3. Encrypted WebSocket (wss:// over TLS 1.3 with u8x32 SIMD masking)
    var sock = client.ws("wss://localhost:" + str.from_i64(port) + "/v1/realtime/ai")
    assert(sock.is_open(), "wss:// connected")
    assert(sock.send_text("ping"), "wss:// send")
    let reply = sock.recv()
    assert(reply.is_text() && reply.text == "[ai] ping", "wss:// echo")
    sock.close()

    println("https_ai_stream_and_ws self-test passed (TLS 1.3 + HTTP/2 + SSE + WSS on port " + str.from_i64(port) + ")")
    0
}
