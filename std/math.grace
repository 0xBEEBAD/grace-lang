//! Grace Mathematics & Bitwise Intrinsics (`std.math`).
//!
//! Pure, branch-light integer arithmetic with DBM-verified preconditions,
//! hardware-accelerated bit manipulation (`clz`, `ctz`, `popcnt`, `rotl`, `rotr`),
//! and IEEE-754 transcendental functions implemented in Grace without libm.

use std.bits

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

/// Overflow-free ceiling division for any `a` and positive `b` (DBM proves `b != 0`).
pub fn div_ceil(a: i64, b: i64) -> i64
    requires b > 0
{
    if a > 0 {
        return (a - 1) / b + 1
    }
    a / b
}

/// Greatest common divisor using Euclidean iteration.
pub fn gcd(a0: i64, b0: i64) -> i64 {
    var a: i64 = abs(a0)
    var b: i64 = abs(b0)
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
        exp = exp >> 1
        if exp != 0 { base = base * base }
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
    // Start at a power-of-two upper bound, including the largest signed input.
    var x = 1 << ((65 - clz(n)) >> 1)
    var y = (x + n / x) >> 1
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

// ---------------------------------------------------------------------------
// IEEE-754 Hardware Float Intrinsics, Constants, FP16 Codecs & Classification
// ---------------------------------------------------------------------------

pub const PI: f64        = 3.14159265358979323846
pub const TAU: f64       = 6.28318530717958647692
pub const E: f64         = 2.71828182845904523536
pub const LN2: f64       = 0.69314718055994530942
pub const LN10: f64      = 2.30258509299404568402
pub const INV_LN2: f64   = 1.44269504088896340736
pub const LOG2_E: f64    = 1.44269504088896340736
pub const LOG10_E: f64   = 0.43429448190325182765
pub const SQRT2: f64     = 1.41421356237309504880
pub const FRAC_PI_2: f64 = 1.57079632679489661923
pub const FRAC_PI_4: f64 = 0.78539816339744830962
pub const INF: f64       = 0x7FF0000000000000
pub const NEG_INF: f64   = 0xFFF0000000000000
pub const NAN: f64       = 0x7FF8000000000000

/// Hardware IEEE-754 square root (`vsqrtsd` / `fsqrt`).
@inline
pub fn sqrt(x: f64) -> f64 {
    __rt.math_sqrt_f64(x)
}

/// Hardware IEEE-754 floating-point absolute value.
@inline
pub fn fabs(x: f64) -> f64 {
    __rt.math_fabs_f64(x)
}

/// Reinterprets `f64` bit pattern as raw 64-bit integer (zero instructions).
@inline
pub fn f64_to_bits(x: f64) -> i64 {
    __rt.math_f64_to_bits(x)
}

/// Reinterprets raw 64-bit integer bits as `f64` (zero instructions).
@inline
pub fn f64_from_bits(b: i64) -> f64 {
    __rt.math_f64_from_bits(b)
}

/// Returns `true` if `x` is IEEE-754 NaN.
@inline
pub fn is_nan(x: f64) -> bool {
    let bits = f64_to_bits(x)
    let exp = (bits >> 52) & 0x7FF
    let mant = bits & 0x000FFFFFFFFFFFFF
    exp == 0x7FF && mant != 0
}

/// Returns `true` if `x` is positive or negative infinity.
@inline
pub fn is_inf(x: f64) -> bool {
    let bits = f64_to_bits(x)
    (bits & 0x7FFFFFFFFFFFFFFF) == 0x7FF0000000000000
}

/// Returns `true` if `x` is neither NaN nor infinite.
@inline
pub fn is_finite(x: f64) -> bool {
    let bits = f64_to_bits(x)
    ((bits >> 52) & 0x7FF) != 0x7FF
}

/// Returns a value with the magnitude of `mag` and the sign bit of `sgn`.
@inline
pub fn copysign(mag: f64, sgn: f64) -> f64 {
    let mb = f64_to_bits(mag) & 0x7FFFFFFFFFFFFFFF
    let sb = f64_to_bits(sgn) & 0x8000000000000000
    f64_from_bits(mb | sb)
}

/// IEEE-754 floor without libm dependency.
@inline
pub fn floor(x: f64) -> f64 {
    let f = trunc(x)
    if x < f { return f - 1.0 }
    f
}

/// IEEE-754 ceiling without libm dependency.
@inline
pub fn ceil(x: f64) -> f64 {
    let f = trunc(x)
    if x > f { return f + 1.0 }
    f
}

/// IEEE-754 truncation toward zero without libm dependency.
@inline
pub fn trunc(x: f64) -> f64 {
    if !is_finite(x) || fabs(x) >= 4503599627370496.0 { return x }
    if x == 0.0 { return x }
    let i = x as i64
    let f = i as f64
    if f == 0.0 { return copysign(0.0, x) }
    f
}

/// Returns the fractional part of `x` (`x - trunc(x)`).
@inline
pub fn fract(x: f64) -> f64 {
    if is_nan(x) { return x }
    if is_inf(x) { return NAN }
    x - trunc(x)
}

/// IEEE-754 round-to-nearest (ties away from zero) without libm dependency.
@inline
pub fn round(x: f64) -> f64 {
    let f = trunc(x)
    if fabs(x - f) >= 0.5 { return f + copysign(1.0, x) }
    f
}

/// Multiply-add `a * b + c`. The backend can fuse it on supported targets.
@inline
pub fn fma(a: f64, b: f64, c: f64) -> f64 {
    __rt.math_fma_f64(a, b, c)
}

/// Hardware IEEE-754 minimum of two `f64` values.
@inline
pub fn fmin(a: f64, b: f64) -> f64 {
    __rt.math_fmin_f64(a, b)
}

/// Hardware IEEE-754 maximum of two `f64` values.
@inline
pub fn fmax(a: f64, b: f64) -> f64 {
    __rt.math_fmax_f64(a, b)
}

/// Converts `f64` to IEEE-754 binary32 (`f32`) raw 32-bit pattern in low 32 bits.
@inline
pub fn f32_to_bits(x: f64) -> i64 {
    __rt.math_f32_to_bits(x)
}

/// Converts raw IEEE-754 binary32 (`f32`) bits (low 32 bits) to `f64`.
@inline
pub fn f32_from_bits(b: i64) -> f64 {
    __rt.math_f32_from_bits(b)
}

/// Exact IEEE-754 binary16 (FP16) to `f64` conversion (`vcvtph2ps` on x86-64-v3 / `fcvt` on ARM64).
@inline
pub fn f16_to_f32(bits: i64) -> f64 {
    __rt.math_f16_to_f32(bits)
}

/// Exact IEEE-754 binary32 (`f64`) to binary16 (FP16) conversion with round-to-nearest-even.
@inline
pub fn f32_to_f16(x: f64) -> i64 {
    let b = f32_to_bits(x)
    let sign = (b >> 16) & 0x8000
    let exp = (b >> 23) & 0xFF
    let mant = b & 0x007FFFFF
    if exp == 0xFF {
        if mant != 0 {
            return sign | 0x7E00 | ((mant >> 13) & 0x03FF)
        }
        return sign | 0x7C00
    }
    let unbiased = exp - 127
    if unbiased > 15 {
        return sign | 0x7C00
    }
    if unbiased >= -14 {
        let h_exp = unbiased + 15
        let round_bit = (mant >> 12) & 1
        let sticky = mant & 0xFFF
        let lsb = (mant >> 13) & 1
        var h_mant = mant >> 13
        if round_bit != 0 && (sticky != 0 || lsb != 0) {
            h_mant += 1
        }
        return sign | ((h_exp << 10) + h_mant)
    }
    if unbiased >= -25 {
        let shift = -14 - unbiased + 13
        let full = mant | 0x00800000
        let h_mant = full >> shift
        let half_bit = 1 << (shift - 1)
        let rem = full & ((1 << shift) - 1)
        var r = h_mant
        if rem > half_bit || (rem == half_bit && (h_mant & 1) != 0) {
            r += 1
        }
        return sign | r
    }
    sign
}

// ---------------------------------------------------------------------------
// Exponential & Logarithmic Transcendentals
// ---------------------------------------------------------------------------

// Shared Horner tail (exp(r) - 1 - r) / r^2. expm1 uses four extra
// coefficients because its small-argument interval extends to +/-0.5.
@inline
fn exp_tail(r: f64, p14: f64) -> f64 {
    var p: f64 = fma(p14, r, 1.6059043836821615e-10)
    p = fma(p, r, 2.0876756987868099e-09)
    p = fma(p, r, 2.5052108385441719e-08)
    p = fma(p, r, 2.7557319223985891e-07)
    p = fma(p, r, 2.7557319223985891e-06)
    p = fma(p, r, 2.4801587301587302e-05)
    p = fma(p, r, 1.9841269841269841e-04)
    p = fma(p, r, 1.3888888888888889e-03)
    p = fma(p, r, 8.3333333333333332e-03)
    p = fma(p, r, 4.1666666666666664e-02)
    p = fma(p, r, 1.6666666666666666e-01)
    fma(p, r, 0.5)
}

@inline
fn exp_poly(r: f64) -> f64 {
    let tail = exp_tail(r, 1.1470745597729725e-11)
    fma(fma(tail, r, 1.0), r, 1.0)
}

@inline
fn scale_pow2(p: f64, k: i64) -> f64 {
    // The rounded exponent can be 1024 even when p * 2^k is finite.
    if k == 1024 { return (p * 2.0) * f64_from_bits(0x7FE0000000000000) }
    if k >= -1022 {
        return p * f64_from_bits((k + 1023) << 52)
    }
    let s1 = f64_from_bits((k + 512 + 1023) << 52)
    let s2 = f64_from_bits((-512 + 1023) << 52)
    (p * s1) * s2
}

/// Double-precision `exp(x)` via Cody-Waite range reduction and a degree-14 polynomial.
pub fn exp(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if x > 709.782712893384 {
        return INF
    }
    if x < -745.1332191019412 {
        return 0.0
    }
    let k = floor(x * 1.44269504088896340736 + 0.5) as i64
    let kf = k as f64
    let r = (x - kf * 0.69314718036912381649) - kf * 1.90821492927058770002e-10
    scale_pow2(exp_poly(r), k)
}

/// Double-precision base-2 exponential `2^x` (exact for all integer `x` in `-1074..=1023`).
pub fn exp2(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if x >= 1024.0 { return INF }
    if x <= -1075.0 { return 0.0 }
    let k = floor(x + 0.5) as i64
    let r = x - (k as f64)
    if r == 0.0 {
        return scale_pow2(1.0, k)
    }
    let rl: f64 = fma(r, 6.93147180559945286227e-01, r * 2.31904681384629955842e-17)
    scale_pow2(exp_poly(rl), k)
}

/// Double-precision `exp(x) - 1`, accurate near `x = 0` without catastrophic cancellation.
pub fn expm1(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if x == 0.0 { return x }
    if x > 709.782712893384 { return INF }
    if x < -40.0 { return -1.0 }
    if fabs(x) <= 0.5 {
        var p = 1.5619206968586226e-16 // 1/18!
        p = fma(p, x, 2.8114572543455206e-15) // 1/17!
        p = fma(p, x, 4.7794773323873853e-14) // 1/16!
        p = fma(p, x, 7.6471637318198165e-13) // 1/15!
        p = fma(p, x, 1.1470745597729725e-11) // 1/14!
        return fma(x * x, exp_tail(x, p), x)
    }
    exp(x) - 1.0
}

// For |t| <= (sqrt(2) - 1)/(sqrt(2) + 1), evaluate the tail of
// atanh(t) = t + t^3/3 + t^5 * P(t^2).
@inline
fn log_tail(s: f64) -> f64 {
    var p = 1.0 / 23.0
    p = fma(p, s, 1.0 / 21.0)
    p = fma(p, s, 1.0 / 19.0)
    p = fma(p, s, 1.0 / 17.0)
    p = fma(p, s, 1.0 / 15.0)
    p = fma(p, s, 1.0 / 13.0)
    p = fma(p, s, 1.0 / 11.0)
    p = fma(p, s, 1.0 / 9.0)
    p = fma(p, s, 1.0 / 7.0)
    fma(p, s, 1.0 / 5.0)
}

@inline
fn log1p_small(x: f64) -> f64 {
    let t = x / (2.0 + x)
    let s = t * t
    let p: f64 = fma(s, log_tail(s), 1.0 / 3.0)
    // Write 2t as x - x*t to retain the leading bits of x.
    x + t * fma(2.0 * s, p, -x)
}

// Normalize x = m * 2^e with 1/sqrt(2) <= m <= sqrt(2).
@inline
fn log_impl(x0: f64, base: i64) -> f64 {
    if is_nan(x0) || x0 < 0.0 { return NAN }
    if x0 == 0.0 { return NEG_INF }
    if is_inf(x0) { return INF }
    var x = x0
    var bias: i64 = 1023
    if x < 2.2250738585072014e-308 {
        x = x * 18014398509481984.0 // 2^54
        bias += 54
    }
    let raw = f64_to_bits(x)
    var e = (raw >> 52) - bias
    var m = f64_from_bits((raw & 0x000FFFFFFFFFFFFF) | 0x3FF0000000000000)
    if m > SQRT2 {
        m = m * 0.5
        e += 1
    }
    let ef = e as f64
    let lm = log1p_small(m - 1.0)
    if base == 2 { return fma(lm, LOG2_E, ef) }
    if base == 10 {
        let low: f64 = fma(lm, LOG10_E, ef * (-2.80372812778517039373e-18))
        return fma(ef, 3.01029995663981198017e-01, low)
    }
    (lm + ef * 1.90821492927058770002e-10) + ef * 0.69314718036912381649
}

/// Natural logarithm.
pub fn log(x: f64) -> f64 {
    log_impl(x, 0)
}

/// Base-2 logarithm, exact for powers of two including subnormals.
pub fn log2(x: f64) -> f64 {
    log_impl(x, 2)
}

/// Base-10 logarithm.
pub fn log10(x: f64) -> f64 {
    log_impl(x, 10)
}

/// Natural logarithm of 1 + x, retaining small increments near zero.
pub fn log1p(x: f64) -> f64 {
    if is_nan(x) || x < -1.0 { return NAN }
    if x == -1.0 { return NEG_INF }
    if is_inf(x) { return INF }
    let ax = fabs(x)
    if ax < 1.0e-16 { return x }
    if ax <= 0.25 { return log1p_small(x) }
    let u = 1.0 + x
    // Recover the rounding error of 1 + x and apply the first-order correction.
    let c = if ax < 1.0 { (1.0 - u) + x } else { (x - u) + 1.0 }
    log(u) + c / u
}

// ---------------------------------------------------------------------------
// Trigonometric & Inverse Trigonometric Functions
// (3-part Cody-Waite for |x| <= 2^19 + Payne-Hanek for |x| > 2^19)
// ---------------------------------------------------------------------------

@inline
fn sin_kernel(r: f64, r2: f64) -> f64 {
    var s = -7.6471637318198165e-13
    s = fma(s, r2, 1.6059043836821615e-10)
    s = fma(s, r2, -2.5052108385441719e-08)
    s = fma(s, r2, 2.7557319223985891e-06)
    s = fma(s, r2, -1.9841269841269841e-04)
    s = fma(s, r2, 8.3333333333333332e-03)
    s = fma(s, r2, -1.6666666666666666e-01)
    fma(r * r2, s, r)
}

@inline
fn cos_kernel(r2: f64) -> f64 {
    var c = 4.7794773323873853e-14
    c = fma(c, r2, -1.1470745597729725e-11)
    c = fma(c, r2, 2.0876756987868099e-09)
    c = fma(c, r2, -2.7557319223985891e-07)
    c = fma(c, r2, 2.4801587301587302e-05)
    c = fma(c, r2, -1.3888888888888889e-03)
    c = fma(c, r2, 4.1666666666666664e-02)
    c = fma(c, r2, -0.5)
    fma(r2, c, 1.0)
}

// Fractional words of 2/pi, most significant first. The leading integer
// word (-1) is zero. Even the maximum binary64 exponent needs only word 18.
fn two_over_pi_word(i: i64) -> i64 {
    if i == 0 { return 0xA2F9836E4E441529 }
    if i == 1 { return 0xFC2757D1F534DDC0 }
    if i == 2 { return 0xDB6295993C439041 }
    if i == 3 { return 0xFE5163ABDEBBC561 }
    if i == 4 { return 0xB7246E3A424DD2E0 }
    if i == 5 { return 0x06492EEA09D1921C }
    if i == 6 { return 0xFE1DEB1CB129A73E }
    if i == 7 { return 0xE88235F52EBB4484 }
    if i == 8 { return 0xE99C7026B45F7E41 }
    if i == 9 { return 0x3991D639835339F4 }
    if i == 10 { return 0x9C845F8BBDF9283B }
    if i == 11 { return 0x1FF897FFDE05980F }
    if i == 12 { return 0xEF2F118B5A0A6D1F }
    if i == 13 { return 0x6D367ECF27CB09B7 }
    if i == 14 { return 0x4F463F669E5FEA2D }
    if i == 15 { return 0x7527BAC7EBE5F17B }
    if i == 16 { return 0x3D0739F78A5292EA }
    if i == 17 { return 0x6BFB5FB11F8D5D08 }
    if i == 18 { return 0x56033046FC7B6BAB }
    0
}

// mode 0 = sine, 1 = cosine, 2 = tangent. A cosine is a sine one quadrant ahead.
@inline
fn trig_reduced(r: f64, q: i64, mode: i64) -> f64 {
    let r2 = r * r
    if mode == 2 {
        if (q & 1) == 0 { return sin_kernel(r, r2) / cos_kernel(r2) }
        return -cos_kernel(r2) / sin_kernel(r, r2)
    }
    let quadrant = (q + mode) & 3
    if quadrant == 0 { return sin_kernel(r, r2) }
    if quadrant == 1 { return cos_kernel(r2) }
    if quadrant == 2 { return -sin_kernel(r, r2) }
    -cos_kernel(r2)
}

// Payne-Hanek reduction for large positive finite x. Write x = m * 2^(e-52).
// Skip whole words of 2/pi that contribute only multiples of four, then
// multiply a 256-bit window by m. Only the upper three product words matter.
fn trig_large_pos(x: f64, mode: i64) -> f64 {
    let raw = f64_to_bits(x)
    let e = (raw >> 52) - 1023
    let m = (raw & 0x000FFFFFFFFFFFFF) | 0x0010000000000000
    let k = (e - 54) >> 6
    let shift = (e - 54) & 63
    let w0 = two_over_pi_word(k)
    let w1 = two_over_pi_word(k + 1)
    let w2 = two_over_pi_word(k + 2)
    let w3 = two_over_pi_word(k + 3)

    let c3 = bits.mul_u128_hi(w3, m)
    let p2 = bits.add_wrap(bits.mul_wrap(w2, m), c3)
    let c2 = bits.mul_u128_hi(w2, m) + (if bits.ult(p2, c3) { 1 } else { 0 })
    let p1 = bits.add_wrap(bits.mul_wrap(w1, m), c2)
    let c1 = bits.mul_u128_hi(w1, m) + (if bits.ult(p1, c2) { 1 } else { 0 })
    let p0 = bits.add_wrap(bits.mul_wrap(w0, m), c1)

    // Align two integer bits and 126 fractional bits, then round to the
    // nearest quadrant before conversion to double to avoid cancellation.
    var hi = p0
    var lo = p1
    if shift != 0 {
        hi = (p0 << shift) | bits.lshr(p1, 64 - shift)
        lo = (p1 << shift) | bits.lshr(p2, 64 - shift)
    }
    var q = bits.lshr(hi, 62)
    hi = hi & 0x3FFFFFFFFFFFFFFF
    let negative = hi >= (1 << 61)
    if negative {
        q += 1
        hi = (1 << 62) - hi
        if lo != 0 { hi -= 1 }
        lo = bits.sub_wrap(0, lo)
    }

    let a = hi as f64
    let b = ((hi - (a as i64)) as f64) + (bits.lshr(lo, 1) as f64) * 1.0842021724855044e-19
    let product: f64 = fma(a, FRAC_PI_2, fma(a, 6.123233995736766e-17, b * FRAC_PI_2))
    let r = product * 2.168404344971009e-19 // 2^-62
    if negative { return trig_reduced(-r, q, mode) }
    trig_reduced(r, q, mode)
}

@inline
fn trig(x: f64, mode: i64) -> f64 {
    if !is_finite(x) { return NAN }
    if x == 0.0 && mode != 1 { return x }
    let ax = fabs(x)
    if ax > 524288.0 {
        let res = trig_large_pos(ax, mode)
        if x < 0.0 && mode != 1 { return -res }
        return res
    }
    let q = floor(x * 0.63661977236758134308 + 0.5) as i64
    let qf = q as f64
    let w1: f64 = fma(-qf, 1.57079632673412561417, x)
    let w2: f64 = fma(-qf, 6.07710050630396597660e-11, w1)
    let r: f64 = fma(-qf, 2.02226624879595063154e-21, w2)
    trig_reduced(r, q, mode)
}

/// Sine of x radians.
pub fn sin(x: f64) -> f64 {
    trig(x, 0)
}

/// Cosine of x radians.
pub fn cos(x: f64) -> f64 {
    trig(x, 1)
}

/// Tangent of x radians.
pub fn tan(x: f64) -> f64 {
    trig(x, 2)
}

/// Double-precision principal arctangent `atan(x)` in `[-PI/2, PI/2]`.
pub fn atan(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if is_inf(x) { return copysign(FRAC_PI_2, x) }
    if x == 0.0 { return x }
    let ax = fabs(x)
    var y: f64 = 0.0
    var off_hi: f64 = 0.0
    var off_lo: f64 = 0.0
    if ax <= 0.2679491924311227 {
        y = ax
    } else if ax <= 1.0 {
        let num: f64 = fma(ax, 1.73205080756887719318e+00, -1.0) + ax * 1.00350842218069028024e-16
        let den = ax + 1.73205080756887719318e+00
        y = num / den
        off_hi = 5.23598775598298926681e-01
        off_lo = -5.36040883225545492420e-17
    } else if ax <= 3.7320508075688772 {
        let num = (ax - 1.73205080756887719318e+00) - 1.00350842218069028024e-16
        let den: f64 = fma(ax, 1.73205080756887719318e+00, 1.0) + ax * 1.00350842218069028024e-16
        y = num / den
        off_hi = 1.04719755119659785336e+00
        off_lo = -1.07208176645109098484e-16
    } else {
        y = -1.0 / ax
        off_hi = 1.57079632679489655800e+00
        off_lo = 6.12323399573676603587e-17
    }
    let y2 = y * y
    var p = 1.0 / 25.0
    p = fma(p, y2, -1.0 / 23.0)
    p = fma(p, y2, 1.0 / 21.0)
    p = fma(p, y2, -1.0 / 19.0)
    p = fma(p, y2, 1.0 / 17.0)
    p = fma(p, y2, -1.0 / 15.0)
    p = fma(p, y2, 1.0 / 13.0)
    p = fma(p, y2, -1.0 / 11.0)
    p = fma(p, y2, 1.0 / 9.0)
    p = fma(p, y2, -1.0 / 7.0)
    p = fma(p, y2, 1.0 / 5.0)
    p = fma(p, y2, -1.0 / 3.0)
    let ay: f64 = fma(y * y2, p, y)
    let res = off_hi + (ay + off_lo)
    copysign(res, x)
}

/// Double-precision four-quadrant arctangent `atan2(y, x)` in `[-PI, PI]`.
pub fn atan2(y: f64, x: f64) -> f64 {
    if is_nan(y) || is_nan(x) { return NAN }
    if is_inf(y) {
        if is_inf(x) {
            if x > 0.0 { return copysign(FRAC_PI_4, y) }
            return copysign(3.0 * FRAC_PI_4, y)
        }
        return copysign(FRAC_PI_2, y)
    }
    if is_inf(x) {
        if x > 0.0 { return copysign(0.0, y) }
        return copysign(PI, y)
    }
    if y == 0.0 {
        if f64_to_bits(x) < 0 { return copysign(PI, y) }
        return copysign(0.0, y)
    }
    if x == 0.0 { return copysign(FRAC_PI_2, y) }
    if x > 0.0 {
        if fabs(y) <= fabs(x) {
            return atan(y / x)
        }
        return copysign(FRAC_PI_2, y) - atan(x / y)
    }
    if fabs(y) <= fabs(x) {
        return copysign(PI, y) + atan(y / x)
    }
    copysign(FRAC_PI_2, y) - atan(x / y)
}

/// Double-precision arcsine `asin(x)` in `[-PI/2, PI/2]`.
pub fn asin(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    let ax = fabs(x)
    if ax > 1.0 { return NAN }
    if x == 0.0 { return x }
    if ax == 1.0 { return copysign(FRAC_PI_2, x) }
    if ax <= 0.5 {
        return atan(x / sqrt(1.0 - x * x))
    }
    let res = FRAC_PI_2 - 2.0 * atan(sqrt((1.0 - ax) / (1.0 + ax)))
    copysign(res, x)
}

/// Double-precision arccosine `acos(x)` in `[0, PI]`.
pub fn acos(x: f64) -> f64 {
    if is_nan(x) || fabs(x) > 1.0 { return NAN }
    if x == 1.0 { return 0.0 }
    if x == -1.0 { return PI }
    if x >= 0.0 {
        return 2.0 * atan(sqrt((1.0 - x) / (1.0 + x)))
    }
    PI - 2.0 * atan(sqrt((1.0 + x) / (1.0 - x)))
}

// ---------------------------------------------------------------------------
// Hyperbolic & Inverse Hyperbolic Functions
// ---------------------------------------------------------------------------

/// Double-precision hyperbolic sine `sinh(x)` (overflow-safe up to `|x| <= 710.47586`).
pub fn sinh(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if is_inf(x) || x == 0.0 { return x }
    let ax = fabs(x)
    if ax < 22.0 {
        let t = expm1(ax)
        return copysign(0.5 * (t + t / (t + 1.0)), x)
    }
    if ax <= 709.782712893384 {
        return copysign(0.5 * exp(ax), x)
    }
    if ax <= 710.4758600739439 {
        let h = exp(0.5 * ax)
        return copysign((0.5 * h) * h, x)
    }
    copysign(INF, x)
}

/// Double-precision hyperbolic cosine `cosh(x)` (overflow-safe up to `|x| <= 710.47586`).
pub fn cosh(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if is_inf(x) { return INF }
    let ax = fabs(x)
    if ax < 22.0 {
        let e = exp(ax)
        return 0.5 * (e + 1.0 / e)
    }
    if ax <= 709.782712893384 {
        return 0.5 * exp(ax)
    }
    if ax <= 710.4758600739439 {
        let h = exp(0.5 * ax)
        return (0.5 * h) * h
    }
    INF
}

/// Double-precision hyperbolic tangent `tanh(x)`.
pub fn tanh(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if x >= 20.0 { return 1.0 }
    if x <= -20.0 { return -1.0 }
    if x == 0.0 { return x }
    let ax = fabs(x)
    let t = expm1(2.0 * ax)
    copysign(t / (t + 2.0), x)
}

/// Double-precision inverse hyperbolic sine `asinh(x)`.
pub fn asinh(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if is_inf(x) || x == 0.0 { return x }
    let ax = fabs(x)
    if ax < 2.0 {
        let x2 = ax * ax
        return copysign(log1p(ax + x2 / (1.0 + sqrt(1.0 + x2))), x)
    }
    if ax < 1.0e8 {
        return copysign(log(ax + sqrt(ax * ax + 1.0)), x)
    }
    copysign(log(ax) + LN2, x)
}

/// Double-precision inverse hyperbolic cosine `acosh(x)` for `x >= 1.0`.
pub fn acosh(x: f64) -> f64 {
    if is_nan(x) || x < 1.0 { return NAN }
    if x == 1.0 { return 0.0 }
    if is_inf(x) { return INF }
    if x < 2.0 {
        let t = x - 1.0
        return log1p(t + sqrt(2.0 * t + t * t))
    }
    if x < 1.0e8 {
        return log(x + sqrt(x * x - 1.0))
    }
    log(x) + LN2
}

/// Double-precision inverse hyperbolic tangent `atanh(x)` for `|x| <= 1.0`.
pub fn atanh(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    let ax = fabs(x)
    if ax > 1.0 { return NAN }
    if ax == 1.0 { return copysign(INF, x) }
    if x == 0.0 { return x }
    copysign(0.5 * log1p((2.0 * ax) / (1.0 - ax)), x)
}

// ---------------------------------------------------------------------------
// Power, Cube Root, Hypotenuse & ML Activations
// ---------------------------------------------------------------------------

@inline
fn is_odd_int_f64(x: f64) -> bool {
    if !is_finite(x) || trunc(x) != x { return false }
    if fabs(x) >= 9007199254740992.0 { return false }
    let i = x as i64
    (i & 1) != 0
}

/// Double-precision power `base^exponent` (handles negative bases with integer exponents and IEEE-754 edge cases).
pub fn powf(base: f64, exponent: f64) -> f64 {
    if exponent == 0.0 { return 1.0 }
    if base == 1.0 { return 1.0 }
    if is_nan(base) || is_nan(exponent) { return NAN }

    if base == 0.0 {
        let neg_zero = f64_to_bits(base) < 0
        let odd = is_odd_int_f64(exponent)
        if exponent < 0.0 {
            if neg_zero && odd { return NEG_INF }
            return INF
        }
        if neg_zero && odd { return copysign(0.0, base) }
        return 0.0
    }

    if is_inf(exponent) {
        let ab = fabs(base)
        if ab == 1.0 { return 1.0 }
        if (ab > 1.0 && exponent > 0.0) || (ab < 1.0 && exponent < 0.0) { return INF }
        return 0.0
    }

    if is_inf(base) {
        if base > 0.0 {
            if exponent > 0.0 { return INF }
            return 0.0
        }
        let odd = is_odd_int_f64(exponent)
        if exponent > 0.0 {
            if odd { return NEG_INF }
            return INF
        }
        if odd { return f64_from_bits(0x8000000000000000) }
        return 0.0
    }

    var neg_res = false
    var ab = base
    if base < 0.0 {
        if trunc(exponent) != exponent { return NAN }
        if is_odd_int_f64(exponent) { neg_res = true }
        ab = -base
    }

    // Keep common powers fast. Longer chains of squarings can amplify each
    // rounding error, so use the compensated logarithm for those instead.
    if exponent == 1.0 { return base }
    if exponent == -1.0 { return 1.0 / base }
    if exponent == 2.0 { return base * base }
    if exponent == 3.0 { return base * base * base }
    if exponent == 0.5 { return sqrt(ab) }

    let mag = pow_positive(ab, exponent)
    if neg_res { return -mag }
    mag
}

// Low part of the finite product p = a*b. Split by masking the significand
// so this also works when the target lowers multiply-add to two instructions.
@inline
fn product_error(a: f64, b: f64, p: f64) -> f64 {
    let ah = f64_from_bits(f64_to_bits(a) & 0xFFFFFFFFF8000000)
    let bh = f64_from_bits(f64_to_bits(b) & 0xFFFFFFFFF8000000)
    let al = a - ah
    let bl = b - bh
    (((ah * bh - p) + ah * bl) + al * bh) + al * bl
}

// Preserve the low bits of ln(x) through multiplication by a large exponent.
// The first two terms of the atanh series dominate the rounding error.
fn pow_positive(x0: f64, exponent: f64) -> f64 {
    var x = x0
    var bias: i64 = 1023
    if x < 2.2250738585072014e-308 {
        x = x * 18014398509481984.0
        bias += 54
    }
    let raw = f64_to_bits(x)
    var e = (raw >> 52) - bias
    var m = f64_from_bits((raw & 0x000FFFFFFFFFFFFF) | 0x3FF0000000000000)
    if m > SQRT2 {
        m = m * 0.5
        e += 1
    }
    let ef = e as f64
    if m == 1.0 { return exp2(ef * exponent) }

    let num = m - 1.0
    let den = m + 1.0
    let t = num / den
    let td = t * den
    let t_err = ((num - td) - product_error(t, den, td) - t * ((2.0 - den) + num)) / den
    let s = t * t
    let cube = t * s
    let cube_err = product_error(t, s, cube) + t * product_error(t, t, s)
    let third = cube / 3.0
    let third_err = ((cube - 3.0 * third) - product_error(3.0, third, 3.0 * third) + cube_err) / 3.0
    let a = t + third
    let tail = cube * s * log_tail(s)
    let a_err = ((t - a) + third) + (third_err + t_err / (1.0 - s) + tail)

    // The high part of ln(2) has enough trailing zero bits that e * hi is exact.
    let shift = ef * 0.69314718036912381649
    let ln_hi = shift + 2.0 * a
    let ln_lo = ((shift - ln_hi) + 2.0 * a) + (2.0 * a_err + ef * 1.90821492927058770002e-10)
    let p_hi = exponent * ln_hi
    if p_hi > 710.0 { return INF }
    if p_hi < -746.0 { return 0.0 }
    let p_lo: f64 = fma(exponent, ln_lo, product_error(exponent, ln_hi, p_hi))
    let k = floor((p_hi + p_lo) * LOG2_E + 0.5) as i64
    let kf = k as f64
    let r = ((p_hi - kf * 0.69314718036912381649) + p_lo) - kf * 1.90821492927058770002e-10
    scale_pow2(exp_poly(r), k)
}

/// Double-precision cube root `cbrt(x)` via exponent scaling & Halley cubic iteration.
pub fn cbrt(x: f64) -> f64 {
    if is_nan(x) { return NAN }
    if is_inf(x) || x == 0.0 { return x }
    var v = fabs(x)
    var scale: f64 = 1.0
    if v < 2.2250738585072014e-308 {
        v = v * 18014398509481984.0 // 2^54 -> cbrt = 2^18
        scale = 1.0 / 262144.0
    }
    let bits = f64_to_bits(v)
    let e_off = (bits >> 52) & 0x7FF
    let q = (e_off / 3) - 341
    let rem = e_off % 3
    var m = f64_from_bits((bits & 0x000FFFFFFFFFFFFF) | 0x3FF0000000000000)
    if rem == 1 { m = m * 2.0 }
    else if rem == 2 { m = m * 4.0 }
    var y = 0.72 + 0.16 * m
    var it: i64 = 0
    while it < 3 {
        let y3 = y * y * y
        y = y * (y3 + 2.0 * m) / (2.0 * y3 + m)
        it += 1
    }
    // Compensate the final Newton correction for rounding of y^2.
    let sq = y * y
    let rem3: f64 = fma(-sq, y, m) - fma(y, y, -sq) * y
    y = y + rem3 / (3.0 * sq)
    let res = y * f64_from_bits((q + 1023) << 52) * scale
    copysign(res, x)
}

/// Overflow- and underflow-safe Euclidean distance `sqrt(x^2 + y^2)`.
pub fn hypot(x: f64, y: f64) -> f64 {
    if is_inf(x) || is_inf(y) { return INF }
    if is_nan(x) || is_nan(y) { return NAN }
    let ax = fabs(x)
    let ay = fabs(y)
    let a = fmax(ax, ay)
    let b = fmin(ax, ay)
    if a == 0.0 { return 0.0 }
    if b == 0.0 { return a }
    if a > 1.0e150 {
        let dn = f64_from_bits((1023 - 600) << 52)
        let up = f64_from_bits((1023 + 600) << 52)
        let sa = a * dn
        let sb = b * dn
        return sqrt(sa * sa + sb * sb) * up
    }
    if a < 1.0e-150 {
        let up = f64_from_bits((1023 + 600) << 52)
        let dn = f64_from_bits((1023 - 600) << 52)
        let sa = a * up
        let sb = b * up
        return sqrt(sa * sa + sb * sb) * dn
    }
    sqrt(a * a + b * b)
}

/// Logistic sigmoid activation `1 / (1 + exp(-x))`.
@inline
pub fn sigmoid(x: f64) -> f64 {
    if x >= 0.0 {
        return 1.0 / (1.0 + exp(-x))
    }
    let ex = exp(x)
    ex / (1.0 + ex)
}

/// SiLU / Swish activation `x * sigmoid(x)` (used in Llama SwiGLU FFN).
@inline
pub fn silu(x: f64) -> f64 {
    x * sigmoid(x)
}

/// Tanh-approximated GELU activation `0.5 * x * (1 + tanh(sqrt(2/pi) * (x + 0.044715 * x^3)))`.
@inline
pub fn gelu(x: f64) -> f64 {
    let x3 = x * x * x
    0.5 * x * (1.0 + tanh(0.7978845608028654 * (x + 0.044715 * x3)))
}
