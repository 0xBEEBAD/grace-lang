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

/// Returns `true` if `path` is a regular file.
pub fn fs_is_file(path: str) -> bool with fs.Read {
    fs.is_file(path)
}

/// Returns `true` if `path` is a directory.
pub fn fs_is_dir(path: str) -> bool with fs.Read {
    fs.is_dir(path)
}

/// Returns last modification time in Unix seconds (or 0 if missing).
pub fn fs_mtime_sec(path: str) -> i64 with fs.Read {
    fs.mtime_sec(path)
}

/// Atomically renames `from` to `to`.
pub fn fs_rename(from: str, to: str) -> bool with fs.Write {
    fs.rename(from, to)
}

/// Creates a hard link `dst` pointing to `src`.
pub fn fs_hard_link(src: str, dst: str) -> bool with fs.Write {
    fs.hard_link(src, dst)
}

/// Marks `path` executable (`0755`).
pub fn fs_chmod_exec(path: str) -> bool with fs.Write {
    fs.chmod_exec(path)
}

/// Recursively removes a file or directory tree.
pub fn fs_remove_all(path: str) -> bool with fs.Write {
    fs.remove_all(path)
}

/// Returns sorted entry names inside directory `path`.
pub fn fs_list_dir(path: str) -> StrVec with fs.Read {
    fs.list_dir(path)
}

/// Returns parent directory of `path`.
pub fn path_parent(path: str) -> str {
    fs.path_parent(path)
}

/// Returns filename stem without extension.
pub fn path_stem(path: str) -> str {
    fs.path_stem(path)
}

/// Returns file extension without leading dot.
pub fn path_ext(path: str) -> str {
    fs.path_ext(path)
}

/// Joins two path segments.
pub fn path_join(a: str, b: str) -> str {
    fs.path_join(a, b)
}

/// Appends UTF-8 `content` to the end of file at `path` (creating if missing).
pub fn fs_append_text(path: str, content: str) -> bool with fs.Write {
    fs.append_text(path, content)
}

/// Recursively walks `root` and returns sorted file paths as an owned `StrVec`.
pub fn fs_walk_dir(root: str) -> StrVec with fs.Read {
    fs.walk_dir(root)
}

/// Reads UTF-8 file at `path` and returns its lines as a `StrVec`.
pub fn fs_read_lines(path: str) -> StrVec with fs.Read {
    fs.read_lines(path)
}

/// Resolves `path` to an absolute filesystem path.
pub fn fs_abs_path(path: str) -> str with fs.Read {
    fs.abs_path(path)
}

/// Matches `text` against a glob `pattern` supporting `*`, `**`, `?`, and `[a-z]`.
pub fn fs_glob_match(pattern: str, text: str) -> bool {
    fs.glob_match(pattern, text)
}
