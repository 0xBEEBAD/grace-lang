# `std.sys`

```grace
use std.sys
```

Grace OS, CLI Arguments, Environment, Process & Stdio (`std.sys`).

Cross-platform process execution (POSIX & Win32), parallel worker pool (`exec_parallel`),
CLI argument access, environment variables, working directory, and raw stdin streaming.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/sys.grace)

## Constants

### `SIGINT` · [L7](https://github.com/egoist/grace/blob/master/std/sys.grace#L7)

```grace
pub const SIGINT: i64 = 2
```

POSIX signal: interrupt.

### `SIGKILL` · [L9](https://github.com/egoist/grace/blob/master/std/sys.grace#L9)

```grace
pub const SIGKILL: i64 = 9
```

POSIX signal: kill (cannot be caught or ignored).

### `SIGTERM` · [L11](https://github.com/egoist/grace/blob/master/std/sys.grace#L11)

```grace
pub const SIGTERM: i64 = 15
```

POSIX signal: termination request.

## Functions

### `argc` · [L14](https://github.com/egoist/grace/blob/master/std/sys.grace#L14)

```grace
pub fn argc() -> i64
```

Returns total command-line argument count (including program name at index 0).

### `arg` · [L19](https://github.com/egoist/grace/blob/master/std/sys.grace#L19)

```grace
pub fn arg(idx: i64) -> str
```

Returns command-line argument at 0-based `idx`, or `""` if out of range.

### `env` · [L24](https://github.com/egoist/grace/blob/master/std/sys.grace#L24)

```grace
pub fn env(name: str) -> str
```

Returns value of environment variable `name`, or `""` if unset.

### `has_env` · [L29](https://github.com/egoist/grace/blob/master/std/sys.grace#L29)

```grace
pub fn has_env(name: str) -> bool
```

Returns `true` if environment variable `name` is set.

### `set_env` · [L34](https://github.com/egoist/grace/blob/master/std/sys.grace#L34)

```grace
pub fn set_env(name: str, value: str) -> bool
```

Sets environment variable `name` to `value`.

### `unset_env` · [L39](https://github.com/egoist/grace/blob/master/std/sys.grace#L39)

```grace
pub fn unset_env(name: str) -> bool
```

Removes environment variable `name`.

### `pid` · [L44](https://github.com/egoist/grace/blob/master/std/sys.grace#L44)

```grace
pub fn pid() -> i64
```

Returns the current operating system process ID.

### `kill` · [L50](https://github.com/egoist/grace/blob/master/std/sys.grace#L50)

```grace
pub fn kill(pid: i64, sig: i64) -> bool
```

Sends POSIX signal `sig` (e.g. `sys.SIGTERM`) to process `pid`.
Returns `false` on unsupported platforms (Windows/Web) or invalid `pid`.

### `arch` · [L55](https://github.com/egoist/grace/blob/master/std/sys.grace#L55)

```grace
pub fn arch() -> str
```

Returns the host CPU architecture (`"x86_64"` or `"aarch64"`).

### `os` · [L60](https://github.com/egoist/grace/blob/master/std/sys.grace#L60)

```grace
pub fn os() -> str
```

Returns the host operating system (`"linux"`, `"macos"`, `"ios"`, `"android"`, `"windows"`, or `"web"`).

### `cwd` · [L65](https://github.com/egoist/grace/blob/master/std/sys.grace#L65)

```grace
pub fn cwd() -> str
```

Returns the current working directory path.

### `chdir` · [L70](https://github.com/egoist/grace/blob/master/std/sys.grace#L70)

```grace
pub fn chdir(dir: str) -> bool
```

Changes current working directory to `dir`.

### `temp_dir` · [L75](https://github.com/egoist/grace/blob/master/std/sys.grace#L75)

```grace
pub fn temp_dir() -> str
```

Returns the OS temporary directory (`$TMPDIR`, `$TEMP`, or `/tmp`).

### `home_dir` · [L80](https://github.com/egoist/grace/blob/master/std/sys.grace#L80)

```grace
pub fn home_dir() -> str
```

Returns the current user's home directory (`$HOME` or `%USERPROFILE%`).

### `find_in_path` · [L85](https://github.com/egoist/grace/blob/master/std/sys.grace#L85)

```grace
pub fn find_in_path(bin: str) -> str
```

Searches `PATH` for executable `bin` and returns its resolved path, or `""` if not found.

### `exec_argv` · [L90](https://github.com/egoist/grace/blob/master/std/sys.grace#L90)

```grace
pub fn exec_argv(argv: StrVec) -> i64
```

Executes child process `argv` inheriting stdio and returns its exit code.

### `exec_capture` · [L95](https://github.com/egoist/grace/blob/master/std/sys.grace#L95)

```grace
pub fn exec_capture(argv: StrVec) -> i64
```

Executes `argv`, captures stdout/stderr (`last_stdout()` / `last_stderr()`), and returns exit code.

### `exec_capture_stdin` · [L100](https://github.com/egoist/grace/blob/master/std/sys.grace#L100)

```grace
pub fn exec_capture_stdin(argv: StrVec, stdin_data: str) -> i64
```

Executes `argv` feeding `stdin_data` to its stdin, capturing stdout/stderr without pipe deadlock.

### `last_stdout` · [L105](https://github.com/egoist/grace/blob/master/std/sys.grace#L105)

```grace
pub fn last_stdout() -> str
```

Returns captured stdout from the most recent `exec_capture` / `exec_capture_stdin` call.

### `last_stderr` · [L110](https://github.com/egoist/grace/blob/master/std/sys.grace#L110)

```grace
pub fn last_stderr() -> str
```

Returns captured stderr from the most recent `exec_capture` / `exec_parallel` call.

### `cpu_count` · [L115](https://github.com/egoist/grace/blob/master/std/sys.grace#L115)

```grace
pub fn cpu_count() -> i64
```

Returns the number of online CPU cores available on this host.

### `exec_parallel` · [L120](https://github.com/egoist/grace/blob/master/std/sys.grace#L120)

```grace
pub fn exec_parallel(cmds: StrVec, max_jobs: i64) -> i64
```

Executes newline-delimited argv commands in parallel (up to `max_jobs` workers, 0 = auto).

### `read_stdin_line` · [L125](https://github.com/egoist/grace/blob/master/std/sys.grace#L125)

```grace
pub fn read_stdin_line() -> str
```

Reads a single line from stdin (stripping `\r` and `\n`).

### `read_stdin_all` · [L130](https://github.com/egoist/grace/blob/master/std/sys.grace#L130)

```grace
pub fn read_stdin_all() -> str
```

Reads all remaining bytes from stdin until EOF as a UTF-8 string.

### `stdin_eof` · [L135](https://github.com/egoist/grace/blob/master/std/sys.grace#L135)

```grace
pub fn stdin_eof() -> bool
```

Returns `true` if stdin has reached end-of-file.

### `read_stdin_bytes` · [L140](https://github.com/egoist/grace/blob/master/std/sys.grace#L140)

```grace
pub fn read_stdin_bytes(n: i64) -> str
```

Reads up to `n` raw bytes from stdin as a string.

### `exit` · [L145](https://github.com/egoist/grace/blob/master/std/sys.grace#L145)

```grace
pub fn exit(code: i64)
```

Terminates the process immediately with exit status `code`.

