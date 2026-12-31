//! Darwin arm64 socket, kqueue and directory-descriptor operations for rt_net_http.
//! libSystem returns C int results in w0. Only ssize_t, off_t and pointers
//! can be consumed directly as 64-bit words.

use std.str
use std.rt_darwin_abi.{DARWIN_IS_IOS, darwin_dns_fallback}
use std.rt_os.*
use std.rt_common.*
use std.rt_alloc.*

extern "C" {
    fn __error() -> i64
    // Fixed-argument libSystem entry points. Darwin's variadic fcntl and openat
    // wrappers take their optional argument on the stack on Apple Silicon.
    fn __fcntl(fd: i64, cmd: i64, arg: i64) -> i64
    fn __openat(parent: i64, path: i64, flags: i64, mode: i64) -> i64
    fn close(fd: i64) -> i64
    fn read(fd: i64, buf: i64, len: i64) -> i64
    fn fstat(fd: i64, st: i64) -> i64
    fn lseek(fd: i64, off: i64, whence: i64) -> i64
    fn unlink(path: i64) -> i64
    fn socket(domain: i64, kind: i64, proto: i64) -> i64
    fn if_nametoindex(name: i64) -> i64
    fn setsockopt(fd: i64, level: i64, opt: i64, val: i64, len: i64) -> i64
    fn getsockopt(fd: i64, level: i64, opt: i64, val: i64, len: i64) -> i64
    fn connect(fd: i64, addr: i64, len: i64) -> i64
    fn bind(fd: i64, addr: i64, len: i64) -> i64
    fn listen(fd: i64, backlog: i64) -> i64
    fn accept(fd: i64, addr: i64, len: i64) -> i64
    fn getsockname(fd: i64, addr: i64, len: i64) -> i64
    fn getpeername(fd: i64, addr: i64, len: i64) -> i64
    fn sendto(fd: i64, buf: i64, len: i64, flags: i64, addr: i64, addrlen: i64) -> i64
    fn recvfrom(fd: i64, buf: i64, len: i64, flags: i64, addr: i64, addrlen: i64) -> i64
    fn sendfile(file: i64, sock: i64, off: i64, len: i64, hdtr: i64, flags: i64) -> i64
    fn shutdown(fd: i64, how: i64) -> i64
    fn poll(fds: i64, count: i64, timeout: i64) -> i64
    fn kqueue() -> i64
    fn kevent(kq: i64, changes: i64, nchanges: i64, ready: i64, nready: i64, timeout: i64) -> i64
}

pub const OS_NET_REUSEPORT: i64 = 1
pub const OS_NET_HAS_DNS_FALLBACK: i64 = DARWIN_IS_IOS

const READABLE: i64 = 1
const WRITABLE: i64 = 2
const HUP: i64 = 4
const ERROR: i64 = 8

const ENOENT: i64 = 2
const EINTR: i64 = 4
const EAGAIN: i64 = 35
const EINPROGRESS: i64 = 36
const EALREADY: i64 = 37

const F_SETFD: i64 = 2
const F_GETFL: i64 = 3
const F_SETFL: i64 = 4
const FD_CLOEXEC: i64 = 1
const O_NONBLOCK: i64 = 4
const O_NOFOLLOW: i64 = 0x100
const O_DIRECTORY: i64 = 0x100000
const O_CLOEXEC: i64 = 0x1000000
const AT_FDCWD: i64 = -2
const SEEK_CUR: i64 = 1

const AF_UNIX: i64 = 1
const AF_INET: i64 = 2
const AF_INET6: i64 = 30
// The first two Darwin sockaddr bytes are sin6_len and sin6_family.
pub const OS_NET_INET6_HEADER: i64 = (AF_INET6 << 8) | 28
const IPPROTO_IPV6: i64 = 41
const IPV6_V6ONLY: i64 = 27
const SOCK_STREAM: i64 = 1
const SOCK_DGRAM: i64 = 2
const SOL_SOCKET: i64 = 0xFFFF
const SO_REUSEADDR: i64 = 4
const SO_REUSEPORT: i64 = 0x200
const SO_SNDTIMEO: i64 = 0x1005
const SO_RCVTIMEO: i64 = 0x1006
const SO_ERROR: i64 = 0x1007
const SO_NOSIGPIPE: i64 = 0x1022
const IPPROTO_TCP: i64 = 6
const TCP_NODELAY: i64 = 1
const MSG_DONTWAIT: i64 = 0x80
const MSG_NOSIGNAL: i64 = 0x80000
const POLLIN: i64 = 1
const POLLOUT: i64 = 4
const POLLERR: i64 = 8
const POLLHUP: i64 = 16
const POLLNVAL: i64 = 32

@inline
fn net_int(value: i64) -> i64 {
    (value << 32) >> 32
}

@inline
fn net_errno() -> i64 {
    __mem.load_i32(__error(), 0)
}

// Darwin has no process-wide socket initialization. SIGPIPE suppression is
// local to each socket so we leave the program's signal handlers intact.
pub fn os_net_init() {}

pub fn os_net_close(fd: i64) {
    // An interrupted close may already have released and recycled the fd.
    if fd >= 0 { let _ = close(fd) }
}

fn net_fcntl(fd: i64, cmd: i64, arg: i64) -> i64 {
    var rc = net_int(__fcntl(fd, cmd, arg))
    while rc < 0 && net_errno() == EINTR {
        rc = net_int(__fcntl(fd, cmd, arg))
    }
    rc
}

pub fn os_net_nonblocking(fd: i64, nb: i64) -> i64 {
    let flags = net_fcntl(fd, F_GETFL, 0)
    if flags < 0 { return 0 }
    let want = if nb != 0 { flags | O_NONBLOCK } else { flags & (~O_NONBLOCK) }
    if want == flags || net_fcntl(fd, F_SETFL, want) == 0 { return 1 }
    0
}

fn net_setopt(fd: i64, level: i64, opt: i64, p: i64, len: i64) -> i64 {
    var rc = net_int(setsockopt(fd, level, opt, p, len))
    while rc < 0 && net_errno() == EINTR {
        rc = net_int(setsockopt(fd, level, opt, p, len))
    }
    rc
}

fn net_set_int(fd: i64, level: i64, opt: i64, value: i64) -> i64 {
    let p = __mem.stack_alloc(4)
    __mem.store_u32(p, 0, value)
    net_setopt(fd, level, opt, p, 4)
}

fn net_prepare_socket(fd: i64, nb: i64) -> i64 {
    if fd < 0 { return -1 }
    if net_fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        net_set_int(fd, SOL_SOCKET, SO_NOSIGPIPE, 1) < 0 ||
        os_net_nonblocking(fd, nb) == 0 {
        os_net_close(fd)
        return -1
    }
    fd
}

fn net_socket(domain: i64, kind: i64, nb: i64) -> i64 {
    var fd = net_int(socket(domain, kind, 0))
    while fd < 0 && net_errno() == EINTR {
        fd = net_int(socket(domain, kind, 0))
    }
    net_prepare_socket(fd, nb)
}

pub fn os_net_socket(udp: i64, nb: i64) -> i64 {
    net_socket(AF_INET, if udp != 0 { SOCK_DGRAM } else { SOCK_STREAM }, nb)
}

pub fn os_net_tcp6_socket(nb: i64) -> i64 { net_socket(AF_INET6, SOCK_STREAM, nb) }

pub fn os_net_udp6_socket(nb: i64) -> i64 { net_socket(AF_INET6, SOCK_DGRAM, nb) }

pub fn os_net_scope(fd: i64, name: str) -> i64 {
    if_nametoindex(__mem.ptr_of(name)) & 0xFFFFFFFF
}

pub fn os_net_nodelay(fd: i64, on: i64) {
    let _ = net_set_int(fd, IPPROTO_TCP, TCP_NODELAY, if on != 0 { 1 } else { 0 })
}

// macOS: SO_KEEPALIVE=0x0008, TCP_KEEPALIVE=0x10, TCP_KEEPINTVL=0x101, TCP_KEEPCNT=0x102
pub fn os_net_keepalive(fd: i64, on: i64, idle: i64, interval: i64, count: i64) {
    if fd < 0 { return }
    let _ = net_set_int(fd, SOL_SOCKET, 0x0008, if on != 0 { 1 } else { 0 })
    if on != 0 {
        if idle > 0 { let _ = net_set_int(fd, IPPROTO_TCP, 0x10, idle) }
        if interval > 0 { let _ = net_set_int(fd, IPPROTO_TCP, 0x101, interval) }
        if count > 0 { let _ = net_set_int(fd, IPPROTO_TCP, 0x102, count) }
    }
}

pub fn os_net_peek_status(fd: i64) -> i64 {
    if fd < 0 { return 1 }
    let rev = os_net_poll(fd, READABLE, 0)
    if rev == 0 { return 0 }
    if rev < 0 || (rev & (HUP | ERROR)) != 0 { return 1 }
    let b = __mem.stack_alloc(1)
    // macOS: MSG_PEEK (0x2) | MSG_DONTWAIT (0x80)
    let rc = recvfrom(fd, b, 1, 0x82, 0, 0)
    if rc == 0 { return 1 }
    if rc > 0 { return 2 }
    let err = net_errno()
    if err == EAGAIN || err == EINTR { return 0 }
    1
}

pub fn os_net_timeout(fd: i64, ms: i64) {
    let t = if ms > 0 { ms } else { 0 }
    let tv = __mem.stack_alloc(16)
    __mem.store_i64(tv, 0, t / 1000)
    // timeval.tv_usec is a 32-bit field followed by four bytes of padding.
    __mem.store_i64(tv, 8, (t % 1000) * 1000)
    let _ = net_setopt(fd, SOL_SOCKET, SO_RCVTIMEO, tv, 16)
    let _ = net_setopt(fd, SOL_SOCKET, SO_SNDTIMEO, tv, 16)
}

pub fn os_net_error(fd: i64) -> i64 {
    let p = __mem.stack_alloc(8)
    while true {
        __mem.store_u32(p, 4, 4)
        if net_int(getsockopt(fd, SOL_SOCKET, SO_ERROR, p, p + 4)) == 0 {
            return __mem.load_i32(p, 0)
        }
        if net_errno() != EINTR { return -1 }
    }
    -1
}

// sockaddr_in starts with separate sin_len and sin_family bytes. sin_port
// and sin_addr have the same network byte order as the shared Grace layer.
fn net_ipv4(addr: i64, ip: i64, port: i64) {
    __mem.store_u8(addr, 0, 16)
    __mem.store_u8(addr, 1, AF_INET)
    __mem.store_u8(addr, 2, port >> 8)
    __mem.store_u8(addr, 3, port)
    __mem.store_u32(addr, 4, ip)
    __mem.store_i64(addr, 8, 0)
}

fn net_connect_addr(fd: i64, addr: i64, len: i64) -> i64 {
    if net_int(connect(fd, addr, len)) == 0 { return 0 }
    let err = net_errno()
    // An interrupted connect may still complete asynchronously. The caller
    // waits for writability and checks SO_ERROR before using the stream.
    if err == EINPROGRESS || err == EALREADY || err == EINTR { return -2 }
    -1
}

pub fn os_net_connect(fd: i64, ip: i64, port: i64) -> i64 {
    let addr = __mem.stack_alloc(16)
    net_ipv4(addr, ip, port)
    net_connect_addr(fd, addr, 16)
}

pub fn os_net_connect6(fd: i64, addr: i64) -> i64 {
    if __mem.load_i64(addr, 8) == 0 && __mem.load_u32(addr, 16) == 0xFFFF0000 {
        if net_set_int(fd, IPPROTO_IPV6, IPV6_V6ONLY, 0) < 0 { return -1 }
    }
    net_connect_addr(fd, addr, 28)
}

pub fn os_net_bind6(fd: i64, addr: i64, reuseport: i64) -> i64 {
    if net_set_int(fd, IPPROTO_IPV6, IPV6_V6ONLY, 1) < 0 { return -1 }
    if net_set_int(fd, SOL_SOCKET, SO_REUSEADDR, 1) < 0 { return -1 }
    if reuseport != 0 && net_set_int(fd, SOL_SOCKET, SO_REUSEPORT, 1) < 0 { return -1 }
    net_bind_addr(fd, addr, 28)
}

fn net_bind_addr(fd: i64, addr: i64, len: i64) -> i64 {
    var rc = net_int(bind(fd, addr, len))
    while rc < 0 && net_errno() == EINTR { rc = net_int(bind(fd, addr, len)) }
    rc
}

pub fn os_net_bind(fd: i64, ip: i64, port: i64, reuseport: i64) -> i64 {
    if net_set_int(fd, SOL_SOCKET, SO_REUSEADDR, 1) < 0 { return -1 }
    if reuseport != 0 && net_set_int(fd, SOL_SOCKET, SO_REUSEPORT, 1) < 0 { return -1 }
    let addr = __mem.stack_alloc(16)
    net_ipv4(addr, ip, port)
    net_bind_addr(fd, addr, 16)
}

pub fn os_net_listen(fd: i64, backlog: i64) -> i64 {
    var rc = net_int(listen(fd, backlog))
    while rc < 0 && net_errno() == EINTR { rc = net_int(listen(fd, backlog)) }
    rc
}

pub fn os_net_sockaddr(fd: i64, peer: i64, addr: i64) -> i64 {
    while true {
        __mem.store_u32(addr, 28, 28)
        let rc = if peer != 0 { getpeername(fd, addr, addr + 28) } else { getsockname(fd, addr, addr + 28) }
        if net_int(rc) == 0 { break }
        if net_errno() != EINTR { return -1 }
    }
    let n = __mem.load_u32(addr, 28)
    if n == 16 && __mem.load_u8(addr, 1) == AF_INET { return 4 }
    if n == 28 && __mem.load_u8(addr, 1) == AF_INET6 { return 6 }
    -1
}

pub fn os_net_addr(fd: i64, peer: i64) -> i64 {
    let addr = __mem.stack_alloc(32)
    if os_net_sockaddr(fd, peer, addr) != 4 { return -1 }
    let port = (__mem.load_u8(addr, 2) << 8) | __mem.load_u8(addr, 3)
    __mem.load_u32(addr, 4) | (port << 32)
}

pub fn os_net_accept(listener: i64, nb: i64, addr: i64) -> i64 {
    os_net_accept_addr(listener, nb, addr, 16)
}

pub fn os_net_accept_addr(listener: i64, nb: i64, addr: i64, capacity: i64) -> i64 {
    // A one-shot try_accept may have to change the listener temporarily.
    // HTTP workers already have nonblocking listeners (nb == 2).
    var restore = -1
    if nb == 1 {
        let flags = net_fcntl(listener, F_GETFL, 0)
        if flags < 0 { return -1 }
        if (flags & O_NONBLOCK) == 0 {
            if net_fcntl(listener, F_SETFL, flags | O_NONBLOCK) < 0 { return -1 }
            restore = flags
        }
    }
    let lenp = if addr != 0 { addr + capacity } else { 0 }
    var fd = -1
    while true {
        if addr != 0 { __mem.store_u32(addr, capacity, capacity) }
        fd = net_int(accept(listener, addr, lenp))
        if fd >= 0 { break }
        let err = net_errno()
        if err == EINTR { continue }
        if err == EAGAIN { fd = -2 }
        break
    }
    if restore >= 0 && net_fcntl(listener, F_SETFL, restore) < 0 {
        os_net_close(fd)
        return -1
    }
    if fd < 0 { return fd }
    // BSD accept inherits the listener's file status flags.
    net_prepare_socket(fd, nb)
}

pub fn os_net_send(fd: i64, ptr: i64, len: i64, ip: i64, port: i64) -> i64 {
    var addr = 0
    var addrlen = 0
    if ip >= 0 {
        addr = __mem.stack_alloc(16)
        net_ipv4(addr, ip, port)
        addrlen = 16
    }
    while true {
        let n = sendto(fd, ptr, len, MSG_NOSIGNAL, addr, addrlen)
        if n >= 0 { return n }
        let err = net_errno()
        if err == EAGAIN { return -2 }
        if err != EINTR { return -1 }
    }
    -1
}

pub fn os_net_recv(fd: i64, ptr: i64, len: i64, addr: i64, nb: i64) -> i64 {
    let flags = if nb != 0 { MSG_DONTWAIT } else { 0 }
    let lenp = if addr != 0 { addr + 16 } else { 0 }
    while true {
        if addr != 0 { __mem.store_u32(addr, 16, 16) }
        let n = recvfrom(fd, ptr, len, flags, addr, lenp)
        if n >= 0 { return n }
        let err = net_errno()
        if err == EAGAIN { return -2 }
        if err != EINTR { return -1 }
    }
    -1
}

pub fn os_net_shutdown(fd: i64, how: i64) -> i64 {
    var rc = net_int(shutdown(fd, how))
    while rc < 0 && net_errno() == EINTR { rc = net_int(shutdown(fd, how)) }
    rc
}

fn net_seek_relative(fd: i64, delta: i64) -> i64 {
    var pos = lseek(fd, delta, SEEK_CUR)
    while pos < 0 && net_errno() == EINTR { pos = lseek(fd, delta, SEEK_CUR) }
    pos
}

// Darwin takes an explicit file offset and reports partial progress through
// *len even on EAGAIN or EINTR. Advance the input fd for successive calls.
pub fn os_net_sendfile(out_fd: i64, in_fd: i64, count: i64) -> i64 {
    if count < 0 { return -1 }
    if count == 0 { return 0 }
    let pos = net_seek_relative(in_fd, 0)
    if pos < 0 { return -1 }
    let len = __mem.stack_alloc(8)
    while true {
        __mem.store_i64(len, 0, count)
        let rc = net_int(sendfile(in_fd, out_fd, pos, len, 0, 0))
        let err = if rc == 0 { 0 } else { net_errno() }
        if err != 0 && err != EINTR && err != EAGAIN { return -1 }
        let n = __mem.load_i64(len, 0)
        if n > 0 {
            if net_seek_relative(in_fd, n) < 0 { return -1 }
            return n
        }
        if err == EAGAIN { return -2 }
        if err == 0 { return 0 }
    }
    -1
}

// Recompute the remaining interval after signals so an interrupted wait
// cannot restart a connection timeout from scratch.
fn net_remaining_ms(start: i64, timeout_ms: i64) -> i64 {
    if timeout_ms < 0 { return -1 }
    if timeout_ms == 0 { return 0 }
    let elapsed = (os_monotonic_ns() - start) / 1000000
    if elapsed >= timeout_ms { return 0 }
    timeout_ms - elapsed
}

pub fn os_net_poll(fd: i64, events: i64, timeout_ms: i64) -> i64 {
    if fd < 0 { return -1 }
    var mask = 0
    if (events & READABLE) != 0 { mask = mask | POLLIN }
    if (events & WRITABLE) != 0 { mask = mask | POLLOUT }
    let p = __mem.stack_alloc(8)
    __mem.store_u32(p, 0, fd)
    __mem.store_u16(p, 4, mask)
    let start = if timeout_ms > 0 { os_monotonic_ns() } else { 0 }
    var wait = timeout_ms
    while true {
        let t = if wait < 0 { -1 } else if wait > 0x7FFFFFFF { 0x7FFFFFFF } else { wait }
        __mem.store_u16(p, 6, 0)
        let n = net_int(poll(p, 1, t))
        if n > 0 { break }
        if n == 0 && wait <= t { return 0 }
        if n < 0 && net_errno() != EINTR { return -1 }
        wait = net_remaining_ms(start, timeout_ms)
        if wait == 0 { return 0 }
    }
    let revents = __mem.load_u16(p, 6)
    var ready = 0
    if (revents & POLLIN) != 0 { ready = ready | READABLE }
    if (revents & POLLOUT) != 0 { ready = ready | WRITABLE }
    if (revents & POLLHUP) != 0 { ready = ready | HUP }
    if (revents & (POLLERR | POLLNVAL)) != 0 { ready = ready | ERROR }
    ready
}

// sockaddr_un.sun_path has 104 bytes including its terminator.
fn net_unix_addr(addr: i64, path: str) -> i64 {
    let n = str.len(path)
    if n == 0 || n >= 104 || rt_memchr(__mem.ptr_of(path), 0, n) != 0 { return -1 }
    __mem.store_u8(addr, 0, n + 3)
    __mem.store_u8(addr, 1, AF_UNIX)
    __mem.memcpy(addr + 2, __mem.ptr_of(path), n)
    __mem.store_u8(addr, n + 2, 0)
    n + 3
}

pub fn os_net_unix_connect(path: str, timeout_ms: i64) -> i64 {
    let addr = __mem.stack_alloc(106)
    let len = net_unix_addr(addr, path)
    if len < 0 { return -1 }
    let fd = net_socket(AF_UNIX, SOCK_STREAM, 1)
    if fd < 0 { return -1 }
    var rc = net_connect_addr(fd, addr, len)
    if rc == -2 {
        let wait = if timeout_ms > 0 { timeout_ms } else { 30000 }
        if os_net_poll(fd, WRITABLE, wait) > 0 { rc = os_net_error(fd) }
    }
    if rc != 0 || os_net_nonblocking(fd, 0) == 0 {
        os_net_close(fd)
        return -1
    }
    if timeout_ms > 0 { os_net_timeout(fd, timeout_ms) }
    fd
}

pub fn os_net_unix_listen(path: str) -> i64 {
    let addr = __mem.stack_alloc(106)
    let len = net_unix_addr(addr, path)
    if len < 0 { return -1 }
    let fd = net_socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return -1 }
    if net_bind_addr(fd, addr, len) != 0 {
        os_net_close(fd)
        return -1
    }
    if os_net_listen(fd, 1024) != 0 {
        os_net_close(fd)
        os_net_unlink(path)
        return -1
    }
    fd
}

pub fn os_net_unlink(path: str) {
    let p = __mem.ptr_of(path)
    while net_int(unlink(p)) < 0 && net_errno() == EINTR {}
}

// Root and descendant descriptors pin each path component across renames.
// O_NONBLOCK also prevents a FIFO from blocking before the file type check.
fn net_open_at(parent: i64, path: str, flags: i64) -> i64 {
    let p = __mem.ptr_of(path)
    if str.len(path) == 0 || rt_memchr(p, 0, str.len(path)) != 0 { return -1 }
    while true {
        let fd = net_int(__openat(parent, p, flags | O_CLOEXEC | O_NONBLOCK, 0))
        if fd >= 0 { return fd }
        let err = net_errno()
        if err == ENOENT { return -2 }
        if err != EINTR { return -1 }
    }
    -1
}

pub fn os_net_root(path: str) -> i64 {
    // A trailing slash would make a symlink an intermediate component and
    // bypass O_NOFOLLOW on the configured root itself.
    var end = str.len(path)
    while end > 1 && str.byte_at(path, end - 1) == 47 { end -= 1 }
    let root = if end == str.len(path) { path } else { str.slice(path, 0, end) }
    let fd = net_open_at(AT_FDCWD, root, O_DIRECTORY | O_NOFOLLOW)
    if fd < 0 { return -1 }
    fd
}

pub fn os_net_open_at(parent: i64, name: str, directory: i64) -> i64 {
    if parent < 0 || str.eq(name, ".") || str.eq(name, "..") ||
        rt_memchr(__mem.ptr_of(name), 47, str.len(name)) != 0 { return -1 }
    let flags = if directory != 0 { O_DIRECTORY | O_NOFOLLOW } else { O_NOFOLLOW }
    net_open_at(parent, name, flags)
}

pub fn os_net_file_size(file: i64) -> i64 {
    // arm64 Darwin struct stat uses the 64-bit inode layout. st_mode is
    // uint16_t at offset 4 and st_size follows four timespecs at offset 96.
    let st = __mem.stack_alloc(144)
    while net_int(fstat(file, st)) < 0 {
        if net_errno() != EINTR { return -1 }
    }
    let kind = __mem.load_u16(st, 4) & 0xF000
    if kind == 0x4000 { return -2 }
    if kind != 0x8000 { return -1 }
    let size = __mem.load_i64(st, 96)
    if size < 0 { return -1 }
    size
}

pub fn os_net_file_read(file: i64, ptr: i64, len: i64) -> i64 {
    var n = read(file, ptr, len)
    while n < 0 && net_errno() == EINTR { n = read(file, ptr, len) }
    n
}

pub fn os_net_file_close(file: i64) {
    if file >= 0 { let _ = close(file) }
}

// System configuration files such as /etc/resolv.conf may be symlinks.
// Only the static server applies the per-component O_NOFOLLOW policy.
pub fn os_net_read_file(path: str) -> Bytes {
    let fd = net_open_at(AT_FDCWD, path, 0)
    if fd < 0 { return Bytes.new() }
    let size = os_net_file_size(fd)
    if size <= 0 || size > 67108864 {
        os_net_file_close(fd)
        return Bytes.new()
    }
    var data = Bytes.with_capacity(size)
    let ptr = __mem.load_i64(__mem.ptr_of(data), 0)
    var off = 0
    while off < size {
        let nr = os_net_file_read(fd, ptr + off, size - off)
        if nr <= 0 { break }
        off += nr
    }
    os_net_file_close(fd)
    if off == size { data.set_len(off) }
    data
}

pub fn os_net_system_ca() -> str {
    os_net_read_file("/etc/ssl/cert.pem").to_str()
}

pub fn os_net_hosts() -> Bytes {
    os_net_read_file("/etc/hosts")
}

pub fn os_net_resolvers() -> Bytes {
    os_net_read_file("/etc/resolv.conf")
}

pub fn os_net_dns_fallback(host: str, ipv6: i64) -> Bytes {
    darwin_dns_fallback(host, ipv6)
}

// kqueue keeps a separate knote for each (fd, filter). Keep sockets level
// triggered so a bounded HTTP accept batch cannot strand queued connections.
// The single EVFILT_USER knote is edge triggered and never consumes a token.
const EVFILT_READ: i64 = -1
const EVFILT_WRITE: i64 = -2
const EVFILT_USER: i64 = -10
const EV_ADD: i64 = 1
const EV_DELETE: i64 = 2
const EV_CLEAR: i64 = 0x20
const EV_RECEIPT: i64 = 0x40
const EV_ERROR: i64 = 0x4000
const EV_EOF: i64 = 0x8000
const NOTE_TRIGGER: i64 = 0x1000000
const KEVENT_SIZE: i64 = 32
const KQ_FD: i64 = 0
const KQ_BUFFER: i64 = 8
const KQ_CAP: i64 = 16
const KQ_SIZE: i64 = 24

fn kq_event(p: i64, ident: i64, filter: i64, flags: i64, fflags: i64, token: i64) {
    __mem.store_i64(p, 0, ident)
    __mem.store_u16(p, 8, filter)
    __mem.store_u16(p, 10, flags)
    __mem.store_u32(p, 12, fflags)
    __mem.store_i64(p, 16, 0)
    __mem.store_i64(p, 24, token)
}

fn kq_change(kq: i64, change: i64) -> i64 {
    var rc = net_int(kevent(kq, change, 1, 0, 0, 0))
    while rc < 0 && net_errno() == EINTR {
        rc = net_int(kevent(kq, change, 1, 0, 0, 0))
    }
    if rc == 0 { 1 } else { 0 }
}

pub fn os_evloop_create(backend: str, worker: i64) -> i64 {
    var kq = net_int(kqueue())
    while kq < 0 && net_errno() == EINTR { kq = net_int(kqueue()) }
    if kq < 0 { return 0 }
    let change = __mem.stack_alloc(32)
    kq_event(change, 1, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0)
    if net_fcntl(kq, F_SETFD, FD_CLOEXEC) < 0 || kq_change(kq, change) == 0 {
        os_net_close(kq)
        return 0
    }
    let el = grace_calloc(1, KQ_SIZE)
    __mem.store_i64(el, KQ_FD, kq)
    el
}

// kqueue is active immediately and has no thread-affine enable step.
pub fn os_evloop_enable(el: i64) {}

pub fn os_evloop_backend(el: i64) -> str {
    if el == 0 { return str.concat("none", "") }
    str.concat("kqueue", "")
}

// Apply both interests in one call. EV_RECEIPT ensures deletion of an absent
// filter cannot abort the next change or consume pending readiness events.
fn kq_update(el: i64, fd: i64, events: i64, token: i64) -> i64 {
    let kq = __mem.load_i64(el, KQ_FD)
    let changes = __mem.stack_alloc(64)
    let receipts = __mem.stack_alloc(64)
    let rd = if (events & READABLE) != 0 { EV_ADD } else { EV_DELETE }
    let wr = if (events & WRITABLE) != 0 { EV_ADD } else { EV_DELETE }
    kq_event(changes, fd, EVFILT_READ, rd | EV_RECEIPT, 0, token)
    kq_event(changes + KEVENT_SIZE, fd, EVFILT_WRITE, wr | EV_RECEIPT, 0, token)
    var n = net_int(kevent(kq, changes, 2, receipts, 2, 0))
    while n < 0 && net_errno() == EINTR {
        n = net_int(kevent(kq, changes, 2, receipts, 2, 0))
    }
    if n != 2 { return 0 }
    let rd_err = __mem.load_i64(receipts, 16)
    let wr_err = __mem.load_i64(receipts, KEVENT_SIZE + 16)
    if rd_err != 0 && (rd != EV_DELETE || rd_err != ENOENT) { return 0 }
    if wr_err != 0 && (wr != EV_DELETE || wr_err != ENOENT) { return 0 }
    if rd_err == ENOENT && wr_err == ENOENT { return 0 }
    1
}

pub fn os_evloop_add(el: i64, fd: i64, events: i64, token: i64) -> i64 {
    if el == 0 || fd < 0 { return 0 }
    let mask = events & (READABLE | WRITABLE)
    if mask == 0 { return 0 }
    if mask == (READABLE | WRITABLE) { return kq_update(el, fd, mask, token) }
    let change = __mem.stack_alloc(32)
    let filter = if mask == READABLE { EVFILT_READ } else { EVFILT_WRITE }
    kq_event(change, fd, filter, EV_ADD, 0, token)
    kq_change(__mem.load_i64(el, KQ_FD), change)
}

pub fn os_evloop_mod(el: i64, fd: i64, events: i64, token: i64) -> i64 {
    if el == 0 || fd < 0 { return 0 }
    kq_update(el, fd, events, token)
}

pub fn os_evloop_del(el: i64, fd: i64) -> i64 {
    if el == 0 || fd < 0 { return 0 }
    kq_update(el, fd, 0, 0)
}

pub fn os_evloop_wake(el: i64) {
    if el == 0 { return }
    let change = __mem.stack_alloc(32)
    kq_event(change, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0)
    let _ = kq_change(__mem.load_i64(el, KQ_FD), change)
}

pub fn os_evloop_poll(
    el: i64, mut tokens: Vec[i64], mut events: Vec[i64], max_events: i64, timeout_ms: i64
) -> i64 {
    if el == 0 || max_events <= 0 || max_events > 0x7FFFFFFF / KEVENT_SIZE { return 0 }
    let kq = __mem.load_i64(el, KQ_FD)
    var buf = __mem.load_i64(el, KQ_BUFFER)
    if max_events > __mem.load_i64(el, KQ_CAP) {
        buf = grace_realloc(buf, max_events * KEVENT_SIZE)
        __mem.store_i64(el, KQ_BUFFER, buf)
        __mem.store_i64(el, KQ_CAP, max_events)
    }
    let ts = __mem.stack_alloc(16)
    let timeout = if timeout_ms < 0 { 0 } else { ts }
    let start = if timeout_ms > 0 { os_monotonic_ns() } else { 0 }
    var wait = timeout_ms
    var n = 0
    while true {
        if timeout != 0 {
            __mem.store_i64(ts, 0, wait / 1000)
            __mem.store_i64(ts, 8, (wait % 1000) * 1000000)
        }
        n = net_int(kevent(kq, 0, 0, buf, max_events, timeout))
        if n >= 0 { break }
        if net_errno() != EINTR { return 0 }
        wait = net_remaining_ms(start, timeout_ms)
        if wait == 0 { return 0 }
    }
    var count = 0
    for i in 0..n {
        let p = buf + i * KEVENT_SIZE
        let filter = __mem.load_i16(p, 8)
        if filter == EVFILT_USER { continue }
        let flags = __mem.load_u16(p, 10)
        var mask = if filter == EVFILT_READ { READABLE } else { WRITABLE }
        if (flags & EV_EOF) != 0 {
            mask = mask | HUP
            if __mem.load_u32(p, 12) != 0 { mask = mask | ERROR }
        }
        if (flags & EV_ERROR) != 0 { mask = mask | ERROR }
        tokens.push(__mem.load_i64(p, 24))
        events.push(mask)
        count += 1
    }
    count
}

pub fn os_evloop_free(el: i64) {
    if el == 0 { return }
    os_net_close(__mem.load_i64(el, KQ_FD))
    grace_free(__mem.load_i64(el, KQ_BUFFER))
    grace_free(el)
}
