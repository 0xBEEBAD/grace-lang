# `ws`

```grace
use ws
```

Pure-Grace RFC 6455 WebSockets (`std.ws`) with Hardware SIMD Masking.

Zero external dependencies. Supports both plaintext `ws://` (`TcpStream`) and
encrypted `wss://` (`TlsStream` over pure-Grace TLS 1.3), client & server:
- Hardware-accelerated `u8x32` SIMD masking/unmasking (AVX2 / 2x NEON, 32 B/iter)
- RFC 6455 §1.3 `Sec-WebSocket-Key` / `Sec-WebSocket-Accept` SHA-1 handshake
- Full 7-bit, 16-bit, and 64-bit payload length framing
- Fragmented message (`FIN=0` + `CONTINUATION`) reassembly
- Automatic `Pong` replies to incoming `Ping` frames (including mid-fragmentation)
- Clean `Close` frame handshake with status code and UTF-8 reason

## Types & Structs

### `WsMessage`

```grace
pub struct WsMessage {
    pub kind: i64,
    pub text: str,
    pub data: Bytes,
    pub close_code: i64,
    pub ok: bool,
}
```

Decoded WebSocket message returned by `WsConn.recv()`.

### `WsConn`

```grace
pub struct WsConn {
    pub is_tls: bool,
    pub is_client: bool,
    pub tcp: TcpStream,
    pub tls: TlsStream,
    pub rx: Bytes,
    pub ok: bool,
    pub closed: bool,
    pub close_code: i64,
    pub max_msg_bytes: i64,
    pub err: str,
}
```

Active RFC 6455 WebSocket connection (client or server, `ws://` or `wss://`).

## Constants

### `WS_OP_CONT`

```grace
pub const WS_OP_CONT: i64   = 0
```

### `WS_OP_TEXT`

```grace
pub const WS_OP_TEXT: i64   = 1
```

### `WS_OP_BINARY`

```grace
pub const WS_OP_BINARY: i64 = 2
```

### `WS_OP_CLOSE`

```grace
pub const WS_OP_CLOSE: i64  = 8
```

### `WS_OP_PING`

```grace
pub const WS_OP_PING: i64   = 9
```

### `WS_OP_PONG`

```grace
pub const WS_OP_PONG: i64   = 10
```

## Functions

### `compute_accept_key`

```grace
pub fn compute_accept_key(sec_ws_key: str) -> str
```

Computes the RFC 6455 `Sec-WebSocket-Accept` header value for `sec_ws_key`.

### `mask_bytes`

```grace
pub fn mask_bytes(mut buf: Bytes, off: i64, len: i64, m0: i64, m1: i64, m2: i64, m3: i64)
```

Applies RFC 6455 4-byte XOR masking in-place over `buf[off..off+len]`
using portable 256-bit `u8x32` hardware SIMD (32 bytes per instruction).

### `connect_config`

```grace
pub fn connect_config(url: str, headers_raw: str, tls_cfg: TlsConfig) -> WsConn
```

Connects to a `ws://` or `wss://` endpoint with custom headers and `TlsConfig`.

### `connect`

```grace
pub fn connect(url: str) -> WsConn
```

Connects to a `ws://` or `wss://` endpoint with default OS Root CA verification.

### `connect_with_headers`

```grace
pub fn connect_with_headers(url: str, headers_raw: str) -> WsConn
```

Connects to a `ws://` or `wss://` endpoint with extra HTTP headers (e.g. `"Authorization: Bearer ..."`).

### `build_upgrade_response`

```grace
pub fn build_upgrade_response(sec_ws_key: str) -> str
```

Builds the HTTP `101 Switching Protocols` response string for a client's `Sec-WebSocket-Key`.

### `accept_tcp`

```grace
pub fn accept_tcp(sock: TcpStream, sec_ws_key: str, initial_rx: Bytes) -> WsConn
```

Completes a server-side RFC 6455 WebSocket upgrade on a plaintext `TcpStream`.

### `accept_tls`

```grace
pub fn accept_tls(mut stream: TlsStream, sec_ws_key: str, initial_rx: Bytes) -> WsConn
```

Completes a server-side RFC 6455 WebSocket upgrade on a `TlsStream` (`wss://`).

## Methods

### `WsMessage.is_valid`

```grace
pub fn is_valid(self) -> bool
```

### `WsMessage.is_text`

```grace
pub fn is_text(self) -> bool
```

### `WsMessage.is_binary`

```grace
pub fn is_binary(self) -> bool
```

### `WsMessage.is_close`

```grace
pub fn is_close(self) -> bool
```

### `WsMessage.is_ping`

```grace
pub fn is_ping(self) -> bool
```

### `WsMessage.is_pong`

```grace
pub fn is_pong(self) -> bool
```

### `WsConn.from_raw_fd`

```grace
pub fn from_raw_fd(fd: i64, is_client: bool, initial_rx: Bytes) -> WsConn
```

Wraps an already-upgraded plaintext TCP fd as a `WsConn`.

### `WsConn.from_tls`

```grace
pub fn from_tls(stream: TlsStream, is_client: bool, initial_rx: Bytes) -> WsConn
```

Wraps an already-upgraded `TlsStream` as a `WsConn`.

### `WsConn.is_open`

```grace
pub fn is_open(self) -> bool
```

Returns `true` if the WebSocket connection is open and ready for I/O.

### `WsConn.last_error`

```grace
pub fn last_error(self) -> str
```

Returns the last error description (empty if healthy).

### `WsConn.fd`

```grace
pub fn fd(self) -> i64
```

Returns the underlying OS socket file descriptor.

### `WsConn.send_text`

```grace
pub fn send_text(mut self, msg: str) -> bool
```

Sends a UTF-8 text WebSocket message.

### `WsConn.send_binary`

```grace
pub fn send_binary(mut self, data: Bytes) -> bool
```

Sends a binary WebSocket message.

### `WsConn.send_ping`

```grace
pub fn send_ping(mut self, payload: Bytes) -> bool
```

Sends a WebSocket Ping control frame (payload <= 125 bytes).

### `WsConn.send_pong`

```grace
pub fn send_pong(mut self, payload: Bytes) -> bool
```

Sends a WebSocket Pong control frame (payload <= 125 bytes).

### `WsConn.recv`

```grace
pub fn recv(mut self) -> WsMessage
```

Receives the next complete WebSocket message (reassembling fragmented frames
and automatically responding to `Ping` frames with `Pong`).

### `WsConn.close_with`

```grace
pub fn close_with(mut self, code: i64, reason: str)
```

Sends a WebSocket Close frame with `code` (e.g. `1000`) and `reason`, then closes the transport.

### `WsConn.close`

```grace
pub fn close(mut self)
```

Cleanly closes the WebSocket connection with normal closure code `1000`.

