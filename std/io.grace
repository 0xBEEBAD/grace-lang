//! Grace Capability-Gated I/O (`std.io`).

pub enum IoKind {
    NotFound,
    PermissionDenied,
    InvalidInput,
    UnexpectedEof,
    Other,
}

pub struct IoError {
    pub kind: IoKind,
    pub path: str,
}

/// Writes `msg` to stdout without a trailing newline.
pub fn io_print(msg: str) {
    io.print(msg)
}

/// Writes `msg` followed by `\n` to stdout.
pub fn io_println(msg: str) {
    io.println(msg)
}

/// Writes `msg` followed by `\n` to stderr.
pub fn io_eprintln(msg: str) {
    io.eprintln(msg)
}

/// Writes `msg` to stderr without a trailing newline.
pub fn io_eprint(msg: str) {
    io.eprint(msg)
}

/// Flushes buffered stdout.
pub fn io_flush() {
    io.flush()
}
