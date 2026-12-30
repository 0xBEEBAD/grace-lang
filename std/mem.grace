//! Grace Memory & Region Allocation (`std.mem`).
//!
//! Grace's memory model combines deterministic RAII drop for owned containers
//! with O(1) chained-slab bump arenas (`with Arena.new() { ... }`) whose lifetime
//! is statically verified by the provenance lattice (`ref T of(arena)`).

/// Rounds `size` up to the next multiple of power-of-two `align`.
@inline
pub fn align_up(size: i64, align: i64) -> i64
    requires align > 0
{
    let mask = align - 1
    (size + mask) & ~mask
}

/// Rounds `v` down to the previous multiple of power-of-two `align`.
@inline
pub fn align_down(v: i64, align: i64) -> i64
    requires align > 0
{
    v & ~(align - 1)
}

/// Returns the number of padding bytes (`0..align-1`) required to align `v` up to power-of-two `align`.
@inline
pub fn padding_for(v: i64, align: i64) -> i64
    requires align > 0
{
    let mask = align - 1
    (align - (v & mask)) & mask
}

/// Returns `true` if `addr` is aligned to power-of-two `align`.
@inline
pub fn is_aligned(addr: i64, align: i64) -> bool
    requires align > 0
{
    (addr & (align - 1)) == 0
}

/// Returns `true` if `n` is a positive power of two.
@inline
pub fn is_power_of_two(n: i64) -> bool {
    n > 0 && (n & (n - 1)) == 0
}

/// Returns the smallest power of two >= `n` (or 1 for `n <= 1`).
@inline
pub fn next_power_of_two(n: i64) -> i64 {
    if n <= 1 {
        return 1
    }
    var v = n - 1
    v = v | (v >> 1)
    v = v | (v >> 2)
    v = v | (v >> 4)
    v = v | (v >> 8)
    v = v | (v >> 16)
    v = v | (v >> 32)
    v + 1
}

/// Returns the smaller of `a` and `b`.
@inline
pub fn min_i64(a: i64, b: i64) -> i64 {
    if a < b { a } else { b }
}

/// Returns the larger of `a` and `b`.
@inline
pub fn max_i64(a: i64, b: i64) -> i64 {
    if a > b { a } else { b }
}

/// Clamps `x` into the closed interval `[lo, hi]`.
@inline
pub fn clamp_i64(x: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi
{
    if x < lo {
        lo
    } else if x > hi {
        hi
    } else {
        x
    }
}

/// Converts `n` kibibytes (`KiB`) to bytes (`n * 1024`).
@inline
pub fn kb(n: i64) -> i64 {
    n * 1024
}

/// Converts `n` mebibytes (`MiB`) to bytes (`n * 1024 * 1024`).
@inline
pub fn mb(n: i64) -> i64 {
    n * 1048576
}

/// Converts `n` gibibytes (`GiB`) to bytes (`n * 1024 * 1024 * 1024`).
@inline
pub fn gb(n: i64) -> i64 {
    n * 1073741824
}
