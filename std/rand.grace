//! Grace Fast Deterministic PRNG (`std.rand`).
//!
//! - `splitmix64`: stateless 64-bit mixer and seeder
//! - `Rng`: Xoshiro256++ 256-bit state generator (`Rng.seeded(seed)`, `Rng.from_entropy()`, `next_i64`, `range`, `fill_bytes`)
//! - Floating-point & distribution helpers: `next_f64`, `next_bool`, `range_f64`, `next_gaussian`, `shuffle_vec`

use std.bits
use std.crypto
use std.math

/// Deterministic Xoshiro256++ 256-bit pseudorandom number generator (RAII-freed at scope exit).
pub struct Rng

impl Rng {
    /// Creates a new generator seeded deterministically via SplitMix64 from `seed`.
    pub fn seeded(seed: i64) -> Rng
    /// Seeds Xoshiro256++ from the OS. Use `std.crypto.random_bytes` directly for secrets.
    pub fn from_entropy() -> Rng {
        let b = crypto.random_bytes(8)
        Rng.seeded(b.read_u64_le(0))
    }
    /// Advances the state and returns the next 64-bit pseudorandom integer.
    pub fn next_i64(mut self) -> i64
    /// Returns a uniformly distributed integer in the half-open interval `[lo, hi)`.
    pub fn range(mut self, lo: i64, hi: i64) -> i64
    /// Fills `buf` with pseudorandom bytes.
    pub fn fill_bytes(mut self, mut buf: Bytes)
}

/// Pure SplitMix64 hash/step function (stateless 64-bit bijection).
@inline
pub fn splitmix64(x: i64) -> i64 {
    let z = bits.add_wrap(x, 0x9E3779B97F4A7C15)
    let a = bits.mul_wrap(z ^ bits.lshr(z, 30), 0xBF58476D1CE4E5B9)
    let b = bits.mul_wrap(a ^ bits.lshr(a, 27), 0x94D049BB133111EB)
    b ^ bits.lshr(b, 31)
}

/// Returns a uniformly distributed `f64` in the half-open interval `[0.0, 1.0)` with 53-bit precision.
@inline
pub fn next_f64(mut rng: Rng) -> f64 {
    let u = bits.lshr(rng.next_i64(), 11)
    (u as f64) * 1.1102230246251565e-16
}

/// Returns a uniformly distributed random `bool`.
@inline
pub fn next_bool(mut rng: Rng) -> bool {
    rng.next_i64() < 0
}

/// Samples the half-open interval `[lo, hi)`. Returns `lo` if `lo >= hi` and
/// NaN for any other interval with a nonfinite endpoint.
pub fn range_f64(mut rng: Rng, lo: f64, hi: f64) -> f64 {
    if lo >= hi {
        return lo
    }
    if !math.is_finite(lo) || !math.is_finite(hi) { return math.NAN }
    let u = next_f64(mut rng)
    let span = hi - lo
    let v = if math.is_inf(span) {
        // Opposite-sign bounds can have an unrepresentable difference.
        (1.0 - u) * lo + u * hi
    } else {
        math.fma(u, span, lo)
    }
    // Rounding can reach the excluded endpoint, even for adjacent bounds.
    if v >= hi {
        let hb = math.f64_to_bits(hi)
        if hi > 0.0 { return math.f64_from_bits(hb - 1) }
        if hi < 0.0 { return math.f64_from_bits(hb + 1) }
        return math.f64_from_bits(0x8000000000000001)
    }
    v
}

/// Returns a standard normal (`mean = 0.0`, `stddev = 1.0`) sample using the Box-Muller transform.
pub fn next_gaussian(mut rng: Rng) -> f64 {
    var u1 = next_f64(mut rng)
    while u1 <= 0.0 {
        u1 = next_f64(mut rng)
    }
    let u2 = next_f64(mut rng)
    let r = math.sqrt(-2.0 * math.log(u1))
    let theta = math.TAU * u2
    r * math.cos(theta)
}

/// Fisher-Yates in-place shuffle of `v` using deterministic `rng`.
pub fn shuffle_vec(mut v: Vec[i64], mut rng: Rng) {
    let n = v.len()
    var i = n - 1
    while i > 0 {
        let j = rng.range(0, i + 1)
        let tmp = v[i]
        v[i] = v[j]
        v[j] = tmp
        i -= 1
    }
}
