//! In-Memory Filesystem Service Handler (`std.memfs`).
//!
//! Provides Blood-style service substitution for `std.fs` (`fs.Read` / `fs.Write`)
//! via `with MemFs.new() { ... }`, `with MemFs { ... }`, `with fs.MemFs { ... }`,
//! or `with mfs { ... }` — enabling pure, isolated unit tests without touching disk.
//! Zero runtime overhead when `MemFs` is not used in a program.

use std.str
use std.collections.{Dict}
use std.effects_rt.*

/// In-memory virtual filesystem storing path-to-content mappings.
pub struct MemFs {
    files: Dict,
}

impl MemFs {
    /// Creates an empty in-memory filesystem.
    pub fn new() -> MemFs {
        MemFs { files: Dict.new() }
    }

    /// Inserts or overwrites virtual file `path` with UTF-8 `content`.
    pub fn set(mut self, path: str, content: str) {
        var f = self.files
        f.set(path, content)
    }

    /// Alias for `set(path, content)`.
    pub fn write(mut self, path: str, content: str) {
        var f = self.files
        f.set(path, content)
    }

    /// Reads virtual file `path` as an owned string, or `""` if absent.
    pub fn get(self, path: str) -> str {
        if !self.files.contains(path) { return str.slice("", 0, 0) }
        let s = self.files.get(path)
        str.slice(s, 0, str.len(s))
    }

    /// Alias for `get(path)`.
    pub fn read(self, path: str) -> str {
        self.get(path)
    }

    /// Returns `true` if virtual file `path` exists.
    pub fn exists(self, path: str) -> bool {
        self.files.contains(path)
    }

    /// Removes virtual file `path`; returns `true` if it existed.
    pub fn remove(mut self, path: str) -> bool {
        var f = self.files
        f.remove(path)
    }

    /// Returns the number of stored virtual files.
    pub fn len(self) -> i64 {
        self.files.len()
    }

    /// Removes all stored virtual files.
    pub fn clear(mut self) {
        var f = self.files
        f.clear()
    }
}

/// Creates a fresh `MemFs` instance (compiler lowering helper).
pub fn memfs_new() -> MemFs {
    MemFs.new()
}

/// Installs `mfs` as the active thread-local filesystem override; returns previous handle.
pub fn memfs_push(mfs: MemFs) -> i64 {
    eff_rt_memfs_push(mfs as i64)
}

/// Restores the previous thread-local filesystem override.
pub fn memfs_pop(prev: i64) {
    eff_rt_memfs_pop(prev)
}

/// Returns `true` if a `MemFs` scope is currently active on this thread.
pub fn memfs_is_active() -> bool {
    eff_rt_memfs_get() != 0
}

fn memfs_current() -> MemFs {
    eff_rt_memfs_get() as MemFs
}

/// Intercepted `fs.read_text` when `MemFs` is active.
pub fn memfs_read_text(path: str) -> str {
    let m = memfs_current()
    m.get(path)
}

/// Intercepted `fs.write_text` when `MemFs` is active.
pub fn memfs_write_text(path: str, content: str) -> bool {
    var m = memfs_current()
    m.set(path, content)
    true
}

/// Intercepted `fs.append_text` when `MemFs` is active.
pub fn memfs_append_text(path: str, content: str) -> bool {
    var m = memfs_current()
    let prev = m.get(path)
    m.set(path, str.concat(prev, content))
    true
}

/// Intercepted `fs.exists` when `MemFs` is active.
pub fn memfs_exists(path: str) -> bool {
    let m = memfs_current()
    m.exists(path)
}

/// Intercepted `fs.is_file` when `MemFs` is active.
pub fn memfs_is_file(path: str) -> bool {
    let m = memfs_current()
    m.exists(path)
}

/// Intercepted `fs.file_size` when `MemFs` is active.
pub fn memfs_file_size(path: str) -> i64 {
    let m = memfs_current()
    if !m.exists(path) { return -1 }
    str.len(m.get(path))
}

/// Intercepted `fs.remove` when `MemFs` is active.
pub fn memfs_remove(path: str) -> bool {
    var m = memfs_current()
    m.remove(path)
}

/// Intercepted `fs.read_lines` when `MemFs` is active.
pub fn memfs_read_lines(path: str) -> StrVec {
    let m = memfs_current()
    str.lines(m.get(path))
}

/// Intercepted `fs.read_bytes` when `MemFs` is active.
pub fn memfs_read_bytes(path: str) -> Bytes {
    let m = memfs_current()
    Bytes.from_str(m.get(path))
}

/// Intercepted `fs.write_bytes` when `MemFs` is active.
pub fn memfs_write_bytes(path: str, content: Bytes) -> bool {
    var m = memfs_current()
    m.set(path, content.to_str())
    true
}

/// Intercepted `fs.copy_file` when `MemFs` is active.
pub fn memfs_copy_file(src: str, dst: str) -> bool {
    var m = memfs_current()
    if !m.exists(src) { return false }
    let data = m.get(src)
    m.set(dst, data)
    true
}

/// Intercepted `fs.rename` when `MemFs` is active.
pub fn memfs_rename(from: str, to: str) -> bool {
    var m = memfs_current()
    if !m.exists(from) { return false }
    let data = m.get(from)
    m.set(to, data)
    let _ = m.remove(from)
    true
}
