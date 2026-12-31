//! Platform-independent raw memory and unsigned arithmetic for the native runtime.
//! Addresses and integer payloads use 64-bit words on every native target.
//! These helpers run before the allocator or thread-local state is initialized.
//!
//! The compiler resolves std.rt_os to a target implementation. os_map supplies
//! zero-filled pages. A failed os_remap leaves the old mapping intact. A
//! successful os_thread_spawn calls entry(record) once on the new thread.
//! The caller retains the record, closure and TLS until os_thread_join returns.
//! Wait and wake operations use the low 32 bits of aligned 64-bit words.

use std.simd.{u8x32}

// Offsets in the shared join record. The two platform words contain stack
// mapping information on Linux or native thread handles on other systems.
pub const RT_THREAD_ID: i64 = 0
pub const RT_THREAD_CLOSURE: i64 = 8
pub const RT_THREAD_RESULT: i64 = 16
pub const RT_THREAD_OS_0: i64 = 24
pub const RT_THREAD_OS_1: i64 = 32
pub const RT_THREAD_TLS: i64 = 40

// 64-bit integer limits
pub const RT_I64_MAX: i64 = 9223372036854775807
pub const RT_I64_MIN: i64 = -9223372036854775807 - 1

// ===========================================================================
// Unsigned arithmetic (Grace `>>` is arithmetic)
// ===========================================================================

/// Logical (unsigned) right shift of 64-bit `x` by `k` bits.
@inline
pub fn rt_u64_shr(x: i64, k: i64) -> i64 {
    if k <= 0 { return x }
    if k >= 64 { return 0 }
    __rt.bits_lshr(x, k)
}

/// Unsigned 64-bit `<`.
@inline
pub fn rt_u64_lt(a: i64, b: i64) -> bool {
    (a ^ RT_I64_MIN) < (b ^ RT_I64_MIN)
}

/// Unsigned 64-bit `<=`.
pub fn rt_u64_le(a: i64, b: i64) -> bool {
    (a ^ RT_I64_MIN) <= (b ^ RT_I64_MIN)
}

/// Unsigned 64-bit `>`.
pub fn rt_u64_gt(a: i64, b: i64) -> bool {
    (a ^ RT_I64_MIN) > (b ^ RT_I64_MIN)
}

/// Unsigned 64-bit `>=`.
pub fn rt_u64_ge(a: i64, b: i64) -> bool {
    (a ^ RT_I64_MIN) >= (b ^ RT_I64_MIN)
}

/// Exact unsigned 64-bit division `n / d` (`d != 0`).
pub fn rt_u64_div(n: i64, d: i64) -> i64 {
    if d == 0 { return 0 }
    if d < 0 {
        if rt_u64_ge(n, d) { return 1 }
        return 0
    }
    if n >= 0 {
        return n / d
    }
    let half = rt_u64_shr(n, 1)
    var q: i64 = (half / d) << 1
    let r = n - q * d
    if rt_u64_ge(r, d) {
        q += 1
    }
    q
}

/// Exact unsigned 64-bit remainder `n % d` (`d != 0`).
pub fn rt_u64_rem(n: i64, d: i64) -> i64 {
    if d == 0 { return 0 }
    if d < 0 {
        if rt_u64_ge(n, d) { return n - d }
        return n
    }
    if n >= 0 {
        return n % d
    }
    let half = rt_u64_shr(n, 1)
    let q = (half / d) << 1
    var r: i64 = n - q * d
    if rt_u64_ge(r, d) {
        r -= d
    }
    r
}

// Compare and search raw bytes, using whole words only where safe.
pub const RT_SWAR_ONES: i64 = 0x0101010101010101
pub const RT_SWAR_HI1: i64 = 0x8080808080808080

const RT_SWAR_LO7: i64 = 0x7F7F7F7F7F7F7F7F

/// One high bit per matching byte. Unlike the first-hit subtraction trick
/// used by memchr, each lane must be exact for popcount and table probes.
@inline
pub fn rt_eq_mask8(word: i64, broadcast: i64) -> i64 {
    let x = word ^ broadcast
    let nonzero = ((x & RT_SWAR_LO7) + RT_SWAR_LO7) | x
    (~nonzero) & RT_SWAR_HI1
}

pub fn rt_count_byte(ptr: i64, len: i64, needle: i64) -> i64 {
    if ptr == 0 || len <= 0 { return 0 }
    let byte = needle & 255
    let broadcast = byte * RT_SWAR_ONES
    var count = 0
    var i = 0
    while i + 8 <= len {
        count += __cpu.popcnt(rt_eq_mask8(__mem.load_i64(ptr, i), broadcast))
        i += 8
    }
    while i < len {
        if __mem.load_u8(ptr, i) == byte { count += 1 }
        i += 1
    }
    count
}

/// Returns the byte length of NUL-terminated string `s` (0 if `s == 0`).
/// Uses a page-safe unaligned 32-byte AVX2 head load for short strings, then
/// 32-byte aligned 256-bit SIMD scans so loads never cross an unmapped page.
@hot
@hot
pub fn rt_cstr_len(s: i64) -> i64 {
    if s == 0 { return 0 }
    var p: i64 = s
    let vz = u8x32.zero()
    if (p & 4095) <= 4064 {
        let m0 = __mem.load_u8x32(p, 0).eq(vz).bitmask()
        if m0 != 0 { return __cpu.ctz(m0) }
        p = (p + 32) & (~31)
    } else {
        while (p & 31) != 0 {
            if __mem.load_u8(p, 0) == 0 { return p - s }
            p += 1
        }
    }
    while (p & 127) != 0 {
        let m = __mem.load_u8x32(p, 0).eq(vz).bitmask()
        if m != 0 { return (p - s) + __cpu.ctz(m) }
        p += 32
    }
    // 128-byte aligned 4x unrolled AVX2/SIMD scan (never crosses a 4096B page!)
    while true {
        let v0 = __mem.load_u8x32(p, 0)
        let v1 = __mem.load_u8x32(p, 32)
        let v2 = __mem.load_u8x32(p, 64)
        let v3 = __mem.load_u8x32(p, 96)
        let mn = v0.min(v1).min(v2.min(v3))
        if mn.eq(vz).bitmask() != 0 {
            let m0 = v0.eq(vz).bitmask()
            if m0 != 0 { return (p - s) + __cpu.ctz(m0) }
            let m1 = v1.eq(vz).bitmask()
            if m1 != 0 { return (p - s) + 32 + __cpu.ctz(m1) }
            let m2 = v2.eq(vz).bitmask()
            if m2 != 0 { return (p - s) + 64 + __cpu.ctz(m2) }
            return (p - s) + 96 + __cpu.ctz(v3.eq(vz).bitmask())
        }
        p += 128
    }
    0
}

/// Lexicographically compares `len` unsigned bytes at `a` and `b`.
/// Returns `< 0`, `0`, or `> 0`.
pub fn rt_memcmp(a: i64, b: i64, len: i64) -> i64 {
    if len <= 0 || a == b { return 0 }
    var i: i64 = 0
    while i + 8 <= len {
        let wa = __mem.load_i64(a, i)
        let wb = __mem.load_i64(b, i)
        if wa != wb {
            let bi = __cpu.ctz(wa ^ wb) >> 3
            return __mem.load_u8(a, i + bi) - __mem.load_u8(b, i + bi)
        }
        i += 8
    }
    while i < len {
        let ba = __mem.load_u8(a, i)
        let bb = __mem.load_u8(b, i)
        if ba != bb { return ba - bb }
        i += 1
    }
    0
}

/// Scans `[buf .. buf + len)` for the first byte equal to `needle & 0xFF`.
/// Returns the matching byte address (`buf + idx`) or `0` if not found.
pub fn rt_memchr(buf: i64, needle: i64, len: i64) -> i64 {
    if buf == 0 || len <= 0 { return 0 }
    let nb = needle & 0xFF
    let mask = nb * RT_SWAR_ONES
    var i: i64 = 0
    while i + 8 <= len {
        let w = __mem.load_i64(buf, i)
        let x = w ^ mask
        let z = (x - RT_SWAR_ONES) & (~x) & RT_SWAR_HI1
        if z != 0 {
            return buf + i + (__cpu.ctz(z) >> 3)
        }
        i += 8
    }
    while i < len {
        if __mem.load_u8(buf, i) == nb {
            return buf + i
        }
        i += 1
    }
    0
}
