# `std.fs`

```grace
use std.fs
```

Grace Capability-Gated Filesystem (`std.fs`).

All host filesystem access is statically capability-gated (`with fs.Read`, `with fs.Write`)
and seamlessly mockable in tests with `with fs.memory(...)`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/fs.grace)

## Functions

### `make_temp_dir` · [L9](https://github.com/egoist/grace/blob/master/std/fs.grace#L9)

```grace
pub fn make_temp_dir(prefix: str) -> str with fs.Write
```

**Effects:** `with fs.Write`

Atomically creates a private directory under the system temporary directory.
Returns the path, or an empty string if creation fails. The caller owns
the directory and can release it with `remove_all`.

### `read_text` · [L14](https://github.com/egoist/grace/blob/master/std/fs.grace#L14)

```grace
pub fn read_text(path: str) -> str with fs.Read
```

**Effects:** `with fs.Read`

Reads entire UTF-8 file at `path`.

### `read_bytes` · [L19](https://github.com/egoist/grace/blob/master/std/fs.grace#L19)

```grace
pub fn read_bytes(path: str) -> Bytes with fs.Read
```

**Effects:** `with fs.Read`

Reads entire raw file at `path` into owned `Bytes`.

### `read_lines` · [L24](https://github.com/egoist/grace/blob/master/std/fs.grace#L24)

```grace
pub fn read_lines(path: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Reads UTF-8 file at `path` and returns its lines as a `StrVec`.

### `write_text` · [L29](https://github.com/egoist/grace/blob/master/std/fs.grace#L29)

```grace
pub fn write_text(path: str, content: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Writes `content` to `path` (creating or truncating).

### `write_bytes` · [L34](https://github.com/egoist/grace/blob/master/std/fs.grace#L34)

```grace
pub fn write_bytes(path: str, content: Bytes) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Writes raw `Bytes` buffer `content` to `path`.

### `append_text` · [L39](https://github.com/egoist/grace/blob/master/std/fs.grace#L39)

```grace
pub fn append_text(path: str, content: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Appends UTF-8 `content` to the end of file at `path` (creating if missing).

### `exists` · [L44](https://github.com/egoist/grace/blob/master/std/fs.grace#L44)

```grace
pub fn exists(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if a file or directory exists at `path`.

### `file_size` · [L49](https://github.com/egoist/grace/blob/master/std/fs.grace#L49)

```grace
pub fn file_size(path: str) -> i64 with fs.Read
```

**Effects:** `with fs.Read`

Returns byte size of file at `path`, or `-1` if missing.

### `remove` · [L54](https://github.com/egoist/grace/blob/master/std/fs.grace#L54)

```grace
pub fn remove(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Removes file at `path`; returns `true` on success.

### `remove_all` · [L59](https://github.com/egoist/grace/blob/master/std/fs.grace#L59)

```grace
pub fn remove_all(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Recursively removes a file or directory tree.

### `mkdir_all` · [L64](https://github.com/egoist/grace/blob/master/std/fs.grace#L64)

```grace
pub fn mkdir_all(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Recursively creates directory tree at `path`; returns `true` on success.

### `copy_file` · [L69](https://github.com/egoist/grace/blob/master/std/fs.grace#L69)

```grace
pub fn copy_file(src: str, dst: str) -> bool with fs.Read + fs.Write
```

**Effects:** `with fs.Read + fs.Write`

Copies a binary or text file from `src` to `dst`; returns `true` on success.

### `is_file` · [L74](https://github.com/egoist/grace/blob/master/std/fs.grace#L74)

```grace
pub fn is_file(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if `path` is a regular file.

### `is_dir` · [L79](https://github.com/egoist/grace/blob/master/std/fs.grace#L79)

```grace
pub fn is_dir(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if `path` is a directory.

### `mtime_sec` · [L84](https://github.com/egoist/grace/blob/master/std/fs.grace#L84)

```grace
pub fn mtime_sec(path: str) -> i64 with fs.Read
```

**Effects:** `with fs.Read`

Returns last modification time in Unix seconds (or 0 if missing).

### `rename` · [L89](https://github.com/egoist/grace/blob/master/std/fs.grace#L89)

```grace
pub fn rename(from: str, to: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Atomically renames `from` to `to`.

### `hard_link` · [L94](https://github.com/egoist/grace/blob/master/std/fs.grace#L94)

```grace
pub fn hard_link(src: str, dst: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Creates a hard link `dst` pointing to `src`.

### `chmod_exec` · [L99](https://github.com/egoist/grace/blob/master/std/fs.grace#L99)

```grace
pub fn chmod_exec(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Marks `path` executable (`0755`).

### `list_dir` · [L104](https://github.com/egoist/grace/blob/master/std/fs.grace#L104)

```grace
pub fn list_dir(path: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Returns sorted entry names inside directory `path`.

### `walk_dir` · [L109](https://github.com/egoist/grace/blob/master/std/fs.grace#L109)

```grace
pub fn walk_dir(root: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Recursively walks `root` and returns sorted file paths as an owned `StrVec`.

### `abs_path` · [L114](https://github.com/egoist/grace/blob/master/std/fs.grace#L114)

```grace
pub fn abs_path(path: str) -> str with fs.Read
```

**Effects:** `with fs.Read`

Resolves `path` to an absolute filesystem path.

### `glob_match` · [L119](https://github.com/egoist/grace/blob/master/std/fs.grace#L119)

```grace
pub fn glob_match(pattern: str, text: str) -> bool
```

Matches `text` against a glob `pattern` supporting `*`, `**`, `?`, and `[a-z]`.

### `path_parent` · [L124](https://github.com/egoist/grace/blob/master/std/fs.grace#L124)

```grace
pub fn path_parent(path: str) -> str
```

Returns parent directory of `path`.

### `path_stem` · [L129](https://github.com/egoist/grace/blob/master/std/fs.grace#L129)

```grace
pub fn path_stem(path: str) -> str
```

Returns filename stem without extension.

### `path_ext` · [L134](https://github.com/egoist/grace/blob/master/std/fs.grace#L134)

```grace
pub fn path_ext(path: str) -> str
```

Returns file extension without leading dot.

### `path_join` · [L139](https://github.com/egoist/grace/blob/master/std/fs.grace#L139)

```grace
pub fn path_join(a: str, b: str) -> str
```

Joins two path segments.

