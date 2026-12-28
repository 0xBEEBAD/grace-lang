//! Grace Fast Deterministic PRNG (`std.rand`).
//!
//! - `splitmix64`: stateless 64-bit mixer & seeder (passes BigCrush)
//! - `Rng`: Xoshiro256++ 256-bit state generator (`Rng.seeded(seed)`, `next_i64`, `range`, `shuffle`)

/// Pure SplitMix64 hash/step function (stateless 64-bit bijection).
pub fn splitmix64(x: i64) -> i64 {
    rand.splitmix64(x)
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
