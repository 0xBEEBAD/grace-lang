# `std.net`

```grace
use std.net
```

Grace Zero-Dependency Async Networking & OS Event Loop (`std.net`).

- `EventLoop`: OS-native async reactor (`io_uring` on Linux with automatic
  fallback to edge-triggered `epoll`, `kqueue` on macOS/BSD, `WSAPoll` on Windows)
- `TcpStream` & `TcpListener`: Non-blocking & blocking TCP sockets with
  `TCP_NODELAY`, `SO_REUSEPORT`, and zero-copy `Bytes` I/O
- `system_ca_pem()`: Cross-platform OS Root CA bundle loader

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/net.grace)

## Types & Structs

### `EventLoop` · [L19](https://github.com/egoist/grace/blob/master/std/net.grace#L19)

```grace
pub struct EventLoop
```

OS-native async I/O event reactor (`io_uring` / `epoll` / `kqueue` / `WSAPoll`),
automatically closed and reclaimed at scope exit.

### `TcpStream` · [L42](https://github.com/egoist/grace/blob/master/std/net.grace#L42)

```grace
pub struct TcpStream {
    pub fd: i64,
}
```

Low-level TCP stream handle with zero-copy `Bytes` I/O.

### `TcpListener` · [L120](https://github.com/egoist/grace/blob/master/std/net.grace#L120)

```grace
pub struct TcpListener {
    pub fd: i64,
    pub port: i64,
}
```

Low-level TCP listener handle supporting `SO_REUSEPORT` and non-blocking `accept`.

## Constants

### `NET_READABLE` · [L9](https://github.com/egoist/grace/blob/master/std/net.grace#L9)

```grace
pub const NET_READABLE: i64 = 1
```

### `NET_WRITABLE` · [L10](https://github.com/egoist/grace/blob/master/std/net.grace#L10)

```grace
pub const NET_WRITABLE: i64 = 2
```

### `NET_HUP` · [L11](https://github.com/egoist/grace/blob/master/std/net.grace#L11)

```grace
pub const NET_HUP: i64      = 4
```

### `NET_ERROR` · [L12](https://github.com/egoist/grace/blob/master/std/net.grace#L12)

```grace
pub const NET_ERROR: i64    = 8
```

### `NET_WOULD_BLOCK` · [L15](https://github.com/egoist/grace/blob/master/std/net.grace#L15)

```grace
pub const NET_WOULD_BLOCK: i64 = -2
```

Return code from non-blocking I/O indicating `EAGAIN` / `EWOULDBLOCK`.

## Functions

### `system_ca_pem` · [L175](https://github.com/egoist/grace/blob/master/std/net.grace#L175)

```grace
pub fn system_ca_pem() -> str
```

Loads the operating system's trusted Root CA certificate bundle in PEM format
(honoring `GRACE_CA_FILE` and `SSL_CERT_FILE`, plus native Windows ROOT store).

### `fd_read_into` · [L180](https://github.com/egoist/grace/blob/master/std/net.grace#L180)

```grace
pub fn fd_read_into(fd: i64, mut buf: Bytes, max_bytes: i64) -> i64
```

Low-level direct fd I/O helpers for custom async reactors.

### `fd_write_slice` · [L184](https://github.com/egoist/grace/blob/master/std/net.grace#L184)

```grace
pub fn fd_write_slice(fd: i64, buf: Bytes, off: i64, len: i64) -> i64
```

### `fd_write_all` · [L188](https://github.com/egoist/grace/blob/master/std/net.grace#L188)

```grace
pub fn fd_write_all(fd: i64, buf: Bytes, off: i64, len: i64) -> i64
```

### `fd_close` · [L192](https://github.com/egoist/grace/blob/master/std/net.grace#L192)

```grace
pub fn fd_close(fd: i64)
```

## Methods

### `EventLoop.new` · [L23](https://github.com/egoist/grace/blob/master/std/net.grace#L23)

```grace
pub fn new() -> EventLoop
```

Creates an event loop selecting the fastest OS backend (`io_uring` -> `epoll` / `kqueue` / `WSAPoll`).

### `EventLoop.with_backend` · [L25](https://github.com/egoist/grace/blob/master/std/net.grace#L25)

```grace
pub fn with_backend(backend: str) -> EventLoop
```

Creates an event loop requesting a specific backend (`"auto"`, `"io_uring"`, `"epoll"`).

### `EventLoop.backend` · [L27](https://github.com/egoist/grace/blob/master/std/net.grace#L27)

```grace
pub fn backend(self) -> str
```

Returns the active backend name (`"io_uring"`, `"epoll"`, `"kqueue"`, `"wsapoll"`).

### `EventLoop.add` · [L29](https://github.com/egoist/grace/blob/master/std/net.grace#L29)

```grace
pub fn add(mut self, fd: i64, events: i64, token: i64) -> bool
```

Registers socket/fd `fd` for `events` (`NET_READABLE | NET_WRITABLE`) associated with `token`.

### `EventLoop.mod_fd` · [L31](https://github.com/egoist/grace/blob/master/std/net.grace#L31)

```grace
pub fn mod_fd(mut self, fd: i64, events: i64, token: i64) -> bool
```

Modifies registered interest mask and token for `fd`.

### `EventLoop.del` · [L33](https://github.com/egoist/grace/blob/master/std/net.grace#L33)

```grace
pub fn del(mut self, fd: i64) -> bool
```

Removes `fd` from the reactor.

### `EventLoop.poll` · [L36](https://github.com/egoist/grace/blob/master/std/net.grace#L36)

```grace
pub fn poll(mut self, mut tokens: Vec, mut events: Vec, max_events: i64, timeout_ms: i64) -> i64
```

Waits up to `timeout_ms` ms for up to `max_events` ready events, writing parallel
`tokens` and `events` into the caller's `Vec`s, and returns the count of ready events.

### `EventLoop.wake` · [L38](https://github.com/egoist/grace/blob/master/std/net.grace#L38)

```grace
pub fn wake(self)
```

Thread-safely wakes a blocked `poll()` call.

### `TcpStream.connect` · [L48](https://github.com/egoist/grace/blob/master/std/net.grace#L48)

```grace
pub fn connect(host: str, port: i64) -> TcpStream
```

Connects to `host:port` with a 10-second default timeout and `TCP_NODELAY`.

### `TcpStream.connect_timeout` · [L53](https://github.com/egoist/grace/blob/master/std/net.grace#L53)

```grace
pub fn connect_timeout(host: str, port: i64, timeout_ms: i64) -> TcpStream
```

Connects to `host:port` with an explicit `timeout_ms` millisecond timeout.

### `TcpStream.from_fd` · [L58](https://github.com/egoist/grace/blob/master/std/net.grace#L58)

```grace
pub fn from_fd(fd: i64) -> TcpStream
```

Wraps an existing OS socket descriptor.

### `TcpStream.is_valid` · [L63](https://github.com/egoist/grace/blob/master/std/net.grace#L63)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if the socket is open and valid.

### `TcpStream.set_nonblocking` · [L68](https://github.com/egoist/grace/blob/master/std/net.grace#L68)

```grace
pub fn set_nonblocking(self, nb: bool) -> bool
```

Switches socket between non-blocking (`true`) and blocking (`false`) mode.

### `TcpStream.set_nodelay` · [L75](https://github.com/egoist/grace/blob/master/std/net.grace#L75)

```grace
pub fn set_nodelay(self, on: bool)
```

Enables or disables Nagle's algorithm (`TCP_NODELAY`).

### `TcpStream.set_timeout_ms` · [L82](https://github.com/egoist/grace/blob/master/std/net.grace#L82)

```grace
pub fn set_timeout_ms(self, ms: i64)
```

Sets blocking read/write timeout in milliseconds.

### `TcpStream.read_into` · [L88](https://github.com/egoist/grace/blob/master/std/net.grace#L88)

```grace
pub fn read_into(self, mut buf: Bytes, max_bytes: i64) -> i64
```

Zero-copy reads up to `max_bytes` directly onto the end of `buf`.
Returns bytes read (> 0), `0` on EOF, `-2` (`NET_WOULD_BLOCK`), or `-1` on error.

### `TcpStream.write_slice` · [L94](https://github.com/egoist/grace/blob/master/std/net.grace#L94)

```grace
pub fn write_slice(self, buf: Bytes, off: i64, len: i64) -> i64
```

Zero-copy writes up to `len` bytes from `buf[off..off+len]`.
Returns bytes written (> 0), `-2` (`NET_WOULD_BLOCK`), or `-1` on error.

### `TcpStream.write_all` · [L99](https://github.com/egoist/grace/blob/master/std/net.grace#L99)

```grace
pub fn write_all(self, buf: Bytes) -> bool
```

Writes the entire contents of `buf` to the socket. Returns `true` on success.

### `TcpStream.write_all_slice` · [L105](https://github.com/egoist/grace/blob/master/std/net.grace#L105)

```grace
pub fn write_all_slice(self, buf: Bytes, off: i64, len: i64) -> bool
```

Writes a slice `buf[off..off+len]` completely to the socket.

### `TcpStream.close` · [L111](https://github.com/egoist/grace/blob/master/std/net.grace#L111)

```grace
pub fn close(mut self)
```

Closes the socket descriptor if open.

### `TcpListener.bind` · [L127](https://github.com/egoist/grace/blob/master/std/net.grace#L127)

```grace
pub fn bind(host: str, port: i64) -> TcpListener
```

Binds and listens on `host:port` (pass `port = 0` for an ephemeral OS port).

### `TcpListener.bind_reuseport` · [L135](https://github.com/egoist/grace/blob/master/std/net.grace#L135)

```grace
pub fn bind_reuseport(host: str, port: i64) -> TcpListener
```

Binds and listens with `SO_REUSEPORT` enabled for multi-worker scaling.

### `TcpListener.is_valid` · [L143](https://github.com/egoist/grace/blob/master/std/net.grace#L143)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if the listener socket is bound and open.

### `TcpListener.set_nonblocking` · [L148](https://github.com/egoist/grace/blob/master/std/net.grace#L148)

```grace
pub fn set_nonblocking(self, nb: bool) -> bool
```

Toggles non-blocking mode on the listening socket.

### `TcpListener.accept` · [L155](https://github.com/egoist/grace/blob/master/std/net.grace#L155)

```grace
pub fn accept(self) -> TcpStream
```

Accepts one incoming TCP connection (blocking).

### `TcpListener.try_accept` · [L160](https://github.com/egoist/grace/blob/master/std/net.grace#L160)

```grace
pub fn try_accept(self) -> TcpStream
```

Accepts one incoming TCP connection in non-blocking mode (`fd == -2` if none queued).

### `TcpListener.close` · [L165](https://github.com/egoist/grace/blob/master/std/net.grace#L165)

```grace
pub fn close(mut self)
```

Closes the listening socket.

