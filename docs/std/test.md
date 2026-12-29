# `test`

```grace
use test
```

Grace Testing & Assertion Utilities (`std.test`).

Zero-dependency assertion helpers for native `test "..." { ... }` blocks executed via `grace test`.

## Functions

### `assert_eq`

```grace
pub fn assert_eq(actual: i64, expected: i64)
```

Traps with an assertion failure if `actual != expected`.

### `assert_ne`

```grace
pub fn assert_ne(actual: i64, unexpected: i64)
```

Traps with an assertion failure if `actual == unexpected`.

### `assert_lt`

```grace
pub fn assert_lt(a: i64, b: i64)
```

Traps with an assertion failure unless `a < b`.

### `assert_le`

```grace
pub fn assert_le(a: i64, b: i64)
```

Traps with an assertion failure unless `a <= b`.

### `assert_true`

```grace
pub fn assert_true(cond: bool)
```

Traps with an assertion failure unless `cond` is `true`.

### `assert_false`

```grace
pub fn assert_false(cond: bool)
```

Traps with an assertion failure unless `cond` is `false`.

