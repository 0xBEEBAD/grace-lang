use std.rt_arch.{ARCH_ARM64}
// Cross-build with --backend native --target macos-arm64, or use grace test
// on Apple Silicon. The first check re-execs this binary to exercise stdin.
use std.fs
use std.io
use std.str
use std.sys
use std.time
use std.rt_fs_sys_time.{Command, fs_temp_dir_create, fs_symlink, fs_read_link}

fn check_startup() {
    // Stream both outputs while the parent is still writing. Reopening the
    // inherited descriptors through the filesystem can fail in a sandbox.
    if sys.arg(1) == "--darwin-echo" {
        while true {
            let chunk = sys.read_stdin_bytes(4096)
            if str.is_empty(chunk) { break }
            io.print(chunk)
            io.eprint(chunk)
        }
        sys.exit(0)
    }
    if sys.arg(1) == "--darwin-early-exit" { sys.exit(6) }
    if sys.arg(1) == "--darwin-stdin" {
        assert sys.argc() == 3 && sys.arg(2) == "苹果 silicon"
        assert !sys.stdin_eof()
        assert sys.read_stdin_line() == str.repeat("a", 4095)
        assert sys.read_stdin_bytes(4) == "tail"
        assert sys.read_stdin_all() == "剩下\n"
        assert sys.stdin_eof()
        print("ok")
        sys.exit(0)
    }
    assert sys.os() == "macos" && sys.arch() == (if ARCH_ARM64 == 1 { "aarch64" } else { "x86_64" })
    assert sys.pid() > 0 && sys.cpu_count() > 0
    assert sys.arg(-1) == "" && sys.arg(sys.argc()) == ""
    var argv = StrVec.new()
    argv.push(sys.arg(0))
    argv.push("--darwin-stdin")
    argv.push("苹果 silicon")
    assert sys.exec_capture_stdin(argv, str.repeat("a", 4095) + "\r\ntail剩下\n") == 0
    assert sys.last_stdout() == "ok" && sys.last_stderr() == ""
}

fn check_tree() with fs.Read + fs.Write {
    let dir = fs_temp_dir_create("grace-darwin-")
    assert str.len(dir) > 0
    let sub = fs.path_join(dir, "目录 with spaces")
    let file = fs.path_join(sub, "数据.txt")
    let alias = fs.path_join(dir, "alias")
    assert fs.mkdir_all(sub) && fs.mkdir_all(sub + "/")
    assert fs.write_text(file, "one\r\n")
    assert fs.append_text(file, "two\n")
    assert fs.file_size(file) == 9 && fs.mtime_sec(file) > 0
    assert fs.is_file(file) && !fs.is_dir(file) && fs.is_dir(sub)
    assert !fs.mkdir_all(file)
    let lines = fs.read_lines(file)
    assert lines.len() == 2 && lines.get(0) == "one" && lines.get(1) == "two"
    assert fs.path_parent(file) == sub
    assert fs.path_stem(file) == "数据" && fs.path_ext(file) == "txt"
    assert fs.glob_match("**/数据.[a-z]xt", file)
    assert fs.hard_link(file, alias) && !fs.copy_file(file, alias)
    assert fs.read_text(file) == "one\r\ntwo\n"
    assert fs.remove(alias) && fs_symlink("目录 with spaces", alias)
    assert fs_read_link(alias) == "目录 with spaces"
    assert fs.abs_path(alias) == fs.abs_path(sub)
    assert fs.abs_path(alias + "/new/../future") == fs.path_join(fs.abs_path(sub), "future")
    let entries = fs.list_dir(dir)
    assert entries.len() == 2 && entries.get(0) == "alias"
    let files = fs.walk_dir(dir)
    assert files.len() == 1 && files.get(0) == file
    assert fs.remove_all(alias + "/") && fs.exists(file)
    assert fs.remove_all(dir) && !fs.exists(file)
    assert fs.file_size(file) == -1 && fs.read_text(file) == ""
}

fn check_binary() with fs.Read + fs.Write {
    let dir = fs_temp_dir_create("grace-darwin-copy-")
    assert str.len(dir) > 0
    let path = fs.path_join(dir, "数据库.db")
    let tmp = path + ".tmp"
    var raw = Bytes.zeroed(8192)
    raw[0] = 83
    raw[4096] = 255
    raw[8191] = 1
    assert fs.write_bytes(tmp, raw)
    assert fs.write_text(path, "previous")
    assert fs.rename(tmp, path) && !fs.exists(tmp)
    assert fs.file_size(path) == 8192
    assert fs.copy_file(path, tmp)
    let data = fs.read_bytes(tmp)
    assert data.len() == 8192 && data[0] == 83 && data[1] == 0
    assert data[4096] == 255 && data[8191] == 1
    assert fs.write_bytes(tmp, Bytes.new()) && fs.file_size(tmp) == 0
    assert fs.copy_file(tmp, path) && fs.file_size(path) == 0
    assert fs.remove_all(dir)
}

fn check_environment() with fs.Read + fs.Write {
    let key = "GRACE_DARWIN_FS_TEST_" + str.from_i64(sys.pid())
    assert !sys.set_env("bad=name", "no") && !sys.unset_env("")
    assert sys.set_env(key, "") && sys.has_env(key)
    assert sys.set_env(key, "继承") && sys.env(key) == "继承"
    let dir = fs_temp_dir_create("grace-darwin-exec-")
    assert str.len(dir) > 0
    let script = fs.path_join(dir, "run test")
    assert fs.write_text(script, "#!/bin/sh\nprintf '%s' \"\$" + key + "\"\nprintf err >&2\nexit 7\n")
    assert fs.chmod_exec(script)
    assert sys.find_in_path(script) == script
    assert str.len(sys.find_in_path("sh")) > 0
    var argv = StrVec.new()
    argv.push(script)
    assert sys.exec_capture(argv) == 7
    assert sys.last_stdout() == "继承" && sys.last_stderr() == "err"
    var cmd = Command.new("./run test")
    cmd.cwd(dir)
    cmd.env(key, "override")
    let output = cmd.output()
    assert output.status == 7 && output.stdout == "override" && output.stderr == "err"
    assert sys.env(key) == "继承"
    assert sys.unset_env(key) && !sys.has_env(key)
    assert sys.exec_capture(argv) == 7 && sys.last_stdout() == ""
    let cwd = sys.cwd()
    assert sys.chdir(dir) && sys.cwd() == fs.abs_path(dir)
    assert sys.chdir(cwd) && fs.remove_all(dir)
    assert sys.exec_capture(argv) == 127 && sys.last_stderr() == ""
    var status = StrVec.new()
    status.push("/bin/sh")
    status.push("-c")
    status.push("exit 12")
    assert sys.exec_argv(status) == 12
}

fn check_capture() {
    var argv = StrVec.new()
    argv.push(sys.arg(0))
    argv.push("--darwin-echo")
    let input = str.repeat("pipe-data\n", 32768)
    assert sys.exec_capture_stdin(argv, input) == 0
    assert sys.last_stdout() == input && sys.last_stderr() == input
    assert sys.exec_capture_stdin(argv, "") == 0
    assert sys.last_stdout() == "" && sys.last_stderr() == ""
    argv.set(1, "--darwin-early-exit")
    assert sys.exec_capture_stdin(argv, input) == 6
}

fn check_parallel() {
    let command = Command.new("/bin/cat")
    var child = command.spawn()
    assert child.is_valid() && child.try_wait() == -1
    var jobs = StrVec.new()
    jobs.push("/bin/sh\n-c\nprintf discarded >&2")
    jobs.push("/bin/sh\n-c\ni=0; while [ \"\$i\" -lt 2048 ]; do printf '%064d' 0 >&2; i=\$((i+1)); done; exit 13")
    jobs.push("/bin/sh\n-c\nexit 0")
    assert sys.exec_parallel(jobs, 2) == 13
    assert sys.last_stdout() == ""
    assert sys.last_stderr() == str.repeat("0", 131072)
    assert child.write_stdin_str("hello") == 5
    child.close_stdin()
    var data = Bytes.new()
    assert child.read_stdout(mut data, 64) == 5 && data.to_str() == "hello"
    child.close()
    assert child.wait() == 0 && child.try_wait() == 0
}

fn check_clocks() {
    let before = time.now_ns()
    time.sleep_ms(2)
    assert before > 0 && time.now_ns() - before >= 2000000
    let sec = time.unix_sec()
    assert sec > 0 && time.unix_ms() >= sec * 1000
    assert time.format_iso8601(-1) == "1969-12-31T23:59:59Z"
    assert time.format_http_date(0) == "Thu, 01 Jan 1970 00:00:00 GMT"
}

fn main() -> i64 with fs.Read + fs.Write {
    check_startup()
    check_tree()
    check_binary()
    check_environment()
    check_capture()
    check_parallel()
    check_clocks()
    println("Darwin filesystem, process and clock checks passed")
    0
}

test "Darwin startup preserves argv and stdin between read modes" { check_startup() }
test "Darwin UTF-8 paths, metadata, globbing and symlink-safe removal" { check_tree() }
test "Darwin binary writes, truncation and atomic replacement" { check_binary() }
test "Darwin environment, executable lookup and spawn actions" { check_environment() }
test "Darwin capture drains stdout and stderr while feeding stdin" { check_capture() }
test "Darwin parallel jobs drain only failed diagnostics and preserve child handles" { check_parallel() }
test "Darwin monotonic and realtime clocks with UTC formatting" { check_clocks() }
