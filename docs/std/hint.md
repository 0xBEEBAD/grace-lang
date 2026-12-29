# `std.hint`

```grace
use std.hint
```

Grace Optimizer & Hardware Execution Hints (`std.hint`).

Zero-cost LLVM intrinsics for branch prediction, invariant propagation,
software cache prefetching, and benchmark barrier fencing.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/hint.grace)

## Functions

### `likely` · [L8](https://github.com/egoist/grace/blob/master/std/hint.grace#L8)

```grace
pub fn likely(cond: bool) -> bool
```

Marks `cond` as expected to be `true` (`@llvm.expect.i1` + `!prof !1`).

### `unlikely` · [L14](https://github.com/egoist/grace/blob/master/std/hint.grace#L14)

```grace
pub fn unlikely(cond: bool) -> bool
```

Marks `cond` as expected to be `false` (`@llvm.expect.i1` + `!prof !0`).

### `assume` · [L20](https://github.com/egoist/grace/blob/master/std/hint.grace#L20)

```grace
pub fn assume(cond: bool)
```

Informs the LLVM optimizer that `cond` is guaranteed true (`@llvm.assume`).

### `black_box` · [L26](https://github.com/egoist/grace/blob/master/std/hint.grace#L26)

```grace
pub fn black_box(x: i64) -> i64
```

Prevents the optimizer from constant-folding or eliminating `x` in benchmarks.

### `prefetch_read` · [L32](https://github.com/egoist/grace/blob/master/std/hint.grace#L32)

```grace
pub fn prefetch_read(buf: Bytes, off: i64)
```

Issues a non-faulting read cache prefetch for `buf` at byte offset `off`.

### `prefetch_write` · [L38](https://github.com/egoist/grace/blob/master/std/hint.grace#L38)

```grace
pub fn prefetch_write(buf: Bytes, off: i64)
```

Issues a non-faulting write cache prefetch for `buf` at byte offset `off`.

### `prefetch_vec_f32` · [L44](https://github.com/egoist/grace/blob/master/std/hint.grace#L44)

```grace
pub fn prefetch_vec_f32(v: Vec[f32], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[f32]` at element index `idx`.

### `prefetch_vec_u32` · [L50](https://github.com/egoist/grace/blob/master/std/hint.grace#L50)

```grace
pub fn prefetch_vec_u32(v: Vec[u32], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[u32]` at element index `idx`.

### `prefetch_vec_i64` · [L56](https://github.com/egoist/grace/blob/master/std/hint.grace#L56)

```grace
pub fn prefetch_vec_i64(v: Vec[i64], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[i64]` at element index `idx`.

### `spin_loop` · [L62](https://github.com/egoist/grace/blob/master/std/hint.grace#L62)

```grace
pub fn spin_loop()
```

Signals a busy-wait spin loop iteration.

