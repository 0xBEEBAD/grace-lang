//! Grace Bitsets & Canonical Bit Codecs (`std.bits`).
//!
//! - `BitSet`: dense 64-bit word bitset with hardware `popcnt` / `ctz` scanning
//!   (8x smaller than `Bytes` and 64x smaller than `Vec[i64]`).
//! - ZigZag & LEB128 varint helpers for compact binary framing.

/// Maps signed 64-bit integer to unsigned ZigZag integer (`0 -> 0, -1 -> 1, 1 -> 2, -2 -> 3`).
pub fn zigzag_encode(n: i64) -> i64 {
    (n << 1) ^ (n >> 63)
}

/// Inverse of `zigzag_encode`.
pub fn zigzag_decode(z: i64) -> i64 {
    __rt.bits_zigzag_decode(z)
}

/// Returns the encoded byte length (1..=10) of an unsigned 64-bit LEB128 varint.
pub fn varint_len(v0: i64) -> i64 {
    __rt.bits_varint_len(v0)
}

/// Byte-swaps a 64-bit word (endian conversion).
pub fn bswap64(x: i64) -> i64 {
    __rt.bits_bswap64(x)
}

/// Byte-swaps the low 32 bits of `x`.
pub fn bswap32(x: i64) -> i64 {
    __rt.bits_bswap32(x)
}
