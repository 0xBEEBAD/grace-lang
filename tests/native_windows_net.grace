// Cross-build with --backend native --target windows-x64. All traffic stays on loopback.
use std.rt_net_http.*
use std.rt_net_os.{os_net_root, os_net_open_at, os_net_file_close, os_net_system_ca, os_net_resolvers}
use std.rt_fs_sys_time.{fs_temp_dir_create, grace_fs_write_text, grace_fs_remove_all}
use std.rt_os.{os_monotonic_ns}
use std.thread
use std.str

fn check_wake() {
    let el = grace_evloop_new()
    assert el != 0 && grace_evloop_backend(el) == "wsapoll"
    var tokens = Vec[i64].new()
    var events = Vec[i64].new()
    var worker = thread.spawn(|| {
        thread.sleep_ns(10_000_000)
        grace_evloop_wake(el)
        1
    })
    assert worker.is_valid()
    let start = os_monotonic_ns()
    assert grace_evloop_poll(el, mut tokens, mut events, 1, 5000) == 0
    assert os_monotonic_ns() - start < 4_000_000_000
    assert tokens.len() == 0 && events.len() == 0
    assert worker.join() == 1
    grace_evloop_free(el)
}

fn check_poll_array() {
    let el = grace_evloop_new()
    assert el != 0
    var sockets = Vec[i64].new()
    // Cross the initial array capacity, then delete a socket to move the last
    // registration. Both the handle and its full 64-bit token must move.
    for i in 0..24 {
        let sock = UdpSocket.bind("127.0.0.1", 0)
        assert sock.is_valid()
        sockets.push(sock.fd)
        assert grace_evloop_add(el, sock.fd, NET_READABLE, 0x100000000 + i) == 1
    }
    assert grace_evloop_del(el, sockets[2]) == 1
    assert grace_evloop_mod(el, sockets[7], NET_READABLE, 0) == 1
    var tx = UdpSocket.bind("127.0.0.1", 0)
    assert tx.is_valid()
    let msg = Bytes.from_str("ping")
    assert tx.send_to(msg, "127.0.0.1", grace_net_sock_bound_port(sockets[7])) == 4
    assert tx.send_to(msg, "127.0.0.1", grace_net_sock_bound_port(sockets[23])) == 4
    assert grace_net_fd_poll_readable(sockets[7], 1000) == 1
    assert grace_net_fd_poll_readable(sockets[23], 1000) == 1
    var tokens = Vec[i64].new()
    var events = Vec[i64].new()
    // Leave both sockets readable. Two one-event polls must reach both.
    assert grace_evloop_poll(el, mut tokens, mut events, 1, 1000) == 1
    let first = tokens[0]
    assert((events[0] & NET_READABLE) != 0)
    assert grace_evloop_poll(el, mut tokens, mut events, 1, 1000) == 1
    let second = tokens[0]
    assert((events[0] & NET_READABLE) != 0)
    assert((first == 0 && second == 0x100000017) || (second == 0 && first == 0x100000017))
    grace_evloop_free(el)
    tx.close()
    for i in 0..sockets.len() { grace_net_fd_close(sockets[i]) }
}

fn check_static_names() {
    let tmp = fs_temp_dir_create("grace_net_")
    assert tmp != ""
    assert grace_fs_write_text(tmp + "/hello.txt", "hello") == 1
    assert grace_fs_write_text(tmp + "/你好.txt", "ok") == 1
    let root = os_net_root(tmp)
    assert root >= 0
    assert os_net_open_at(root, "missing.txt", 0) == -2
    assert os_net_open_at(root, "hello.txt", 1) == -1
    assert os_net_open_at(root, "child/hello.txt", 0) == -1
    assert os_net_open_at(root, "..\\hello.txt", 0) == -1
    os_net_file_close(root)
    let app = grace_http_new()
    grace_http_static_dir(app, tmp)
    let body = Bytes.new()
    let ok = grace_http_eval_raw(app, "GET", "/%E4%BD%A0%E5%A5%BD.txt", "", body, "127.0.0.1")
    assert grace_http_resp_get_status(ok) == 200
    assert grace_http_resp_get_body_bytes(ok).to_str() == "ok"
    grace_http_resp_free(ok)
    var denied = StrVec.new()
    denied.push("/hello.txt%3A%3A%24DATA")
    denied.push("/hello.txt.")
    denied.push("/hello.txt%20")
    denied.push("/con.txt")
    denied.push("/NUL")
    denied.push("/Com1.log")
    denied.push("/LPT%C2%B2")
    for i in 0..denied.len() {
        let r = grace_http_eval_raw(app, "GET", denied.get(i), "", body, "127.0.0.1")
        assert grace_http_resp_get_status(r) == 403
        grace_http_resp_free(r)
    }
    grace_http_free(app)
    assert grace_fs_remove_all(tmp) == 1
}

fn main() -> i64 {
    check_wake()
    check_poll_array()
    check_static_names()
    // A machine may have no configured IPv4 resolver or installed roots.
    let conf = os_net_resolvers().to_str()
    if conf != "" { assert str.starts_with(conf, "nameserver ") && str.ends_with(conf, "\n") }
    let ca = os_net_system_ca()
    if ca != "" {
        assert str.starts_with(ca, "-----BEGIN CERTIFICATE-----")
        assert str.ends_with(str.trim(ca), "-----END CERTIFICATE-----")
    }
    println("Win64 networking checks passed")
    0
}
