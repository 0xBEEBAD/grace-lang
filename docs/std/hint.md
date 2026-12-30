# `std.hint`

```grace
use std.hint
```

Optimization and hardware hints for native Grace and WebAssembly.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/hint.grace)

## Functions

### `likely` · [L6](https://github.com/egoist/grace/blob/master/std/hint.grace#L6)

```grace
pub fn likely(cond: bool) -> bool
```

Returns `cond` unchanged. A branch using this result favors the true
path when the compiler lays out basic blocks.

### `unlikely` · [L12](https://github.com/egoist/grace/blob/master/std/hint.grace#L12)

```grace
pub fn unlikely(cond: bool) -> bool
```

Returns `cond` unchanged and favors the false path for branch layout.

### `assume` · [L20](https://github.com/egoist/grace/blob/master/std/hint.grace#L20)

```grace
pub fn assume(cond: bool)
```

States that `cond` is always true here. Development builds trap on false.
Optimized builds may remove the check and simplify subsequent tests using
this guarantee. Validate untrusted inputs separately before using assume.

### `black_box` · [L29](https://github.com/egoist/grace/blob/master/std/hint.grace#L29)

```grace
pub fn black_box(x: i64) -> i64
```

Returns `x` while keeping its value opaque to the Grace optimizer. Use
`black_box(input)` to hide a known benchmark input, or wrap a computation
to retain it even when its result is unused. This is a compiler hint,
with no hardware memory fence or guarantee about a downstream Wasm JIT.

### `prefetch_read` · [L35](https://github.com/egoist/grace/blob/master/std/hint.grace#L35)

```grace
pub fn prefetch_read(buf: Bytes, off: i64)
```

Issues a non-faulting read cache prefetch for `buf` at byte offset `off`.

### `prefetch_write` · [L41](https://github.com/egoist/grace/blob/master/std/hint.grace#L41)

```grace
pub fn prefetch_write(buf: Bytes, off: i64)
```

Issues a non-faulting write cache prefetch for `buf` at byte offset `off`.

### `prefetch_vec_f32` · [L47](https://github.com/egoist/grace/blob/master/std/hint.grace#L47)

```grace
pub fn prefetch_vec_f32(v: Vec[f32], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[f32]` at element index `idx`.

### `prefetch_vec_u32` · [L53](https://github.com/egoist/grace/blob/master/std/hint.grace#L53)

```grace
pub fn prefetch_vec_u32(v: Vec[u32], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[u32]` at element index `idx`.

### `prefetch_vec_i64` · [L59](https://github.com/egoist/grace/blob/master/std/hint.grace#L59)

```grace
pub fn prefetch_vec_i64(v: Vec[i64], idx: i64)
```

Issues a non-faulting read cache prefetch for `Vec[i64]` at element index `idx`.

### `spin_loop` · [L65](https://github.com/egoist/grace/blob/master/std/hint.grace#L65)

```grace
pub fn spin_loop()
```

Signals a busy-wait spin loop iteration.

