# `math`

```grace
use math
```

Grace Mathematics & Bitwise Intrinsics (`std.math`).

Pure, branch-light integer arithmetic with DBM-verified preconditions
plus hardware-accelerated bit manipulation (`clz`, `ctz`, `popcnt`, `rotl`, `rotr`).

## Constants

### `PI`

```grace
pub const PI: f64      = 3.14159265358979323846
```

### `TAU`

```grace
pub const TAU: f64     = 6.28318530717958647692
```

### `LN2`

```grace
pub const LN2: f64     = 0.69314718055994530942
```

### `INV_LN2`

```grace
pub const INV_LN2: f64 = 1.44269504088896340736
```

### `SQRT2`

```grace
pub const SQRT2: f64   = 1.41421356237309504880
```

## Functions

### `abs`

```grace
pub fn abs(x: i64) -> i64
```

### `min`

```grace
pub fn min(a: i64, b: i64) -> i64
```

### `max`

```grace
pub fn max(a: i64, b: i64) -> i64
```

### `clamp`

```grace
pub fn clamp(x: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi
```

### `signum`

```grace
pub fn signum(x: i64) -> i64
```

### `midpoint`

```grace
pub fn midpoint(a: i64, b: i64) -> i64
```

Overflow-free midpoint of two `i64` values: `(a & b) + ((a ^ b) >> 1)`.

### `div_ceil`

```grace
pub fn div_ceil(a: i64, b: i64) -> i64
    requires a >= 0 && b > 0
```

Ceiling division for non-negative `a` and positive `b` (DBM proves `b != 0`).

### `gcd`

```grace
pub fn gcd(a0: i64, b0: i64) -> i64
```

Greatest common divisor using Euclidean iteration.

### `lcm`

```grace
pub fn lcm(a: i64, b: i64) -> i64
```

Least common multiple (returns 0 if either operand is 0).

### `pow`

```grace
pub fn pow(base0: i64, exp0: i64) -> i64
    requires exp0 >= 0
```

Fast exponentiation by squaring for non-negative `exp`.

### `isqrt`

```grace
pub fn isqrt(n: i64) -> i64
    requires n >= 0
```

Integer square root `floor(sqrt(n))` via Newton-Raphson iteration.

### `popcnt`

```grace
pub fn popcnt(x: i64) -> i64
```

Hardware-accelerated population count (number of set bits in `x`).

### `clz`

```grace
pub fn clz(x: i64) -> i64
```

Hardware-accelerated count leading zeros (64 if `x == 0`).

### `ctz`

```grace
pub fn ctz(x: i64) -> i64
```

Hardware-accelerated count trailing zeros (64 if `x == 0`).

### `rotl`

```grace
pub fn rotl(x: i64, k: i64) -> i64
```

Bitwise rotate-left of 64-bit integer by `k & 63`.

### `rotr`

```grace
pub fn rotr(x: i64, k: i64) -> i64
```

Bitwise rotate-right of 64-bit integer by `k & 63`.

### `saturating_add`

```grace
pub fn saturating_add(a: i64, b: i64) -> i64
```

Saturating signed 64-bit addition.

### `saturating_sub`

```grace
pub fn saturating_sub(a: i64, b: i64) -> i64
```

Saturating signed 64-bit subtraction.

### `sqrt`

```grace
pub fn sqrt(x: f64) -> f64
```

Hardware IEEE-754 square root (`vsqrtsd` / `fsqrt`).

### `fabs`

```grace
pub fn fabs(x: f64) -> f64
```

Hardware IEEE-754 floating-point absolute value.

### `floor`

```grace
pub fn floor(x: f64) -> f64
```

IEEE-754 floor without libm dependency.

### `ceil`

```grace
pub fn ceil(x: f64) -> f64
```

IEEE-754 ceiling without libm dependency.

### `round`

```grace
pub fn round(x: f64) -> f64
```

IEEE-754 round-to-nearest (ties away from zero) without libm dependency.

### `fma`

```grace
pub fn fma(a: f64, b: f64, c: f64) -> f64
```

Hardware IEEE-754 fused multiply-add `a * b + c` (`vfmadd213sd` / `fmadd`).

### `fmin`

```grace
pub fn fmin(a: f64, b: f64) -> f64
```

Hardware IEEE-754 minimum of two `f64` values.

### `fmax`

```grace
pub fn fmax(a: f64, b: f64) -> f64
```

Hardware IEEE-754 maximum of two `f64` values.

### `f64_to_bits`

```grace
pub fn f64_to_bits(x: f64) -> i64
```

Reinterprets `f64` bit pattern as raw 64-bit integer (zero instructions).

### `f64_from_bits`

```grace
pub fn f64_from_bits(b: i64) -> f64
```

Reinterprets raw 64-bit integer bits as `f64` (zero instructions).

### `f32_to_bits`

```grace
pub fn f32_to_bits(x: f64) -> i64
```

Converts `f64` to IEEE-754 binary32 (`f32`) raw 32-bit pattern in low 32 bits.

### `f32_from_bits`

```grace
pub fn f32_from_bits(b: i64) -> f64
```

Converts raw IEEE-754 binary32 (`f32`) bits (low 32 bits) to `f64`.

### `f16_to_f32`

```grace
pub fn f16_to_f32(bits: i64) -> f64
```

Exact IEEE-754 binary16 (FP16) to `f64` conversion (`vcvtph2ps` on x86-64-v3 / `fcvt` on ARM64).

### `f32_to_f16`

```grace
pub fn f32_to_f16(x: f64) -> i64
```

Exact IEEE-754 binary32 (`f64`) to binary16 (FP16) conversion with round-to-nearest-even.

### `exp`

```grace
pub fn exp(x: f64) -> f64
```

Double-precision `exp(x)` via Cody-Waite range reduction & degree-12 Horner polynomial (< 2 ULP).

### `log`

```grace
pub fn log(x0: f64) -> f64
```

Double-precision natural logarithm `ln(x)` (< 2 ULP for all positive finite `x`).

### `sin`

```grace
pub fn sin(x: f64) -> f64
```

Double-precision `sin(x)` via Cody-Waite quadrant reduction (< 2 ULP).

### `cos`

```grace
pub fn cos(x: f64) -> f64
```

Double-precision `cos(x)` via Cody-Waite quadrant reduction (< 2 ULP).

### `tanh`

```grace
pub fn tanh(x: f64) -> f64
```

Double-precision hyperbolic tangent `tanh(x)`.

### `powf`

```grace
pub fn powf(base: f64, exponent: f64) -> f64
```

Double-precision power `base^exponent` for `base >= 0`.

### `sigmoid`

```grace
pub fn sigmoid(x: f64) -> f64
```

Logistic sigmoid activation `1 / (1 + exp(-x))`.

### `silu`

```grace
pub fn silu(x: f64) -> f64
```

SiLU / Swish activation `x * sigmoid(x)` (used in Llama SwiGLU FFN).

### `gelu`

```grace
pub fn gelu(x: f64) -> f64
```

Tanh-approximated GELU activation `0.5 * x * (1 + tanh(sqrt(2/pi) * (x + 0.044715 * x^3)))`.

