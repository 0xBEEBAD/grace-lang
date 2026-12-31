// Exercise the Grace runtime entry points directly, with no external DNS or HTTP service.
use std.rt_net_http.*
use std.str
use std.sys

test "TCP loopback, empty accept queue, readiness, sliced send and half close" {
    assert grace_net_tcp_listen_raw("127.0.0.1", 65536, 0) == -1
    assert grace_net_tcp_listen_raw("127.0.0.256", 0, 0) == -1
    let listener = grace_net_tcp_listen_raw("127.0.0.1", 0, 0)
    assert listener >= 0
    let port = grace_net_sock_bound_port(listener)
    assert port > 0
    assert grace_net_tcp_accept_raw(listener, 1) == NET_WOULD_BLOCK
    let client = grace_net_tcp_connect_raw("LOCALHOST", port, 1000)
    assert client >= 0
    assert grace_net_fd_poll_readable(listener, 1000) == 1
    let peer = grace_net_tcp_accept_raw(listener, 1)
    assert peer >= 0
    assert str.eq(net_fd_peer_addr(client), net_fd_local_addr(peer))
    assert str.eq(net_fd_local_addr(client), net_fd_peer_addr(peer))
    var buf = Bytes.from_str("prefix")
    assert grace_net_fd_read_into(peer, mut buf, 10) == NET_WOULD_BLOCK

    let backend = if sys.os() == "windows" { "wsapoll" } else if sys.os() == "macos" || sys.os() == "ios" { "kqueue" } else { "epoll" }
    let el = grace_evloop_with_backend(backend)
    assert str.eq(grace_evloop_backend(el), backend)
    var tokens = Vec[i64].new()
    var events = Vec[i64].new()
    assert grace_evloop_add(el, peer, NET_READABLE, 4) == 1
    assert grace_evloop_mod(el, peer, NET_READABLE, 0x123456789) == 1
    grace_evloop_wake(el)
    assert grace_evloop_poll(el, mut tokens, mut events, 4, 1000) == 0
    let payload = Bytes.from_str("[ping]")
    assert grace_net_fd_write_slice(client, payload, 1, 9223372036854775807) == -1
    assert grace_net_fd_write_all(client, payload, 1, 4) == 4
    assert grace_evloop_poll(el, mut tokens, mut events, 4, 1000) == 1
    assert tokens[0] == 0x123456789 && (events[0] & NET_READABLE) != 0
    assert grace_net_fd_read_into(peer, mut buf, 4096) == 4
    assert str.eq(buf.to_str(), "prefixping")
    assert grace_evloop_del(el, peer) == 1
    assert net_fd_shutdown(client, SHUT_WR)
    assert grace_net_fd_poll_readable(peer, 1000) == 1
    assert grace_net_fd_read_into(peer, mut buf, 1) == 0
    grace_evloop_free(el)
    grace_net_fd_close(peer)
    grace_net_fd_close(client)
    grace_net_fd_close(listener)
}

test "UDP loopback carries a compressed DNS answer and records its peer" {
    var client = UdpSocket.bind("localhost", 0)
    var server = UdpSocket.bind("127.0.0.1", 0)
    assert client.is_valid() && server.is_valid()
    assert server.port > 0 && client.port > 0
    client.set_timeout_ms(1000)
    server.set_timeout_ms(1000)
    assert client.connect("localhost", server.port)
    let q = net_dns_build_query("example.test.", DNS_QTYPE_A, 0x1729)
    assert q.len() == 30
    assert client.send(q) == q.len()
    var msg = Bytes.new()
    assert server.recv_from(mut msg, 512) == q.len()
    assert server.last_peer_port == client.port
    assert str.eq(server.last_peer_addr(), net_fd_local_addr(client.fd))
    assert str.eq(net_dns_decode_name(msg, 12), "example.test")
    msg[2] = 0x81
    msg[3] = 0x80
    msg[7] = 1
    msg.push_u16_be(0xC00C)
    msg.push_u16_be(DNS_QTYPE_A)
    msg.push_u16_be(1)
    msg.push_u16_be(0)
    msg.push_u16_be(60)
    msg.push_u16_be(4)
    msg.push(127)
    msg.push(0)
    msg.push(0)
    msg.push(1)
    assert server.send_to(msg, "127.0.0.1", client.port) == msg.len()
    var reply = Bytes.new()
    assert client.recv_from(mut reply, 512) == msg.len()
    assert str.eq(net_dns_decode_name(reply, q.len()), "example.test")
    var addresses = StrVec.new()
    assert net_dns_parse_response(reply, 0x1234, DNS_QTYPE_A, mut addresses) == -1
    assert net_dns_parse_response(reply, 0x1729, DNS_QTYPE_A, mut addresses) == 0x0100007F
    assert addresses.len() == 1 && str.eq(addresses.get(0), "127.0.0.1")
    reply[7] = 2
    assert net_dns_parse_response(reply, 0x1729, DNS_QTYPE_A, mut addresses) == -1
    assert addresses.len() == 1
    assert client.set_nonblocking(true)
    assert client.recv_from(mut reply, 512) == NET_WOULD_BLOCK
    client.close()
    server.close()
}

test "DNS rejects bad labels and compression cycles" {
    assert net_parse_ipv4("127.01.0.1") == -1
    assert str.eq(net_format_ipv4(net_parse_ipv4("255.254.253.252")), "255.254.253.252")
    assert net_dns_build_query("example..", DNS_QTYPE_A, 1).len() == 0
    assert net_dns_build_query("a..b", DNS_QTYPE_A, 1).len() == 0
    var name = Bytes.new()
    name.push(1)
    name.push(97)
    name.push_u16_be(0xC000)
    assert str.eq(net_dns_decode_name(name, 0), "")
    assert str.eq(net_dns_decode_name(name, -1), "")
}

test "HTTP headers, URL escapes and TLS cache handles" {
    assert str.eq(grace_url_encode("a b+c"), "a%20b%2Bc")
    assert str.eq(grace_url_decode("a+b%2Bc"), "a b+c")
    let body = Bytes.from_str("ok")
    let resp = grace_http_cresp_from_parts(201, "X-Flag: yes\r\nContent-Length: 2", body)
    assert grace_http_cresp_status(resp) == 201 && grace_http_cresp_ok(resp) == 1
    assert str.eq(grace_http_cresp_header(resp, "x-FLAG"), "yes")
    assert str.eq(grace_http_cresp_body(resp), "ok")
    grace_http_cresp_free(resp)
    let r = grace_http_resp_redirect("/target", 302)
    assert str.eq(grace_http_resp_get_extra_headers(r), "Location: /target\r\n")
    grace_http_resp_free(r)
    assert grace_tls_cache_put(17) == 1
    assert grace_tls_cache_put(19) == 0
    assert grace_tls_cache_has() == 1
    assert grace_tls_cache_take() == 17
    assert grace_tls_cache_has() == 0
}

test "HTTP loopback handles interim responses, chunk trailers, HEAD and premature EOF" {
    let listener = grace_net_tcp_listen_raw("127.0.0.1", 0, 0)
    assert listener >= 0
    let client = grace_net_tcp_connect_raw("127.0.0.1", grace_net_sock_bound_port(listener), 1000)
    assert client >= 0
    let peer = grace_net_tcp_accept_raw(listener, 0)
    assert peer >= 0
    grace_net_fd_close(listener)
    let reply = Bytes.from_str("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nX-Test: value\r\n\r\n2;ext=1\r\nhe\r\n3\r\nllo\r\n0\r\nX-End: yes\r\n\r\n")
    assert grace_net_fd_write_all(peer, reply, 0, reply.len()) == reply.len()
    var reuse = Vec[i64].new()
    let r = net_http_read_response(client, "GET", mut reuse)
    assert grace_http_cresp_status(r) == 200 && reuse[0] == 1
    assert str.eq(grace_http_cresp_header(r, "x-test"), "value")
    assert str.eq(grace_http_cresp_body(r), "hello")
    grace_http_cresp_free(r)

    let head = Bytes.from_str("HTTP/1.1 200 OK\r\nContent-Length: 123\r\n\r\n")
    assert grace_net_fd_write_all(peer, head, 0, head.len()) == head.len()
    let hr = net_http_read_response(client, "HEAD", mut reuse)
    assert grace_http_cresp_status(hr) == 200 && reuse[0] == 1
    assert str.eq(grace_http_cresp_body(hr), "")
    grace_http_cresp_free(hr)

    let partial = Bytes.from_str("HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nshort")
    assert grace_net_fd_write_all(peer, partial, 0, partial.len()) == partial.len()
    grace_net_fd_close(peer)
    let bad = net_http_read_response(client, "GET", mut reuse)
    assert grace_http_cresp_status(bad) == 0 && reuse[0] == 0
    grace_http_cresp_free(bad)
    grace_net_fd_close(client)
}

test "HTTP chunk decoder distinguishes partial, invalid and complete input" {
    var state = Vec[i64].new()
    let chunk = Bytes.from_str("--1\r\na\r\n0\r\n\r\n")
    let partial = http_dechunk_bytes_checked(chunk, 2, chunk.len() - 3, mut state)
    assert state[0] == 0 && str.eq(partial.to_str(), "a")
    let full = http_dechunk_bytes_checked(chunk, 2, chunk.len() - 2, mut state)
    assert state[0] == 1 && str.eq(full.to_str(), "a")
    let wrong = Bytes.from_str("1\r\naXX0\r\n\r\n")
    let _ = http_dechunk_bytes_checked(wrong, 0, wrong.len(), mut state)
    assert state[0] == -1
    let huge = Bytes.from_str("ffffffffffffffff\r\n")
    let _ = http_dechunk_bytes_checked(huge, 0, huge.len(), mut state)
    assert state[0] == -1
    let _ = http_dechunk_bytes_checked(chunk, 2, 9223372036854775807, mut state)
    assert state[0] == -1
}

test "HTTP server route dispatch, incomplete input and pipelined HEAD" {
    let app = grace_http_new()
    grace_http_get_text(app, "/items/:id", "item")
    grace_http_get_json(app, "/status", "{}")
    var rx = Bytes.from_str("GET /items/123?q=yes HTTP/1.1\r\nHost: localhost\r\n")
    var wire = Bytes.new()
    let partial = rx.len()
    assert grace_http_eval_h1_wire(app, mut rx, "127.0.0.1", mut wire) == 0
    assert rx.len() == partial
    rx.push_str("\r\nHEAD /status HTTP/1.1\r\nConnection: close\r\n\r\n")
    assert grace_http_eval_h1_wire(app, mut rx, "127.0.0.1", mut wire) == 1
    assert str.ends_with(wire.to_str(), "\r\n\r\nitem")
    assert grace_http_eval_h1_wire(app, mut rx, "127.0.0.1", mut wire) == 2
    assert rx.len() == 0
    assert str.contains(wire.to_str(), "Content-Length: 2\r\n")
    assert str.ends_with(wire.to_str(), "\r\n\r\n")
    rx.push_str("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nx")
    assert grace_http_eval_h1_wire(app, mut rx, "127.0.0.1", mut wire) == -1
    grace_http_route_upgrade(app, 1, "/ws/:id", 123, 0)
    var meta = Vec[i64].new()
    let empty = Bytes.new()
    assert grace_http_match_upgrade_raw(app, "GET", "/ws/42?q=a+b", "Cookie: theme=dark", empty, "127.0.0.1", mut meta) == 1
    assert meta[0] == 1 && meta[2] == 123
    assert str.eq(grace_http_req_param(meta[1], "id"), "42")
    assert str.eq(grace_http_req_query(meta[1], "q"), "a b")
    assert str.eq(grace_http_req_cookie(meta[1], "theme"), "dark")
    grace_http_req_free_raw(meta[1])
    grace_http_free(app)
}

test "HTTP server and pooled client round trip over localhost" {
    let app = grace_http_new()
    grace_http_get_text(app, "/ping", "pong")
    let port = grace_http_start_bg(app, 0)
    assert port > 0 && port == grace_http_bound_port(app)
    let base = str.concat("http://localhost:", str.from_i64(port))
    let ok = grace_http_client_request("GET", str.concat(base, "/ping?ok=1#fragment"), "", "", "")
    assert grace_http_cresp_status(ok) == 200
    assert str.eq(grace_http_cresp_body(ok), "pong")
    grace_http_cresp_free(ok)
    let miss = grace_http_client_request("GET", str.concat(base, "/missing"), "", "", "Connection: close")
    assert grace_http_cresp_status(miss) == 404
    grace_http_cresp_free(miss)
    grace_http_stop(app)
    assert grace_http_bound_port(app) == 0
    grace_http_free(app)
}

test "HTTP rejects malformed framing fields and response header injection" {
    let app = grace_http_new()
    var wire = Bytes.new()
    var rx = Bytes.from_str("POST / HTTP/1.1\r\nContent-Length : 8\r\n\r\n")
    assert grace_http_eval_h1_wire(app, mut rx, "127.0.0.1", mut wire) == -1
    grace_http_free(app)
    let r = grace_http_resp_text(200, "ok")
    let _ = grace_http_resp_header(r, "Extra", "good\r\nBad: injected")
    let _ = grace_http_resp_header(r, "Content-Length", "123")
    let _ = grace_http_resp_header(r, "X-Safe", "good")
    assert str.eq(grace_http_resp_get_extra_headers(r), "X-Safe: good\r\n")
    grace_http_resp_free(r)
}
