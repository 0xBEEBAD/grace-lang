//! Grace Bitsets & Canonical Bit Codecs (`std.bits`).
//!
//! - `BitSet`: dense 64-bit word bitset with hardware `popcnt` / `ctz` scanning
//!   (8x smaller than `Bytes` and 64x smaller than `Vec[i64]`).
//! - ZigZag & LEB128 varint helpers for compact binary framing.

/// Dense 64-bit word bitset with hardware `popcnt` and `ctz` scanning (RAII-freed at scope exit).
pub struct BitSet

impl BitSet {
    /// Creates a zero-initialized bitset holding `nbits` bits.
    pub fn new(nbits: i64) -> BitSet
    /// Sets bit `idx` to 1.
    pub fn set(mut self, idx: i64)
    /// Clears bit `idx` to 0.
    pub fn clear(mut self, idx: i64)
    /// Returns `true` if bit `idx` is set.
    pub fn test(self, idx: i64) -> bool
    /// Flips bit `idx`.
    pub fn toggle(mut self, idx: i64)
    /// Returns total number of set bits (hardware `popcnt`).
    pub fn count(self) -> i64
    /// Returns the index of the next set bit at or after `from`, or `-1` if none.
    pub fn next_set(self, from: i64) -> i64
    /// Resets all bits in the set to 0.
    pub fn clear_all(mut self)
    /// Computes bitwise OR `self |= other` in place.
    pub fn union_with(mut self, other: BitSet)
    /// Computes bitwise AND `self &= other` in place.
    pub fn intersect_with(mut self, other: BitSet)
}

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

/// Byte-swaps a 64-bit word (inline hardware `bswap` / `rev`).
@inline
pub fn bswap64(x: i64) -> i64 {
    __rt.bits_bswap64(x)
}

/// Byte-swaps the low 32 bits of `x` (inline hardware `bswap` / `rev32`).
@inline
pub fn bswap32(x: i64) -> i64 {
    __rt.bits_bswap32(x)
}

/// Byte-swaps the low 16 bits of `x`.
@inline
pub fn bswap16(x: i64) -> i64 {
    __rt.bits_bswap16(x)
}

/// Counts trailing zero bits in `x` (inline `tzcnt` / `rbit+clz`; returns 64 for 0).
@inline
pub fn ctz(x: i64) -> i64 {
    __rt.math_ctz(x)
}

/// Counts leading zero bits in `x` (inline `lzcnt` / `clz`; returns 64 for 0).
@inline
pub fn clz(x: i64) -> i64 {
    __rt.math_clz(x)
}

/// Counts set bits in `x` (inline hardware `popcnt` / `cnt`).
@inline
pub fn popcnt(x: i64) -> i64 {
    __rt.math_popcnt(x)
}

/// Rotates 64-bit `x` left by `n` bits (inline `rol` / `ror`).
@inline
pub fn rotl(x: i64, n: i64) -> i64 {
    __rt.math_rotl(x, n)
}

/// Rotates 64-bit `x` right by `n` bits (inline `ror`).
@inline
pub fn rotr(x: i64, n: i64) -> i64 {
    __rt.math_rotr(x, n)
}

/// Clears the lowest set bit (`x & (x - 1)` — single `blsr` instruction on BMI1).
@inline
pub fn blsr(x: i64) -> i64 {
    x & (x - 1)
}

/// Isolates the lowest set bit (`x & -x` — single `blsi` instruction on BMI1).
@inline
pub fn blsi(x: i64) -> i64 {
    x & (0 - x)
}

/// Unsigned logical right shift of 64-bit `x` by `n` bits (`lshr i64`).
@inline
pub fn lshr(x: i64, n: i64) -> i64 {
    __rt.bits_lshr(x, n)
}

/// Wrapping 64-bit integer addition (never traps even in checked debug mode).
@inline
pub fn add_wrap(a: i64, b: i64) -> i64 {
    __rt.bits_add_wrap(a, b)
}

/// Wrapping 64-bit integer subtraction (never traps even in checked debug mode).
@inline
pub fn sub_wrap(a: i64, b: i64) -> i64 {
    __rt.bits_sub_wrap(a, b)
}

/// Wrapping 64-bit integer multiplication (low 64 bits of `a * b`).
@inline
pub fn mul_wrap(a: i64, b: i64) -> i64 {
    __rt.bits_mul_wrap(a, b)
}

/// High 64 bits of unsigned 64x64->128-bit product `(u64(a) * u64(b)) >> 64` (hardware `mulx`/`umulh`).
@inline
pub fn mul_u128_hi(a: i64, b: i64) -> i64 {
    __rt.bits_mul_u128_hi(a, b)
}

/// Unsigned 64-bit less-than comparison (`icmp ult`).
@inline
pub fn ult(a: i64, b: i64) -> bool {
    __rt.bits_ult(a, b)
}

/// Unsigned 64-bit less-than-or-equal comparison (`icmp ule`).
@inline
pub fn ule(a: i64, b: i64) -> bool {
    __rt.bits_ule(a, b)
}

/// Unsigned 64-bit greater-than comparison (`icmp ugt`).
@inline
pub fn ugt(a: i64, b: i64) -> bool {
    __rt.bits_ugt(a, b)
}

/// Unsigned 64-bit greater-than-or-equal comparison (`icmp uge`).
@inline
pub fn uge(a: i64, b: i64) -> bool {
    __rt.bits_uge(a, b)
}

/// Unsigned 64-bit division (`udiv i64`).
@inline
pub fn udiv(a: i64, b: i64) -> i64 {
    __rt.bits_udiv(a, b)
}

/// Unsigned 64-bit remainder (`urem i64`).
@inline
pub fn urem(a: i64, b: i64) -> i64 {
    __rt.bits_urem(a, b)
}

/// Rotates the low 32 bits of `x` left by `n` bits.
@inline
pub fn rotl32(x: i64, n: i64) -> i64 {
    __rt.bits_rotl32(x, n)
}

/// Rotates the low 32 bits of `x` right by `n` bits.
@inline
pub fn rotr32(x: i64, n: i64) -> i64 {
    __rt.bits_rotr32(x, n)
}
