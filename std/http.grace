// std.http — Native zero-dependency HTTP/1.1 static & multi-route server
//
// Capability-checked via `net.Listen` and `fs.Read`.
// Serves static sites, WebAssembly islands (application/wasm), JSON APIs, and SSR HTML natively.

pub fn http_serve_dir(port: i64, root_dir: str) -> i64 with net.Listen + fs.Read {
    http.serve_dir(port, root_dir)
}
