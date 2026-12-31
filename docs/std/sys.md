# `std.sys`

```grace
use std.sys
```

Grace OS, CLI Arguments, Environment, Process & Stdio (`std.sys`).

Cross-platform process execution (POSIX & Win32), parallel worker pool (`exec_parallel`),
CLI argument access, environment variables, working directory, and raw stdin streaming.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/sys.grace)

## Functions

### `argc` · [L7](https://github.com/egoist/grace/blob/master/std/sys.grace#L7)

```grace
pub fn argc() -> i64
```

Returns total command-line argument count (including program name at index 0).

### `arg` · [L12](https://github.com/egoist/grace/blob/master/std/sys.grace#L12)

```grace
pub fn arg(idx: i64) -> str
```

Returns command-line argument at 0-based `idx`, or `""` if out of range.

### `env` · [L17](https://github.com/egoist/grace/blob/master/std/sys.grace#L17)

```grace
pub fn env(name: str) -> str
```

Returns value of environment variable `name`, or `""` if unset.

### `has_env` · [L22](https://github.com/egoist/grace/blob/master/std/sys.grace#L22)

```grace
pub fn has_env(name: str) -> bool
```

Returns `true` if environment variable `name` is set.

### `set_env` · [L27](https://github.com/egoist/grace/blob/master/std/sys.grace#L27)

```grace
pub fn set_env(name: str, value: str) -> bool
```

Sets environment variable `name` to `value`.

### `unset_env` · [L32](https://github.com/egoist/grace/blob/master/std/sys.grace#L32)

```grace
pub fn unset_env(name: str) -> bool
```

Removes environment variable `name`.

### `pid` · [L37](https://github.com/egoist/grace/blob/master/std/sys.grace#L37)

```grace
pub fn pid() -> i64
```

Returns the current operating system process ID.

### `arch` · [L42](https://github.com/egoist/grace/blob/master/std/sys.grace#L42)

```grace
pub fn arch() -> str
```

Returns the host CPU architecture (`"x86_64"` or `"aarch64"`).

### `os` · [L47](https://github.com/egoist/grace/blob/master/std/sys.grace#L47)

```grace
pub fn os() -> str
```

Returns the host operating system (`"linux"`, `"macos"`, `"ios"`, `"android"`, `"windows"`, or `"web"`).

### `cwd` · [L52](https://github.com/egoist/grace/blob/master/std/sys.grace#L52)

```grace
pub fn cwd() -> str
```

Returns the current working directory path.

### `chdir` · [L57](https://github.com/egoist/grace/blob/master/std/sys.grace#L57)

```grace
pub fn chdir(dir: str) -> bool
```

Changes current working directory to `dir`.

### `temp_dir` · [L62](https://github.com/egoist/grace/blob/master/std/sys.grace#L62)

```grace
pub fn temp_dir() -> str
```

Returns the OS temporary directory (`$TMPDIR`, `$TEMP`, or `/tmp`).

### `home_dir` · [L67](https://github.com/egoist/grace/blob/master/std/sys.grace#L67)

```grace
pub fn home_dir() -> str
```

Returns the current user's home directory (`$HOME` or `%USERPROFILE%`).

### `find_in_path` · [L72](https://github.com/egoist/grace/blob/master/std/sys.grace#L72)

```grace
pub fn find_in_path(bin: str) -> str
```

Searches `PATH` for executable `bin` and returns its resolved path, or `""` if not found.

### `exec_argv` · [L77](https://github.com/egoist/grace/blob/master/std/sys.grace#L77)

```grace
pub fn exec_argv(argv: StrVec) -> i64
```

Executes child process `argv` inheriting stdio and returns its exit code.

### `exec_capture` · [L82](https://github.com/egoist/grace/blob/master/std/sys.grace#L82)

```grace
pub fn exec_capture(argv: StrVec) -> i64
```

Executes `argv`, captures stdout/stderr (`last_stdout()` / `last_stderr()`), and returns exit code.

### `exec_capture_stdin` · [L87](https://github.com/egoist/grace/blob/master/std/sys.grace#L87)

```grace
pub fn exec_capture_stdin(argv: StrVec, stdin_data: str) -> i64
```

Executes `argv` feeding `stdin_data` to its stdin, capturing stdout/stderr without pipe deadlock.

### `last_stdout` · [L92](https://github.com/egoist/grace/blob/master/std/sys.grace#L92)

```grace
pub fn last_stdout() -> str
```

Returns captured stdout from the most recent `exec_capture` / `exec_capture_stdin` call.

### `last_stderr` · [L97](https://github.com/egoist/grace/blob/master/std/sys.grace#L97)

```grace
pub fn last_stderr() -> str
```

Returns captured stderr from the most recent `exec_capture` / `exec_parallel` call.

### `cpu_count` · [L102](https://github.com/egoist/grace/blob/master/std/sys.grace#L102)

```grace
pub fn cpu_count() -> i64
```

Returns the number of online CPU cores available on this host.

### `exec_parallel` · [L107](https://github.com/egoist/grace/blob/master/std/sys.grace#L107)

```grace
pub fn exec_parallel(cmds: StrVec, max_jobs: i64) -> i64
```

Executes newline-delimited argv commands in parallel (up to `max_jobs` workers, 0 = auto).

### `read_stdin_line` · [L112](https://github.com/egoist/grace/blob/master/std/sys.grace#L112)

```grace
pub fn read_stdin_line() -> str
```

Reads a single line from stdin (stripping `\r` and `\n`).

### `read_stdin_all` · [L117](https://github.com/egoist/grace/blob/master/std/sys.grace#L117)

```grace
pub fn read_stdin_all() -> str
```

Reads all remaining bytes from stdin until EOF as a UTF-8 string.

### `stdin_eof` · [L122](https://github.com/egoist/grace/blob/master/std/sys.grace#L122)

```grace
pub fn stdin_eof() -> bool
```

Returns `true` if stdin has reached end-of-file.

### `read_stdin_bytes` · [L127](https://github.com/egoist/grace/blob/master/std/sys.grace#L127)

```grace
pub fn read_stdin_bytes(n: i64) -> str
```

Reads up to `n` raw bytes from stdin as a string.

### `exit` · [L132](https://github.com/egoist/grace/blob/master/std/sys.grace#L132)

```grace
pub fn exit(code: i64)
```

Terminates the process immediately with exit status `code`.

