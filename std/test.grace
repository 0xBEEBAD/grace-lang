//! Grace Testing & Assertion Utilities (`std.test`).

pub fn assert_eq(actual: i64, expected: i64) {
    assert actual == expected
}

pub fn assert_ne(actual: i64, unexpected: i64) {
    assert actual != unexpected
}

pub fn assert_lt(a: i64, b: i64) {
    assert a < b
}

pub fn assert_le(a: i64, b: i64) {
    assert a <= b
}

pub fn assert_true(cond: bool) {
    assert cond
}

pub fn assert_false(cond: bool) {
    assert !cond
}
