# `hint`

```grace
use hint
```

Grace Optimizer & Hardware Execution Hints (`std.hint`).

Zero-cost LLVM intrinsics for branch prediction, invariant propagation,
software cache prefetching, and benchmark barrier fencing.

## Functions

### `likely`

```grace
pub fn likely(cond: bool) -> bool
```

Marks `cond` as expected to be `true` (`@llvm.expect.i1` + `!prof !1`).

### `unlikely`

```grace
pub fn unlikely(cond: bool) -> bool
```

Marks `cond` as expected to be `false` (`@llvm.expect.i1` + `!prof !0`).

### `assume`

```grace
pub fn assume(cond: bool)
```

Informs the LLVM optimizer that `cond` is guaranteed true (`@llvm.assume`).

### `black_box`

```grace
pub fn black_box(x: i64) -> i64
```

Prevents the optimizer from constant-folding or eliminating `x` in benchmarks.

### `prefetch_read`

```grace
pub fn prefetch_read(buf: Bytes, off: i64)
```

Issues a non-faulting read cache prefetch for `buf` at byte offset `off`.

### `prefetch_write`

```grace
pub fn prefetch_write(buf: Bytes, off: i64)
```

Issues a non-faulting write cache prefetch for `buf` at byte offset `off`.

### `prefetch_vec_f32`

```grace
pub fn prefetch_vec_f32(v: Vec[f32], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[f32]` at element index `idx`.

### `prefetch_vec_u32`

```grace
pub fn prefetch_vec_u32(v: Vec[u32], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[u32]` at element index `idx`.

### `prefetch_vec_i64`

```grace
pub fn prefetch_vec_i64(v: Vec[i64], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[i64]` at element index `idx`.

### `spin_loop`

```grace
pub fn spin_loop()
```

Signals a busy-wait spin loop iteration.

