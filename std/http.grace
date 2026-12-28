//! Grace Zero-Dependency POSIX HTTP/1.1 Server & Client (`std.http`).
//!
//! - Dynamic routing (`HttpServer.new()`, `.get/post/put/patch/delete/any(pattern, handler)`)
//! - Named path params (`:id`), wildcard tails (`*path`), query strings, headers, cookies, JSON bodies
//! - Fluent `Response` builder (`.html`, `.json`, `.text`, `.redirect`, `.empty`, `.header`, `.cookie`, `.status`)
//! - HTTP/1.1 Keep-Alive, CORS middleware, request logging, concurrent pthread workers
//! - Zero-dependency POSIX HTTP/1.1 client (`http_get`, `http_post`, `http_post_json`, `http_request`)

/// Serves static directory `root_dir` on `127.0.0.1:port`.
pub fn http_serve_dir(port: i64, root_dir: str) -> i64 with net.Listen + fs.Read {
    http.serve_dir(port, root_dir)
}

/// Performs an HTTP/1.1 GET request to `url` (`http://host[:port]/path`).
pub fn http_get(url: str) -> HttpResp {
    http.request("GET", url, "", "", "")
}

/// Performs an HTTP/1.1 POST request with `body` and `content_type`.
pub fn http_post(url: str, body: str, content_type: str) -> HttpResp {
    http.request("POST", url, body, content_type, "")
}

/// Performs an HTTP/1.1 POST request with `application/json` content type.
pub fn http_post_json(url: str, body: str) -> HttpResp {
    http.request("POST", url, body, "application/json", "")
}

/// Performs an HTTP/1.1 request with custom `method`, `body`, `content_type`, and optional extra `headers`.
pub fn http_request(method: str, url: str, body: str, content_type: str, headers: str) -> HttpResp {
    http.request(method, url, body, content_type, headers)
}

/// Percent-encodes `s` per RFC 3986.
pub fn url_encode(s: str) -> str {
    http.url_encode(s)
}

/// Decodes percent-encoded URL/query string `s` (including `+` as space).
pub fn url_decode(s: str) -> str {
    http.url_decode(s)
}
