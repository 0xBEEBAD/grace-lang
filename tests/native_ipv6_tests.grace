use std.net
use std.net.{TcpListener, TcpStream}
use std.rt_net_os.{os_net_listen}
use std.str
use std.sys
use std.time

test "IPv6 literals check compression, brackets, scopes and IPv4 tails before dialing" {
    assert net.is_ipv6_literal("::") && net.is_ipv6_literal("::1")
    assert net.is_ipv6_literal("[2001:db8:11::cafe]")
    assert net.is_ipv6_literal("2001:0DB8:0000:1:2:3:4:5")
    assert net.is_ipv6_literal("1:2:3:4:5:6:192.0.2.4")
    assert net.is_ipv6_literal("::ffff:127.0.0.1")
    assert net.is_ipv6_literal("fe80::1%eth0") && net.is_ipv6_literal("[fe80::1%2]")
    assert !net.is_ipv6_literal("") && !net.is_ipv6_literal("[]")
    assert !net.is_ipv6_literal(":::1") && !net.is_ipv6_literal(":1:2:3:4:5:6:7")
    assert !net.is_ipv6_literal("1::2::3") && !net.is_ipv6_literal("::1:")
    assert !net.is_ipv6_literal("1:2:3:4:5:6:7") && !net.is_ipv6_literal("1:2:3:4:5:6:7:8:9")
    assert !net.is_ipv6_literal("::1:2:3:4:5:6:7:8") && !net.is_ipv6_literal("1:2:3:4:5:6:7:8::")
    assert !net.is_ipv6_literal("::10000") && !net.is_ipv6_literal("::xyz")
    assert !net.is_ipv6_literal("[::1") && !net.is_ipv6_literal("[::1]:80")
    assert !net.is_ipv6_literal("::1%") && !net.is_ipv6_literal("::1%4294967296")
    assert !net.is_ipv6_literal("::1%x%y") && !net.is_ipv6_literal("127.0.0.1")
    assert !net.is_ipv6_literal("::192.0.2.999") && !net.is_ipv6_literal("::ffff:127.0.00.1")
    assert !net.is_ipv6_literal("1:2:3:4:5:6:7:192.0.2.4")
    assert !TcpListener.bind("::1::2", 0).is_valid()
    assert !TcpStream.connect_timeout("[::1]:8888", 80, 50).is_valid()
}

test "IPv6 TCP loopback, ephemeral ports, accept modes, addresses and bounded waits" {
    var server = TcpListener.bind("::1", 0)
    if !server.is_valid() {
        println("  skipped IPv6 TCP (IPv6 loopback unavailable)")
        return
    }
    assert server.port > 0 && server.local_addr() == "[::1]:" + str.from_i64(server.port)
    assert server.try_accept().fd == net.NET_WOULD_BLOCK
    var client = TcpStream.connect_timeout("[0:0:0:0:0:0:0:1]", server.port, 1000)
    assert client.is_valid() && client.peer_addr() == server.local_addr()
    assert net.fd_poll_readable(server.fd, 1000)
    var peer = server.try_accept()
    assert peer.is_valid() && client.local_addr() == peer.peer_addr()
    assert peer.local_addr() == client.peer_addr()
    var data = Bytes.new()
    assert peer.read_into(mut data, 4) == net.NET_WOULD_BLOCK
    assert client.write_all(Bytes.from_str("ping"))
    assert peer.poll_readable(1000) && peer.read_into(mut data, 4) == 4
    assert data.to_str() == "ping" && peer.write_all(data)
    data.clear()
    assert client.read_into(mut data, 4) == 4 && data.to_str() == "ping"
    let start = time.now_ns()
    assert !client.poll_readable(10)
    assert time.now_ns() - start < 2000000000
    client.close()
    peer.close()
    let port = server.port
    server.close()
    let before = time.now_ns()
    var refused = TcpStream.connect_timeout("::1", port, 100)
    assert !refused.is_valid() && time.now_ns() - before < 2000000000
    assert refused.peer_addr() == "" && server.local_addr() == ""
    println("  verified IPv6 TCP loopback")
}

test "IPv6-mapped clients reach IPv4 listeners without changing IPv4 addresses" {
    var available = TcpListener.bind("[::1]", 0)
    if !available.is_valid() { return }
    available.close()
    var server = TcpListener.bind("127.0.0.1", 0)
    var client = TcpStream.connect_timeout("::ffff:127.0.0.1", server.port, 1000)
    assert client.is_valid() && net.fd_poll_readable(server.fd, 1000)
    var accepted = server.accept()
    assert accepted.is_valid() && accepted.local_addr() == server.local_addr()
    assert client.peer_addr() == "[::ffff:127.0.0.1]:" + str.from_i64(server.port)
    assert server.local_addr() == "127.0.0.1:" + str.from_i64(server.port)
    client.close()
    accepted.close()
    server.close()
}

test "Linux scoped IPv6 connects respect the timeout when the accept queue is full" {
    if sys.os() != "linux" { return }
    var listener = TcpListener.bind("::1", 0)
    if !listener.is_valid() { return }
    // Linux permits one connection to wait in the queue at backlog zero.
    // Leave it unaccepted so another connect has to honor its own deadline.
    assert os_net_listen(listener.fd, 0) == 0
    var first = TcpStream.connect_timeout("::1%lo", listener.port, 1000)
    assert first.is_valid() && net.fd_poll_readable(listener.fd, 1000)
    let start = time.now_ns()
    var timed = TcpStream.connect_timeout("::1", listener.port, 60)
    let elapsed = time.now_ns() - start
    assert !timed.is_valid() && elapsed < 2000000000
    first.close()
    listener.close()
}
