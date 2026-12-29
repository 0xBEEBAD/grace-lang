# `std.simd`

```grace
use std.simd
```

Grace Portable Hardware SIMD Vectors (`std.simd`).

First-class SSA LLVM vector types lowering directly to native hardware SIMD:
- **x86-64 (`-march=x86-64-v3`)**: AVX2 256-bit YMM (`vmovdqu`, `vpcmpeqb`, `vpmovmskb`, `tzcnt`)
- **ARM64 / Apple Silicon**: NEON 128-bit Q (`ldp`/`ld1`, `cmeq`, `umaxv`, `rbit`+`clz`)

All `.load` and `.store` methods are memory-safe by default and automatically
bounds-check-elided by Grace's DBM verifier inside loops like `while i + 32 <= n`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/simd.grace)

## Types & Structs

### `u8x16` · [L11](https://github.com/egoist/grace/blob/master/std/simd.grace#L11)

```grace
pub struct u8x16
```

16-lane unsigned 8-bit vector (128-bit SSE2 / NEON).

### `u8x32` · [L13](https://github.com/egoist/grace/blob/master/std/simd.grace#L13)

```grace
pub struct u8x32
```

32-lane unsigned 8-bit vector (256-bit AVX2 / 2x NEON).

### `i32x4` · [L15](https://github.com/egoist/grace/blob/master/std/simd.grace#L15)

```grace
pub struct i32x4
```

4-lane signed 32-bit integer vector (128-bit).

### `i32x8` · [L17](https://github.com/egoist/grace/blob/master/std/simd.grace#L17)

```grace
pub struct i32x8
```

8-lane signed 32-bit integer vector (256-bit).

### `i32x16` · [L19](https://github.com/egoist/grace/blob/master/std/simd.grace#L19)

```grace
pub struct i32x16
```

16-lane signed 32-bit integer vector (512-bit AVX-512 / 2x AVX2 / 4x NEON).

### `i64x2` · [L21](https://github.com/egoist/grace/blob/master/std/simd.grace#L21)

```grace
pub struct i64x2
```

2-lane signed 64-bit integer vector (128-bit).

### `i64x4` · [L23](https://github.com/egoist/grace/blob/master/std/simd.grace#L23)

```grace
pub struct i64x4
```

4-lane signed 64-bit integer vector (256-bit).

### `f32x4` · [L25](https://github.com/egoist/grace/blob/master/std/simd.grace#L25)

```grace
pub struct f32x4
```

4-lane 32-bit float vector (128-bit).

### `f32x8` · [L27](https://github.com/egoist/grace/blob/master/std/simd.grace#L27)

```grace
pub struct f32x8
```

8-lane 32-bit float vector (256-bit).

### `f32x16` · [L29](https://github.com/egoist/grace/blob/master/std/simd.grace#L29)

```grace
pub struct f32x16
```

16-lane 32-bit float vector (512-bit AVX-512 / 2x AVX2 / 4x NEON).

### `f64x2` · [L31](https://github.com/egoist/grace/blob/master/std/simd.grace#L31)

```grace
pub struct f64x2
```

2-lane 64-bit float vector (128-bit).

### `f64x4` · [L33](https://github.com/egoist/grace/blob/master/std/simd.grace#L33)

```grace
pub struct f64x4
```

4-lane 64-bit float vector (256-bit).

### `m8x16` · [L36](https://github.com/egoist/grace/blob/master/std/simd.grace#L36)

```grace
pub struct m8x16
```

16-lane hardware comparison mask (`<16 x i1>`).

### `m8x32` · [L38](https://github.com/egoist/grace/blob/master/std/simd.grace#L38)

```grace
pub struct m8x32
```

32-lane hardware comparison mask (`<32 x i1>`).

### `m32x4` · [L40](https://github.com/egoist/grace/blob/master/std/simd.grace#L40)

```grace
pub struct m32x4
```

4-lane hardware comparison mask (`<4 x i1>`).

### `m32x8` · [L42](https://github.com/egoist/grace/blob/master/std/simd.grace#L42)

```grace
pub struct m32x8
```

8-lane hardware comparison mask (`<8 x i1>`).

### `m32x16` · [L44](https://github.com/egoist/grace/blob/master/std/simd.grace#L44)

```grace
pub struct m32x16
```

16-lane hardware comparison mask (`<16 x i1>`).

### `m64x2` · [L46](https://github.com/egoist/grace/blob/master/std/simd.grace#L46)

```grace
pub struct m64x2
```

2-lane hardware comparison mask (`<2 x i1>`).

### `m64x4` · [L48](https://github.com/egoist/grace/blob/master/std/simd.grace#L48)

```grace
pub struct m64x4
```

4-lane hardware comparison mask (`<4 x i1>`).

## Methods

### `u8x16.splat` · [L52](https://github.com/egoist/grace/blob/master/std/simd.grace#L52)

```grace
pub fn splat(v: i64) -> u8x16
```

Broadcasts scalar byte `v & 0xFF` to all 16 lanes.

### `u8x16.zero` · [L54](https://github.com/egoist/grace/blob/master/std/simd.grace#L54)

```grace
pub fn zero() -> u8x16
```

Returns an all-zero 16-byte vector.

### `u8x16.load` · [L56](https://github.com/egoist/grace/blob/master/std/simd.grace#L56)

```grace
pub fn load(buf: Bytes, off: i64) -> u8x16
```

Loads 16 unaligned bytes from `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x16.load_str` · [L58](https://github.com/egoist/grace/blob/master/std/simd.grace#L58)

```grace
pub fn load_str(s: str, off: i64) -> u8x16
```

Loads 16 unaligned bytes from string `s` at byte offset `off`.

### `u8x16.store` · [L60](https://github.com/egoist/grace/blob/master/std/simd.grace#L60)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

Stores 16 unaligned bytes into `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x16.eq` · [L62](https://github.com/egoist/grace/blob/master/std/simd.grace#L62)

```grace
pub fn eq(self, other: u8x16) -> m8x16
```

Lane-wise equality comparison returning a hardware 16-bit mask.

### `u8x16.ne` · [L64](https://github.com/egoist/grace/blob/master/std/simd.grace#L64)

```grace
pub fn ne(self, other: u8x16) -> m8x16
```

Lane-wise inequality comparison.

### `u8x16.lt` · [L66](https://github.com/egoist/grace/blob/master/std/simd.grace#L66)

```grace
pub fn lt(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `<` comparison.

### `u8x16.le` · [L68](https://github.com/egoist/grace/blob/master/std/simd.grace#L68)

```grace
pub fn le(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `<=` comparison.

### `u8x16.gt` · [L70](https://github.com/egoist/grace/blob/master/std/simd.grace#L70)

```grace
pub fn gt(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `>` comparison.

### `u8x16.ge` · [L72](https://github.com/egoist/grace/blob/master/std/simd.grace#L72)

```grace
pub fn ge(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `>=` comparison.

### `u8x16.movemask` · [L74](https://github.com/egoist/grace/blob/master/std/simd.grace#L74)

```grace
pub fn movemask(self) -> i64
```

Extracts the MSB of each byte lane into a 16-bit integer mask (`pmovmskb`).

### `u8x16.min` · [L76](https://github.com/egoist/grace/blob/master/std/simd.grace#L76)

```grace
pub fn min(self, other: u8x16) -> u8x16
```

Lane-wise unsigned minimum.

### `u8x16.max` · [L78](https://github.com/egoist/grace/blob/master/std/simd.grace#L78)

```grace
pub fn max(self, other: u8x16) -> u8x16
```

Lane-wise unsigned maximum.

### `u8x16.sat_add` · [L80](https://github.com/egoist/grace/blob/master/std/simd.grace#L80)

```grace
pub fn sat_add(self, other: u8x16) -> u8x16
```

Unsigned saturating lane-wise addition.

### `u8x16.sat_sub` · [L82](https://github.com/egoist/grace/blob/master/std/simd.grace#L82)

```grace
pub fn sat_sub(self, other: u8x16) -> u8x16
```

Unsigned saturating lane-wise subtraction.

### `u8x16.reduce_add` · [L84](https://github.com/egoist/grace/blob/master/std/simd.grace#L84)

```grace
pub fn reduce_add(self) -> i64
```

Sums all 16 lanes without 8-bit overflow (widened to 32-bit).

### `u8x16.reduce_min` · [L86](https://github.com/egoist/grace/blob/master/std/simd.grace#L86)

```grace
pub fn reduce_min(self) -> i64
```

Returns minimum byte across all 16 lanes.

### `u8x16.reduce_max` · [L88](https://github.com/egoist/grace/blob/master/std/simd.grace#L88)

```grace
pub fn reduce_max(self) -> i64
```

Returns maximum byte across all 16 lanes.

### `u8x16.lane` · [L90](https://github.com/egoist/grace/blob/master/std/simd.grace#L90)

```grace
pub fn lane(self, idx: i64) -> i64
```

Extracts byte at lane `idx` (0..15).

### `u8x16.with_lane` · [L92](https://github.com/egoist/grace/blob/master/std/simd.grace#L92)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> u8x16
```

Returns a new vector with lane `idx` replaced by `val`.

### `u8x16.dot_i8` · [L94](https://github.com/egoist/grace/blob/master/std/simd.grace#L94)

```grace
pub fn dot_i8(self, other: u8x16) -> i64
```

Signed 16-lane int8×int8 dot product (`sum(sext(self[i]) * sext(other[i]))`).

### `u8x16.concat` · [L96](https://github.com/egoist/grace/blob/master/std/simd.grace#L96)

```grace
pub fn concat(self, hi: u8x16) -> u8x32
```

Concatenates `self` (low 16 bytes) and `hi` (high 16 bytes) into a `u8x32` (`vinserti128`).

### `u8x32.splat` · [L101](https://github.com/egoist/grace/blob/master/std/simd.grace#L101)

```grace
pub fn splat(v: i64) -> u8x32
```

Broadcasts scalar byte `v & 0xFF` to all 32 lanes (`vpbroadcastb`).

### `u8x32.zero` · [L103](https://github.com/egoist/grace/blob/master/std/simd.grace#L103)

```grace
pub fn zero() -> u8x32
```

Returns an all-zero 32-byte vector.

### `u8x32.load` · [L105](https://github.com/egoist/grace/blob/master/std/simd.grace#L105)

```grace
pub fn load(buf: Bytes, off: i64) -> u8x32
```

Loads 32 unaligned bytes from `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x32.load_str` · [L107](https://github.com/egoist/grace/blob/master/std/simd.grace#L107)

```grace
pub fn load_str(s: str, off: i64) -> u8x32
```

Loads 32 unaligned bytes from string `s` at byte offset `off`.

### `u8x32.store` · [L109](https://github.com/egoist/grace/blob/master/std/simd.grace#L109)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

Stores 32 unaligned bytes into `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x32.eq` · [L111](https://github.com/egoist/grace/blob/master/std/simd.grace#L111)

```grace
pub fn eq(self, other: u8x32) -> m8x32
```

Lane-wise equality comparison (`vpcmpeqb` / `cmeq`).

### `u8x32.ne` · [L113](https://github.com/egoist/grace/blob/master/std/simd.grace#L113)

```grace
pub fn ne(self, other: u8x32) -> m8x32
```

Lane-wise inequality comparison.

### `u8x32.lt` · [L115](https://github.com/egoist/grace/blob/master/std/simd.grace#L115)

```grace
pub fn lt(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `<` comparison.

### `u8x32.le` · [L117](https://github.com/egoist/grace/blob/master/std/simd.grace#L117)

```grace
pub fn le(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `<=` comparison.

### `u8x32.gt` · [L119](https://github.com/egoist/grace/blob/master/std/simd.grace#L119)

```grace
pub fn gt(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `>` comparison.

### `u8x32.ge` · [L121](https://github.com/egoist/grace/blob/master/std/simd.grace#L121)

```grace
pub fn ge(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `>=` comparison.

### `u8x32.movemask` · [L123](https://github.com/egoist/grace/blob/master/std/simd.grace#L123)

```grace
pub fn movemask(self) -> i64
```

Extracts the MSB of each byte lane into a 32-bit integer mask (`vpmovmskb`).

### `u8x32.min` · [L125](https://github.com/egoist/grace/blob/master/std/simd.grace#L125)

```grace
pub fn min(self, other: u8x32) -> u8x32
```

Lane-wise unsigned minimum.

### `u8x32.max` · [L127](https://github.com/egoist/grace/blob/master/std/simd.grace#L127)

```grace
pub fn max(self, other: u8x32) -> u8x32
```

Lane-wise unsigned maximum.

### `u8x32.sat_add` · [L129](https://github.com/egoist/grace/blob/master/std/simd.grace#L129)

```grace
pub fn sat_add(self, other: u8x32) -> u8x32
```

Unsigned saturating lane-wise addition.

### `u8x32.sat_sub` · [L131](https://github.com/egoist/grace/blob/master/std/simd.grace#L131)

```grace
pub fn sat_sub(self, other: u8x32) -> u8x32
```

Unsigned saturating lane-wise subtraction.

### `u8x32.reduce_add` · [L133](https://github.com/egoist/grace/blob/master/std/simd.grace#L133)

```grace
pub fn reduce_add(self) -> i64
```

Sums all 32 lanes without 8-bit overflow (widened to 32-bit).

### `u8x32.reduce_min` · [L135](https://github.com/egoist/grace/blob/master/std/simd.grace#L135)

```grace
pub fn reduce_min(self) -> i64
```

Returns minimum byte across all 32 lanes.

### `u8x32.reduce_max` · [L137](https://github.com/egoist/grace/blob/master/std/simd.grace#L137)

```grace
pub fn reduce_max(self) -> i64
```

Returns maximum byte across all 32 lanes.

### `u8x32.lane` · [L139](https://github.com/egoist/grace/blob/master/std/simd.grace#L139)

```grace
pub fn lane(self, idx: i64) -> i64
```

Extracts byte at lane `idx` (0..31).

### `u8x32.with_lane` · [L141](https://github.com/egoist/grace/blob/master/std/simd.grace#L141)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> u8x32
```

Returns a new vector with lane `idx` replaced by `val`.

### `u8x32.pack_i32x8` · [L143](https://github.com/egoist/grace/blob/master/std/simd.grace#L143)

```grace
pub fn pack_i32x8(a: i32x8, b: i32x8, c: i32x8, d: i32x8) -> u8x32
```

Packs four `i32x8` vectors (truncated to low 8 bits per lane) into 32 contiguous bytes.

### `u8x32.sum_i8` · [L145](https://github.com/egoist/grace/blob/master/std/simd.grace#L145)

```grace
pub fn sum_i8(self) -> i64
```

Signed sum of all 32 `i8` lanes.

### `u8x32.dot_i8` · [L147](https://github.com/egoist/grace/blob/master/std/simd.grace#L147)

```grace
pub fn dot_i8(self, other: u8x32) -> i64
```

Signed 32-lane int8×int8 dot product (`sum(sext(self[i]) * sext(other[i]))` -> AVX2/AVX-512 `vpmaddwd` / NEON `sdot`).

### `u8x32.dot_u8_i8` · [L149](https://github.com/egoist/grace/blob/master/std/simd.grace#L149)

```grace
pub fn dot_u8_i8(self, other: u8x32) -> i64
```

Unsigned×signed 32-lane dot product (`sum(zext(self[i]) * sext(other[i]))` -> AVX-512 VNNI `vpdpbusd` / NEON `usdot`).

### `u8x32.dot_i8_vec` · [L151](https://github.com/egoist/grace/blob/master/std/simd.grace#L151)

```grace
pub fn dot_i8_vec(self, other: u8x32) -> i32x8
```

Zero-hsum signed 32-lane dot product returning 8 partial `i32` sums (`i32x8`).

### `u8x32.dot_u8_i8_vec` · [L153](https://github.com/egoist/grace/blob/master/std/simd.grace#L153)

```grace
pub fn dot_u8_i8_vec(self, other: u8x32) -> i32x8
```

Zero-hsum unsigned×signed 32-lane dot product returning 8 partial `i32` sums (`i32x8`).

### `u8x32.dot_i8_vec16` · [L155](https://github.com/egoist/grace/blob/master/std/simd.grace#L155)

```grace
pub fn dot_i8_vec16(self, other: u8x32) -> i32x16
```

Zero-hsum signed 32-lane pairwise dot product returning 16 `i32` partial sums (`i32x16` -> single AVX-512 `vpmaddwd zmm`).

### `u8x32.dot_u8_i8_vec16` · [L157](https://github.com/egoist/grace/blob/master/std/simd.grace#L157)

```grace
pub fn dot_u8_i8_vec16(self, other: u8x32) -> i32x16
```

Zero-hsum unsigned×signed 32-lane pairwise dot product returning 16 `i32` partial sums (`i32x16` -> single AVX-512 `vpmaddwd zmm`).

### `m8x32.bitmask` · [L162](https://github.com/egoist/grace/blob/master/std/simd.grace#L162)

```grace
pub fn bitmask(self) -> i64
```

Packs all 32 comparison mask bits into a 32-bit integer (`vpmovmskb`).

### `m8x32.any` · [L164](https://github.com/egoist/grace/blob/master/std/simd.grace#L164)

```grace
pub fn any(self) -> bool
```

Returns `true` if any lane is true (`umaxv` on ARM64 NEON, `vpmovmskb+test` on AVX2).

### `m8x32.all` · [L166](https://github.com/egoist/grace/blob/master/std/simd.grace#L166)

```grace
pub fn all(self) -> bool
```

Returns `true` if all 32 lanes are true.

### `m8x32.none` · [L168](https://github.com/egoist/grace/blob/master/std/simd.grace#L168)

```grace
pub fn none(self) -> bool
```

Returns `true` if no lane is true.

### `m8x32.count_ones` · [L170](https://github.com/egoist/grace/blob/master/std/simd.grace#L170)

```grace
pub fn count_ones(self) -> i64
```

Counts how many lanes are true (`popcnt`).

### `m8x32.first_set` · [L172](https://github.com/egoist/grace/blob/master/std/simd.grace#L172)

```grace
pub fn first_set(self) -> i64
```

Returns index of the first true lane (`ctz`), or `-1` if none.

### `m8x32.select` · [L174](https://github.com/egoist/grace/blob/master/std/simd.grace#L174)

```grace
pub fn select(self, a: u8x32, b: u8x32) -> u8x32
```

Selects lane-wise from `a` where true, else `b`.

### `m8x16.bitmask` · [L179](https://github.com/egoist/grace/blob/master/std/simd.grace#L179)

```grace
pub fn bitmask(self) -> i64
```

Packs all 16 comparison mask bits into a 16-bit integer.

### `m8x16.any` · [L181](https://github.com/egoist/grace/blob/master/std/simd.grace#L181)

```grace
pub fn any(self) -> bool
```

Returns `true` if any lane is true.

### `m8x16.all` · [L183](https://github.com/egoist/grace/blob/master/std/simd.grace#L183)

```grace
pub fn all(self) -> bool
```

Returns `true` if all 16 lanes are true.

### `m8x16.none` · [L185](https://github.com/egoist/grace/blob/master/std/simd.grace#L185)

```grace
pub fn none(self) -> bool
```

Returns `true` if no lane is true.

### `m8x16.count_ones` · [L187](https://github.com/egoist/grace/blob/master/std/simd.grace#L187)

```grace
pub fn count_ones(self) -> i64
```

Counts how many lanes are true.

### `m8x16.first_set` · [L189](https://github.com/egoist/grace/blob/master/std/simd.grace#L189)

```grace
pub fn first_set(self) -> i64
```

Returns index of the first true lane, or `-1` if none.

### `m8x16.select` · [L191](https://github.com/egoist/grace/blob/master/std/simd.grace#L191)

```grace
pub fn select(self, a: u8x16, b: u8x16) -> u8x16
```

Selects lane-wise from `a` where true, else `b`.

### `i32x4.splat` · [L195](https://github.com/egoist/grace/blob/master/std/simd.grace#L195)

```grace
pub fn splat(v: i64) -> i32x4
```

### `i32x4.zero` · [L196](https://github.com/egoist/grace/blob/master/std/simd.grace#L196)

```grace
pub fn zero() -> i32x4
```

### `i32x4.load` · [L197](https://github.com/egoist/grace/blob/master/std/simd.grace#L197)

```grace
pub fn load(buf: Bytes, off: i64) -> i32x4
```

### `i32x4.load_vec` · [L198](https://github.com/egoist/grace/blob/master/std/simd.grace#L198)

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x4
```

### `i32x4.load_i8` · [L200](https://github.com/egoist/grace/blob/master/std/simd.grace#L200)

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x4
```

Loads 4 signed `i8` bytes from `buf` at `off` and sign-extends to `i32x4`.

### `i32x4.load_u8` · [L202](https://github.com/egoist/grace/blob/master/std/simd.grace#L202)

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x4
```

Loads 4 unsigned `u8` bytes from `buf` at `off` and zero-extends to `i32x4`.

### `i32x4.load_i16` · [L204](https://github.com/egoist/grace/blob/master/std/simd.grace#L204)

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x4
```

Loads 4 signed `i16` values from `buf` at `off` and sign-extends to `i32x4`.

### `i32x4.load_u16` · [L206](https://github.com/egoist/grace/blob/master/std/simd.grace#L206)

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x4
```

Loads 4 unsigned `u16` values from `buf` at `off` and zero-extends to `i32x4`.

### `i32x4.store` · [L207](https://github.com/egoist/grace/blob/master/std/simd.grace#L207)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x4.store_vec` · [L208](https://github.com/egoist/grace/blob/master/std/simd.grace#L208)

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x4.to_f32x4` · [L210](https://github.com/egoist/grace/blob/master/std/simd.grace#L210)

```grace
pub fn to_f32x4(self) -> f32x4
```

Converts 4 signed `i32` lanes to `f32x4` (`cvtdq2ps` / `scvtf`).

### `i32x4.eq` · [L211](https://github.com/egoist/grace/blob/master/std/simd.grace#L211)

```grace
pub fn eq(self, other: i32x4) -> m32x4
```

### `i32x4.lt` · [L212](https://github.com/egoist/grace/blob/master/std/simd.grace#L212)

```grace
pub fn lt(self, other: i32x4) -> m32x4
```

### `i32x4.gt` · [L213](https://github.com/egoist/grace/blob/master/std/simd.grace#L213)

```grace
pub fn gt(self, other: i32x4) -> m32x4
```

### `i32x4.min` · [L214](https://github.com/egoist/grace/blob/master/std/simd.grace#L214)

```grace
pub fn min(self, other: i32x4) -> i32x4
```

### `i32x4.max` · [L215](https://github.com/egoist/grace/blob/master/std/simd.grace#L215)

```grace
pub fn max(self, other: i32x4) -> i32x4
```

### `i32x4.reduce_add` · [L216](https://github.com/egoist/grace/blob/master/std/simd.grace#L216)

```grace
pub fn reduce_add(self) -> i64
```

### `i32x4.reduce_min` · [L217](https://github.com/egoist/grace/blob/master/std/simd.grace#L217)

```grace
pub fn reduce_min(self) -> i64
```

### `i32x4.reduce_max` · [L218](https://github.com/egoist/grace/blob/master/std/simd.grace#L218)

```grace
pub fn reduce_max(self) -> i64
```

### `i32x4.lane` · [L219](https://github.com/egoist/grace/blob/master/std/simd.grace#L219)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x4.with_lane` · [L220](https://github.com/egoist/grace/blob/master/std/simd.grace#L220)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x4
```

### `i32x8.splat` · [L224](https://github.com/egoist/grace/blob/master/std/simd.grace#L224)

```grace
pub fn splat(v: i64) -> i32x8
```

### `i32x8.zero` · [L225](https://github.com/egoist/grace/blob/master/std/simd.grace#L225)

```grace
pub fn zero() -> i32x8
```

### `i32x8.load` · [L226](https://github.com/egoist/grace/blob/master/std/simd.grace#L226)

```grace
pub fn load(buf: Bytes, off: i64) -> i32x8
```

### `i32x8.load_vec` · [L227](https://github.com/egoist/grace/blob/master/std/simd.grace#L227)

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x8
```

### `i32x8.load_i8` · [L229](https://github.com/egoist/grace/blob/master/std/simd.grace#L229)

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x8
```

Loads 8 signed `i8` bytes from `buf` at `off` and sign-extends to `i32x8` (`vpmovsxbd` / `sxtl`).

### `i32x8.load_u8` · [L231](https://github.com/egoist/grace/blob/master/std/simd.grace#L231)

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x8
```

Loads 8 unsigned `u8` bytes from `buf` at `off` and zero-extends to `i32x8` (`vpmovzxbd` / `uxtl`).

### `i32x8.load_i16` · [L233](https://github.com/egoist/grace/blob/master/std/simd.grace#L233)

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x8
```

Loads 8 signed `i16` values from `buf` at `off` and sign-extends to `i32x8` (`vpmovsxwd`).

### `i32x8.load_u16` · [L235](https://github.com/egoist/grace/blob/master/std/simd.grace#L235)

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x8
```

Loads 8 unsigned `u16` values from `buf` at `off` and zero-extends to `i32x8` (`vpmovzxwd`).

### `i32x8.store` · [L236](https://github.com/egoist/grace/blob/master/std/simd.grace#L236)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x8.store_vec` · [L237](https://github.com/egoist/grace/blob/master/std/simd.grace#L237)

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x8.to_f32x8` · [L239](https://github.com/egoist/grace/blob/master/std/simd.grace#L239)

```grace
pub fn to_f32x8(self) -> f32x8
```

Converts 8 signed `i32` lanes to `f32x8` (`vcvtdq2ps` / `scvtf`).

### `i32x8.eq` · [L240](https://github.com/egoist/grace/blob/master/std/simd.grace#L240)

```grace
pub fn eq(self, other: i32x8) -> m32x8
```

### `i32x8.lt` · [L241](https://github.com/egoist/grace/blob/master/std/simd.grace#L241)

```grace
pub fn lt(self, other: i32x8) -> m32x8
```

### `i32x8.gt` · [L242](https://github.com/egoist/grace/blob/master/std/simd.grace#L242)

```grace
pub fn gt(self, other: i32x8) -> m32x8
```

### `i32x8.min` · [L243](https://github.com/egoist/grace/blob/master/std/simd.grace#L243)

```grace
pub fn min(self, other: i32x8) -> i32x8
```

### `i32x8.max` · [L244](https://github.com/egoist/grace/blob/master/std/simd.grace#L244)

```grace
pub fn max(self, other: i32x8) -> i32x8
```

### `i32x8.reduce_add` · [L245](https://github.com/egoist/grace/blob/master/std/simd.grace#L245)

```grace
pub fn reduce_add(self) -> i64
```

### `i32x8.reduce_min` · [L246](https://github.com/egoist/grace/blob/master/std/simd.grace#L246)

```grace
pub fn reduce_min(self) -> i64
```

### `i32x8.reduce_max` · [L247](https://github.com/egoist/grace/blob/master/std/simd.grace#L247)

```grace
pub fn reduce_max(self) -> i64
```

### `i32x8.lane` · [L248](https://github.com/egoist/grace/blob/master/std/simd.grace#L248)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x8.with_lane` · [L249](https://github.com/egoist/grace/blob/master/std/simd.grace#L249)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x8
```

### `i32x16.splat` · [L253](https://github.com/egoist/grace/blob/master/std/simd.grace#L253)

```grace
pub fn splat(v: i64) -> i32x16
```

### `i32x16.zero` · [L254](https://github.com/egoist/grace/blob/master/std/simd.grace#L254)

```grace
pub fn zero() -> i32x16
```

### `i32x16.load` · [L255](https://github.com/egoist/grace/blob/master/std/simd.grace#L255)

```grace
pub fn load(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_vec` · [L256](https://github.com/egoist/grace/blob/master/std/simd.grace#L256)

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x16
```

### `i32x16.load_i8` · [L257](https://github.com/egoist/grace/blob/master/std/simd.grace#L257)

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_u8` · [L258](https://github.com/egoist/grace/blob/master/std/simd.grace#L258)

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_i16` · [L259](https://github.com/egoist/grace/blob/master/std/simd.grace#L259)

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_u16` · [L260](https://github.com/egoist/grace/blob/master/std/simd.grace#L260)

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.store` · [L261](https://github.com/egoist/grace/blob/master/std/simd.grace#L261)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x16.store_vec` · [L262](https://github.com/egoist/grace/blob/master/std/simd.grace#L262)

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x16.to_f32x16` · [L264](https://github.com/egoist/grace/blob/master/std/simd.grace#L264)

```grace
pub fn to_f32x16(self) -> f32x16
```

Converts 16 signed `i32` lanes to `f32x16` (`vcvtdq2ps zmm` / 2x AVX2).

### `i32x16.as_f32x16` · [L266](https://github.com/egoist/grace/blob/master/std/simd.grace#L266)

```grace
pub fn as_f32x16(self) -> f32x16
```

Reinterprets the raw 32-bit patterns of 16 `i32` lanes as `f32x16` (zero-cost bitcast).

### `i32x16.eq` · [L267](https://github.com/egoist/grace/blob/master/std/simd.grace#L267)

```grace
pub fn eq(self, other: i32x16) -> m32x16
```

### `i32x16.lt` · [L268](https://github.com/egoist/grace/blob/master/std/simd.grace#L268)

```grace
pub fn lt(self, other: i32x16) -> m32x16
```

### `i32x16.gt` · [L269](https://github.com/egoist/grace/blob/master/std/simd.grace#L269)

```grace
pub fn gt(self, other: i32x16) -> m32x16
```

### `i32x16.min` · [L270](https://github.com/egoist/grace/blob/master/std/simd.grace#L270)

```grace
pub fn min(self, other: i32x16) -> i32x16
```

### `i32x16.max` · [L271](https://github.com/egoist/grace/blob/master/std/simd.grace#L271)

```grace
pub fn max(self, other: i32x16) -> i32x16
```

### `i32x16.reduce_add` · [L272](https://github.com/egoist/grace/blob/master/std/simd.grace#L272)

```grace
pub fn reduce_add(self) -> i64
```

### `i32x16.reduce_min` · [L273](https://github.com/egoist/grace/blob/master/std/simd.grace#L273)

```grace
pub fn reduce_min(self) -> i64
```

### `i32x16.reduce_max` · [L274](https://github.com/egoist/grace/blob/master/std/simd.grace#L274)

```grace
pub fn reduce_max(self) -> i64
```

### `i32x16.lane` · [L275](https://github.com/egoist/grace/blob/master/std/simd.grace#L275)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x16.with_lane` · [L276](https://github.com/egoist/grace/blob/master/std/simd.grace#L276)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x16
```

### `f32x4.splat` · [L280](https://github.com/egoist/grace/blob/master/std/simd.grace#L280)

```grace
pub fn splat(v: f64) -> f32x4
```

### `f32x4.zero` · [L281](https://github.com/egoist/grace/blob/master/std/simd.grace#L281)

```grace
pub fn zero() -> f32x4
```

### `f32x4.load` · [L282](https://github.com/egoist/grace/blob/master/std/simd.grace#L282)

```grace
pub fn load(buf: Bytes, off: i64) -> f32x4
```

### `f32x4.load_vec` · [L283](https://github.com/egoist/grace/blob/master/std/simd.grace#L283)

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x4
```

### `f32x4.store` · [L284](https://github.com/egoist/grace/blob/master/std/simd.grace#L284)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x4.store_vec` · [L285](https://github.com/egoist/grace/blob/master/std/simd.grace#L285)

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x4.fma` · [L287](https://github.com/egoist/grace/blob/master/std/simd.grace#L287)

```grace
pub fn fma(self, b: f32x4, c: f32x4) -> f32x4
```

Fused multiply-add `self * b + c` (`vfmadd231ps` / `fmla`).

### `f32x4.sqrt` · [L289](https://github.com/egoist/grace/blob/master/std/simd.grace#L289)

```grace
pub fn sqrt(self) -> f32x4
```

Lane-wise square root (`sqrtps` / `fsqrt`).

### `f32x4.abs` · [L291](https://github.com/egoist/grace/blob/master/std/simd.grace#L291)

```grace
pub fn abs(self) -> f32x4
```

Lane-wise absolute value.

### `f32x4.to_i32x4` · [L293](https://github.com/egoist/grace/blob/master/std/simd.grace#L293)

```grace
pub fn to_i32x4(self) -> i32x4
```

Truncating conversion from `f32x4` to `i32x4`.

### `f32x4.eq` · [L294](https://github.com/egoist/grace/blob/master/std/simd.grace#L294)

```grace
pub fn eq(self, other: f32x4) -> m32x4
```

### `f32x4.lt` · [L295](https://github.com/egoist/grace/blob/master/std/simd.grace#L295)

```grace
pub fn lt(self, other: f32x4) -> m32x4
```

### `f32x4.gt` · [L296](https://github.com/egoist/grace/blob/master/std/simd.grace#L296)

```grace
pub fn gt(self, other: f32x4) -> m32x4
```

### `f32x4.min` · [L297](https://github.com/egoist/grace/blob/master/std/simd.grace#L297)

```grace
pub fn min(self, other: f32x4) -> f32x4
```

### `f32x4.max` · [L298](https://github.com/egoist/grace/blob/master/std/simd.grace#L298)

```grace
pub fn max(self, other: f32x4) -> f32x4
```

### `f32x4.reduce_add` · [L299](https://github.com/egoist/grace/blob/master/std/simd.grace#L299)

```grace
pub fn reduce_add(self) -> f64
```

### `f32x4.reduce_min` · [L300](https://github.com/egoist/grace/blob/master/std/simd.grace#L300)

```grace
pub fn reduce_min(self) -> f64
```

### `f32x4.reduce_max` · [L301](https://github.com/egoist/grace/blob/master/std/simd.grace#L301)

```grace
pub fn reduce_max(self) -> f64
```

### `f32x4.lane` · [L302](https://github.com/egoist/grace/blob/master/std/simd.grace#L302)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x4.with_lane` · [L303](https://github.com/egoist/grace/blob/master/std/simd.grace#L303)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x4
```

### `f32x8.splat` · [L307](https://github.com/egoist/grace/blob/master/std/simd.grace#L307)

```grace
pub fn splat(v: f64) -> f32x8
```

### `f32x8.zero` · [L308](https://github.com/egoist/grace/blob/master/std/simd.grace#L308)

```grace
pub fn zero() -> f32x8
```

### `f32x8.load` · [L309](https://github.com/egoist/grace/blob/master/std/simd.grace#L309)

```grace
pub fn load(buf: Bytes, off: i64) -> f32x8
```

### `f32x8.load_vec` · [L310](https://github.com/egoist/grace/blob/master/std/simd.grace#L310)

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x8
```

### `f32x8.store` · [L311](https://github.com/egoist/grace/blob/master/std/simd.grace#L311)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x8.store_vec` · [L312](https://github.com/egoist/grace/blob/master/std/simd.grace#L312)

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x8.fma` · [L314](https://github.com/egoist/grace/blob/master/std/simd.grace#L314)

```grace
pub fn fma(self, b: f32x8, c: f32x8) -> f32x8
```

Fused multiply-add `self * b + c` (`vfmadd231ps ymm` / 2x NEON `fmla`).

### `f32x8.sqrt` · [L316](https://github.com/egoist/grace/blob/master/std/simd.grace#L316)

```grace
pub fn sqrt(self) -> f32x8
```

Lane-wise square root (`vsqrtps` / 2x NEON `fsqrt`).

### `f32x8.abs` · [L318](https://github.com/egoist/grace/blob/master/std/simd.grace#L318)

```grace
pub fn abs(self) -> f32x8
```

Lane-wise absolute value.

### `f32x8.to_i32x8` · [L320](https://github.com/egoist/grace/blob/master/std/simd.grace#L320)

```grace
pub fn to_i32x8(self) -> i32x8
```

Truncating conversion from `f32x8` to `i32x8` (`vcvttps2dq` / `fcvtzs`).

### `f32x8.eq` · [L321](https://github.com/egoist/grace/blob/master/std/simd.grace#L321)

```grace
pub fn eq(self, other: f32x8) -> m32x8
```

### `f32x8.lt` · [L322](https://github.com/egoist/grace/blob/master/std/simd.grace#L322)

```grace
pub fn lt(self, other: f32x8) -> m32x8
```

### `f32x8.gt` · [L323](https://github.com/egoist/grace/blob/master/std/simd.grace#L323)

```grace
pub fn gt(self, other: f32x8) -> m32x8
```

### `f32x8.min` · [L324](https://github.com/egoist/grace/blob/master/std/simd.grace#L324)

```grace
pub fn min(self, other: f32x8) -> f32x8
```

### `f32x8.max` · [L325](https://github.com/egoist/grace/blob/master/std/simd.grace#L325)

```grace
pub fn max(self, other: f32x8) -> f32x8
```

### `f32x8.reduce_add` · [L326](https://github.com/egoist/grace/blob/master/std/simd.grace#L326)

```grace
pub fn reduce_add(self) -> f64
```

### `f32x8.reduce_min` · [L327](https://github.com/egoist/grace/blob/master/std/simd.grace#L327)

```grace
pub fn reduce_min(self) -> f64
```

### `f32x8.reduce_max` · [L328](https://github.com/egoist/grace/blob/master/std/simd.grace#L328)

```grace
pub fn reduce_max(self) -> f64
```

### `f32x8.lane` · [L329](https://github.com/egoist/grace/blob/master/std/simd.grace#L329)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x8.with_lane` · [L330](https://github.com/egoist/grace/blob/master/std/simd.grace#L330)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x8
```

### `f32x8.concat` · [L332](https://github.com/egoist/grace/blob/master/std/simd.grace#L332)

```grace
pub fn concat(self, hi: f32x8) -> f32x16
```

Concatenates `self` (low 8 floats) and `hi` (high 8 floats) into a 16-lane `f32x16`.

### `f32x16.splat` · [L336](https://github.com/egoist/grace/blob/master/std/simd.grace#L336)

```grace
pub fn splat(v: f64) -> f32x16
```

### `f32x16.zero` · [L337](https://github.com/egoist/grace/blob/master/std/simd.grace#L337)

```grace
pub fn zero() -> f32x16
```

### `f32x16.load` · [L338](https://github.com/egoist/grace/blob/master/std/simd.grace#L338)

```grace
pub fn load(buf: Bytes, off: i64) -> f32x16
```

### `f32x16.load_vec` · [L339](https://github.com/egoist/grace/blob/master/std/simd.grace#L339)

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x16
```

### `f32x16.store` · [L340](https://github.com/egoist/grace/blob/master/std/simd.grace#L340)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x16.store_vec` · [L341](https://github.com/egoist/grace/blob/master/std/simd.grace#L341)

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x16.fma` · [L343](https://github.com/egoist/grace/blob/master/std/simd.grace#L343)

```grace
pub fn fma(self, b: f32x16, c: f32x16) -> f32x16
```

Fused multiply-add `self * b + c` (`vfmadd231ps zmm` / 2x AVX2 / 4x NEON).

### `f32x16.sqrt` · [L344](https://github.com/egoist/grace/blob/master/std/simd.grace#L344)

```grace
pub fn sqrt(self) -> f32x16
```

### `f32x16.abs` · [L345](https://github.com/egoist/grace/blob/master/std/simd.grace#L345)

```grace
pub fn abs(self) -> f32x16
```

### `f32x16.to_i32x16` · [L346](https://github.com/egoist/grace/blob/master/std/simd.grace#L346)

```grace
pub fn to_i32x16(self) -> i32x16
```

### `f32x16.eq` · [L347](https://github.com/egoist/grace/blob/master/std/simd.grace#L347)

```grace
pub fn eq(self, other: f32x16) -> m32x16
```

### `f32x16.lt` · [L348](https://github.com/egoist/grace/blob/master/std/simd.grace#L348)

```grace
pub fn lt(self, other: f32x16) -> m32x16
```

### `f32x16.gt` · [L349](https://github.com/egoist/grace/blob/master/std/simd.grace#L349)

```grace
pub fn gt(self, other: f32x16) -> m32x16
```

### `f32x16.min` · [L350](https://github.com/egoist/grace/blob/master/std/simd.grace#L350)

```grace
pub fn min(self, other: f32x16) -> f32x16
```

### `f32x16.max` · [L351](https://github.com/egoist/grace/blob/master/std/simd.grace#L351)

```grace
pub fn max(self, other: f32x16) -> f32x16
```

### `f32x16.reduce_add` · [L352](https://github.com/egoist/grace/blob/master/std/simd.grace#L352)

```grace
pub fn reduce_add(self) -> f64
```

### `f32x16.reduce_min` · [L353](https://github.com/egoist/grace/blob/master/std/simd.grace#L353)

```grace
pub fn reduce_min(self) -> f64
```

### `f32x16.reduce_max` · [L354](https://github.com/egoist/grace/blob/master/std/simd.grace#L354)

```grace
pub fn reduce_max(self) -> f64
```

### `f32x16.lane` · [L355](https://github.com/egoist/grace/blob/master/std/simd.grace#L355)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x16.with_lane` · [L356](https://github.com/egoist/grace/blob/master/std/simd.grace#L356)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x16
```

### `m32x4.bitmask` · [L360](https://github.com/egoist/grace/blob/master/std/simd.grace#L360)

```grace
pub fn bitmask(self) -> i64
```

### `m32x4.any` · [L361](https://github.com/egoist/grace/blob/master/std/simd.grace#L361)

```grace
pub fn any(self) -> bool
```

### `m32x4.all` · [L362](https://github.com/egoist/grace/blob/master/std/simd.grace#L362)

```grace
pub fn all(self) -> bool
```

### `m32x4.none` · [L363](https://github.com/egoist/grace/blob/master/std/simd.grace#L363)

```grace
pub fn none(self) -> bool
```

### `m32x4.count_ones` · [L364](https://github.com/egoist/grace/blob/master/std/simd.grace#L364)

```grace
pub fn count_ones(self) -> i64
```

### `m32x4.first_set` · [L365](https://github.com/egoist/grace/blob/master/std/simd.grace#L365)

```grace
pub fn first_set(self) -> i64
```

### `m32x4.select` · [L366](https://github.com/egoist/grace/blob/master/std/simd.grace#L366)

```grace
pub fn select(self, a: f32x4, b: f32x4) -> f32x4
```

### `m32x8.bitmask` · [L370](https://github.com/egoist/grace/blob/master/std/simd.grace#L370)

```grace
pub fn bitmask(self) -> i64
```

### `m32x8.any` · [L371](https://github.com/egoist/grace/blob/master/std/simd.grace#L371)

```grace
pub fn any(self) -> bool
```

### `m32x8.all` · [L372](https://github.com/egoist/grace/blob/master/std/simd.grace#L372)

```grace
pub fn all(self) -> bool
```

### `m32x8.none` · [L373](https://github.com/egoist/grace/blob/master/std/simd.grace#L373)

```grace
pub fn none(self) -> bool
```

### `m32x8.count_ones` · [L374](https://github.com/egoist/grace/blob/master/std/simd.grace#L374)

```grace
pub fn count_ones(self) -> i64
```

### `m32x8.first_set` · [L375](https://github.com/egoist/grace/blob/master/std/simd.grace#L375)

```grace
pub fn first_set(self) -> i64
```

### `m32x8.select` · [L376](https://github.com/egoist/grace/blob/master/std/simd.grace#L376)

```grace
pub fn select(self, a: f32x8, b: f32x8) -> f32x8
```

### `m32x16.bitmask` · [L380](https://github.com/egoist/grace/blob/master/std/simd.grace#L380)

```grace
pub fn bitmask(self) -> i64
```

### `m32x16.any` · [L381](https://github.com/egoist/grace/blob/master/std/simd.grace#L381)

```grace
pub fn any(self) -> bool
```

### `m32x16.all` · [L382](https://github.com/egoist/grace/blob/master/std/simd.grace#L382)

```grace
pub fn all(self) -> bool
```

### `m32x16.none` · [L383](https://github.com/egoist/grace/blob/master/std/simd.grace#L383)

```grace
pub fn none(self) -> bool
```

### `m32x16.count_ones` · [L384](https://github.com/egoist/grace/blob/master/std/simd.grace#L384)

```grace
pub fn count_ones(self) -> i64
```

### `m32x16.first_set` · [L385](https://github.com/egoist/grace/blob/master/std/simd.grace#L385)

```grace
pub fn first_set(self) -> i64
```

### `m32x16.select` · [L386](https://github.com/egoist/grace/blob/master/std/simd.grace#L386)

```grace
pub fn select(self, a: f32x16, b: f32x16) -> f32x16
```

### `i64x4.splat` · [L390](https://github.com/egoist/grace/blob/master/std/simd.grace#L390)

```grace
pub fn splat(v: i64) -> i64x4
```

### `i64x4.zero` · [L391](https://github.com/egoist/grace/blob/master/std/simd.grace#L391)

```grace
pub fn zero() -> i64x4
```

### `i64x4.load` · [L392](https://github.com/egoist/grace/blob/master/std/simd.grace#L392)

```grace
pub fn load(buf: Bytes, off: i64) -> i64x4
```

### `i64x4.load_vec` · [L393](https://github.com/egoist/grace/blob/master/std/simd.grace#L393)

```grace
pub fn load_vec(v: Vec, idx: i64) -> i64x4
```

### `i64x4.store` · [L394](https://github.com/egoist/grace/blob/master/std/simd.grace#L394)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i64x4.store_vec` · [L395](https://github.com/egoist/grace/blob/master/std/simd.grace#L395)

```grace
pub fn store_vec(self, mut v: Vec, idx: i64)
```

### `i64x4.eq` · [L396](https://github.com/egoist/grace/blob/master/std/simd.grace#L396)

```grace
pub fn eq(self, other: i64x4) -> m64x4
```

### `i64x4.lt` · [L397](https://github.com/egoist/grace/blob/master/std/simd.grace#L397)

```grace
pub fn lt(self, other: i64x4) -> m64x4
```

### `i64x4.gt` · [L398](https://github.com/egoist/grace/blob/master/std/simd.grace#L398)

```grace
pub fn gt(self, other: i64x4) -> m64x4
```

### `i64x4.min` · [L399](https://github.com/egoist/grace/blob/master/std/simd.grace#L399)

```grace
pub fn min(self, other: i64x4) -> i64x4
```

### `i64x4.max` · [L400](https://github.com/egoist/grace/blob/master/std/simd.grace#L400)

```grace
pub fn max(self, other: i64x4) -> i64x4
```

### `i64x4.reduce_add` · [L401](https://github.com/egoist/grace/blob/master/std/simd.grace#L401)

```grace
pub fn reduce_add(self) -> i64
```

### `i64x4.reduce_min` · [L402](https://github.com/egoist/grace/blob/master/std/simd.grace#L402)

```grace
pub fn reduce_min(self) -> i64
```

### `i64x4.reduce_max` · [L403](https://github.com/egoist/grace/blob/master/std/simd.grace#L403)

```grace
pub fn reduce_max(self) -> i64
```

### `i64x4.lane` · [L404](https://github.com/egoist/grace/blob/master/std/simd.grace#L404)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i64x4.with_lane` · [L405](https://github.com/egoist/grace/blob/master/std/simd.grace#L405)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i64x4
```

### `f64x4.splat` · [L409](https://github.com/egoist/grace/blob/master/std/simd.grace#L409)

```grace
pub fn splat(v: f64) -> f64x4
```

### `f64x4.zero` · [L410](https://github.com/egoist/grace/blob/master/std/simd.grace#L410)

```grace
pub fn zero() -> f64x4
```

### `f64x4.load` · [L411](https://github.com/egoist/grace/blob/master/std/simd.grace#L411)

```grace
pub fn load(buf: Bytes, off: i64) -> f64x4
```

### `f64x4.load_vec` · [L412](https://github.com/egoist/grace/blob/master/std/simd.grace#L412)

```grace
pub fn load_vec(v: Vec[f64], idx: i64) -> f64x4
```

### `f64x4.store` · [L413](https://github.com/egoist/grace/blob/master/std/simd.grace#L413)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f64x4.store_vec` · [L414](https://github.com/egoist/grace/blob/master/std/simd.grace#L414)

```grace
pub fn store_vec(self, mut v: Vec[f64], idx: i64)
```

### `f64x4.fma` · [L415](https://github.com/egoist/grace/blob/master/std/simd.grace#L415)

```grace
pub fn fma(self, b: f64x4, c: f64x4) -> f64x4
```

### `f64x4.sqrt` · [L416](https://github.com/egoist/grace/blob/master/std/simd.grace#L416)

```grace
pub fn sqrt(self) -> f64x4
```

### `f64x4.abs` · [L417](https://github.com/egoist/grace/blob/master/std/simd.grace#L417)

```grace
pub fn abs(self) -> f64x4
```

### `f64x4.eq` · [L418](https://github.com/egoist/grace/blob/master/std/simd.grace#L418)

```grace
pub fn eq(self, other: f64x4) -> m64x4
```

### `f64x4.lt` · [L419](https://github.com/egoist/grace/blob/master/std/simd.grace#L419)

```grace
pub fn lt(self, other: f64x4) -> m64x4
```

### `f64x4.gt` · [L420](https://github.com/egoist/grace/blob/master/std/simd.grace#L420)

```grace
pub fn gt(self, other: f64x4) -> m64x4
```

### `f64x4.min` · [L421](https://github.com/egoist/grace/blob/master/std/simd.grace#L421)

```grace
pub fn min(self, other: f64x4) -> f64x4
```

### `f64x4.max` · [L422](https://github.com/egoist/grace/blob/master/std/simd.grace#L422)

```grace
pub fn max(self, other: f64x4) -> f64x4
```

### `f64x4.reduce_add` · [L423](https://github.com/egoist/grace/blob/master/std/simd.grace#L423)

```grace
pub fn reduce_add(self) -> f64
```

### `f64x4.reduce_min` · [L424](https://github.com/egoist/grace/blob/master/std/simd.grace#L424)

```grace
pub fn reduce_min(self) -> f64
```

### `f64x4.reduce_max` · [L425](https://github.com/egoist/grace/blob/master/std/simd.grace#L425)

```grace
pub fn reduce_max(self) -> f64
```

### `f64x4.lane` · [L426](https://github.com/egoist/grace/blob/master/std/simd.grace#L426)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f64x4.with_lane` · [L427](https://github.com/egoist/grace/blob/master/std/simd.grace#L427)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f64x4
```

