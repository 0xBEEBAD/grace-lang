//! Grace OS, CLI Arguments, Environment, Process & Stdio (`std.sys`).

pub fn sys_argc() -> i64 {
    sys.argc()
}

pub fn sys_arg(idx: i64) -> str {
    sys.arg(idx)
}

pub fn sys_env(name: str) -> str {
    sys.env(name)
}

pub fn sys_has_env(name: str) -> bool {
    sys.has_env(name)
}

pub fn sys_pid() -> i64 {
    sys.pid()
}

pub fn sys_arch() -> str {
    sys.arch()
}

pub fn sys_os() -> str {
    sys.os()
}

pub fn sys_cwd() -> str {
    sys.cwd()
}

pub fn sys_temp_dir() -> str {
    sys.temp_dir()
}

pub fn sys_find_in_path(bin: str) -> str {
    sys.find_in_path(bin)
}

pub fn sys_exec_argv(argv: StrVec) -> i64 {
    sys.exec_argv(argv)
}

pub fn sys_exec_capture(argv: StrVec) -> i64 {
    sys.exec_capture(argv)
}

pub fn sys_exec_capture_stdin(argv: StrVec, stdin_data: str) -> i64 {
    sys.exec_capture_stdin(argv, stdin_data)
}

pub fn sys_last_stdout() -> str {
    sys.last_stdout()
}

pub fn sys_last_stderr() -> str {
    sys.last_stderr()
}

pub fn sys_read_stdin_line() -> str {
    sys.read_stdin_line()
}

pub fn sys_stdin_eof() -> bool {
    sys.stdin_eof()
}

pub fn sys_read_stdin_bytes(n: i64) -> str {
    sys.read_stdin_bytes(n)
}

pub fn sys_exit(code: i64) {
    sys.exit(code)
}

/// Sets environment variable `name` to `value`.
pub fn sys_set_env(name: str, value: str) -> bool {
    sys.set_env(name, value)
}

/// Removes environment variable `name`.
pub fn sys_unset_env(name: str) -> bool {
    sys.unset_env(name)
}

/// Changes current working directory to `dir`.
pub fn sys_chdir(dir: str) -> bool {
    sys.chdir(dir)
}

/// Reads all remaining bytes from stdin until EOF as a UTF-8 string.
pub fn sys_read_stdin_all() -> str {
    sys.read_stdin_all()
}

/// Returns the current user's home directory (`$HOME`).
pub fn sys_home_dir() -> str {
    sys.home_dir()
}
