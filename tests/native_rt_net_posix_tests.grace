// POSIX filesystem fixtures for native Linux and macOS builds.
use std.net.{TcpStream}
use std.rt_net_http.*
use std.rt_fs_sys_time.{fs_temp_dir_create, fs_symlink, grace_fs_mkdir_all, grace_fs_write_text, grace_fs_remove_all, grace_fs_rename}
use std.str
use std.sys

test "Unix listener preserves existing paths and removes its own socket" {
    let tmp = fs_temp_dir_create("grace_unix_")
    assert str.len(tmp) > 0
    let cwd = sys.cwd()
    // A sandbox's temporary path can exceed the sockaddr_un name limit.
    assert sys.chdir(tmp)
    defer {
        assert sys.chdir(cwd)
        assert grace_fs_remove_all(tmp) == 1
    }
    let path = "listener.sock"
    var listener = UnixListener.bind(path)
    assert listener.is_valid()
    assert listener.try_accept() == NET_WOULD_BLOCK
    var conflict = UnixListener.bind(path)
    assert !conflict.is_valid()
    conflict.close()
    var client = TcpStream.connect_unix(path, 1000)
    assert client.is_valid()
    assert grace_net_fd_poll_readable(listener.fd, 1000) == 1
    let peer = listener.try_accept()
    assert peer >= 0
    client.close()
    grace_net_fd_close(peer)
    listener.close()
    assert grace_net_unix_connect_raw(path, 1000) == -1
}

fn check_forbidden(app: i64, path: str) {
    let r = grace_http_eval_raw(app, "GET", path, "", Bytes.new(), "127.0.0.1")
    assert grace_http_resp_get_status(r) == 403
    assert grace_http_resp_get_body_bytes(r).to_str() == "Forbidden\n"
    grace_http_resp_free(r)
}

test "static root stays pinned and symlinks cannot fall through to clean URLs" {
    let tmp = fs_temp_dir_create("grace_http_links_")
    assert str.len(tmp) > 0
    let root = tmp + "/public"
    let outside = tmp + "/secret.txt"
    assert grace_fs_mkdir_all(root + "/docs") == 1
    assert grace_fs_write_text(outside, "secret") == 1
    assert grace_fs_write_text(root + "/index.html", "home") == 1
    assert grace_fs_write_text(root + "/page.html", "fallback") == 1
    assert grace_fs_write_text(root + "/404.html", "missing") == 1
    assert fs_symlink(outside, root + "/link.txt")
    assert fs_symlink(tmp, root + "/links")
    assert fs_symlink(outside, root + "/page")
    assert fs_symlink(outside, root + "/docs/index.html")
    assert fs_symlink(root, tmp + "/linked-root")
    assert grace_http_serve_dir(0, tmp + "/linked-root") == 1

    let app = grace_http_new()
    grace_http_static_dir(app, root)
    check_forbidden(app, "/link.txt")
    check_forbidden(app, "/links/secret.txt")
    check_forbidden(app, "/page")
    check_forbidden(app, "/docs/")
    assert grace_fs_rename(root, tmp + "/moved") == 1
    assert grace_fs_mkdir_all(root) == 1
    assert grace_fs_write_text(root + "/index.html", "replacement") == 1
    let r = grace_http_eval_raw(app, "GET", "/", "", Bytes.new(), "127.0.0.1")
    assert grace_http_resp_get_status(r) == 200
    assert grace_http_resp_get_body_bytes(r).to_str() == "home"
    grace_http_resp_free(r)
    grace_http_free(app)
    assert grace_fs_remove_all(tmp) == 1
}
