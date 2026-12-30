//! Grace Capability-Gated Filesystem (`std.fs`).
//!
//! All host filesystem access is statically capability-gated (`with fs.Read`, `with fs.Write`)
//! and seamlessly mockable in tests with `with fs.memory(...)`.

/// Atomically creates a private directory under the system temporary directory.
/// Returns the path, or an empty string if creation fails. The caller owns
/// the directory and can release it with `remove_all`.
pub fn make_temp_dir(prefix: str) -> str with fs.Write {
    __rt.fs_make_temp_dir(prefix)
}

/// Reads entire UTF-8 file at `path`.
pub fn read_text(path: str) -> str with fs.Read {
    __rt.fs_read_text(path)
}

/// Reads entire raw file at `path` into owned `Bytes`.
pub fn read_bytes(path: str) -> Bytes with fs.Read {
    __rt.fs_read_bytes(path)
}

/// Reads UTF-8 file at `path` and returns its lines as a `StrVec`.
pub fn read_lines(path: str) -> StrVec with fs.Read {
    __rt.fs_read_lines(path)
}

/// Writes `content` to `path` (creating or truncating).
pub fn write_text(path: str, content: str) -> bool with fs.Write {
    __rt.fs_write_text(path, content)
}

/// Writes raw `Bytes` buffer `content` to `path`.
pub fn write_bytes(path: str, content: Bytes) -> bool with fs.Write {
    __rt.fs_write_bytes(path, content)
}

/// Appends UTF-8 `content` to the end of file at `path` (creating if missing).
pub fn append_text(path: str, content: str) -> bool with fs.Write {
    __rt.fs_append_text(path, content)
}

/// Returns `true` if a file or directory exists at `path`.
pub fn exists(path: str) -> bool with fs.Read {
    __rt.fs_exists(path)
}

/// Returns byte size of file at `path`, or `-1` if missing.
pub fn file_size(path: str) -> i64 with fs.Read {
    __rt.fs_file_size(path)
}

/// Removes file at `path`; returns `true` on success.
pub fn remove(path: str) -> bool with fs.Write {
    __rt.fs_remove(path)
}

/// Recursively removes a file or directory tree.
pub fn remove_all(path: str) -> bool with fs.Write {
    __rt.fs_remove_all(path)
}

/// Recursively creates directory tree at `path`; returns `true` on success.
pub fn mkdir_all(path: str) -> bool with fs.Write {
    __rt.fs_mkdir_all(path)
}

/// Copies a binary or text file from `src` to `dst`; returns `true` on success.
pub fn copy_file(src: str, dst: str) -> bool with fs.Read + fs.Write {
    __rt.fs_copy_file(src, dst)
}

/// Returns `true` if `path` is a regular file.
pub fn is_file(path: str) -> bool with fs.Read {
    __rt.fs_is_file(path)
}

/// Returns `true` if `path` is a directory.
pub fn is_dir(path: str) -> bool with fs.Read {
    __rt.fs_is_dir(path)
}

/// Returns last modification time in Unix seconds (or 0 if missing).
pub fn mtime_sec(path: str) -> i64 with fs.Read {
    __rt.fs_mtime_sec(path)
}

/// Atomically renames `from` to `to`.
pub fn rename(from: str, to: str) -> bool with fs.Write {
    __rt.fs_rename(from, to)
}

/// Creates a hard link `dst` pointing to `src`.
pub fn hard_link(src: str, dst: str) -> bool with fs.Write {
    __rt.fs_hard_link(src, dst)
}

/// Marks `path` executable (`0755`).
pub fn chmod_exec(path: str) -> bool with fs.Write {
    __rt.fs_chmod_exec(path)
}

/// Returns sorted entry names inside directory `path`.
pub fn list_dir(path: str) -> StrVec with fs.Read {
    __rt.fs_list_dir(path)
}

/// Recursively walks `root` and returns sorted file paths as an owned `StrVec`.
pub fn walk_dir(root: str) -> StrVec with fs.Read {
    __rt.fs_walk_dir(root)
}

/// Resolves `path` to an absolute filesystem path.
pub fn abs_path(path: str) -> str with fs.Read {
    __rt.fs_abs_path(path)
}

/// Matches `text` against a glob `pattern` supporting `*`, `**`, `?`, and `[a-z]`.
pub fn glob_match(pattern: str, text: str) -> bool {
    __rt.fs_glob_match(pattern, text)
}

/// Returns parent directory of `path`.
pub fn path_parent(path: str) -> str {
    __rt.fs_path_parent(path)
}

/// Returns filename stem without extension.
pub fn path_stem(path: str) -> str {
    __rt.fs_path_stem(path)
}

/// Returns file extension without leading dot.
pub fn path_ext(path: str) -> str {
    __rt.fs_path_ext(path)
}

/// Joins two path segments.
pub fn path_join(a: str, b: str) -> str {
    __rt.fs_path_join(a, b)
}
