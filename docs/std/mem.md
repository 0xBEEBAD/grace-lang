# `std.mem`

```grace
use std.mem
```

Grace Memory & Region Allocation (`std.mem`).

Grace's memory model combines deterministic RAII drop for owned containers
with O(1) chained-slab bump arenas (`with Arena.new() { ... }`) whose lifetime
is statically verified by the provenance lattice (`ref T of(arena)`).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/mem.grace)

## Functions

### `align_up` · [L9](https://github.com/egoist/grace/blob/master/std/mem.grace#L9)

```grace
pub fn align_up(size: i64, align: i64) -> i64
    requires align > 0
```

Rounds `size` up to the next multiple of power-of-two `align`.

### `align_down` · [L18](https://github.com/egoist/grace/blob/master/std/mem.grace#L18)

```grace
pub fn align_down(v: i64, align: i64) -> i64
    requires align > 0
```

Rounds `v` down to the previous multiple of power-of-two `align`.

### `padding_for` · [L26](https://github.com/egoist/grace/blob/master/std/mem.grace#L26)

```grace
pub fn padding_for(v: i64, align: i64) -> i64
    requires align > 0
```

Returns the number of padding bytes (`0..align-1`) required to align `v` up to power-of-two `align`.

### `is_aligned` · [L35](https://github.com/egoist/grace/blob/master/std/mem.grace#L35)

```grace
pub fn is_aligned(addr: i64, align: i64) -> bool
    requires align > 0
```

Returns `true` if `addr` is aligned to power-of-two `align`.

### `is_power_of_two` · [L43](https://github.com/egoist/grace/blob/master/std/mem.grace#L43)

```grace
pub fn is_power_of_two(n: i64) -> bool
```

Returns `true` if `n` is a positive power of two.

### `next_power_of_two` · [L49](https://github.com/egoist/grace/blob/master/std/mem.grace#L49)

```grace
pub fn next_power_of_two(n: i64) -> i64
```

Returns the smallest power of two >= `n` (or 1 for `n <= 1`).

### `min_i64` · [L65](https://github.com/egoist/grace/blob/master/std/mem.grace#L65)

```grace
pub fn min_i64(a: i64, b: i64) -> i64
```

Returns the smaller of `a` and `b`.

### `max_i64` · [L71](https://github.com/egoist/grace/blob/master/std/mem.grace#L71)

```grace
pub fn max_i64(a: i64, b: i64) -> i64
```

Returns the larger of `a` and `b`.

### `clamp_i64` · [L77](https://github.com/egoist/grace/blob/master/std/mem.grace#L77)

```grace
pub fn clamp_i64(x: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi
```

Clamps `x` into the closed interval `[lo, hi]`.

### `kb` · [L91](https://github.com/egoist/grace/blob/master/std/mem.grace#L91)

```grace
pub fn kb(n: i64) -> i64
```

Converts `n` kibibytes (`KiB`) to bytes (`n * 1024`).

### `mb` · [L97](https://github.com/egoist/grace/blob/master/std/mem.grace#L97)

```grace
pub fn mb(n: i64) -> i64
```

Converts `n` mebibytes (`MiB`) to bytes (`n * 1024 * 1024`).

### `gb` · [L103](https://github.com/egoist/grace/blob/master/std/mem.grace#L103)

```grace
pub fn gb(n: i64) -> i64
```

Converts `n` gibibytes (`GiB`) to bytes (`n * 1024 * 1024 * 1024`).

