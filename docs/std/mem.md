# `mem`

```grace
use mem
```

Grace Memory & Region Allocation (`std.mem`).

Grace's memory model combines deterministic RAII drop for owned containers
with O(1) chained-slab bump arenas (`with Arena.new() { ... }`) whose lifetime
is statically verified by the provenance lattice (`ref T of(arena)`).

## Functions

### `align_up`

```grace
pub fn align_up(size: i64, align: i64) -> i64
    requires align > 0
```

Rounds `size` up to the next multiple of power-of-two `align`.

### `is_aligned`

```grace
pub fn is_aligned(addr: i64, align: i64) -> bool
    requires align > 0
```

Returns `true` if `addr` is aligned to power-of-two `align`.

### `is_power_of_two`

```grace
pub fn is_power_of_two(n: i64) -> bool
```

Returns `true` if `n` is a positive power of two.

### `next_power_of_two`

```grace
pub fn next_power_of_two(n: i64) -> i64
```

Returns the smallest power of two >= `n` (or 1 for `n <= 1`).

