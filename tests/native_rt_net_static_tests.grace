// Run with --backend native. All files are under a private temporary directory.
use std.rt_net_http.*
use std.rt_fs_sys_time.{fs_temp_dir_create, grace_fs_mkdir_all, grace_fs_write_text, grace_fs_write_bytes, grace_fs_remove_all}
use std.rt_net_os.{os_net_root, os_net_open_at, os_net_file_close}
use std.str
use std.sys

fn static_check(s: i64, path: str, status: i64, value: str) {
    let r = grace_http_eval_raw(s, "GET", path, "", Bytes.new(), "127.0.0.1")
    assert grace_http_resp_get_status(r) == status
    assert str.eq(grace_http_resp_get_body_bytes(r).to_str(), value)
    grace_http_resp_free(r)
}

test "static directory serves binary files, resolves clean URLs and confines path lookup" {
    let tmp = fs_temp_dir_create("grace_http_")
    assert str.len(tmp) > 0
    let root = str.concat(tmp, "/public")
    let outside = str.concat(tmp, "/secret.txt")
    assert grace_fs_mkdir_all(str.concat(root, "/docs")) == 1
    assert grace_fs_write_text(outside, "secret") == 1
    assert grace_fs_write_text(str.concat(root, "/index.html"), "home") == 1
    assert grace_fs_write_text(str.concat(root, "/docs/index.html"), "docs") == 1
    assert grace_fs_write_text(str.concat(root, "/about.html"), "about") == 1
    assert grace_fs_write_text(str.concat(root, "/two words.txt"), "space") == 1
    var binary = Bytes.new()
    binary.push(0)
    binary.push(97)
    binary.push(255)
    assert grace_fs_write_bytes(str.concat(root, "/app.wasm"), binary) == 1

    // A regular file cannot be configured as a directory, even on an unbound port.
    assert os_net_root(outside) == -1
    assert grace_http_serve_dir(0, outside) == 1
    let s = grace_http_new()
    grace_http_static_dir(s, root)
    static_check(s, "/", 200, "home")
    static_check(s, "/docs", 200, "docs")
    static_check(s, "/docs/", 200, "docs")
    static_check(s, "/about?test=query", 200, "about")
    static_check(s, "/two%20words.txt", 200, "space")
    static_check(s, "/spa", 200, "home")
    static_check(s, "/missing.txt", 404, "Not Found\n")
    assert grace_fs_write_text(str.concat(root, "/404.html"), "missing") == 1
    static_check(s, "/missing", 404, "missing")
    static_check(s, "/../secret.txt", 403, "Forbidden\n")
    static_check(s, "/docs/%2e%2E/%2e%2e/secret.txt", 403, "Forbidden\n")
    static_check(s, "/%2fetc/passwd", 403, "Forbidden\n")
    static_check(s, "/..%5csecret.txt", 403, "Forbidden\n")
    static_check(s, "/about.html%00.txt", 400, "Bad Request\n")
    static_check(s, "/bad%2", 400, "Bad Request\n")

    let blob = grace_http_eval_raw(s, "GET", "/app.wasm", "", Bytes.new(), "127.0.0.1")
    assert grace_http_resp_get_status(blob) == 200
    assert str.eq(grace_http_resp_get_ctype(blob), "application/wasm")
    assert grace_http_resp_get_body_bytes(blob).eq(binary)
    grace_http_resp_free(blob)
    let port = grace_http_start_bg(s, 0)
    assert port > 0
    let base = str.concat("http://localhost:", str.from_i64(port))
    let resp = grace_http_client_request("GET", str.concat(base, "/docs/"), "", "", "Connection: close")
    assert grace_http_cresp_status(resp) == 200
    assert str.eq(grace_http_cresp_body(resp), "docs")
    grace_http_cresp_free(resp)
    grace_http_free(s)

    // Exact assets remain binary-safe beside a catch-all renderer. A
    // directory or clean URL must reach the renderer instead of index.html.
    let app = grace_http_new()
    grace_http_static_dir(app, root)
    grace_http_get_text(app, "/about.html", "explicit")
    grace_http_get_text(app, "/*slug", "render")
    static_check(app, "/", 200, "render")
    static_check(app, "/docs", 200, "render")
    static_check(app, "/docs/", 200, "render")
    static_check(app, "/about", 200, "render")
    static_check(app, "/about.html", 200, "explicit")
    static_check(app, "/docs/index.html", 200, "docs")
    static_check(app, "/missing.txt", 200, "render")
    static_check(app, "/../secret.txt", 403, "Forbidden\n")
    let asset = grace_http_eval_raw(app, "GET", "/app.wasm?v=1", "", Bytes.new(), "127.0.0.1")
    assert grace_http_resp_get_status(asset) == 200
    assert grace_http_resp_get_body_bytes(asset).eq(binary)
    grace_http_resp_free(asset)
    grace_http_free(app)
    assert grace_fs_remove_all(tmp) == 1
}

test "file-to-socket transfer advances the file offset and reaches EOF" {
    let tmp = fs_temp_dir_create("grace_sendfile_")
    assert str.len(tmp) > 0
    assert grace_fs_write_text(tmp + "/data.txt", "abcdef") == 1
    let root = os_net_root(tmp)
    assert root >= 0
    let file = os_net_open_at(root, "data.txt", 0)
    assert file >= 0
    os_net_file_close(root)

    let listener = grace_net_tcp_listen_raw("127.0.0.1", 0, 0)
    assert listener >= 0
    let peer = grace_net_tcp_connect_raw("127.0.0.1", grace_net_sock_bound_port(listener), 1000)
    assert peer >= 0
    let fd = grace_net_tcp_accept_raw(listener, 0)
    assert fd >= 0
    grace_net_fd_close(listener)
    assert net_fd_sendfile(fd, file, 0) == 0
    assert net_fd_sendfile(fd, file, 2) == 2
    assert net_fd_sendfile(fd, file, 32) == 4
    assert net_fd_sendfile(fd, file, 1) == 0
    os_net_file_close(file)
    grace_net_fd_close(fd)
    var body = Bytes.new()
    while body.len() < 6 { assert grace_net_fd_read_into(peer, mut body, 6) > 0 }
    assert body.to_str() == "abcdef"
    grace_net_fd_close(peer)
    assert grace_fs_remove_all(tmp) == 1
}

test "CA bundle overrides use GRACE_CA_FILE first and fall back to SSL_CERT_FILE" {
    let tmp = fs_temp_dir_create("grace_ca_")
    assert str.len(tmp) > 0
    let had_grace = sys.has_env("GRACE_CA_FILE")
    let had_ssl = sys.has_env("SSL_CERT_FILE")
    let grace = sys.env("GRACE_CA_FILE")
    let ssl = sys.env("SSL_CERT_FILE")
    assert grace_fs_write_text(tmp + "/grace.pem", "grace bundle") == 1
    assert grace_fs_write_text(tmp + "/ssl.pem", "ssl bundle") == 1
    assert sys.set_env("SSL_CERT_FILE", tmp + "/ssl.pem")
    assert sys.set_env("GRACE_CA_FILE", tmp + "/grace.pem")
    assert grace_net_system_ca_pem() == "grace bundle"
    assert sys.set_env("GRACE_CA_FILE", tmp + "/missing.pem")
    assert grace_net_system_ca_pem() == "ssl bundle"
    if had_grace { assert sys.set_env("GRACE_CA_FILE", grace) }
    else { assert sys.unset_env("GRACE_CA_FILE") }
    if had_ssl { assert sys.set_env("SSL_CERT_FILE", ssl) }
    else { assert sys.unset_env("SSL_CERT_FILE") }
    assert grace_fs_remove_all(tmp) == 1
}
