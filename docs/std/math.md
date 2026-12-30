# `std.math`

```grace
use std.math
```

Grace Mathematics & Bitwise Intrinsics (`std.math`).

Pure, branch-light integer arithmetic with DBM-verified preconditions,
hardware-accelerated bit manipulation (`clz`, `ctz`, `popcnt`, `rotl`, `rotr`),
and IEEE-754 transcendental functions implemented in Grace without libm.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/math.grace)

## Constants

### `PI` · [L152](https://github.com/egoist/grace/blob/master/std/math.grace#L152)

```grace
pub const PI: f64        = 3.14159265358979323846
```

### `TAU` · [L153](https://github.com/egoist/grace/blob/master/std/math.grace#L153)

```grace
pub const TAU: f64       = 6.28318530717958647692
```

### `E` · [L154](https://github.com/egoist/grace/blob/master/std/math.grace#L154)

```grace
pub const E: f64         = 2.71828182845904523536
```

### `LN2` · [L155](https://github.com/egoist/grace/blob/master/std/math.grace#L155)

```grace
pub const LN2: f64       = 0.69314718055994530942
```

### `LN10` · [L156](https://github.com/egoist/grace/blob/master/std/math.grace#L156)

```grace
pub const LN10: f64      = 2.30258509299404568402
```

### `INV_LN2` · [L157](https://github.com/egoist/grace/blob/master/std/math.grace#L157)

```grace
pub const INV_LN2: f64   = 1.44269504088896340736
```

### `LOG2_E` · [L158](https://github.com/egoist/grace/blob/master/std/math.grace#L158)

```grace
pub const LOG2_E: f64    = 1.44269504088896340736
```

### `LOG10_E` · [L159](https://github.com/egoist/grace/blob/master/std/math.grace#L159)

```grace
pub const LOG10_E: f64   = 0.43429448190325182765
```

### `SQRT2` · [L160](https://github.com/egoist/grace/blob/master/std/math.grace#L160)

```grace
pub const SQRT2: f64     = 1.41421356237309504880
```

### `FRAC_PI_2` · [L161](https://github.com/egoist/grace/blob/master/std/math.grace#L161)

```grace
pub const FRAC_PI_2: f64 = 1.57079632679489661923
```

### `FRAC_PI_4` · [L162](https://github.com/egoist/grace/blob/master/std/math.grace#L162)

```grace
pub const FRAC_PI_4: f64 = 0.78539816339744830962
```

### `INF` · [L163](https://github.com/egoist/grace/blob/master/std/math.grace#L163)

```grace
pub const INF: f64       = 0x7FF0000000000000
```

### `NEG_INF` · [L164](https://github.com/egoist/grace/blob/master/std/math.grace#L164)

```grace
pub const NEG_INF: f64   = 0xFFF0000000000000
```

### `NAN` · [L165](https://github.com/egoist/grace/blob/master/std/math.grace#L165)

```grace
pub const NAN: f64       = 0x7FF8000000000000
```

## Functions

### `abs` · [L9](https://github.com/egoist/grace/blob/master/std/math.grace#L9)

```grace
pub fn abs(x: i64) -> i64
```

### `min` · [L13](https://github.com/egoist/grace/blob/master/std/math.grace#L13)

```grace
pub fn min(a: i64, b: i64) -> i64
```

### `max` · [L17](https://github.com/egoist/grace/blob/master/std/math.grace#L17)

```grace
pub fn max(a: i64, b: i64) -> i64
```

### `clamp` · [L21](https://github.com/egoist/grace/blob/master/std/math.grace#L21)

```grace
pub fn clamp(x: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi
```

### `signum` · [L33](https://github.com/egoist/grace/blob/master/std/math.grace#L33)

```grace
pub fn signum(x: i64) -> i64
```

### `midpoint` · [L44](https://github.com/egoist/grace/blob/master/std/math.grace#L44)

```grace
pub fn midpoint(a: i64, b: i64) -> i64
```

Overflow-free midpoint of two `i64` values: `(a & b) + ((a ^ b) >> 1)`.

### `div_ceil` · [L49](https://github.com/egoist/grace/blob/master/std/math.grace#L49)

```grace
pub fn div_ceil(a: i64, b: i64) -> i64
    requires b > 0
```

Overflow-free ceiling division for any `a` and positive `b` (DBM proves `b != 0`).

### `gcd` · [L59](https://github.com/egoist/grace/blob/master/std/math.grace#L59)

```grace
pub fn gcd(a0: i64, b0: i64) -> i64
```

Greatest common divisor using Euclidean iteration.

### `lcm` · [L71](https://github.com/egoist/grace/blob/master/std/math.grace#L71)

```grace
pub fn lcm(a: i64, b: i64) -> i64
```

Least common multiple (returns 0 if either operand is 0).

### `pow` · [L80](https://github.com/egoist/grace/blob/master/std/math.grace#L80)

```grace
pub fn pow(base0: i64, exp0: i64) -> i64
    requires exp0 >= 0
```

Fast exponentiation by squaring for non-negative `exp`.

### `isqrt` · [L97](https://github.com/egoist/grace/blob/master/std/math.grace#L97)

```grace
pub fn isqrt(n: i64) -> i64
    requires n >= 0
```

Integer square root `floor(sqrt(n))` via Newton-Raphson iteration.

### `popcnt` · [L114](https://github.com/egoist/grace/blob/master/std/math.grace#L114)

```grace
pub fn popcnt(x: i64) -> i64
```

Hardware-accelerated population count (number of set bits in `x`).

### `clz` · [L119](https://github.com/egoist/grace/blob/master/std/math.grace#L119)

```grace
pub fn clz(x: i64) -> i64
```

Hardware-accelerated count leading zeros (64 if `x == 0`).

### `ctz` · [L124](https://github.com/egoist/grace/blob/master/std/math.grace#L124)

```grace
pub fn ctz(x: i64) -> i64
```

Hardware-accelerated count trailing zeros (64 if `x == 0`).

### `rotl` · [L129](https://github.com/egoist/grace/blob/master/std/math.grace#L129)

```grace
pub fn rotl(x: i64, k: i64) -> i64
```

Bitwise rotate-left of 64-bit integer by `k & 63`.

### `rotr` · [L134](https://github.com/egoist/grace/blob/master/std/math.grace#L134)

```grace
pub fn rotr(x: i64, k: i64) -> i64
```

Bitwise rotate-right of 64-bit integer by `k & 63`.

### `saturating_add` · [L139](https://github.com/egoist/grace/blob/master/std/math.grace#L139)

```grace
pub fn saturating_add(a: i64, b: i64) -> i64
```

Saturating signed 64-bit addition.

### `saturating_sub` · [L144](https://github.com/egoist/grace/blob/master/std/math.grace#L144)

```grace
pub fn saturating_sub(a: i64, b: i64) -> i64
```

Saturating signed 64-bit subtraction.

### `sqrt` · [L169](https://github.com/egoist/grace/blob/master/std/math.grace#L169)

```grace
pub fn sqrt(x: f64) -> f64
```

Hardware IEEE-754 square root (`vsqrtsd` / `fsqrt`).

### `fabs` · [L175](https://github.com/egoist/grace/blob/master/std/math.grace#L175)

```grace
pub fn fabs(x: f64) -> f64
```

Hardware IEEE-754 floating-point absolute value.

### `f64_to_bits` · [L181](https://github.com/egoist/grace/blob/master/std/math.grace#L181)

```grace
pub fn f64_to_bits(x: f64) -> i64
```

Reinterprets `f64` bit pattern as raw 64-bit integer (zero instructions).

### `f64_from_bits` · [L187](https://github.com/egoist/grace/blob/master/std/math.grace#L187)

```grace
pub fn f64_from_bits(b: i64) -> f64
```

Reinterprets raw 64-bit integer bits as `f64` (zero instructions).

### `is_nan` · [L193](https://github.com/egoist/grace/blob/master/std/math.grace#L193)

```grace
pub fn is_nan(x: f64) -> bool
```

Returns `true` if `x` is IEEE-754 NaN.

### `is_inf` · [L202](https://github.com/egoist/grace/blob/master/std/math.grace#L202)

```grace
pub fn is_inf(x: f64) -> bool
```

Returns `true` if `x` is positive or negative infinity.

### `is_finite` · [L209](https://github.com/egoist/grace/blob/master/std/math.grace#L209)

```grace
pub fn is_finite(x: f64) -> bool
```

Returns `true` if `x` is neither NaN nor infinite.

### `copysign` · [L216](https://github.com/egoist/grace/blob/master/std/math.grace#L216)

```grace
pub fn copysign(mag: f64, sgn: f64) -> f64
```

Returns a value with the magnitude of `mag` and the sign bit of `sgn`.

### `floor` · [L224](https://github.com/egoist/grace/blob/master/std/math.grace#L224)

```grace
pub fn floor(x: f64) -> f64
```

IEEE-754 floor without libm dependency.

### `ceil` · [L232](https://github.com/egoist/grace/blob/master/std/math.grace#L232)

```grace
pub fn ceil(x: f64) -> f64
```

IEEE-754 ceiling without libm dependency.

### `trunc` · [L240](https://github.com/egoist/grace/blob/master/std/math.grace#L240)

```grace
pub fn trunc(x: f64) -> f64
```

IEEE-754 truncation toward zero without libm dependency.

### `fract` · [L251](https://github.com/egoist/grace/blob/master/std/math.grace#L251)

```grace
pub fn fract(x: f64) -> f64
```

Returns the fractional part of `x` (`x - trunc(x)`).

### `round` · [L259](https://github.com/egoist/grace/blob/master/std/math.grace#L259)

```grace
pub fn round(x: f64) -> f64
```

IEEE-754 round-to-nearest (ties away from zero) without libm dependency.

### `fma` · [L267](https://github.com/egoist/grace/blob/master/std/math.grace#L267)

```grace
pub fn fma(a: f64, b: f64, c: f64) -> f64
```

Multiply-add `a * b + c`. The backend can fuse it on supported targets.

### `fmin` · [L273](https://github.com/egoist/grace/blob/master/std/math.grace#L273)

```grace
pub fn fmin(a: f64, b: f64) -> f64
```

Hardware IEEE-754 minimum of two `f64` values.

### `fmax` · [L279](https://github.com/egoist/grace/blob/master/std/math.grace#L279)

```grace
pub fn fmax(a: f64, b: f64) -> f64
```

Hardware IEEE-754 maximum of two `f64` values.

### `f32_to_bits` · [L285](https://github.com/egoist/grace/blob/master/std/math.grace#L285)

```grace
pub fn f32_to_bits(x: f64) -> i64
```

Converts `f64` to IEEE-754 binary32 (`f32`) raw 32-bit pattern in low 32 bits.

### `f32_from_bits` · [L291](https://github.com/egoist/grace/blob/master/std/math.grace#L291)

```grace
pub fn f32_from_bits(b: i64) -> f64
```

Converts raw IEEE-754 binary32 (`f32`) bits (low 32 bits) to `f64`.

### `f16_to_f32` · [L297](https://github.com/egoist/grace/blob/master/std/math.grace#L297)

```grace
pub fn f16_to_f32(bits: i64) -> f64
```

Exact IEEE-754 binary16 (FP16) to `f64` conversion (`vcvtph2ps` on x86-64-v3 / `fcvt` on ARM64).

### `f32_to_f16` · [L303](https://github.com/egoist/grace/blob/master/std/math.grace#L303)

```grace
pub fn f32_to_f16(x: f64) -> i64
```

Exact IEEE-754 binary32 (`f64`) to binary16 (FP16) conversion with round-to-nearest-even.

### `exp` · [L385](https://github.com/egoist/grace/blob/master/std/math.grace#L385)

```grace
pub fn exp(x: f64) -> f64
```

Double-precision `exp(x)` via Cody-Waite range reduction and a degree-14 polynomial.

### `exp2` · [L400](https://github.com/egoist/grace/blob/master/std/math.grace#L400)

```grace
pub fn exp2(x: f64) -> f64
```

Double-precision base-2 exponential `2^x` (exact for all integer `x` in `-1074..=1023`).

### `expm1` · [L414](https://github.com/egoist/grace/blob/master/std/math.grace#L414)

```grace
pub fn expm1(x: f64) -> f64
```

Double-precision `exp(x) - 1`, accurate near `x = 0` without catastrophic cancellation.

### `log` · [L485](https://github.com/egoist/grace/blob/master/std/math.grace#L485)

```grace
pub fn log(x: f64) -> f64
```

Natural logarithm.

### `log2` · [L490](https://github.com/egoist/grace/blob/master/std/math.grace#L490)

```grace
pub fn log2(x: f64) -> f64
```

Base-2 logarithm, exact for powers of two including subnormals.

### `log10` · [L495](https://github.com/egoist/grace/blob/master/std/math.grace#L495)

```grace
pub fn log10(x: f64) -> f64
```

Base-10 logarithm.

### `log1p` · [L500](https://github.com/egoist/grace/blob/master/std/math.grace#L500)

```grace
pub fn log1p(x: f64) -> f64
```

Natural logarithm of 1 + x, retaining small increments near zero.

### `sin` · [L649](https://github.com/egoist/grace/blob/master/std/math.grace#L649)

```grace
pub fn sin(x: f64) -> f64
```

Sine of x radians.

### `cos` · [L654](https://github.com/egoist/grace/blob/master/std/math.grace#L654)

```grace
pub fn cos(x: f64) -> f64
```

Cosine of x radians.

### `tan` · [L659](https://github.com/egoist/grace/blob/master/std/math.grace#L659)

```grace
pub fn tan(x: f64) -> f64
```

Tangent of x radians.

### `atan` · [L664](https://github.com/egoist/grace/blob/master/std/math.grace#L664)

```grace
pub fn atan(x: f64) -> f64
```

Double-precision principal arctangent `atan(x)` in `[-PI/2, PI/2]`.

### `atan2` · [L710](https://github.com/egoist/grace/blob/master/std/math.grace#L710)

```grace
pub fn atan2(y: f64, x: f64) -> f64
```

Double-precision four-quadrant arctangent `atan2(y, x)` in `[-PI, PI]`.

### `asin` · [L741](https://github.com/egoist/grace/blob/master/std/math.grace#L741)

```grace
pub fn asin(x: f64) -> f64
```

Double-precision arcsine `asin(x)` in `[-PI/2, PI/2]`.

### `acos` · [L755](https://github.com/egoist/grace/blob/master/std/math.grace#L755)

```grace
pub fn acos(x: f64) -> f64
```

Double-precision arccosine `acos(x)` in `[0, PI]`.

### `sinh` · [L770](https://github.com/egoist/grace/blob/master/std/math.grace#L770)

```grace
pub fn sinh(x: f64) -> f64
```

Double-precision hyperbolic sine `sinh(x)` (overflow-safe up to `|x| <= 710.47586`).

### `cosh` · [L789](https://github.com/egoist/grace/blob/master/std/math.grace#L789)

```grace
pub fn cosh(x: f64) -> f64
```

Double-precision hyperbolic cosine `cosh(x)` (overflow-safe up to `|x| <= 710.47586`).

### `tanh` · [L808](https://github.com/egoist/grace/blob/master/std/math.grace#L808)

```grace
pub fn tanh(x: f64) -> f64
```

Double-precision hyperbolic tangent `tanh(x)`.

### `asinh` · [L819](https://github.com/egoist/grace/blob/master/std/math.grace#L819)

```grace
pub fn asinh(x: f64) -> f64
```

Double-precision inverse hyperbolic sine `asinh(x)`.

### `acosh` · [L834](https://github.com/egoist/grace/blob/master/std/math.grace#L834)

```grace
pub fn acosh(x: f64) -> f64
```

Double-precision inverse hyperbolic cosine `acosh(x)` for `x >= 1.0`.

### `atanh` · [L849](https://github.com/egoist/grace/blob/master/std/math.grace#L849)

```grace
pub fn atanh(x: f64) -> f64
```

Double-precision inverse hyperbolic tangent `atanh(x)` for `|x| <= 1.0`.

### `powf` · [L871](https://github.com/egoist/grace/blob/master/std/math.grace#L871)

```grace
pub fn powf(base: f64, exponent: f64) -> f64
```

Double-precision power `base^exponent` (handles negative bases with integer exponents and IEEE-754 edge cases).

### `cbrt` · [L988](https://github.com/egoist/grace/blob/master/std/math.grace#L988)

```grace
pub fn cbrt(x: f64) -> f64
```

Double-precision cube root `cbrt(x)` via exponent scaling & Halley cubic iteration.

### `hypot` · [L1020](https://github.com/egoist/grace/blob/master/std/math.grace#L1020)

```grace
pub fn hypot(x: f64, y: f64) -> f64
```

Overflow- and underflow-safe Euclidean distance `sqrt(x^2 + y^2)`.

### `sigmoid` · [L1048](https://github.com/egoist/grace/blob/master/std/math.grace#L1048)

```grace
pub fn sigmoid(x: f64) -> f64
```

Logistic sigmoid activation `1 / (1 + exp(-x))`.

### `silu` · [L1058](https://github.com/egoist/grace/blob/master/std/math.grace#L1058)

```grace
pub fn silu(x: f64) -> f64
```

SiLU / Swish activation `x * sigmoid(x)` (used in Llama SwiGLU FFN).

### `gelu` · [L1064](https://github.com/egoist/grace/blob/master/std/math.grace#L1064)

```grace
pub fn gelu(x: f64) -> f64
```

Tanh-approximated GELU activation `0.5 * x * (1 + tanh(sqrt(2/pi) * (x + 0.044715 * x^3)))`.

