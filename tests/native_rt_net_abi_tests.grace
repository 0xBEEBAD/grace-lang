// Check the compiler's public std.net and std.http method mappings as well as
// the raw runtime entry points. All network traffic stays on loopback.
use std.net.{TcpListener, TcpStream}
use std.http.{HttpServer, Request, Response}
use std.rt_net_http.*
use std.str
use std.sys

test "std.net TCP methods and automatic event backend" {
    var server = TcpListener.bind("localhost", 0)
    assert server.is_valid() && server.port > 0
    var client = TcpStream.connect_timeout("127.0.0.1", server.port, 1000)
    assert client.is_valid()
    // connect() can complete before the listener has queued the peer.
    assert grace_net_fd_poll_readable(server.fd, 1000) == 1
    var conn = server.try_accept()
    assert conn.is_valid()
    let el = grace_evloop_new()
    let backend = grace_evloop_backend(el)
    if sys.os() == "linux" {
        assert str.eq(backend, "io_uring") || str.eq(backend, "epoll")
    } else if sys.os() == "android" {
        assert backend == "epoll"
    } else if sys.os() == "macos" || sys.os() == "ios" {
        assert backend == "kqueue"
    } else {
        assert sys.os() == "windows" && backend == "wsapoll"
    }
    assert grace_evloop_add(el, conn.fd, NET_READABLE, 123) == 1
    let b = Bytes.from_str("test")
    assert client.write_all(b)
    var tokens = Vec[i64].new()
    var events = Vec[i64].new()
    assert grace_evloop_poll(el, mut tokens, mut events, 4, 1000) == 1
    assert tokens[0] == 123 && (events[0] & NET_READABLE) != 0
    var rx = Bytes.new()
    assert conn.read_into(mut rx, 16) == 4
    assert str.eq(rx.to_str(), "test")
    grace_evloop_free(el)
    conn.close()
    client.close()
    server.close()
}

test "HttpServer calls native route closure with request parameters" {
    var app = HttpServer.new()
    app.get("/ping/:who", |req| Response.text(str.concat(req.param("who"), req.query("q"))))
    let port = app.start_bg(0)
    assert port > 0 && app.bound_port() == port
    let base = str.concat("http://localhost:", str.from_i64(port))
    let r = grace_http_client_request("GET", str.concat(base, "/ping/pong?q=ok"), "", "", "Connection: close")
    assert grace_http_cresp_status(r) == 200
    assert str.eq(grace_http_cresp_body(r), "pongok")
    grace_http_cresp_free(r)
    app.stop()
}

test "HttpServer multiplexes partial requests, CORS preflight and restart" {
    var app = HttpServer.new()
    app.workers(1)
    app.cors("https://client.test")
    app.cors("bad\r\nX-Forged: yes")
    app.get_text("/ping", "pong")
    let port = app.start_bg(0)
    assert port > 0
    let url = "http://127.0.0.1:" + str.from_i64(port) + "/ping"

    // A partial header must not occupy the only worker. Its receive buffer
    // must also survive another connection's complete request and response.
    var partial = TcpStream.connect_timeout("127.0.0.1", port, 1000)
    assert partial.is_valid()
    assert partial.write_all(Bytes.from_str("GET /ping HTTP/1.1\r\nHost: localhost\r\n"))
    let opts = grace_http_client_request("OPTIONS", url, "", "", "Connection: close")
    assert grace_http_cresp_status(opts) == 204
    assert grace_http_cresp_header(opts, "Access-Control-Allow-Origin") == "https://client.test"
    assert grace_http_cresp_header(opts, "X-Forged") == ""
    assert grace_http_cresp_header(opts, "Access-Control-Allow-Methods").contains("OPTIONS")
    grace_http_cresp_free(opts)
    assert partial.write_all(Bytes.from_str("Connection: close\r\n\r\n"))
    assert partial.poll_readable(1000)
    var reuse = Vec[i64].new()
    let first = net_http_read_response(partial.fd, "GET", mut reuse)
    assert grace_http_cresp_status(first) == 200 && grace_http_cresp_body(first) == "pong"
    assert grace_http_cresp_header(first, "Access-Control-Allow-Origin") == "https://client.test"
    grace_http_cresp_free(first)
    partial.close()
    app.stop()
    assert app.bound_port() == 0

    app.cors("")
    app.workers(2)
    let second = app.start_bg(0)
    assert second > 0 && second == app.bound_port()
    let endpoint = "http://127.0.0.1:" + str.from_i64(second) + "/ping"
    for i in 0..12 {
        let reply = grace_http_client_request("GET", endpoint, "", "", "Connection: close")
        assert grace_http_cresp_status(reply) == 200 && grace_http_cresp_body(reply) == "pong"
        assert grace_http_cresp_header(reply, "Access-Control-Allow-Origin") == ""
        grace_http_cresp_free(reply)
    }
    app.stop()
    app.stop()
}
