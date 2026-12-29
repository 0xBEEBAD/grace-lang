# `sys`

```grace
use sys
```

Grace OS, CLI Arguments, Environment, Process & Stdio (`std.sys`).

Cross-platform process execution (POSIX & Win32), parallel worker pool (`exec_parallel`),
CLI argument access, environment variables, working directory, and raw stdin streaming.

## Functions

### `argc`

```grace
pub fn argc() -> i64
```

Returns total command-line argument count (including program name at index 0).

### `arg`

```grace
pub fn arg(idx: i64) -> str
```

Returns command-line argument at 0-based `idx`, or `""` if out of range.

### `env`

```grace
pub fn env(name: str) -> str
```

Returns value of environment variable `name`, or `""` if unset.

### `has_env`

```grace
pub fn has_env(name: str) -> bool
```

Returns `true` if environment variable `name` is set.

### `set_env`

```grace
pub fn set_env(name: str, value: str) -> bool
```

Sets environment variable `name` to `value`.

### `unset_env`

```grace
pub fn unset_env(name: str) -> bool
```

Removes environment variable `name`.

### `pid`

```grace
pub fn pid() -> i64
```

Returns the current operating system process ID.

### `arch`

```grace
pub fn arch() -> str
```

Returns the host CPU architecture (`"x86_64"` or `"aarch64"`).

### `os`

```grace
pub fn os() -> str
```

Returns the host operating system (`"linux"`, `"macos"`, or `"windows"`).

### `cwd`

```grace
pub fn cwd() -> str
```

Returns the current working directory path.

### `chdir`

```grace
pub fn chdir(dir: str) -> bool
```

Changes current working directory to `dir`.

### `temp_dir`

```grace
pub fn temp_dir() -> str
```

Returns the OS temporary directory (`$TMPDIR`, `$TEMP`, or `/tmp`).

### `home_dir`

```grace
pub fn home_dir() -> str
```

Returns the current user's home directory (`$HOME` or `%USERPROFILE%`).

### `find_in_path`

```grace
pub fn find_in_path(bin: str) -> str
```

Searches `PATH` for executable `bin` and returns its resolved path, or `""` if not found.

### `exec_argv`

```grace
pub fn exec_argv(argv: StrVec) -> i64
```

Executes child process `argv` inheriting stdio and returns its exit code.

### `exec_capture`

```grace
pub fn exec_capture(argv: StrVec) -> i64
```

Executes `argv`, captures stdout/stderr (`last_stdout()` / `last_stderr()`), and returns exit code.

### `exec_capture_stdin`

```grace
pub fn exec_capture_stdin(argv: StrVec, stdin_data: str) -> i64
```

Executes `argv` feeding `stdin_data` to its stdin, capturing stdout/stderr without pipe deadlock.

### `last_stdout`

```grace
pub fn last_stdout() -> str
```

Returns captured stdout from the most recent `exec_capture` / `exec_capture_stdin` call.

### `last_stderr`

```grace
pub fn last_stderr() -> str
```

Returns captured stderr from the most recent `exec_capture` / `exec_parallel` call.

### `cpu_count`

```grace
pub fn cpu_count() -> i64
```

Returns the number of online CPU cores available on this host.

### `exec_parallel`

```grace
pub fn exec_parallel(cmds: StrVec, max_jobs: i64) -> i64
```

Executes newline-delimited argv commands in parallel (up to `max_jobs` workers, 0 = auto).

### `read_stdin_line`

```grace
pub fn read_stdin_line() -> str
```

Reads a single line from stdin (stripping `\r` and `\n`).

### `read_stdin_all`

```grace
pub fn read_stdin_all() -> str
```

Reads all remaining bytes from stdin until EOF as a UTF-8 string.

### `stdin_eof`

```grace
pub fn stdin_eof() -> bool
```

Returns `true` if stdin has reached end-of-file.

### `read_stdin_bytes`

```grace
pub fn read_stdin_bytes(n: i64) -> str
```

Reads up to `n` raw bytes from stdin as a string.

### `exit`

```grace
pub fn exit(code: i64)
```

Terminates the process immediately with exit status `code`.

