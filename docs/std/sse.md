# `sse`

```grace
use sse
```

Pure-Grace WHATWG Server-Sent Events (`std.sse`) — Streaming Client & Server.

Designed for zero-latency LLM token streaming (OpenAI, Anthropic, Gemini) and
live real-time feeds over both `http://` and pure-Grace TLS 1.3 `https://`:
- Spec-compliant incremental WHATWG `SseParser` (multi-line `data:`, `event:`,
  persistent `id:`, `retry:`, comments `: ...`, `\r\n`/`\n`/`\r`, UTF-8 BOM)
- Incremental HTTP/1.1 `Transfer-Encoding: chunked` streaming decoder (delivers
  each token as soon as its TCP/TLS packet arrives without buffering the body)
- Ergonomic `sse.connect`, `sse.post_json`, `sse.request` clients
- Zero-buffering `SseWriter` server emitter over `TcpStream` or `TlsStream`

## Types & Structs

### `SseEvent`

```grace
pub struct SseEvent {
    pub event: str,
    pub data: str,
    pub id: str,
    pub retry_ms: i64,
    pub ok: bool,
}
```

A single decoded Server-Sent Event.

### `SseParser`

```grace
pub struct SseParser {
    pub buf: Bytes,
    pub cur_event: str,
    pub cur_data: StringBuilder,
    pub has_data: bool,
    pub last_id: str,
    pub retry_ms: i64,
    pub bom_checked: bool,
}
```

Incremental WHATWG EventSource parser. Feed arbitrary byte chunks and pop events.

### `SseStream`

```grace
pub struct SseStream {
    pub is_tls: bool,
    pub tcp: TcpStream,
    pub tls: TlsStream,
    pub raw_rx: Bytes,
    pub parser: SseParser,
    pub status_code: i64,
    pub chunked: bool,
    pub chunk_rem: i64,      // -1 = expecting chunk size line, -2 = expecting trailing \r\n after chunk
    pub content_rem: i64,    // >= 0 if Content-Length bounded, -1 if unbounded
    pub ok: bool,
    pub eof: bool,
    pub err: str,
}
```

Live streaming SSE client over `http://` or pure-Grace TLS 1.3 `https://`.

### `SseWriter`

```grace
pub struct SseWriter {
    pub is_tls: bool,
    pub tcp: TcpStream,
    pub tls: TlsStream,
    pub open: bool,
}
```

Server-side Server-Sent Events writer (flushes every event immediately over TCP or TLS).

## Functions

### `request`

```grace
pub fn request(method: str, url: str, body: str, headers_raw: str, tls_cfg: TlsConfig) -> SseStream
```

Opens an SSE stream with arbitrary HTTP method, body, custom headers, and `TlsConfig`.

### `connect`

```grace
pub fn connect(url: str) -> SseStream
```

Connects to a GET SSE endpoint (`http://` or `https://`).

### `connect_with_headers`

```grace
pub fn connect_with_headers(url: str, headers_raw: str) -> SseStream
```

Connects to a GET SSE endpoint with custom request headers.

### `post_json`

```grace
pub fn post_json(url: str, json_body: str, headers_raw: str) -> SseStream
```

Sends a POST JSON request and returns an incremental SSE token stream (ideal for OpenAI/Anthropic APIs).

## Methods

### `SseEvent.is_valid`

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if this is a real event (not stream EOF / error).

### `SseEvent.is_done`

```grace
pub fn is_done(self) -> bool
```

Convenience helper for OpenAI/Anthropic-style LLM streams (`data: [DONE]`).

### `SseParser.new`

```grace
pub fn new() -> SseParser
```

### `SseParser.feed`

```grace
pub fn feed(mut self, chunk: Bytes)
```

### `SseParser.feed_slice`

```grace
pub fn feed_slice(mut self, chunk: Bytes, off: i64, len: i64)
```

### `SseParser.feed_str`

```grace
pub fn feed_str(mut self, s: str)
```

### `SseParser.next_event`

```grace
pub fn next_event(mut self) -> SseEvent
```

Parses and returns the next complete `SseEvent`, or an invalid (`!ev.ok`)
event when more bytes must be fed.

### `SseStream.is_valid`

```grace
pub fn is_valid(self) -> bool
```

### `SseStream.status`

```grace
pub fn status(self) -> i64
```

### `SseStream.last_event_id`

```grace
pub fn last_event_id(self) -> str
```

### `SseStream.last_error`

```grace
pub fn last_error(self) -> str
```

### `SseStream.next`

```grace
pub fn next(mut self) -> SseEvent
```

Blocks until the next Server-Sent Event arrives (or returns `!ev.ok` on stream EOF).

### `SseStream.close`

```grace
pub fn close(mut self)
```

### `SseWriter.from_raw_fd`

```grace
pub fn from_raw_fd(fd: i64) -> SseWriter
```

Creates an `SseWriter` on a raw TCP fd and immediately emits the SSE HTTP response headers.

### `SseWriter.from_tcp`

```grace
pub fn from_tcp(sock: TcpStream) -> SseWriter
```

Creates an `SseWriter` on a `TcpStream` (emitting headers immediately).

### `SseWriter.from_tls`

```grace
pub fn from_tls(stream: TlsStream) -> SseWriter
```

Creates an `SseWriter` on an encrypted `TlsStream` (emitting headers immediately).

### `SseWriter.is_open`

```grace
pub fn is_open(self) -> bool
```

### `SseWriter.send`

```grace
pub fn send(mut self, data: str) -> bool
```

Emits a default `message` event with `data`.

### `SseWriter.send_event`

```grace
pub fn send_event(mut self, event: str, data: str) -> bool
```

Emits a named event (`event: <name>\ndata: <data>\n\n`).

### `SseWriter.send_full`

```grace
pub fn send_full(mut self, event: str, id: str, data: str) -> bool
```

Emits a full SSE frame with event name, event id, and data payload.

### `SseWriter.send_retry`

```grace
pub fn send_retry(mut self, ms: i64) -> bool
```

Sends a reconnect interval hint (`retry: <ms>\n\n`).

### `SseWriter.comment`

```grace
pub fn comment(mut self, text: str) -> bool
```

Sends an SSE keep-alive comment (`: <text>\n\n`).

### `SseWriter.close`

```grace
pub fn close(mut self)
```

Closes the SSE stream cleanly.

