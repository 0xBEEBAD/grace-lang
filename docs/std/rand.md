# `std.rand`

```grace
use std.rand
```

Grace Fast Deterministic PRNG (`std.rand`).

- `splitmix64`: stateless 64-bit mixer & seeder (passes BigCrush)
- `Rng`: Xoshiro256++ 256-bit state generator (`Rng.seeded(seed)`, `next_i64`, `range`)

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/rand.grace)

## Types & Structs

### `Rng` · [L7](https://github.com/egoist/grace/blob/master/std/rand.grace#L7)

```grace
pub struct Rng
```

Deterministic Xoshiro256++ 256-bit pseudorandom number generator (RAII-freed at scope exit).

## Functions

### `splitmix64` · [L21](https://github.com/egoist/grace/blob/master/std/rand.grace#L21)

```grace
pub fn splitmix64(x: i64) -> i64
```

Pure SplitMix64 hash/step function (stateless 64-bit bijection).

### `shuffle_vec` · [L26](https://github.com/egoist/grace/blob/master/std/rand.grace#L26)

```grace
pub fn shuffle_vec(mut v: Vec[i64], mut rng: Rng)
```

Fisher-Yates in-place shuffle of `v` using deterministic `rng`.

## Methods

### `Rng.seeded` · [L11](https://github.com/egoist/grace/blob/master/std/rand.grace#L11)

```grace
pub fn seeded(seed: i64) -> Rng
```

Creates a new generator seeded deterministically via SplitMix64 from `seed`.

### `Rng.next_i64` · [L13](https://github.com/egoist/grace/blob/master/std/rand.grace#L13)

```grace
pub fn next_i64(mut self) -> i64
```

Advances the state and returns the next 64-bit pseudorandom integer.

### `Rng.range` · [L15](https://github.com/egoist/grace/blob/master/std/rand.grace#L15)

```grace
pub fn range(mut self, lo: i64, hi: i64) -> i64
```

Returns a uniformly distributed integer in the half-open interval `[lo, hi)`.

### `Rng.fill_bytes` · [L17](https://github.com/egoist/grace/blob/master/std/rand.grace#L17)

```grace
pub fn fill_bytes(mut self, mut buf: Bytes)
```

Fills `buf` with pseudorandom bytes.

