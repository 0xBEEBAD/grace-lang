//! Grace Zero-Dependency HTTP/1.1 Server & Client (`std.http`).
//!
//! - Dynamic routing (`HttpServer.new()`, `.get/post/put/patch/delete/any(pattern, handler)`)
//! - Named path params (`:id`), wildcard tails (`*path`), query strings, headers, cookies, JSON bodies
//! - Fluent `Response` builder (`.html`, `.json`, `.text`, `.redirect`, `.empty`, `.header`, `.cookie`, `.status`)
//! - HTTP/1.1 Keep-Alive, CORS middleware, request logging, concurrent worker threads (POSIX & Winsock2)
//! - Zero-dependency HTTP/1.1 client (`http.get`, `http.post`, `http.post_json`, `http.request`)

use std.json.{JsonDoc}

/// Multi-route concurrent HTTP/1.1 server with static file serving, CORS, and capturing closure handlers.
pub struct HttpServer

impl HttpServer {
    /// Creates a new `HttpServer` instance.
    pub fn new() -> HttpServer
    /// Registers a dynamic route for HTTP `method` (`"*"` matches any) and `pattern` (`:param`, `*wild`).
    pub fn route(mut self, method: str, pattern: str, handler: fn(Request) -> Response)
    /// Registers a `GET` route handler.
    pub fn get(mut self, pattern: str, handler: fn(Request) -> Response)
    /// Registers a `POST` route handler.
    pub fn post(mut self, pattern: str, handler: fn(Request) -> Response)
    /// Registers a `PUT` route handler.
    pub fn put(mut self, pattern: str, handler: fn(Request) -> Response)
    /// Registers a `PATCH` route handler.
    pub fn patch(mut self, pattern: str, handler: fn(Request) -> Response)
    /// Registers a `DELETE` route handler.
    pub fn delete(mut self, pattern: str, handler: fn(Request) -> Response)
    /// Registers a route handler matching any HTTP method.
    pub fn any(mut self, pattern: str, handler: fn(Request) -> Response)
    /// Registers a static inline HTML `GET` route.
    pub fn get_html(mut self, path: str, body: str)
    /// Registers a static inline JSON `GET` route.
    pub fn get_json(mut self, path: str, body: str)
    /// Registers a static inline plain-text `GET` route.
    pub fn get_text(mut self, path: str, body: str)
    /// Configures a fallback directory for serving static assets (with `index.html` & `404.html`).
    pub fn static_dir(mut self, dir: str)
    /// Enables CORS headers allowing `allow_origin` (e.g. `"*"`).
    pub fn cors(mut self, allow_origin: str)
    /// Enables or disables per-request stderr access logging.
    pub fn logger(mut self, enabled: bool)
    /// Binds to `host:port` and blocks serving requests until stopped.
    pub fn listen_host(mut self, host: str, port: i64) -> i64 with net.Listen
    /// Binds to `127.0.0.1:port` and blocks serving requests until stopped.
    pub fn listen(mut self, port: i64) -> i64 with net.Listen
    /// Starts the server on a background thread (pass `port = 0` for an ephemeral OS port) and returns the bound port.
    pub fn start_bg(mut self, port: i64) -> i64 with net.Listen
    /// Returns the TCP port currently bound by this server.
    pub fn bound_port(self) -> i64
    /// Gracefully stops the listener and waits for active connections to drain.
    pub fn stop(mut self)
}

/// Incoming HTTP/1.1 request passed to route handlers.
pub struct Request

impl Request {
    /// Returns HTTP method (`"GET"`, `"POST"`, …).
    pub fn method(self) -> str
    /// Returns URL-decoded request path.
    pub fn path(self) -> str
    /// Returns raw query string (without leading `?`).
    pub fn raw_query(self) -> str
    /// Returns request body as UTF-8 string.
    pub fn body(self) -> str
    /// Returns client remote IP address.
    pub fn remote_addr(self) -> str
    /// Returns named route parameter `:name` or wildcard `*name`.
    pub fn param(self, name: str) -> str
    /// Returns query parameter `name`, or `""` if absent.
    pub fn query(self, name: str) -> str
    /// Returns query parameter `name`, or `default_val` if absent.
    pub fn query_or(self, name: str, default_val: str) -> str
    /// Parses query parameter `name` as `i64`, falling back to `default_val`.
    pub fn query_i64(self, name: str, default_val: i64) -> i64
    /// Returns request header `name` (case-insensitive), or `""`.
    pub fn header(self, name: str) -> str
    /// Returns cookie value `name` from the `Cookie` header, or `""`.
    pub fn cookie(self, name: str) -> str
    /// Parses the request body into a `JsonDoc`.
    pub fn json(self) -> JsonDoc
}

/// Fluent HTTP/1.1 response builder returned from route handlers.
pub struct Response

impl Response {
    /// Creates a response with HTTP `status`, `content_type`, and `body`.
    pub fn new(status: i64, content_type: str, body: str) -> Response
    /// Creates an HTML response (`Response.html(body)` defaults to 200, or `Response.html(status, body)`).
    pub fn html(status: i64, body: str) -> Response
    /// Creates a JSON response (`Response.json(body)` defaults to 200, or `Response.json(status, body)`).
    pub fn json(status: i64, body: str) -> Response
    /// Creates a plain-text response (`Response.text(body)` defaults to 200, or `Response.text(status, body)`).
    pub fn text(status: i64, body: str) -> Response
    /// Creates an empty response (`Response.empty()` defaults to 204, or `Response.empty(status)`).
    pub fn empty(status: i64) -> Response
    /// Creates an HTTP redirect (`Response.redirect(location)` defaults to 302, or `Response.redirect(location, status)`).
    pub fn redirect(location: str, status: i64) -> Response
    /// Overrides the HTTP status code and returns `self` for chaining.
    pub fn status(mut self, code: i64) -> Response
    /// Adds response header `name: value` and returns `self` for chaining.
    pub fn header(mut self, name: str, value: str) -> Response
    /// Adds a `Set-Cookie: name=value` header and returns `self` for chaining.
    pub fn cookie(mut self, name: str, value: str) -> Response
}

/// Response returned by the HTTP/1.1 client (`http.get`, `http.post`, `http.request`).
pub struct HttpResp

impl HttpResp {
    /// Returns HTTP status code (e.g. `200`, `404`), or `0` on connection error.
    pub fn status(self) -> i64
    /// Returns `true` if `200 <= status() < 300`.
    pub fn ok(self) -> bool
    /// Returns decoded response body (handles `Transfer-Encoding: chunked` automatically).
    pub fn body(self) -> str
    /// Returns response header `name` (case-insensitive), or `""`.
    pub fn header(self, name: str) -> str
    /// Parses the response body into a `JsonDoc`.
    pub fn json(self) -> JsonDoc
}

/// Serves static directory `root_dir` on `127.0.0.1:port`.
pub fn serve_dir(port: i64, root_dir: str) -> i64 with net.Listen + fs.Read {
    __rt.http_serve_dir(port, root_dir)
}

/// Performs an HTTP/1.1 GET request to `url` (`http://host[:port]/path`).
pub fn get(url: str) -> HttpResp {
    __rt.http_request("GET", url, "", "", "")
}

/// Performs an HTTP/1.1 POST request with `body` and `content_type`.
pub fn post(url: str, body: str, content_type: str) -> HttpResp {
    __rt.http_request("POST", url, body, content_type, "")
}

/// Performs an HTTP/1.1 POST request with `application/json` content type.
pub fn post_json(url: str, body: str) -> HttpResp {
    __rt.http_request("POST", url, body, "application/json", "")
}

/// Performs an HTTP/1.1 request with custom `method`, `body`, `content_type`, and optional extra `headers`.
pub fn request(method: str, url: str, body: str, content_type: str, headers: str) -> HttpResp {
    __rt.http_request(method, url, body, content_type, headers)
}

/// Percent-encodes `s` per RFC 3986.
pub fn url_encode(s: str) -> str {
    __rt.http_url_encode(s)
}

/// Decodes percent-encoded URL/query string `s` (including `+` as space).
pub fn url_decode(s: str) -> str {
    __rt.http_url_decode(s)
}
