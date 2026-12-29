# `std.test`

```grace
use std.test
```

Grace Testing & Assertion Utilities (`std.test`).

Zero-dependency assertion helpers for native `test "..." { ... }` blocks executed via `grace test`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/test.grace)

## Functions

### `assert_eq` · [L6](https://github.com/egoist/grace/blob/master/std/test.grace#L6)

```grace
pub fn assert_eq(actual: i64, expected: i64)
```

Traps with an assertion failure if `actual != expected`.

### `assert_ne` · [L11](https://github.com/egoist/grace/blob/master/std/test.grace#L11)

```grace
pub fn assert_ne(actual: i64, unexpected: i64)
```

Traps with an assertion failure if `actual == unexpected`.

### `assert_lt` · [L16](https://github.com/egoist/grace/blob/master/std/test.grace#L16)

```grace
pub fn assert_lt(a: i64, b: i64)
```

Traps with an assertion failure unless `a < b`.

### `assert_le` · [L21](https://github.com/egoist/grace/blob/master/std/test.grace#L21)

```grace
pub fn assert_le(a: i64, b: i64)
```

Traps with an assertion failure unless `a <= b`.

### `assert_true` · [L26](https://github.com/egoist/grace/blob/master/std/test.grace#L26)

```grace
pub fn assert_true(cond: bool)
```

Traps with an assertion failure unless `cond` is `true`.

### `assert_false` · [L31](https://github.com/egoist/grace/blob/master/std/test.grace#L31)

```grace
pub fn assert_false(cond: bool)
```

Traps with an assertion failure unless `cond` is `false`.

