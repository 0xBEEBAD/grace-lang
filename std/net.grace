//! Grace Zero-Dependency Async Networking & OS Event Loop (`std.net`).
//!
//! - `EventLoop`: OS-native async reactor (`io_uring` on Linux with automatic
//!   fallback to edge-triggered `epoll`, `kqueue` on macOS/BSD, `WSAPoll` on Windows)
//! - `TcpStream` & `TcpListener`: Non-blocking & blocking TCP sockets with
//!   `TCP_NODELAY`, `SO_REUSEPORT`, and zero-copy `Bytes` I/O
//! - `system_ca_pem()`: Cross-platform OS Root CA bundle loader

pub const NET_READABLE: i64 = 1
pub const NET_WRITABLE: i64 = 2
pub const NET_HUP: i64      = 4
pub const NET_ERROR: i64    = 8

/// Return code from non-blocking I/O indicating `EAGAIN` / `EWOULDBLOCK`.
pub const NET_WOULD_BLOCK: i64 = -2

/// OS-native async I/O event reactor (`io_uring` / `epoll` / `kqueue` / `WSAPoll`),
/// automatically closed and reclaimed at scope exit.
pub struct EventLoop

impl EventLoop {
    /// Creates an event loop selecting the fastest OS backend (`io_uring` -> `epoll` / `kqueue` / `WSAPoll`).
    pub fn new() -> EventLoop
    /// Creates an event loop requesting a specific backend (`"auto"`, `"io_uring"`, `"epoll"`).
    pub fn with_backend(backend: str) -> EventLoop
    /// Returns the active backend name (`"io_uring"`, `"epoll"`, `"kqueue"`, `"wsapoll"`).
    pub fn backend(self) -> str
    /// Registers socket/fd `fd` for `events` (`NET_READABLE | NET_WRITABLE`) associated with `token`.
    pub fn add(mut self, fd: i64, events: i64, token: i64) -> bool
    /// Modifies registered interest mask and token for `fd`.
    pub fn mod_fd(mut self, fd: i64, events: i64, token: i64) -> bool
    /// Removes `fd` from the reactor.
    pub fn del(mut self, fd: i64) -> bool
    /// Waits up to `timeout_ms` ms for up to `max_events` ready events, writing parallel
    /// `tokens` and `events` into the caller's `Vec`s, and returns the count of ready events.
    pub fn poll(mut self, mut tokens: Vec, mut events: Vec, max_events: i64, timeout_ms: i64) -> i64
    /// Thread-safely wakes a blocked `poll()` call.
    pub fn wake(self)
}

/// Low-level TCP stream handle with zero-copy `Bytes` I/O.
pub struct TcpStream {
    pub fd: i64,
}

impl TcpStream {
    /// Connects to `host:port` with a 10-second default timeout and `TCP_NODELAY`.
    pub fn connect(host: str, port: i64) -> TcpStream {
        TcpStream { fd: __rt.net_tcp_connect(host, port, 10000) }
    }

    /// Connects to `host:port` with an explicit `timeout_ms` millisecond timeout.
    pub fn connect_timeout(host: str, port: i64, timeout_ms: i64) -> TcpStream {
        TcpStream { fd: __rt.net_tcp_connect(host, port, timeout_ms) }
    }

    /// Wraps an existing OS socket descriptor.
    pub fn from_fd(fd: i64) -> TcpStream {
        TcpStream { fd: fd }
    }

    /// Returns `true` if the socket is open and valid.
    pub fn is_valid(self) -> bool {
        self.fd >= 0
    }

    /// Switches socket between non-blocking (`true`) and blocking (`false`) mode.
    pub fn set_nonblocking(self, nb: bool) -> bool {
        var flag: i64 = 0
        if nb { flag = 1 }
        __rt.net_fd_set_nonblocking(self.fd, flag)
    }

    /// Enables or disables Nagle's algorithm (`TCP_NODELAY`).
    pub fn set_nodelay(self, on: bool) {
        var flag: i64 = 0
        if on { flag = 1 }
        __rt.net_fd_set_nodelay(self.fd, flag)
    }

    /// Sets blocking read/write timeout in milliseconds.
    pub fn set_timeout_ms(self, ms: i64) {
        __rt.net_fd_set_timeout_ms(self.fd, ms)
    }

    /// Zero-copy reads up to `max_bytes` directly onto the end of `buf`.
    /// Returns bytes read (> 0), `0` on EOF, `-2` (`NET_WOULD_BLOCK`), or `-1` on error.
    pub fn read_into(self, mut buf: Bytes, max_bytes: i64) -> i64 {
        __rt.net_fd_read_into(self.fd, buf, max_bytes)
    }

    /// Zero-copy writes up to `len` bytes from `buf[off..off+len]`.
    /// Returns bytes written (> 0), `-2` (`NET_WOULD_BLOCK`), or `-1` on error.
    pub fn write_slice(self, buf: Bytes, off: i64, len: i64) -> i64 {
        __rt.net_fd_write_slice(self.fd, buf, off, len)
    }

    /// Writes the entire contents of `buf` to the socket. Returns `true` on success.
    pub fn write_all(self, buf: Bytes) -> bool {
        if buf.len() == 0 { return true }
        __rt.net_fd_write_all(self.fd, buf, 0, buf.len()) == buf.len()
    }

    /// Writes a slice `buf[off..off+len]` completely to the socket.
    pub fn write_all_slice(self, buf: Bytes, off: i64, len: i64) -> bool {
        if len <= 0 { return true }
        __rt.net_fd_write_all(self.fd, buf, off, len) == len
    }

    /// Closes the socket descriptor if open.
    pub fn close(mut self) {
        if self.fd >= 0 {
            __rt.net_fd_close(self.fd)
            self.fd = -1
        }
    }
}

/// Low-level TCP listener handle supporting `SO_REUSEPORT` and non-blocking `accept`.
pub struct TcpListener {
    pub fd: i64,
    pub port: i64,
}

impl TcpListener {
    /// Binds and listens on `host:port` (pass `port = 0` for an ephemeral OS port).
    pub fn bind(host: str, port: i64) -> TcpListener {
        let fd = __rt.net_tcp_listen(host, port, 0)
        var bp: i64 = 0
        if fd >= 0 { bp = __rt.net_sock_bound_port(fd) }
        TcpListener { fd: fd, port: bp }
    }

    /// Binds and listens with `SO_REUSEPORT` enabled for multi-worker scaling.
    pub fn bind_reuseport(host: str, port: i64) -> TcpListener {
        let fd = __rt.net_tcp_listen(host, port, 1)
        var bp: i64 = 0
        if fd >= 0 { bp = __rt.net_sock_bound_port(fd) }
        TcpListener { fd: fd, port: bp }
    }

    /// Returns `true` if the listener socket is bound and open.
    pub fn is_valid(self) -> bool {
        self.fd >= 0
    }

    /// Toggles non-blocking mode on the listening socket.
    pub fn set_nonblocking(self, nb: bool) -> bool {
        var flag: i64 = 0
        if nb { flag = 1 }
        __rt.net_fd_set_nonblocking(self.fd, flag)
    }

    /// Accepts one incoming TCP connection (blocking).
    pub fn accept(self) -> TcpStream {
        TcpStream { fd: __rt.net_tcp_accept(self.fd, 0) }
    }

    /// Accepts one incoming TCP connection in non-blocking mode (`fd == -2` if none queued).
    pub fn try_accept(self) -> TcpStream {
        TcpStream { fd: __rt.net_tcp_accept(self.fd, 1) }
    }

    /// Closes the listening socket.
    pub fn close(mut self) {
        if self.fd >= 0 {
            __rt.net_fd_close(self.fd)
            self.fd = -1
        }
    }
}

/// Loads the operating system's trusted Root CA certificate bundle in PEM format
/// (honoring `GRACE_CA_FILE` and `SSL_CERT_FILE`, plus native Windows ROOT store).
pub fn system_ca_pem() -> str {
    __rt.net_system_ca_pem()
}

/// Low-level direct fd I/O helpers for custom async reactors.
pub fn fd_read_into(fd: i64, mut buf: Bytes, max_bytes: i64) -> i64 {
    __rt.net_fd_read_into(fd, buf, max_bytes)
}

pub fn fd_write_slice(fd: i64, buf: Bytes, off: i64, len: i64) -> i64 {
    __rt.net_fd_write_slice(fd, buf, off, len)
}

pub fn fd_write_all(fd: i64, buf: Bytes, off: i64, len: i64) -> i64 {
    __rt.net_fd_write_all(fd, buf, off, len)
}

pub fn fd_close(fd: i64) {
    __rt.net_fd_close(fd)
}
