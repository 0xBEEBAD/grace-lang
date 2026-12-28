//! Grace OS, CLI Arguments, Environment, Process & Stdio (`std.sys`).

pub fn argc() -> i64 {
    __rt.sys_argc()
}

pub fn arg(idx: i64) -> str {
    __rt.sys_arg(idx)
}

pub fn env(name: str) -> str {
    __rt.sys_env(name)
}

pub fn has_env(name: str) -> bool {
    __rt.sys_has_env(name)
}

/// Sets environment variable `name` to `value`.
pub fn set_env(name: str, value: str) -> bool {
    __rt.sys_set_env(name, value)
}

/// Removes environment variable `name`.
pub fn unset_env(name: str) -> bool {
    __rt.sys_unset_env(name)
}

pub fn pid() -> i64 {
    __rt.sys_pid()
}

pub fn arch() -> str {
    __rt.sys_arch()
}

pub fn os() -> str {
    __rt.sys_os()
}

pub fn cwd() -> str {
    __rt.sys_cwd()
}

/// Changes current working directory to `dir`.
pub fn chdir(dir: str) -> bool {
    __rt.sys_chdir(dir)
}

pub fn temp_dir() -> str {
    __rt.sys_temp_dir()
}

/// Returns the current user's home directory (`$HOME`).
pub fn home_dir() -> str {
    __rt.sys_home_dir()
}

pub fn find_in_path(bin: str) -> str {
    __rt.sys_find_in_path(bin)
}

pub fn exec_argv(argv: StrVec) -> i64 {
    __rt.sys_exec_argv(argv)
}

pub fn exec_capture(argv: StrVec) -> i64 {
    __rt.sys_exec_capture(argv)
}

pub fn exec_capture_stdin(argv: StrVec, stdin_data: str) -> i64 {
    __rt.sys_exec_capture_stdin(argv, stdin_data)
}

pub fn last_stdout() -> str {
    __rt.sys_last_stdout()
}

pub fn last_stderr() -> str {
    __rt.sys_last_stderr()
}

/// Returns the number of online CPU cores available on this host.
pub fn cpu_count() -> i64 {
    __rt.sys_cpu_count()
}

/// Executes newline-delimited argv commands in parallel (up to `max_jobs` workers, 0 = auto).
pub fn exec_parallel(cmds: StrVec, max_jobs: i64) -> i64 {
    __rt.sys_exec_parallel(cmds, max_jobs)
}

pub fn read_stdin_line() -> str {
    __rt.sys_read_stdin_line()
}

/// Reads all remaining bytes from stdin until EOF as a UTF-8 string.
pub fn read_stdin_all() -> str {
    __rt.sys_read_stdin_all()
}

pub fn stdin_eof() -> bool {
    __rt.sys_stdin_eof()
}

pub fn read_stdin_bytes(n: i64) -> str {
    __rt.sys_read_stdin_bytes(n)
}

pub fn exit(code: i64) {
    __rt.sys_exit(code)
}
