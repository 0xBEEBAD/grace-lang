//! Grace Mathematics & Bitwise Intrinsics (`std.math`).
//!
//! Pure, branch-light integer arithmetic with DBM-verified preconditions
//! plus hardware-accelerated bit manipulation (`clz`, `ctz`, `popcnt`, `rotl`, `rotr`).

pub fn abs_i64(x: i64) -> i64 {
    if x < 0 { -x } else { x }
}

pub fn min_i64(a: i64, b: i64) -> i64 {
    if a < b { a } else { b }
}

pub fn max_i64(a: i64, b: i64) -> i64 {
    if a > b { a } else { b }
}

pub fn clamp_i64(x: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi
{
    if x < lo {
        lo
    } else if x > hi {
        hi
    } else {
        x
    }
}

pub fn signum_i64(x: i64) -> i64 {
    if x > 0 {
        1
    } else if x < 0 {
        -1
    } else {
        0
    }
}

/// Overflow-free midpoint of two `i64` values: `(a & b) + ((a ^ b) >> 1)`.
pub fn midpoint_i64(a: i64, b: i64) -> i64 {
    (a & b) + ((a ^ b) >> 1)
}

/// Ceiling division for non-negative `a` and positive `b` (DBM proves `b != 0`).
pub fn div_ceil_i64(a: i64, b: i64) -> i64
    requires a >= 0 && b > 0
{
    (a + b - 1) / b
}

/// Greatest common divisor using Euclidean iteration.
pub fn gcd_i64(a0: i64, b0: i64) -> i64 {
    var a = abs_i64(a0)
    var b = abs_i64(b0)
    while b != 0 {
        let t = a % b
        a = b
        b = t
    }
    a
}

/// Least common multiple (returns 0 if either operand is 0).
pub fn lcm_i64(a: i64, b: i64) -> i64 {
    if a == 0 || b == 0 {
        return 0
    }
    let g = gcd_i64(a, b)
    abs_i64((a / g) * b)
}

/// Fast exponentiation by squaring for non-negative `exp`.
pub fn pow_i64(base0: i64, exp0: i64) -> i64
    requires exp0 >= 0
{
    var res: i64 = 1
    var base: i64 = base0
    var exp: i64 = exp0
    while exp > 0 {
        if (exp & 1) != 0 {
            res = res * base
        }
        base = base * base
        exp = exp >> 1
    }
    res
}

/// Integer square root `floor(sqrt(n))` via Newton-Raphson iteration.
pub fn isqrt_i64(n: i64) -> i64
    requires n >= 0
{
    if n < 2 {
        return n
    }
    var x = n
    var y = (x + 1) >> 1
    while y < x {
        x = y
        y = (x + n / x) >> 1
    }
    x
}

/// Hardware-accelerated population count (number of set bits in `x`).
pub fn popcnt_i64(x: i64) -> i64 {
    math.popcnt(x)
}

/// Hardware-accelerated count leading zeros (64 if `x == 0`).
pub fn clz_i64(x: i64) -> i64 {
    math.clz(x)
}

/// Hardware-accelerated count trailing zeros (64 if `x == 0`).
pub fn ctz_i64(x: i64) -> i64 {
    math.ctz(x)
}

/// Bitwise rotate-left of 64-bit integer by `k & 63`.
pub fn rotl_i64(x: i64, k: i64) -> i64 {
    math.rotl(x, k)
}

/// Bitwise rotate-right of 64-bit integer by `k & 63`.
pub fn rotr_i64(x: i64, k: i64) -> i64 {
    math.rotr(x, k)
}

/// Saturating signed 64-bit addition.
pub fn saturating_add_i64(a: i64, b: i64) -> i64 {
    math.saturating_add(a, b)
}

/// Saturating signed 64-bit subtraction.
pub fn saturating_sub_i64(a: i64, b: i64) -> i64 {
    math.saturating_sub(a, b)
}
