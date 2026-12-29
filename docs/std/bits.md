# `bits`

```grace
use bits
```

Grace Bitsets & Canonical Bit Codecs (`std.bits`).

- `BitSet`: dense 64-bit word bitset with hardware `popcnt` / `ctz` scanning
  (8x smaller than `Bytes` and 64x smaller than `Vec[i64]`).
- ZigZag & LEB128 varint helpers for compact binary framing.

## Types & Structs

### `BitSet`

```grace
pub struct BitSet
```

Dense 64-bit word bitset with hardware `popcnt` and `ctz` scanning (RAII-freed at scope exit).

## Functions

### `zigzag_encode`

```grace
pub fn zigzag_encode(n: i64) -> i64
```

Maps signed 64-bit integer to unsigned ZigZag integer (`0 -> 0, -1 -> 1, 1 -> 2, -2 -> 3`).

### `zigzag_decode`

```grace
pub fn zigzag_decode(z: i64) -> i64
```

Inverse of `zigzag_encode`.

### `varint_len`

```grace
pub fn varint_len(v0: i64) -> i64
```

Returns the encoded byte length (1..=10) of an unsigned 64-bit LEB128 varint.

### `bswap64`

```grace
pub fn bswap64(x: i64) -> i64
```

Byte-swaps a 64-bit word (inline hardware `bswap` / `rev`).

### `bswap32`

```grace
pub fn bswap32(x: i64) -> i64
```

Byte-swaps the low 32 bits of `x` (inline hardware `bswap` / `rev32`).

### `bswap16`

```grace
pub fn bswap16(x: i64) -> i64
```

Byte-swaps the low 16 bits of `x`.

### `ctz`

```grace
pub fn ctz(x: i64) -> i64
```

Counts trailing zero bits in `x` (inline `tzcnt` / `rbit+clz`; returns 64 for 0).

### `clz`

```grace
pub fn clz(x: i64) -> i64
```

Counts leading zero bits in `x` (inline `lzcnt` / `clz`; returns 64 for 0).

### `popcnt`

```grace
pub fn popcnt(x: i64) -> i64
```

Counts set bits in `x` (inline hardware `popcnt` / `cnt`).

### `rotl`

```grace
pub fn rotl(x: i64, n: i64) -> i64
```

Rotates 64-bit `x` left by `n` bits (inline `rol` / `ror`).

### `rotr`

```grace
pub fn rotr(x: i64, n: i64) -> i64
```

Rotates 64-bit `x` right by `n` bits (inline `ror`).

### `blsr`

```grace
pub fn blsr(x: i64) -> i64
```

Clears the lowest set bit (`x & (x - 1)` — single `blsr` instruction on BMI1).

### `blsi`

```grace
pub fn blsi(x: i64) -> i64
```

Isolates the lowest set bit (`x & -x` — single `blsi` instruction on BMI1).

### `lshr`

```grace
pub fn lshr(x: i64, n: i64) -> i64
```

Unsigned logical right shift of 64-bit `x` by `n` bits (`lshr i64`).

### `add_wrap`

```grace
pub fn add_wrap(a: i64, b: i64) -> i64
```

Wrapping 64-bit integer addition (never traps even in checked debug mode).

### `sub_wrap`

```grace
pub fn sub_wrap(a: i64, b: i64) -> i64
```

Wrapping 64-bit integer subtraction (never traps even in checked debug mode).

### `mul_wrap`

```grace
pub fn mul_wrap(a: i64, b: i64) -> i64
```

Wrapping 64-bit integer multiplication (low 64 bits of `a * b`).

### `mul_u128_hi`

```grace
pub fn mul_u128_hi(a: i64, b: i64) -> i64
```

High 64 bits of unsigned 64x64->128-bit product `(u64(a) * u64(b)) >> 64` (hardware `mulx`/`umulh`).

### `ult`

```grace
pub fn ult(a: i64, b: i64) -> bool
```

Unsigned 64-bit less-than comparison (`icmp ult`).

### `ule`

```grace
pub fn ule(a: i64, b: i64) -> bool
```

Unsigned 64-bit less-than-or-equal comparison (`icmp ule`).

### `ugt`

```grace
pub fn ugt(a: i64, b: i64) -> bool
```

Unsigned 64-bit greater-than comparison (`icmp ugt`).

### `uge`

```grace
pub fn uge(a: i64, b: i64) -> bool
```

Unsigned 64-bit greater-than-or-equal comparison (`icmp uge`).

### `udiv`

```grace
pub fn udiv(a: i64, b: i64) -> i64
```

Unsigned 64-bit division (`udiv i64`).

### `urem`

```grace
pub fn urem(a: i64, b: i64) -> i64
```

Unsigned 64-bit remainder (`urem i64`).

### `rotl32`

```grace
pub fn rotl32(x: i64, n: i64) -> i64
```

Rotates the low 32 bits of `x` left by `n` bits.

### `rotr32`

```grace
pub fn rotr32(x: i64, n: i64) -> i64
```

Rotates the low 32 bits of `x` right by `n` bits.

## Methods

### `BitSet.new`

```grace
pub fn new(nbits: i64) -> BitSet
```

Creates a zero-initialized bitset holding `nbits` bits.

### `BitSet.set`

```grace
pub fn set(mut self, idx: i64)
```

Sets bit `idx` to 1.

### `BitSet.clear`

```grace
pub fn clear(mut self, idx: i64)
```

Clears bit `idx` to 0.

### `BitSet.test`

```grace
pub fn test(self, idx: i64) -> bool
```

Returns `true` if bit `idx` is set.

### `BitSet.toggle`

```grace
pub fn toggle(mut self, idx: i64)
```

Flips bit `idx`.

### `BitSet.count`

```grace
pub fn count(self) -> i64
```

Returns total number of set bits (hardware `popcnt`).

### `BitSet.next_set`

```grace
pub fn next_set(self, from: i64) -> i64
```

Returns the index of the next set bit at or after `from`, or `-1` if none.

### `BitSet.clear_all`

```grace
pub fn clear_all(mut self)
```

Resets all bits in the set to 0.

### `BitSet.union_with`

```grace
pub fn union_with(mut self, other: BitSet)
```

Computes bitwise OR `self |= other` in place.

### `BitSet.intersect_with`

```grace
pub fn intersect_with(mut self, other: BitSet)
```

Computes bitwise AND `self &= other` in place.

