//! Grace Testing & Assertion Utilities (`std.test`).
//!
//! Assertion helpers for native `test "..." { ... }` blocks executed via `grace test`.

use std.str
use std.math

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

/// Traps with an assertion failure unless `a > b`.
pub fn assert_gt(a: i64, b: i64) {
    assert a > b
}

/// Traps with an assertion failure unless `a >= b`.
pub fn assert_ge(a: i64, b: i64) {
    assert a >= b
}

/// Traps with an assertion failure unless `cond` is `true`.
pub fn assert_true(cond: bool) {
    assert cond
}

/// Traps with an assertion failure unless `cond` is `false`.
pub fn assert_false(cond: bool) {
    assert !cond
}

/// Traps with an assertion failure unless `actual` equals `expected` byte-for-byte.
pub fn assert_eq_str(actual: str, expected: str) {
    assert str.eq(actual, expected)
}

/// Traps with an assertion failure if `actual` equals `unexpected`.
pub fn assert_ne_str(actual: str, unexpected: str) {
    assert !str.eq(actual, unexpected)
}

/// Accepts exact equality or finite values within absolute tolerance `eps`.
/// NaNs and negative tolerances always fail.
pub fn assert_approx_f64(a: f64, b: f64, eps: f64) {
    assert eps >= 0.0
    assert a == b || (math.is_finite(a) && math.is_finite(b) && math.fabs(a - b) <= eps)
}

/// Traps with an assertion failure unless byte buffers `a` and `b` have identical contents.
pub fn assert_eq_bytes(a: Bytes, b: Bytes) {
    assert a.eq(b)
}

/// Traps with an assertion failure unless `haystack` contains substring `needle`.
pub fn assert_contains(haystack: str, needle: str) {
    assert str.contains(haystack, needle)
}
