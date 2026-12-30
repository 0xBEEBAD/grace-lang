# `std.memfs`

```grace
use std.memfs
```

In-Memory Filesystem Service Handler (`std.memfs`).

Provides Blood-style service substitution for `std.fs` (`fs.Read` / `fs.Write`)
via `with MemFs.new() { ... }`, `with MemFs { ... }`, `with fs.MemFs { ... }`,
or `with mfs { ... }` — enabling pure, isolated unit tests without touching disk.
Zero runtime overhead when `MemFs` is not used in a program.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/memfs.grace)

## Types & Structs

### `MemFs` · [L13](https://github.com/egoist/grace/blob/master/std/memfs.grace#L13)

```grace
pub struct MemFs {
    files: Dict,
}
```

In-memory virtual filesystem storing path-to-content mappings.

## Functions

### `memfs_new` · [L71](https://github.com/egoist/grace/blob/master/std/memfs.grace#L71)

```grace
pub fn memfs_new() -> MemFs
```

Creates a fresh `MemFs` instance (compiler lowering helper).

### `memfs_push` · [L76](https://github.com/egoist/grace/blob/master/std/memfs.grace#L76)

```grace
pub fn memfs_push(mfs: MemFs) -> i64
```

Installs `mfs` as the active thread-local filesystem override; returns previous handle.

### `memfs_pop` · [L81](https://github.com/egoist/grace/blob/master/std/memfs.grace#L81)

```grace
pub fn memfs_pop(prev: i64)
```

Restores the previous thread-local filesystem override.

### `memfs_is_active` · [L86](https://github.com/egoist/grace/blob/master/std/memfs.grace#L86)

```grace
pub fn memfs_is_active() -> bool
```

Returns `true` if a `MemFs` scope is currently active on this thread.

### `memfs_read_text` · [L95](https://github.com/egoist/grace/blob/master/std/memfs.grace#L95)

```grace
pub fn memfs_read_text(path: str) -> str
```

Intercepted `fs.read_text` when `MemFs` is active.

### `memfs_write_text` · [L101](https://github.com/egoist/grace/blob/master/std/memfs.grace#L101)

```grace
pub fn memfs_write_text(path: str, content: str) -> bool
```

Intercepted `fs.write_text` when `MemFs` is active.

### `memfs_append_text` · [L108](https://github.com/egoist/grace/blob/master/std/memfs.grace#L108)

```grace
pub fn memfs_append_text(path: str, content: str) -> bool
```

Intercepted `fs.append_text` when `MemFs` is active.

### `memfs_exists` · [L116](https://github.com/egoist/grace/blob/master/std/memfs.grace#L116)

```grace
pub fn memfs_exists(path: str) -> bool
```

Intercepted `fs.exists` when `MemFs` is active.

### `memfs_is_file` · [L122](https://github.com/egoist/grace/blob/master/std/memfs.grace#L122)

```grace
pub fn memfs_is_file(path: str) -> bool
```

Intercepted `fs.is_file` when `MemFs` is active.

### `memfs_file_size` · [L128](https://github.com/egoist/grace/blob/master/std/memfs.grace#L128)

```grace
pub fn memfs_file_size(path: str) -> i64
```

Intercepted `fs.file_size` when `MemFs` is active.

### `memfs_remove` · [L135](https://github.com/egoist/grace/blob/master/std/memfs.grace#L135)

```grace
pub fn memfs_remove(path: str) -> bool
```

Intercepted `fs.remove` when `MemFs` is active.

### `memfs_read_lines` · [L141](https://github.com/egoist/grace/blob/master/std/memfs.grace#L141)

```grace
pub fn memfs_read_lines(path: str) -> StrVec
```

Intercepted `fs.read_lines` when `MemFs` is active.

### `memfs_read_bytes` · [L147](https://github.com/egoist/grace/blob/master/std/memfs.grace#L147)

```grace
pub fn memfs_read_bytes(path: str) -> Bytes
```

Intercepted `fs.read_bytes` when `MemFs` is active.

### `memfs_write_bytes` · [L153](https://github.com/egoist/grace/blob/master/std/memfs.grace#L153)

```grace
pub fn memfs_write_bytes(path: str, content: Bytes) -> bool
```

Intercepted `fs.write_bytes` when `MemFs` is active.

### `memfs_copy_file` · [L160](https://github.com/egoist/grace/blob/master/std/memfs.grace#L160)

```grace
pub fn memfs_copy_file(src: str, dst: str) -> bool
```

Intercepted `fs.copy_file` when `MemFs` is active.

### `memfs_rename` · [L169](https://github.com/egoist/grace/blob/master/std/memfs.grace#L169)

```grace
pub fn memfs_rename(from: str, to: str) -> bool
```

Intercepted `fs.rename` when `MemFs` is active.

## Methods

### `MemFs.new` · [L19](https://github.com/egoist/grace/blob/master/std/memfs.grace#L19)

```grace
pub fn new() -> MemFs
```

Creates an empty in-memory filesystem.

### `MemFs.set` · [L24](https://github.com/egoist/grace/blob/master/std/memfs.grace#L24)

```grace
pub fn set(mut self, path: str, content: str)
```

Inserts or overwrites virtual file `path` with UTF-8 `content`.

### `MemFs.write` · [L30](https://github.com/egoist/grace/blob/master/std/memfs.grace#L30)

```grace
pub fn write(mut self, path: str, content: str)
```

Alias for `set(path, content)`.

### `MemFs.get` · [L36](https://github.com/egoist/grace/blob/master/std/memfs.grace#L36)

```grace
pub fn get(self, path: str) -> str
```

Reads virtual file `path` as an owned string, or `""` if absent.

### `MemFs.read` · [L43](https://github.com/egoist/grace/blob/master/std/memfs.grace#L43)

```grace
pub fn read(self, path: str) -> str
```

Alias for `get(path)`.

### `MemFs.exists` · [L48](https://github.com/egoist/grace/blob/master/std/memfs.grace#L48)

```grace
pub fn exists(self, path: str) -> bool
```

Returns `true` if virtual file `path` exists.

### `MemFs.remove` · [L53](https://github.com/egoist/grace/blob/master/std/memfs.grace#L53)

```grace
pub fn remove(mut self, path: str) -> bool
```

Removes virtual file `path`; returns `true` if it existed.

### `MemFs.len` · [L59](https://github.com/egoist/grace/blob/master/std/memfs.grace#L59)

```grace
pub fn len(self) -> i64
```

Returns the number of stored virtual files.

### `MemFs.clear` · [L64](https://github.com/egoist/grace/blob/master/std/memfs.grace#L64)

```grace
pub fn clear(mut self)
```

Removes all stored virtual files.

