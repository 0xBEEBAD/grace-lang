# `std.bigint`

```grace
use std.bigint
```

Grace Arbitrary-Precision Signed Integers (`std.bigint`).

Arbitrary-precision arithmetic implemented in Grace.
- Base `2^30` (`1_073_741_824`) little-endian limb representation: every limb product
  `(2^30 - 1)^2 < 2^60` fits comfortably inside signed `i64` with zero overflow.
- Schoolbook multiplication for `< 32` limbs and zero-copy slice **Karatsuba**
  recursion for `>= 32` limbs.
- Normalized base-`2^30` **Knuth Algorithm D** long division (`O(N * M)`) with
  O(N) fast path for single-limb divisors.
- Fast chunked base-`10^9` decimal parsing and formatting, O(N) hex/binary/bytes codecs.
- Binary exponentiation (`pow`), modular exponentiation (`mod_pow`), Euclidean `gcd`/`lcm`,
  and two's-complement bitwise operations (`shl`, `shr`, `bit_and`, `bit_or`, `bit_xor`).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/bigint.grace)

## Types & Structs

### `BigInt` · [L30](https://github.com/egoist/grace/blob/master/std/bigint.grace#L30)

```grace
pub struct BigInt {
    pub neg: bool,
    pub limbs: Vec[i64],
}
```

Arbitrary-precision signed integer stored in canonical base-`2^30` sign-magnitude form.

Invariants:
- `limbs` are stored least-significant limb first, each in `0 .. 2^30 - 1`.
- No trailing zero limbs (`limbs.len() == 0` or `limbs[limbs.len() - 1] > 0`).
- Zero is always represented as `neg == false` and `limbs.len() == 0`.

### `DivRem` · [L36](https://github.com/egoist/grace/blob/master/std/bigint.grace#L36)

```grace
pub struct DivRem {
    pub quot: BigInt,
    pub rem: BigInt,
}
```

Quotient and remainder pair returned by `BigInt.div_rem`.

## Functions

### `zero` · [L1302](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1302)

```grace
pub fn zero() -> BigInt
```

Returns `BigInt.zero()`.

### `one` · [L1305](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1305)

```grace
pub fn one() -> BigInt
```

Returns `BigInt.one()`.

### `from_i64` · [L1308](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1308)

```grace
pub fn from_i64(v: i64) -> BigInt
```

Constructs a `BigInt` from `i64`.

### `from_str` · [L1311](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1311)

```grace
pub fn from_str(s: str) -> BigInt
```

Parses a `BigInt` from decimal, `0x` hex, `0b` binary, or `0o` octal string.

### `from_be_bytes` · [L1314](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1314)

```grace
pub fn from_be_bytes(b: Bytes) -> BigInt
```

Constructs an unsigned `BigInt` from big-endian bytes.

### `gcd` · [L1317](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1317)

```grace
pub fn gcd(a: BigInt, b: BigInt) -> BigInt
```

Computes `gcd(|a|, |b|)`.

### `add` · [L1320](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1320)

```grace
pub fn add(a: BigInt, b: BigInt) -> BigInt
```

Returns `a + b` (module-level helper usable on immutable `let` bindings).

### `sub` · [L1325](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1325)

```grace
pub fn sub(a: BigInt, b: BigInt) -> BigInt
```

Returns `a - b`.

### `mul` · [L1328](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1328)

```grace
pub fn mul(a: BigInt, b: BigInt) -> BigInt
```

Returns `a * b`.

## Methods

### `BigInt.zero` · [L622](https://github.com/egoist/grace/blob/master/std/bigint.grace#L622)

```grace
pub fn zero() -> BigInt
```

Returns `0`.

### `BigInt.one` · [L627](https://github.com/egoist/grace/blob/master/std/bigint.grace#L627)

```grace
pub fn one() -> BigInt
```

Returns `1`.

### `BigInt.from_i64` · [L635](https://github.com/egoist/grace/blob/master/std/bigint.grace#L635)

```grace
pub fn from_i64(v: i64) -> BigInt
```

Constructs a `BigInt` from a signed 64-bit integer (handles full `i64` range including `i64::MIN`).

### `BigInt.from_str` · [L662](https://github.com/egoist/grace/blob/master/std/bigint.grace#L662)

```grace
pub fn from_str(s: str) -> BigInt
```

Parses a `BigInt` from decimal, `0x`/`0X` hex, `0b`/`0B` binary, or `0o`/`0O` octal string.
Accepts surrounding whitespace, an optional sign, and single `_` separators between digits.
Empty or malformed input returns zero.

### `BigInt.from_be_bytes` · [L784](https://github.com/egoist/grace/blob/master/std/bigint.grace#L784)

```grace
pub fn from_be_bytes(b: Bytes) -> BigInt
```

Constructs a non-negative `BigInt` from unsigned big-endian bytes in O(N) time.

### `BigInt.clone` · [L819](https://github.com/egoist/grace/blob/master/std/bigint.grace#L819)

```grace
pub fn clone(self) -> BigInt
```

Returns a deep copy of this `BigInt`.

### `BigInt.is_zero` · [L833](https://github.com/egoist/grace/blob/master/std/bigint.grace#L833)

```grace
pub fn is_zero(self) -> bool
```

Returns `true` if `self == 0`.

### `BigInt.is_neg` · [L838](https://github.com/egoist/grace/blob/master/std/bigint.grace#L838)

```grace
pub fn is_neg(self) -> bool
```

Returns `true` if `self < 0`.

### `BigInt.is_pos` · [L843](https://github.com/egoist/grace/blob/master/std/bigint.grace#L843)

```grace
pub fn is_pos(self) -> bool
```

Returns `true` if `self > 0`.

### `BigInt.is_even` · [L848](https://github.com/egoist/grace/blob/master/std/bigint.grace#L848)

```grace
pub fn is_even(self) -> bool
```

Returns `true` if `self` is even (`0` is even).

### `BigInt.is_odd` · [L853](https://github.com/egoist/grace/blob/master/std/bigint.grace#L853)

```grace
pub fn is_odd(self) -> bool
```

Returns `true` if `self` is odd.

### `BigInt.signum` · [L858](https://github.com/egoist/grace/blob/master/std/bigint.grace#L858)

```grace
pub fn signum(self) -> i64
```

Returns `-1` if negative, `0` if zero, or `1` if positive.

### `BigInt.bit_len` · [L864](https://github.com/egoist/grace/blob/master/std/bigint.grace#L864)

```grace
pub fn bit_len(self) -> i64
```

Returns the number of significant bits in `|self|` (`0` for `0`).

### `BigInt.to_i64` · [L872](https://github.com/egoist/grace/blob/master/std/bigint.grace#L872)

```grace
pub fn to_i64(self) -> i64
```

Converts to signed `i64` (exact for all `i64` values; saturates outside `[i64::MIN, i64::MAX]`).

### `BigInt.to_str` · [L886](https://github.com/egoist/grace/blob/master/std/bigint.grace#L886)

```grace
pub fn to_str(self) -> str
```

Formats `self` as a base-10 decimal string using fast chunked base-`10^9` conversion.

### `BigInt.to_hex` · [L931](https://github.com/egoist/grace/blob/master/std/bigint.grace#L931)

```grace
pub fn to_hex(self) -> str
```

Formats `self` as a lowercase hexadecimal string without `"0x"` prefix (leading `"-"` if negative).

### `BigInt.to_be_bytes` · [L965](https://github.com/egoist/grace/blob/master/std/bigint.grace#L965)

```grace
pub fn to_be_bytes(self) -> Bytes
```

Serializes the magnitude `|self|` as minimal unsigned big-endian bytes (`[0]` for zero).

### `BigInt.abs` · [L996](https://github.com/egoist/grace/blob/master/std/bigint.grace#L996)

```grace
pub fn abs(self) -> BigInt
```

Returns `|self|`.

### `BigInt.negate` · [L1003](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1003)

```grace
pub fn negate(self) -> BigInt
```

Returns `-self`.

### `BigInt.cmp` · [L1010](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1010)

```grace
pub fn cmp(self, other: BigInt) -> i64
```

Three-way comparison: returns `-1` (`self < other`), `0` (`self == other`), or `1` (`self > other`).

### `BigInt.eq` · [L1022](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1022)

```grace
pub fn eq(self, other: BigInt) -> bool
```

Returns `true` if `self == other`.

### `BigInt.ne` · [L1025](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1025)

```grace
pub fn ne(self, other: BigInt) -> bool
```

Returns `true` if `self != other`.

### `BigInt.lt` · [L1028](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1028)

```grace
pub fn lt(self, other: BigInt) -> bool
```

Returns `true` if `self < other`.

### `BigInt.le` · [L1031](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1031)

```grace
pub fn le(self, other: BigInt) -> bool
```

Returns `true` if `self <= other`.

### `BigInt.gt` · [L1034](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1034)

```grace
pub fn gt(self, other: BigInt) -> bool
```

Returns `true` if `self > other`.

### `BigInt.ge` · [L1037](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1037)

```grace
pub fn ge(self, other: BigInt) -> bool
```

Returns `true` if `self >= other`.

### `BigInt.add` · [L1041](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1041)

```grace
pub fn add(self, other: BigInt) -> BigInt
```

Returns `self + other`. For an immutable binding, use `bigint.add(a, b)`
with compilers that classify all methods named `add` as mutating.

### `BigInt.sub` · [L1046](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1046)

```grace
pub fn sub(self, other: BigInt) -> BigInt
```

Returns `self - other`.

### `BigInt.mul` · [L1051](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1051)

```grace
pub fn mul(self, other: BigInt) -> BigInt
```

Returns `self * other` (uses schoolbook for `< 32` limbs and Karatsuba for `>= 32` limbs).

### `BigInt.div_rem` · [L1067](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1067)

```grace
pub fn div_rem(self, other: BigInt) -> DivRem
```

Truncated division returning both quotient and remainder (`self == quot * other + rem`, `|rem| < |other|`).
Traps if `other == 0`.

### `BigInt.div` · [L1086](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1086)

```grace
pub fn div(self, other: BigInt) -> BigInt
```

Returns truncated quotient `self / other` (rounded toward zero). Traps if `other == 0`.

### `BigInt.rem` · [L1092](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1092)

```grace
pub fn rem(self, other: BigInt) -> BigInt
```

Returns truncated remainder `self % other` (same sign as `self`). Traps if `other == 0`.

### `BigInt.pow` · [L1098](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1098)

```grace
pub fn pow(self, exp: i64) -> BigInt
```

Returns `self ^ exp` using binary exponentiation (`exp < 0` returns `0`; `0^0 == 1`).

### `BigInt.mod_pow` · [L1119](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1119)

```grace
pub fn mod_pow(self, exp: BigInt, modulus: BigInt) -> BigInt
```

Computes modular exponentiation `(self ^ exp) mod modulus` in `[0, modulus - 1]`.
Requires `modulus > 0` and `exp >= 0`.

### `BigInt.gcd` · [L1149](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1149)

```grace
pub fn gcd(self, other: BigInt) -> BigInt
```

Returns the non-negative greatest common divisor `gcd(|self|, |other|)`.

### `BigInt.lcm` · [L1161](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1161)

```grace
pub fn lcm(self, other: BigInt) -> BigInt
```

Returns the non-negative least common multiple `lcm(|self|, |other|)` (`0` if either is `0`).

### `BigInt.bit_at` · [L1170](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1170)

```grace
pub fn bit_at(self, idx: i64) -> i64
```

Returns bit `idx` (`0` or `1`) of `|self|` (`0` if `idx < 0` or `idx >= bit_len()`).

### `BigInt.shl` · [L1179](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1179)

```grace
pub fn shl(self, shift_bits: i64) -> BigInt
```

Shifts `self` left by `shift_bits` bits (`self * 2^shift_bits`).

### `BigInt.shr` · [L1218](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1218)

```grace
pub fn shr(self, shift_bits: i64) -> BigInt
```

Arithmetic shift right by `shift_bits` bits (`floor(self / 2^shift_bits)`).

### `BigInt.bit_and` · [L1282](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1282)

```grace
pub fn bit_and(self, other: BigInt) -> BigInt
```

Bitwise AND (`self & other`) with two's-complement semantics for negative integers.

### `BigInt.bit_or` · [L1287](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1287)

```grace
pub fn bit_or(self, other: BigInt) -> BigInt
```

Bitwise OR (`self | other`) with two's-complement semantics for negative integers.

### `BigInt.bit_xor` · [L1292](https://github.com/egoist/grace/blob/master/std/bigint.grace#L1292)

```grace
pub fn bit_xor(self, other: BigInt) -> BigInt
```

Bitwise XOR (`self ^ other`) with two's-complement semantics for negative integers.

