# `std.rand`

```grace
use std.rand
```

Grace Fast Deterministic PRNG (`std.rand`).

- `splitmix64`: stateless 64-bit mixer and seeder
- `Rng`: Xoshiro256++ 256-bit state generator (`Rng.seeded(seed)`, `Rng.from_entropy()`, `next_i64`, `range`, `fill_bytes`)
- Floating-point & distribution helpers: `next_f64`, `next_bool`, `range_f64`, `next_gaussian`, `shuffle_vec`

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/rand.grace)

## Types & Structs

### `Rng` · [L12](https://github.com/egoist/grace/blob/master/std/rand.grace#L12)

```grace
pub struct Rng
```

Deterministic Xoshiro256++ 256-bit pseudorandom number generator (RAII-freed at scope exit).

## Functions

### `splitmix64` · [L32](https://github.com/egoist/grace/blob/master/std/rand.grace#L32)

```grace
pub fn splitmix64(x: i64) -> i64
```

Pure SplitMix64 hash/step function (stateless 64-bit bijection).

### `next_f64` · [L41](https://github.com/egoist/grace/blob/master/std/rand.grace#L41)

```grace
pub fn next_f64(mut rng: Rng) -> f64
```

Returns a uniformly distributed `f64` in the half-open interval `[0.0, 1.0)` with 53-bit precision.

### `next_bool` · [L48](https://github.com/egoist/grace/blob/master/std/rand.grace#L48)

```grace
pub fn next_bool(mut rng: Rng) -> bool
```

Returns a uniformly distributed random `bool`.

### `range_f64` · [L54](https://github.com/egoist/grace/blob/master/std/rand.grace#L54)

```grace
pub fn range_f64(mut rng: Rng, lo: f64, hi: f64) -> f64
```

Samples the half-open interval `[lo, hi)`. Returns `lo` if `lo >= hi` and
NaN for any other interval with a nonfinite endpoint.

### `next_gaussian` · [L78](https://github.com/egoist/grace/blob/master/std/rand.grace#L78)

```grace
pub fn next_gaussian(mut rng: Rng) -> f64
```

Returns a standard normal (`mean = 0.0`, `stddev = 1.0`) sample using the Box-Muller transform.

### `shuffle_vec` · [L90](https://github.com/egoist/grace/blob/master/std/rand.grace#L90)

```grace
pub fn shuffle_vec(mut v: Vec[i64], mut rng: Rng)
```

Fisher-Yates in-place shuffle of `v` using deterministic `rng`.

## Methods

### `Rng.seeded` · [L16](https://github.com/egoist/grace/blob/master/std/rand.grace#L16)

```grace
pub fn seeded(seed: i64) -> Rng
```

Creates a new generator seeded deterministically via SplitMix64 from `seed`.

### `Rng.from_entropy` · [L18](https://github.com/egoist/grace/blob/master/std/rand.grace#L18)

```grace
pub fn from_entropy() -> Rng
```

Seeds Xoshiro256++ from the OS. Use `std.crypto.random_bytes` directly for secrets.

### `Rng.next_i64` · [L23](https://github.com/egoist/grace/blob/master/std/rand.grace#L23)

```grace
pub fn next_i64(mut self) -> i64
```

Advances the state and returns the next 64-bit pseudorandom integer.

### `Rng.range` · [L25](https://github.com/egoist/grace/blob/master/std/rand.grace#L25)

```grace
pub fn range(mut self, lo: i64, hi: i64) -> i64
```

Returns a uniformly distributed integer in the half-open interval `[lo, hi)`.

### `Rng.fill_bytes` · [L27](https://github.com/egoist/grace/blob/master/std/rand.grace#L27)

```grace
pub fn fill_bytes(mut self, mut buf: Bytes)
```

Fills `buf` with pseudorandom bytes.

