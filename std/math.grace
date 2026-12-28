//! Grace Mathematics & Bitwise Intrinsics (`std.math`).
//!
//! Pure, branch-light integer arithmetic with DBM-verified preconditions
//! plus hardware-accelerated bit manipulation (`clz`, `ctz`, `popcnt`, `rotl`, `rotr`).

pub fn abs(x: i64) -> i64 {
    if x < 0 { -x } else { x }
}

pub fn min(a: i64, b: i64) -> i64 {
    if a < b { a } else { b }
}

pub fn max(a: i64, b: i64) -> i64 {
    if a > b { a } else { b }
}

pub fn clamp(x: i64, lo: i64, hi: i64) -> i64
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

pub fn signum(x: i64) -> i64 {
    if x > 0 {
        1
    } else if x < 0 {
        -1
    } else {
        0
    }
}

/// Overflow-free midpoint of two `i64` values: `(a & b) + ((a ^ b) >> 1)`.
pub fn midpoint(a: i64, b: i64) -> i64 {
    (a & b) + ((a ^ b) >> 1)
}

/// Ceiling division for non-negative `a` and positive `b` (DBM proves `b != 0`).
pub fn div_ceil(a: i64, b: i64) -> i64
    requires a >= 0 && b > 0
{
    (a + b - 1) / b
}

/// Greatest common divisor using Euclidean iteration.
pub fn gcd(a0: i64, b0: i64) -> i64 {
    var a = abs(a0)
    var b = abs(b0)
    while b != 0 {
        let t = a % b
        a = b
        b = t
    }
    a
}

/// Least common multiple (returns 0 if either operand is 0).
pub fn lcm(a: i64, b: i64) -> i64 {
    if a == 0 || b == 0 {
        return 0
    }
    let g = gcd(a, b)
    abs((a / g) * b)
}

/// Fast exponentiation by squaring for non-negative `exp`.
pub fn pow(base0: i64, exp0: i64) -> i64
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
pub fn isqrt(n: i64) -> i64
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
pub fn popcnt(x: i64) -> i64 {
    __rt.math_popcnt(x)
}

/// Hardware-accelerated count leading zeros (64 if `x == 0`).
pub fn clz(x: i64) -> i64 {
    __rt.math_clz(x)
}

/// Hardware-accelerated count trailing zeros (64 if `x == 0`).
pub fn ctz(x: i64) -> i64 {
    __rt.math_ctz(x)
}

/// Bitwise rotate-left of 64-bit integer by `k & 63`.
pub fn rotl(x: i64, k: i64) -> i64 {
    __rt.math_rotl(x, k)
}

/// Bitwise rotate-right of 64-bit integer by `k & 63`.
pub fn rotr(x: i64, k: i64) -> i64 {
    __rt.math_rotr(x, k)
}

/// Saturating signed 64-bit addition.
pub fn saturating_add(a: i64, b: i64) -> i64 {
    __rt.math_saturating_add(a, b)
}

/// Saturating signed 64-bit subtraction.
pub fn saturating_sub(a: i64, b: i64) -> i64 {
    __rt.math_saturating_sub(a, b)
}
