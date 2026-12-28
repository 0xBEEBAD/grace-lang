//! Grace Capability-Gated Filesystem (`std.fs`).
//!
//! All host filesystem access is statically capability-gated (`with fs.Read`, `with fs.Write`)
//! and seamlessly mockable in tests with `with fs.memory(...)`.

/// Reads entire UTF-8 file at `path`.
pub fn fs_read_text(path: str) -> str with fs.Read {
    fs.read_text(path)
}

/// Reads entire raw file at `path` into owned `Bytes`.
pub fn fs_read_bytes(path: str) -> Bytes with fs.Read {
    fs.read_bytes(path)
}

/// Writes `content` to `path` (creating or truncating).
pub fn fs_write_text(path: str, content: str) -> bool with fs.Write {
    fs.write_text(path, content)
}

/// Writes raw `Bytes` buffer `content` to `path`.
pub fn fs_write_bytes(path: str, content: Bytes) -> bool with fs.Write {
    fs.write_bytes(path, content)
}

/// Returns `true` if a file or directory exists at `path`.
pub fn fs_exists(path: str) -> bool with fs.Read {
    fs.exists(path)
}

/// Returns byte size of file at `path`, or `-1` if missing.
pub fn fs_file_size(path: str) -> i64 with fs.Read {
    fs.file_size(path)
}

/// Removes file at `path`; returns `true` on success.
pub fn fs_remove(path: str) -> bool with fs.Write {
    fs.remove(path)
}

/// Recursively creates directory tree at `path`; returns `true` on success.
pub fn fs_mkdir_all(path: str) -> bool with fs.Write {
    fs.mkdir_all(path)
}

/// Copies a binary or text file from `src` to `dst`; returns `true` on success.
pub fn fs_copy_file(src: str, dst: str) -> bool with fs.Read + fs.Write {
    fs.copy_file(src, dst)
}
