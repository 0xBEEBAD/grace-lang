# `std.math`

```grace
use std.math
```

Grace Mathematics & Bitwise Intrinsics (`std.math`).

Pure, branch-light integer arithmetic with DBM-verified preconditions
plus hardware-accelerated bit manipulation (`clz`, `ctz`, `popcnt`, `rotl`, `rotr`).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/math.grace)

## Constants

### `PI` · [L146](https://github.com/egoist/grace/blob/master/std/math.grace#L146)

```grace
pub const PI: f64      = 3.14159265358979323846
```

### `TAU` · [L147](https://github.com/egoist/grace/blob/master/std/math.grace#L147)

```grace
pub const TAU: f64     = 6.28318530717958647692
```

### `LN2` · [L148](https://github.com/egoist/grace/blob/master/std/math.grace#L148)

```grace
pub const LN2: f64     = 0.69314718055994530942
```

### `INV_LN2` · [L149](https://github.com/egoist/grace/blob/master/std/math.grace#L149)

```grace
pub const INV_LN2: f64 = 1.44269504088896340736
```

### `SQRT2` · [L150](https://github.com/egoist/grace/blob/master/std/math.grace#L150)

```grace
pub const SQRT2: f64   = 1.41421356237309504880
```

## Functions

### `abs` · [L6](https://github.com/egoist/grace/blob/master/std/math.grace#L6)

```grace
pub fn abs(x: i64) -> i64
```

### `min` · [L10](https://github.com/egoist/grace/blob/master/std/math.grace#L10)

```grace
pub fn min(a: i64, b: i64) -> i64
```

### `max` · [L14](https://github.com/egoist/grace/blob/master/std/math.grace#L14)

```grace
pub fn max(a: i64, b: i64) -> i64
```

### `clamp` · [L18](https://github.com/egoist/grace/blob/master/std/math.grace#L18)

```grace
pub fn clamp(x: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi
```

### `signum` · [L30](https://github.com/egoist/grace/blob/master/std/math.grace#L30)

```grace
pub fn signum(x: i64) -> i64
```

### `midpoint` · [L41](https://github.com/egoist/grace/blob/master/std/math.grace#L41)

```grace
pub fn midpoint(a: i64, b: i64) -> i64
```

Overflow-free midpoint of two `i64` values: `(a & b) + ((a ^ b) >> 1)`.

### `div_ceil` · [L46](https://github.com/egoist/grace/blob/master/std/math.grace#L46)

```grace
pub fn div_ceil(a: i64, b: i64) -> i64
    requires a >= 0 && b > 0
```

Ceiling division for non-negative `a` and positive `b` (DBM proves `b != 0`).

### `gcd` · [L53](https://github.com/egoist/grace/blob/master/std/math.grace#L53)

```grace
pub fn gcd(a0: i64, b0: i64) -> i64
```

Greatest common divisor using Euclidean iteration.

### `lcm` · [L65](https://github.com/egoist/grace/blob/master/std/math.grace#L65)

```grace
pub fn lcm(a: i64, b: i64) -> i64
```

Least common multiple (returns 0 if either operand is 0).

### `pow` · [L74](https://github.com/egoist/grace/blob/master/std/math.grace#L74)

```grace
pub fn pow(base0: i64, exp0: i64) -> i64
    requires exp0 >= 0
```

Fast exponentiation by squaring for non-negative `exp`.

### `isqrt` · [L91](https://github.com/egoist/grace/blob/master/std/math.grace#L91)

```grace
pub fn isqrt(n: i64) -> i64
    requires n >= 0
```

Integer square root `floor(sqrt(n))` via Newton-Raphson iteration.

### `popcnt` · [L107](https://github.com/egoist/grace/blob/master/std/math.grace#L107)

```grace
pub fn popcnt(x: i64) -> i64
```

Hardware-accelerated population count (number of set bits in `x`).

### `clz` · [L112](https://github.com/egoist/grace/blob/master/std/math.grace#L112)

```grace
pub fn clz(x: i64) -> i64
```

Hardware-accelerated count leading zeros (64 if `x == 0`).

### `ctz` · [L117](https://github.com/egoist/grace/blob/master/std/math.grace#L117)

```grace
pub fn ctz(x: i64) -> i64
```

Hardware-accelerated count trailing zeros (64 if `x == 0`).

### `rotl` · [L122](https://github.com/egoist/grace/blob/master/std/math.grace#L122)

```grace
pub fn rotl(x: i64, k: i64) -> i64
```

Bitwise rotate-left of 64-bit integer by `k & 63`.

### `rotr` · [L127](https://github.com/egoist/grace/blob/master/std/math.grace#L127)

```grace
pub fn rotr(x: i64, k: i64) -> i64
```

Bitwise rotate-right of 64-bit integer by `k & 63`.

### `saturating_add` · [L132](https://github.com/egoist/grace/blob/master/std/math.grace#L132)

```grace
pub fn saturating_add(a: i64, b: i64) -> i64
```

Saturating signed 64-bit addition.

### `saturating_sub` · [L137](https://github.com/egoist/grace/blob/master/std/math.grace#L137)

```grace
pub fn saturating_sub(a: i64, b: i64) -> i64
```

Saturating signed 64-bit subtraction.

### `sqrt` · [L154](https://github.com/egoist/grace/blob/master/std/math.grace#L154)

```grace
pub fn sqrt(x: f64) -> f64
```

Hardware IEEE-754 square root (`vsqrtsd` / `fsqrt`).

### `fabs` · [L160](https://github.com/egoist/grace/blob/master/std/math.grace#L160)

```grace
pub fn fabs(x: f64) -> f64
```

Hardware IEEE-754 floating-point absolute value.

### `floor` · [L166](https://github.com/egoist/grace/blob/master/std/math.grace#L166)

```grace
pub fn floor(x: f64) -> f64
```

IEEE-754 floor without libm dependency.

### `ceil` · [L176](https://github.com/egoist/grace/blob/master/std/math.grace#L176)

```grace
pub fn ceil(x: f64) -> f64
```

IEEE-754 ceiling without libm dependency.

### `round` · [L186](https://github.com/egoist/grace/blob/master/std/math.grace#L186)

```grace
pub fn round(x: f64) -> f64
```

IEEE-754 round-to-nearest (ties away from zero) without libm dependency.

### `fma` · [L194](https://github.com/egoist/grace/blob/master/std/math.grace#L194)

```grace
pub fn fma(a: f64, b: f64, c: f64) -> f64
```

Hardware IEEE-754 fused multiply-add `a * b + c` (`vfmadd213sd` / `fmadd`).

### `fmin` · [L200](https://github.com/egoist/grace/blob/master/std/math.grace#L200)

```grace
pub fn fmin(a: f64, b: f64) -> f64
```

Hardware IEEE-754 minimum of two `f64` values.

### `fmax` · [L206](https://github.com/egoist/grace/blob/master/std/math.grace#L206)

```grace
pub fn fmax(a: f64, b: f64) -> f64
```

Hardware IEEE-754 maximum of two `f64` values.

### `f64_to_bits` · [L212](https://github.com/egoist/grace/blob/master/std/math.grace#L212)

```grace
pub fn f64_to_bits(x: f64) -> i64
```

Reinterprets `f64` bit pattern as raw 64-bit integer (zero instructions).

### `f64_from_bits` · [L218](https://github.com/egoist/grace/blob/master/std/math.grace#L218)

```grace
pub fn f64_from_bits(b: i64) -> f64
```

Reinterprets raw 64-bit integer bits as `f64` (zero instructions).

### `f32_to_bits` · [L224](https://github.com/egoist/grace/blob/master/std/math.grace#L224)

```grace
pub fn f32_to_bits(x: f64) -> i64
```

Converts `f64` to IEEE-754 binary32 (`f32`) raw 32-bit pattern in low 32 bits.

### `f32_from_bits` · [L230](https://github.com/egoist/grace/blob/master/std/math.grace#L230)

```grace
pub fn f32_from_bits(b: i64) -> f64
```

Converts raw IEEE-754 binary32 (`f32`) bits (low 32 bits) to `f64`.

### `f16_to_f32` · [L236](https://github.com/egoist/grace/blob/master/std/math.grace#L236)

```grace
pub fn f16_to_f32(bits: i64) -> f64
```

Exact IEEE-754 binary16 (FP16) to `f64` conversion (`vcvtph2ps` on x86-64-v3 / `fcvt` on ARM64).

### `f32_to_f16` · [L242](https://github.com/egoist/grace/blob/master/std/math.grace#L242)

```grace
pub fn f32_to_f16(x: f64) -> i64
```

Exact IEEE-754 binary32 (`f64`) to binary16 (FP16) conversion with round-to-nearest-even.

### `exp` · [L284](https://github.com/egoist/grace/blob/master/std/math.grace#L284)

```grace
pub fn exp(x: f64) -> f64
```

Double-precision `exp(x)` via Cody-Waite range reduction & degree-12 Horner polynomial (< 2 ULP).

### `log` · [L316](https://github.com/egoist/grace/blob/master/std/math.grace#L316)

```grace
pub fn log(x0: f64) -> f64
```

Double-precision natural logarithm `ln(x)` (< 2 ULP for all positive finite `x`).

### `sin` · [L376](https://github.com/egoist/grace/blob/master/std/math.grace#L376)

```grace
pub fn sin(x: f64) -> f64
```

Double-precision `sin(x)` via Cody-Waite quadrant reduction (< 2 ULP).

### `cos` · [L389](https://github.com/egoist/grace/blob/master/std/math.grace#L389)

```grace
pub fn cos(x: f64) -> f64
```

Double-precision `cos(x)` via Cody-Waite quadrant reduction (< 2 ULP).

### `tanh` · [L402](https://github.com/egoist/grace/blob/master/std/math.grace#L402)

```grace
pub fn tanh(x: f64) -> f64
```

Double-precision hyperbolic tangent `tanh(x)`.

### `powf` · [L414](https://github.com/egoist/grace/blob/master/std/math.grace#L414)

```grace
pub fn powf(base: f64, exponent: f64) -> f64
```

Double-precision power `base^exponent` for `base >= 0`.

### `sigmoid` · [L423](https://github.com/egoist/grace/blob/master/std/math.grace#L423)

```grace
pub fn sigmoid(x: f64) -> f64
```

Logistic sigmoid activation `1 / (1 + exp(-x))`.

### `silu` · [L433](https://github.com/egoist/grace/blob/master/std/math.grace#L433)

```grace
pub fn silu(x: f64) -> f64
```

SiLU / Swish activation `x * sigmoid(x)` (used in Llama SwiGLU FFN).

### `gelu` · [L439](https://github.com/egoist/grace/blob/master/std/math.grace#L439)

```grace
pub fn gelu(x: f64) -> f64
```

Tanh-approximated GELU activation `0.5 * x * (1 + tanh(sqrt(2/pi) * (x + 0.044715 * x^3)))`.

