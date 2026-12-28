//! Grace Testing & Assertion Utilities (`std.test`).
//!
//! Zero-dependency assertion helpers for native `test "..." { ... }` blocks executed via `grace test`.

/// Traps with an assertion failure if `actual != expected`.
pub fn assert_eq(actual: i64, expected: i64) {
    assert actual == expected
}

/// Traps with an assertion failure if `actual == unexpected`.
pub fn assert_ne(actual: i64, unexpected: i64) {
    assert actual != unexpected
}

/// Traps with an assertion failure unless `a < b`.
pub fn assert_lt(a: i64, b: i64) {
    assert a < b
}

/// Traps with an assertion failure unless `a <= b`.
pub fn assert_le(a: i64, b: i64) {
    assert a <= b
}

/// Traps with an assertion failure unless `cond` is `true`.
pub fn assert_true(cond: bool) {
    assert cond
}

/// Traps with an assertion failure unless `cond` is `false`.
pub fn assert_false(cond: bool) {
    assert !cond
}
