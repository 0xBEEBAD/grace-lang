# `std.bits`

```grace
use std.bits
```

Grace Bitsets & Canonical Bit Codecs (`std.bits`).

- `BitSet`: dense 64-bit word bitset with hardware `popcnt` / `ctz` scanning
  (8x smaller than `Bytes` and 64x smaller than `Vec[i64]`).
- ZigZag & LEB128 varint helpers for compact binary framing.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/bits.grace)

## Types & Structs

### `BitSet` · [L8](https://github.com/egoist/grace/blob/master/std/bits.grace#L8)

```grace
pub struct BitSet
```

Dense 64-bit word bitset with hardware `popcnt` and `ctz` scanning (RAII-freed at scope exit).

## Functions

### `zigzag_encode` · [L34](https://github.com/egoist/grace/blob/master/std/bits.grace#L34)

```grace
pub fn zigzag_encode(n: i64) -> i64
```

Maps signed 64-bit integer to unsigned ZigZag integer (`0 -> 0, -1 -> 1, 1 -> 2, -2 -> 3`).

### `zigzag_decode` · [L40](https://github.com/egoist/grace/blob/master/std/bits.grace#L40)

```grace
pub fn zigzag_decode(z: i64) -> i64
```

Inverse of `zigzag_encode`.

### `varint_len` · [L46](https://github.com/egoist/grace/blob/master/std/bits.grace#L46)

```grace
pub fn varint_len(v0: i64) -> i64
```

Returns the encoded byte length (1..=10) of an unsigned 64-bit LEB128 varint.

### `bswap64` · [L52](https://github.com/egoist/grace/blob/master/std/bits.grace#L52)

```grace
pub fn bswap64(x: i64) -> i64
```

Byte-swaps a 64-bit word (inline hardware `bswap` / `rev`).

### `bswap32` · [L58](https://github.com/egoist/grace/blob/master/std/bits.grace#L58)

```grace
pub fn bswap32(x: i64) -> i64
```

Byte-swaps the low 32 bits of `x` (inline hardware `bswap` / `rev32`).

### `bswap16` · [L64](https://github.com/egoist/grace/blob/master/std/bits.grace#L64)

```grace
pub fn bswap16(x: i64) -> i64
```

Byte-swaps the low 16 bits of `x`.

### `ctz` · [L70](https://github.com/egoist/grace/blob/master/std/bits.grace#L70)

```grace
pub fn ctz(x: i64) -> i64
```

Counts trailing zero bits in `x` (inline `tzcnt` / `rbit+clz`; returns 64 for 0).

### `clz` · [L76](https://github.com/egoist/grace/blob/master/std/bits.grace#L76)

```grace
pub fn clz(x: i64) -> i64
```

Counts leading zero bits in `x` (inline `lzcnt` / `clz`; returns 64 for 0).

### `popcnt` · [L82](https://github.com/egoist/grace/blob/master/std/bits.grace#L82)

```grace
pub fn popcnt(x: i64) -> i64
```

Counts set bits in `x` (inline hardware `popcnt` / `cnt`).

### `rotl` · [L88](https://github.com/egoist/grace/blob/master/std/bits.grace#L88)

```grace
pub fn rotl(x: i64, n: i64) -> i64
```

Rotates 64-bit `x` left by `n` bits (inline `rol` / `ror`).

### `rotr` · [L94](https://github.com/egoist/grace/blob/master/std/bits.grace#L94)

```grace
pub fn rotr(x: i64, n: i64) -> i64
```

Rotates 64-bit `x` right by `n` bits (inline `ror`).

### `blsr` · [L100](https://github.com/egoist/grace/blob/master/std/bits.grace#L100)

```grace
pub fn blsr(x: i64) -> i64
```

Clears the lowest set bit (`x & (x - 1)` — single `blsr` instruction on BMI1).

### `blsi` · [L106](https://github.com/egoist/grace/blob/master/std/bits.grace#L106)

```grace
pub fn blsi(x: i64) -> i64
```

Isolates the lowest set bit (`x & -x` — single `blsi` instruction on BMI1).

### `lshr` · [L112](https://github.com/egoist/grace/blob/master/std/bits.grace#L112)

```grace
pub fn lshr(x: i64, n: i64) -> i64
```

Unsigned logical right shift of 64-bit `x` by `n` bits (`lshr i64`).

### `add_wrap` · [L118](https://github.com/egoist/grace/blob/master/std/bits.grace#L118)

```grace
pub fn add_wrap(a: i64, b: i64) -> i64
```

Wrapping 64-bit integer addition (never traps even in checked debug mode).

### `sub_wrap` · [L124](https://github.com/egoist/grace/blob/master/std/bits.grace#L124)

```grace
pub fn sub_wrap(a: i64, b: i64) -> i64
```

Wrapping 64-bit integer subtraction (never traps even in checked debug mode).

### `mul_wrap` · [L130](https://github.com/egoist/grace/blob/master/std/bits.grace#L130)

```grace
pub fn mul_wrap(a: i64, b: i64) -> i64
```

Wrapping 64-bit integer multiplication (low 64 bits of `a * b`).

### `mul_u128_hi` · [L136](https://github.com/egoist/grace/blob/master/std/bits.grace#L136)

```grace
pub fn mul_u128_hi(a: i64, b: i64) -> i64
```

High 64 bits of unsigned 64x64->128-bit product `(u64(a) * u64(b)) >> 64` (hardware `mulx`/`umulh`).

### `ult` · [L142](https://github.com/egoist/grace/blob/master/std/bits.grace#L142)

```grace
pub fn ult(a: i64, b: i64) -> bool
```

Unsigned 64-bit less-than comparison (`icmp ult`).

### `ule` · [L148](https://github.com/egoist/grace/blob/master/std/bits.grace#L148)

```grace
pub fn ule(a: i64, b: i64) -> bool
```

Unsigned 64-bit less-than-or-equal comparison (`icmp ule`).

### `ugt` · [L154](https://github.com/egoist/grace/blob/master/std/bits.grace#L154)

```grace
pub fn ugt(a: i64, b: i64) -> bool
```

Unsigned 64-bit greater-than comparison (`icmp ugt`).

### `uge` · [L160](https://github.com/egoist/grace/blob/master/std/bits.grace#L160)

```grace
pub fn uge(a: i64, b: i64) -> bool
```

Unsigned 64-bit greater-than-or-equal comparison (`icmp uge`).

### `udiv` · [L166](https://github.com/egoist/grace/blob/master/std/bits.grace#L166)

```grace
pub fn udiv(a: i64, b: i64) -> i64
```

Unsigned 64-bit division (`udiv i64`).

### `urem` · [L172](https://github.com/egoist/grace/blob/master/std/bits.grace#L172)

```grace
pub fn urem(a: i64, b: i64) -> i64
```

Unsigned 64-bit remainder (`urem i64`).

### `rotl32` · [L178](https://github.com/egoist/grace/blob/master/std/bits.grace#L178)

```grace
pub fn rotl32(x: i64, n: i64) -> i64
```

Rotates the low 32 bits of `x` left by `n` bits.

### `rotr32` · [L184](https://github.com/egoist/grace/blob/master/std/bits.grace#L184)

```grace
pub fn rotr32(x: i64, n: i64) -> i64
```

Rotates the low 32 bits of `x` right by `n` bits.

### `varint_encode` · [L198](https://github.com/egoist/grace/blob/master/std/bits.grace#L198)

```grace
pub fn varint_encode(mut dst: Bytes, v: i64)
```

Appends the unsigned 64-bit LEB128 varint encoding of `v` (1..=10 bytes) to `dst`.

### `varint_decode` · [L209](https://github.com/egoist/grace/blob/master/std/bits.grace#L209)

```grace
pub fn varint_decode(src: Bytes, pos: i64, mut out_len: Vec) -> i64
```

Decodes an unsigned 64-bit LEB128 varint from `src` starting at byte offset `pos`.
Writes the number of bytes consumed (`1..=10`, or `0` on truncated/overflowing input) to `out_len[0]`.

### `svarint_encode` · [L230](https://github.com/egoist/grace/blob/master/std/bits.grace#L230)

```grace
pub fn svarint_encode(mut dst: Bytes, v: i64)
```

Appends the ZigZag-encoded signed 64-bit LEB128 varint of `v` (1..=10 bytes) to `dst`.

### `svarint_decode` · [L236](https://github.com/egoist/grace/blob/master/std/bits.grace#L236)

```grace
pub fn svarint_decode(src: Bytes, pos: i64, mut out_len: Vec) -> i64
```

Decodes a ZigZag-encoded signed 64-bit LEB128 varint from `src` starting at byte offset `pos`.
Writes the number of bytes consumed (`1..=10`, or `0` on truncated/overflowing input) to `out_len[0]`.

### `add_carry` · [L242](https://github.com/egoist/grace/blob/master/std/bits.grace#L242)

```grace
pub fn add_carry(a: i64, b: i64, carry_in: i64, mut out_carry: Vec) -> i64
```

Unsigned 64-bit addition with carry-in (`0` or `1`) for multi-limb arithmetic.
Returns `(a + b + carry_in) mod 2^64` and stores carry-out (`0` or `1`) in `out_carry[0]`.

### `sub_borrow` · [L254](https://github.com/egoist/grace/blob/master/std/bits.grace#L254)

```grace
pub fn sub_borrow(a: i64, b: i64, borrow_in: i64, mut out_borrow: Vec) -> i64
```

Unsigned 64-bit subtraction with borrow-in (`0` or `1`) for multi-limb arithmetic.
Returns `(a - b - borrow_in) mod 2^64` and stores borrow-out (`0` or `1`) in `out_borrow[0]`.

## Methods

### `BitSet.new` · [L12](https://github.com/egoist/grace/blob/master/std/bits.grace#L12)

```grace
pub fn new(nbits: i64) -> BitSet
```

Creates a zero-initialized bitset holding `nbits` bits.

### `BitSet.set` · [L14](https://github.com/egoist/grace/blob/master/std/bits.grace#L14)

```grace
pub fn set(mut self, idx: i64)
```

Sets bit `idx` to 1.

### `BitSet.clear` · [L16](https://github.com/egoist/grace/blob/master/std/bits.grace#L16)

```grace
pub fn clear(mut self, idx: i64)
```

Clears bit `idx` to 0.

### `BitSet.test` · [L18](https://github.com/egoist/grace/blob/master/std/bits.grace#L18)

```grace
pub fn test(self, idx: i64) -> bool
```

Returns `true` if bit `idx` is set.

### `BitSet.toggle` · [L20](https://github.com/egoist/grace/blob/master/std/bits.grace#L20)

```grace
pub fn toggle(mut self, idx: i64)
```

Flips bit `idx`.

### `BitSet.count` · [L22](https://github.com/egoist/grace/blob/master/std/bits.grace#L22)

```grace
pub fn count(self) -> i64
```

Returns total number of set bits (hardware `popcnt`).

### `BitSet.next_set` · [L24](https://github.com/egoist/grace/blob/master/std/bits.grace#L24)

```grace
pub fn next_set(self, from: i64) -> i64
```

Returns the index of the next set bit at or after `from`, or `-1` if none.

### `BitSet.clear_all` · [L26](https://github.com/egoist/grace/blob/master/std/bits.grace#L26)

```grace
pub fn clear_all(mut self)
```

Resets all bits in the set to 0.

### `BitSet.union_with` · [L28](https://github.com/egoist/grace/blob/master/std/bits.grace#L28)

```grace
pub fn union_with(mut self, other: BitSet)
```

Computes bitwise OR `self |= other` in place.

### `BitSet.intersect_with` · [L30](https://github.com/egoist/grace/blob/master/std/bits.grace#L30)

```grace
pub fn intersect_with(mut self, other: BitSet)
```

Computes bitwise AND `self &= other` in place.

