//! Grace Capability-Gated I/O (`std.io`).
//!
//! Provides standard stream writing (`print`, `println`, `eprint`, `eprintln`, `flush`)
//! and structured I/O error types (`IoKind`, `IoError`).

/// Categorized host I/O error kind.
pub enum IoKind {
    NotFound,
    PermissionDenied,
    InvalidInput,
    UnexpectedEof,
    Other,
}

/// Structured host I/O error pairing an `IoKind` with the offending file path.
pub struct IoError {
    pub kind: IoKind,
    pub path: str,
}

/// Writes `msg` to stdout without a trailing newline.
pub fn print(msg: str) {
    __rt.io_print(msg)
}

/// Writes `msg` followed by `\n` to stdout.
pub fn println(msg: str) {
    __rt.io_println(msg)
}

/// Writes `msg` followed by `\n` to stderr.
pub fn eprintln(msg: str) {
    __rt.io_eprintln(msg)
}

/// Writes `msg` to stderr without a trailing newline.
pub fn eprint(msg: str) {
    __rt.io_eprint(msg)
}

/// Flushes buffered stdout.
pub fn flush() {
    __rt.io_flush()
}
