//! Grace Dense Byte Buffers & SIMD Scanning (`std.bytes`).
//!
//! `Bytes` is an owned, RAII-freed contiguous 1-byte buffer with:
//! - `Bytes.new()`, `Bytes.with_capacity(n)`, `Bytes.zeroed(n)`
//! - DBM-elided or inline `icmp ult` bounds-checked `b[i]` / `b[i] = v`
//! - Hardware-accelerated `find_byte` (`memchr`), `count_byte` (AVX2),
//!   `find_sub`, `eq`, `fill`, and little/big-endian integer codecs.

/// Finds the first index >= `from` of `needle` in `b`, or `-1` if absent.
pub fn find_byte_from(b: Bytes, needle: i64, from: i64) -> i64 {
    bytes.find_byte(b, needle, from)
}

/// Counts occurrences of byte `needle` in `b` using AVX2 32-byte SIMD lanes.
pub fn count_byte(b: Bytes, needle: i64) -> i64 {
    bytes.count_byte(b, needle)
}

/// Returns `true` if `a` and `b` contain identical bytes.
pub fn eq_bytes(a: Bytes, b: Bytes) -> bool {
    bytes.eq(a, b)
}

/// Fills all bytes in `b` with `val & 0xFF` (`memset`).
pub fn fill_bytes(mut b: Bytes, val: i64) {
    bytes.fill(b, val)
}
