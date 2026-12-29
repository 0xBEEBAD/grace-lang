# `std.fs`

```grace
use std.fs
```

Grace Capability-Gated Filesystem (`std.fs`).

All host filesystem access is statically capability-gated (`with fs.Read`, `with fs.Write`)
and seamlessly mockable in tests with `with fs.memory(...)`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/fs.grace)

## Functions

### `read_text` · [L7](https://github.com/egoist/grace/blob/master/std/fs.grace#L7)

```grace
pub fn read_text(path: str) -> str with fs.Read
```

**Effects:** `with fs.Read`

Reads entire UTF-8 file at `path`.

### `read_bytes` · [L12](https://github.com/egoist/grace/blob/master/std/fs.grace#L12)

```grace
pub fn read_bytes(path: str) -> Bytes with fs.Read
```

**Effects:** `with fs.Read`

Reads entire raw file at `path` into owned `Bytes`.

### `read_lines` · [L17](https://github.com/egoist/grace/blob/master/std/fs.grace#L17)

```grace
pub fn read_lines(path: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Reads UTF-8 file at `path` and returns its lines as a `StrVec`.

### `write_text` · [L22](https://github.com/egoist/grace/blob/master/std/fs.grace#L22)

```grace
pub fn write_text(path: str, content: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Writes `content` to `path` (creating or truncating).

### `write_bytes` · [L27](https://github.com/egoist/grace/blob/master/std/fs.grace#L27)

```grace
pub fn write_bytes(path: str, content: Bytes) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Writes raw `Bytes` buffer `content` to `path`.

### `append_text` · [L32](https://github.com/egoist/grace/blob/master/std/fs.grace#L32)

```grace
pub fn append_text(path: str, content: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Appends UTF-8 `content` to the end of file at `path` (creating if missing).

### `exists` · [L37](https://github.com/egoist/grace/blob/master/std/fs.grace#L37)

```grace
pub fn exists(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if a file or directory exists at `path`.

### `file_size` · [L42](https://github.com/egoist/grace/blob/master/std/fs.grace#L42)

```grace
pub fn file_size(path: str) -> i64 with fs.Read
```

**Effects:** `with fs.Read`

Returns byte size of file at `path`, or `-1` if missing.

### `remove` · [L47](https://github.com/egoist/grace/blob/master/std/fs.grace#L47)

```grace
pub fn remove(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Removes file at `path`; returns `true` on success.

### `remove_all` · [L52](https://github.com/egoist/grace/blob/master/std/fs.grace#L52)

```grace
pub fn remove_all(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Recursively removes a file or directory tree.

### `mkdir_all` · [L57](https://github.com/egoist/grace/blob/master/std/fs.grace#L57)

```grace
pub fn mkdir_all(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Recursively creates directory tree at `path`; returns `true` on success.

### `copy_file` · [L62](https://github.com/egoist/grace/blob/master/std/fs.grace#L62)

```grace
pub fn copy_file(src: str, dst: str) -> bool with fs.Read + fs.Write
```

**Effects:** `with fs.Read + fs.Write`

Copies a binary or text file from `src` to `dst`; returns `true` on success.

### `is_file` · [L67](https://github.com/egoist/grace/blob/master/std/fs.grace#L67)

```grace
pub fn is_file(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if `path` is a regular file.

### `is_dir` · [L72](https://github.com/egoist/grace/blob/master/std/fs.grace#L72)

```grace
pub fn is_dir(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if `path` is a directory.

### `mtime_sec` · [L77](https://github.com/egoist/grace/blob/master/std/fs.grace#L77)

```grace
pub fn mtime_sec(path: str) -> i64 with fs.Read
```

**Effects:** `with fs.Read`

Returns last modification time in Unix seconds (or 0 if missing).

### `rename` · [L82](https://github.com/egoist/grace/blob/master/std/fs.grace#L82)

```grace
pub fn rename(from: str, to: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Atomically renames `from` to `to`.

### `hard_link` · [L87](https://github.com/egoist/grace/blob/master/std/fs.grace#L87)

```grace
pub fn hard_link(src: str, dst: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Creates a hard link `dst` pointing to `src`.

### `chmod_exec` · [L92](https://github.com/egoist/grace/blob/master/std/fs.grace#L92)

```grace
pub fn chmod_exec(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Marks `path` executable (`0755`).

### `list_dir` · [L97](https://github.com/egoist/grace/blob/master/std/fs.grace#L97)

```grace
pub fn list_dir(path: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Returns sorted entry names inside directory `path`.

### `walk_dir` · [L102](https://github.com/egoist/grace/blob/master/std/fs.grace#L102)

```grace
pub fn walk_dir(root: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Recursively walks `root` and returns sorted file paths as an owned `StrVec`.

### `abs_path` · [L107](https://github.com/egoist/grace/blob/master/std/fs.grace#L107)

```grace
pub fn abs_path(path: str) -> str with fs.Read
```

**Effects:** `with fs.Read`

Resolves `path` to an absolute filesystem path.

### `glob_match` · [L112](https://github.com/egoist/grace/blob/master/std/fs.grace#L112)

```grace
pub fn glob_match(pattern: str, text: str) -> bool
```

Matches `text` against a glob `pattern` supporting `*`, `**`, `?`, and `[a-z]`.

### `path_parent` · [L117](https://github.com/egoist/grace/blob/master/std/fs.grace#L117)

```grace
pub fn path_parent(path: str) -> str
```

Returns parent directory of `path`.

### `path_stem` · [L122](https://github.com/egoist/grace/blob/master/std/fs.grace#L122)

```grace
pub fn path_stem(path: str) -> str
```

Returns filename stem without extension.

### `path_ext` · [L127](https://github.com/egoist/grace/blob/master/std/fs.grace#L127)

```grace
pub fn path_ext(path: str) -> str
```

Returns file extension without leading dot.

### `path_join` · [L132](https://github.com/egoist/grace/blob/master/std/fs.grace#L132)

```grace
pub fn path_join(a: str, b: str) -> str
```

Joins two path segments.

