# `fs`

```grace
use fs
```

Grace Capability-Gated Filesystem (`std.fs`).

All host filesystem access is statically capability-gated (`with fs.Read`, `with fs.Write`)
and seamlessly mockable in tests with `with fs.memory(...)`.

## Functions

### `read_text`

```grace
pub fn read_text(path: str) -> str with fs.Read
```

**Effects:** `with fs.Read`

Reads entire UTF-8 file at `path`.

### `read_bytes`

```grace
pub fn read_bytes(path: str) -> Bytes with fs.Read
```

**Effects:** `with fs.Read`

Reads entire raw file at `path` into owned `Bytes`.

### `read_lines`

```grace
pub fn read_lines(path: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Reads UTF-8 file at `path` and returns its lines as a `StrVec`.

### `write_text`

```grace
pub fn write_text(path: str, content: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Writes `content` to `path` (creating or truncating).

### `write_bytes`

```grace
pub fn write_bytes(path: str, content: Bytes) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Writes raw `Bytes` buffer `content` to `path`.

### `append_text`

```grace
pub fn append_text(path: str, content: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Appends UTF-8 `content` to the end of file at `path` (creating if missing).

### `exists`

```grace
pub fn exists(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if a file or directory exists at `path`.

### `file_size`

```grace
pub fn file_size(path: str) -> i64 with fs.Read
```

**Effects:** `with fs.Read`

Returns byte size of file at `path`, or `-1` if missing.

### `remove`

```grace
pub fn remove(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Removes file at `path`; returns `true` on success.

### `remove_all`

```grace
pub fn remove_all(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Recursively removes a file or directory tree.

### `mkdir_all`

```grace
pub fn mkdir_all(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Recursively creates directory tree at `path`; returns `true` on success.

### `copy_file`

```grace
pub fn copy_file(src: str, dst: str) -> bool with fs.Read + fs.Write
```

**Effects:** `with fs.Read + fs.Write`

Copies a binary or text file from `src` to `dst`; returns `true` on success.

### `is_file`

```grace
pub fn is_file(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if `path` is a regular file.

### `is_dir`

```grace
pub fn is_dir(path: str) -> bool with fs.Read
```

**Effects:** `with fs.Read`

Returns `true` if `path` is a directory.

### `mtime_sec`

```grace
pub fn mtime_sec(path: str) -> i64 with fs.Read
```

**Effects:** `with fs.Read`

Returns last modification time in Unix seconds (or 0 if missing).

### `rename`

```grace
pub fn rename(from: str, to: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Atomically renames `from` to `to`.

### `hard_link`

```grace
pub fn hard_link(src: str, dst: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Creates a hard link `dst` pointing to `src`.

### `chmod_exec`

```grace
pub fn chmod_exec(path: str) -> bool with fs.Write
```

**Effects:** `with fs.Write`

Marks `path` executable (`0755`).

### `list_dir`

```grace
pub fn list_dir(path: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Returns sorted entry names inside directory `path`.

### `walk_dir`

```grace
pub fn walk_dir(root: str) -> StrVec with fs.Read
```

**Effects:** `with fs.Read`

Recursively walks `root` and returns sorted file paths as an owned `StrVec`.

### `abs_path`

```grace
pub fn abs_path(path: str) -> str with fs.Read
```

**Effects:** `with fs.Read`

Resolves `path` to an absolute filesystem path.

### `glob_match`

```grace
pub fn glob_match(pattern: str, text: str) -> bool
```

Matches `text` against a glob `pattern` supporting `*`, `**`, `?`, and `[a-z]`.

### `path_parent`

```grace
pub fn path_parent(path: str) -> str
```

Returns parent directory of `path`.

### `path_stem`

```grace
pub fn path_stem(path: str) -> str
```

Returns filename stem without extension.

### `path_ext`

```grace
pub fn path_ext(path: str) -> str
```

Returns file extension without leading dot.

### `path_join`

```grace
pub fn path_join(a: str, b: str) -> str
```

Joins two path segments.

