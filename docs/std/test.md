# `std.test`

```grace
use std.test
```

Grace Testing & Assertion Utilities (`std.test`).

Assertion helpers for native `test "..." { ... }` blocks executed via `grace test`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/test.grace)

## Functions

### `assert_eq` · [L9](https://github.com/egoist/grace/blob/master/std/test.grace#L9)

```grace
pub fn assert_eq(actual: i64, expected: i64)
```

Traps with an assertion failure if `actual != expected`.

### `assert_ne` · [L14](https://github.com/egoist/grace/blob/master/std/test.grace#L14)

```grace
pub fn assert_ne(actual: i64, unexpected: i64)
```

Traps with an assertion failure if `actual == unexpected`.

### `assert_lt` · [L19](https://github.com/egoist/grace/blob/master/std/test.grace#L19)

```grace
pub fn assert_lt(a: i64, b: i64)
```

Traps with an assertion failure unless `a < b`.

### `assert_le` · [L24](https://github.com/egoist/grace/blob/master/std/test.grace#L24)

```grace
pub fn assert_le(a: i64, b: i64)
```

Traps with an assertion failure unless `a <= b`.

### `assert_gt` · [L29](https://github.com/egoist/grace/blob/master/std/test.grace#L29)

```grace
pub fn assert_gt(a: i64, b: i64)
```

Traps with an assertion failure unless `a > b`.

### `assert_ge` · [L34](https://github.com/egoist/grace/blob/master/std/test.grace#L34)

```grace
pub fn assert_ge(a: i64, b: i64)
```

Traps with an assertion failure unless `a >= b`.

### `assert_true` · [L39](https://github.com/egoist/grace/blob/master/std/test.grace#L39)

```grace
pub fn assert_true(cond: bool)
```

Traps with an assertion failure unless `cond` is `true`.

### `assert_false` · [L44](https://github.com/egoist/grace/blob/master/std/test.grace#L44)

```grace
pub fn assert_false(cond: bool)
```

Traps with an assertion failure unless `cond` is `false`.

### `assert_eq_str` · [L49](https://github.com/egoist/grace/blob/master/std/test.grace#L49)

```grace
pub fn assert_eq_str(actual: str, expected: str)
```

Traps with an assertion failure unless `actual` equals `expected` byte-for-byte.

### `assert_ne_str` · [L54](https://github.com/egoist/grace/blob/master/std/test.grace#L54)

```grace
pub fn assert_ne_str(actual: str, unexpected: str)
```

Traps with an assertion failure if `actual` equals `unexpected`.

### `assert_approx_f64` · [L60](https://github.com/egoist/grace/blob/master/std/test.grace#L60)

```grace
pub fn assert_approx_f64(a: f64, b: f64, eps: f64)
```

Accepts exact equality or finite values within absolute tolerance `eps`.
NaNs and negative tolerances always fail.

### `assert_eq_bytes` · [L66](https://github.com/egoist/grace/blob/master/std/test.grace#L66)

```grace
pub fn assert_eq_bytes(a: Bytes, b: Bytes)
```

Traps with an assertion failure unless byte buffers `a` and `b` have identical contents.

### `assert_contains` · [L71](https://github.com/egoist/grace/blob/master/std/test.grace#L71)

```grace
pub fn assert_contains(haystack: str, needle: str)
```

Traps with an assertion failure unless `haystack` contains substring `needle`.

