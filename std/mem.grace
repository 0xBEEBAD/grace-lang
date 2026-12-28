//! Grace Memory & Region Allocation (`std.mem`).
//!
//! Grace's memory model combines deterministic RAII drop for owned containers
//! with O(1) chained-slab bump arenas (`with Arena.new() { ... }`) whose lifetime
//! is statically verified by the provenance lattice (`ref T of(arena)`).

/// Rounds `size` up to the next multiple of power-of-two `align`.
pub fn align_up(size: i64, align: i64) -> i64
    requires align > 0
{
    let mask = align - 1
    (size + mask) & ~mask
}

/// Returns `true` if `addr` is aligned to power-of-two `align`.
pub fn is_aligned(addr: i64, align: i64) -> bool
    requires align > 0
{
    (addr & (align - 1)) == 0
}

/// Returns `true` if `n` is a positive power of two.
pub fn is_power_of_two(n: i64) -> bool {
    n > 0 && (n & (n - 1)) == 0
}

/// Returns the smallest power of two >= `n` (or 1 for `n <= 1`).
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
