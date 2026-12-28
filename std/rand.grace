//! Grace Fast Deterministic PRNG (`std.rand`).
//!
//! - `splitmix64`: stateless 64-bit mixer & seeder (passes BigCrush)
//! - `Rng`: Xoshiro256++ 256-bit state generator (`Rng.seeded(seed)`, `next_i64`, `range`)

/// Deterministic Xoshiro256++ 256-bit pseudorandom number generator (RAII-freed at scope exit).
pub struct Rng

impl Rng {
    /// Creates a new generator seeded deterministically via SplitMix64 from `seed`.
    pub fn seeded(seed: i64) -> Rng
    /// Advances the state and returns the next 64-bit pseudorandom integer.
    pub fn next_i64(mut self) -> i64
    /// Returns a uniformly distributed integer in the half-open interval `[lo, hi)`.
    pub fn range(mut self, lo: i64, hi: i64) -> i64
    /// Fills `buf` with pseudorandom bytes.
    pub fn fill_bytes(mut self, mut buf: Bytes)
}

/// Pure SplitMix64 hash/step function (stateless 64-bit bijection).
pub fn splitmix64(x: i64) -> i64 {
    __rt.rand_splitmix64(x)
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
