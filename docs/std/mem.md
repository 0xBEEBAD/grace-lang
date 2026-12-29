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

### `align_up` · [L8](https://github.com/egoist/grace/blob/master/std/mem.grace#L8)

```grace
pub fn align_up(size: i64, align: i64) -> i64
    requires align > 0
```

Rounds `size` up to the next multiple of power-of-two `align`.

### `is_aligned` · [L16](https://github.com/egoist/grace/blob/master/std/mem.grace#L16)

```grace
pub fn is_aligned(addr: i64, align: i64) -> bool
    requires align > 0
```

Returns `true` if `addr` is aligned to power-of-two `align`.

### `is_power_of_two` · [L23](https://github.com/egoist/grace/blob/master/std/mem.grace#L23)

```grace
pub fn is_power_of_two(n: i64) -> bool
```

Returns `true` if `n` is a positive power of two.

### `next_power_of_two` · [L28](https://github.com/egoist/grace/blob/master/std/mem.grace#L28)

```grace
pub fn next_power_of_two(n: i64) -> i64
```

Returns the smallest power of two >= `n` (or 1 for `n <= 1`).

