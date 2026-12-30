# `std.simd`

```grace
use std.simd
```

Grace Portable Hardware SIMD Vectors (`std.simd`).

First-class vector types lowered to hardware SIMD.
- **x86-64 (`-march=x86-64-v3`)**: AVX2 256-bit YMM (`vmovdqu`, `vpcmpeqb`, `vpmovmskb`, `tzcnt`)
- **ARM64 / Apple Silicon**: NEON 128-bit Q (`ldp`/`ld1`, `cmeq`, `umaxv`, `rbit`+`clz`)

Wider operations split over multiple native registers.
A 512-bit value uses two AVX2 vectors or four NEON vectors.
Comparison masks use bit 0 for lane 0. `.first_set()` returns -1 for an empty mask.

All `.load` and `.store` methods are memory-safe by default and automatically
bounds-check-elided by Grace's DBM verifier inside loops like `while i + 32 <= n`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/simd.grace)

## Types & Structs

### `u8x16` · [L15](https://github.com/egoist/grace/blob/master/std/simd.grace#L15)

```grace
pub struct u8x16
```

16-lane unsigned 8-bit vector (128-bit SSE2 / NEON).

### `u8x32` · [L17](https://github.com/egoist/grace/blob/master/std/simd.grace#L17)

```grace
pub struct u8x32
```

32-lane unsigned 8-bit vector (256-bit AVX2 / 2x NEON).

### `i32x4` · [L19](https://github.com/egoist/grace/blob/master/std/simd.grace#L19)

```grace
pub struct i32x4
```

4-lane signed 32-bit integer vector (128-bit).

### `i32x8` · [L21](https://github.com/egoist/grace/blob/master/std/simd.grace#L21)

```grace
pub struct i32x8
```

8-lane signed 32-bit integer vector (256-bit).

### `i32x16` · [L23](https://github.com/egoist/grace/blob/master/std/simd.grace#L23)

```grace
pub struct i32x16
```

16-lane signed 32-bit integer vector (512-bit 2x AVX2 / 4x NEON).

### `i64x2` · [L25](https://github.com/egoist/grace/blob/master/std/simd.grace#L25)

```grace
pub struct i64x2
```

2-lane signed 64-bit integer vector (128-bit).

### `i64x4` · [L27](https://github.com/egoist/grace/blob/master/std/simd.grace#L27)

```grace
pub struct i64x4
```

4-lane signed 64-bit integer vector (256-bit).

### `f32x4` · [L29](https://github.com/egoist/grace/blob/master/std/simd.grace#L29)

```grace
pub struct f32x4
```

4-lane 32-bit float vector (128-bit).

### `f32x8` · [L31](https://github.com/egoist/grace/blob/master/std/simd.grace#L31)

```grace
pub struct f32x8
```

8-lane 32-bit float vector (256-bit).

### `f32x16` · [L33](https://github.com/egoist/grace/blob/master/std/simd.grace#L33)

```grace
pub struct f32x16
```

16-lane 32-bit float vector (512-bit 2x AVX2 / 4x NEON).

### `f64x2` · [L35](https://github.com/egoist/grace/blob/master/std/simd.grace#L35)

```grace
pub struct f64x2
```

2-lane 64-bit float vector (128-bit).

### `f64x4` · [L37](https://github.com/egoist/grace/blob/master/std/simd.grace#L37)

```grace
pub struct f64x4
```

4-lane 64-bit float vector (256-bit).

### `m8x16` · [L40](https://github.com/egoist/grace/blob/master/std/simd.grace#L40)

```grace
pub struct m8x16
```

16-lane hardware comparison mask (`<16 x i1>`).

### `m8x32` · [L42](https://github.com/egoist/grace/blob/master/std/simd.grace#L42)

```grace
pub struct m8x32
```

32-lane hardware comparison mask (`<32 x i1>`).

### `m32x4` · [L44](https://github.com/egoist/grace/blob/master/std/simd.grace#L44)

```grace
pub struct m32x4
```

4-lane hardware comparison mask (`<4 x i1>`).

### `m32x8` · [L46](https://github.com/egoist/grace/blob/master/std/simd.grace#L46)

```grace
pub struct m32x8
```

8-lane hardware comparison mask (`<8 x i1>`).

### `m32x16` · [L48](https://github.com/egoist/grace/blob/master/std/simd.grace#L48)

```grace
pub struct m32x16
```

16-lane hardware comparison mask (`<16 x i1>`).

### `m64x2` · [L50](https://github.com/egoist/grace/blob/master/std/simd.grace#L50)

```grace
pub struct m64x2
```

2-lane hardware comparison mask (`<2 x i1>`).

### `m64x4` · [L52](https://github.com/egoist/grace/blob/master/std/simd.grace#L52)

```grace
pub struct m64x4
```

4-lane hardware comparison mask (`<4 x i1>`).

## Methods

### `u8x16.splat` · [L56](https://github.com/egoist/grace/blob/master/std/simd.grace#L56)

```grace
pub fn splat(v: i64) -> u8x16
```

Broadcasts scalar byte `v & 0xFF` to all 16 lanes.

### `u8x16.zero` · [L58](https://github.com/egoist/grace/blob/master/std/simd.grace#L58)

```grace
pub fn zero() -> u8x16
```

Returns an all-zero 16-byte vector.

### `u8x16.load` · [L60](https://github.com/egoist/grace/blob/master/std/simd.grace#L60)

```grace
pub fn load(buf: Bytes, off: i64) -> u8x16
```

Loads 16 unaligned bytes from `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x16.load_str` · [L62](https://github.com/egoist/grace/blob/master/std/simd.grace#L62)

```grace
pub fn load_str(s: str, off: i64) -> u8x16
```

Loads 16 unaligned bytes from string `s` at byte offset `off`.

### `u8x16.store` · [L64](https://github.com/egoist/grace/blob/master/std/simd.grace#L64)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

Stores 16 unaligned bytes into `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x16.eq` · [L66](https://github.com/egoist/grace/blob/master/std/simd.grace#L66)

```grace
pub fn eq(self, other: u8x16) -> m8x16
```

Lane-wise equality comparison returning a hardware 16-bit mask.

### `u8x16.ne` · [L68](https://github.com/egoist/grace/blob/master/std/simd.grace#L68)

```grace
pub fn ne(self, other: u8x16) -> m8x16
```

Lane-wise inequality comparison.

### `u8x16.lt` · [L70](https://github.com/egoist/grace/blob/master/std/simd.grace#L70)

```grace
pub fn lt(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `<` comparison.

### `u8x16.le` · [L72](https://github.com/egoist/grace/blob/master/std/simd.grace#L72)

```grace
pub fn le(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `<=` comparison.

### `u8x16.gt` · [L74](https://github.com/egoist/grace/blob/master/std/simd.grace#L74)

```grace
pub fn gt(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `>` comparison.

### `u8x16.ge` · [L76](https://github.com/egoist/grace/blob/master/std/simd.grace#L76)

```grace
pub fn ge(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `>=` comparison.

### `u8x16.movemask` · [L78](https://github.com/egoist/grace/blob/master/std/simd.grace#L78)

```grace
pub fn movemask(self) -> i64
```

Extracts the MSB of each byte lane into a 16-bit integer mask (`pmovmskb`).

### `u8x16.min` · [L80](https://github.com/egoist/grace/blob/master/std/simd.grace#L80)

```grace
pub fn min(self, other: u8x16) -> u8x16
```

Lane-wise unsigned minimum.

### `u8x16.max` · [L82](https://github.com/egoist/grace/blob/master/std/simd.grace#L82)

```grace
pub fn max(self, other: u8x16) -> u8x16
```

Lane-wise unsigned maximum.

### `u8x16.sat_add` · [L84](https://github.com/egoist/grace/blob/master/std/simd.grace#L84)

```grace
pub fn sat_add(self, other: u8x16) -> u8x16
```

Unsigned saturating lane-wise addition.

### `u8x16.sat_sub` · [L86](https://github.com/egoist/grace/blob/master/std/simd.grace#L86)

```grace
pub fn sat_sub(self, other: u8x16) -> u8x16
```

Unsigned saturating lane-wise subtraction.

### `u8x16.reduce_add` · [L88](https://github.com/egoist/grace/blob/master/std/simd.grace#L88)

```grace
pub fn reduce_add(self) -> i64
```

Sums all 16 lanes without 8-bit overflow (widened to 32-bit).

### `u8x16.reduce_min` · [L90](https://github.com/egoist/grace/blob/master/std/simd.grace#L90)

```grace
pub fn reduce_min(self) -> i64
```

Returns minimum byte across all 16 lanes.

### `u8x16.reduce_max` · [L92](https://github.com/egoist/grace/blob/master/std/simd.grace#L92)

```grace
pub fn reduce_max(self) -> i64
```

Returns maximum byte across all 16 lanes.

### `u8x16.lane` · [L94](https://github.com/egoist/grace/blob/master/std/simd.grace#L94)

```grace
pub fn lane(self, idx: i64) -> i64
```

Extracts byte at lane `idx` (0..15).

### `u8x16.with_lane` · [L96](https://github.com/egoist/grace/blob/master/std/simd.grace#L96)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> u8x16
```

Returns a new vector with lane `idx` replaced by `val`.

### `u8x16.dot_i8` · [L98](https://github.com/egoist/grace/blob/master/std/simd.grace#L98)

```grace
pub fn dot_i8(self, other: u8x16) -> i64
```

Signed 16-lane int8×int8 dot product (`sum(sext(self[i]) * sext(other[i]))`).

### `u8x16.concat` · [L100](https://github.com/egoist/grace/blob/master/std/simd.grace#L100)

```grace
pub fn concat(self, hi: u8x16) -> u8x32
```

Concatenates `self` (low 16 bytes) and `hi` (high 16 bytes) into a `u8x32` (`vinserti128`).

### `u8x16.shuffle` · [L102](https://github.com/egoist/grace/blob/master/std/simd.grace#L102)

```grace
pub fn shuffle(self, idx: u8x16) -> u8x16
```

Permutes bytes of `self` according to lane indices in `idx` (`vpshufb` / NEON `tbl` / Wasm `swizzle`).

### `u8x16.as_i32x4` · [L104](https://github.com/egoist/grace/blob/master/std/simd.grace#L104)

```grace
pub fn as_i32x4(self) -> i32x4
```

Reinterprets raw 128-bit pattern as `i32x4` (zero-cost bitcast).

### `u8x32.splat` · [L109](https://github.com/egoist/grace/blob/master/std/simd.grace#L109)

```grace
pub fn splat(v: i64) -> u8x32
```

Broadcasts scalar byte `v & 0xFF` to all 32 lanes (`vpbroadcastb`).

### `u8x32.zero` · [L111](https://github.com/egoist/grace/blob/master/std/simd.grace#L111)

```grace
pub fn zero() -> u8x32
```

Returns an all-zero 32-byte vector.

### `u8x32.load` · [L113](https://github.com/egoist/grace/blob/master/std/simd.grace#L113)

```grace
pub fn load(buf: Bytes, off: i64) -> u8x32
```

Loads 32 unaligned bytes from `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x32.load_str` · [L115](https://github.com/egoist/grace/blob/master/std/simd.grace#L115)

```grace
pub fn load_str(s: str, off: i64) -> u8x32
```

Loads 32 unaligned bytes from string `s` at byte offset `off`.

### `u8x32.store` · [L117](https://github.com/egoist/grace/blob/master/std/simd.grace#L117)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

Stores 32 unaligned bytes into `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x32.eq` · [L119](https://github.com/egoist/grace/blob/master/std/simd.grace#L119)

```grace
pub fn eq(self, other: u8x32) -> m8x32
```

Lane-wise equality comparison (`vpcmpeqb` / `cmeq`).

### `u8x32.ne` · [L121](https://github.com/egoist/grace/blob/master/std/simd.grace#L121)

```grace
pub fn ne(self, other: u8x32) -> m8x32
```

Lane-wise inequality comparison.

### `u8x32.lt` · [L123](https://github.com/egoist/grace/blob/master/std/simd.grace#L123)

```grace
pub fn lt(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `<` comparison.

### `u8x32.le` · [L125](https://github.com/egoist/grace/blob/master/std/simd.grace#L125)

```grace
pub fn le(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `<=` comparison.

### `u8x32.gt` · [L127](https://github.com/egoist/grace/blob/master/std/simd.grace#L127)

```grace
pub fn gt(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `>` comparison.

### `u8x32.ge` · [L129](https://github.com/egoist/grace/blob/master/std/simd.grace#L129)

```grace
pub fn ge(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `>=` comparison.

### `u8x32.movemask` · [L131](https://github.com/egoist/grace/blob/master/std/simd.grace#L131)

```grace
pub fn movemask(self) -> i64
```

Extracts the MSB of each byte lane into a 32-bit integer mask (`vpmovmskb`).

### `u8x32.min` · [L133](https://github.com/egoist/grace/blob/master/std/simd.grace#L133)

```grace
pub fn min(self, other: u8x32) -> u8x32
```

Lane-wise unsigned minimum.

### `u8x32.max` · [L135](https://github.com/egoist/grace/blob/master/std/simd.grace#L135)

```grace
pub fn max(self, other: u8x32) -> u8x32
```

Lane-wise unsigned maximum.

### `u8x32.sat_add` · [L137](https://github.com/egoist/grace/blob/master/std/simd.grace#L137)

```grace
pub fn sat_add(self, other: u8x32) -> u8x32
```

Unsigned saturating lane-wise addition.

### `u8x32.sat_sub` · [L139](https://github.com/egoist/grace/blob/master/std/simd.grace#L139)

```grace
pub fn sat_sub(self, other: u8x32) -> u8x32
```

Unsigned saturating lane-wise subtraction.

### `u8x32.reduce_add` · [L141](https://github.com/egoist/grace/blob/master/std/simd.grace#L141)

```grace
pub fn reduce_add(self) -> i64
```

Sums all 32 lanes without 8-bit overflow (widened to 32-bit).

### `u8x32.reduce_min` · [L143](https://github.com/egoist/grace/blob/master/std/simd.grace#L143)

```grace
pub fn reduce_min(self) -> i64
```

Returns minimum byte across all 32 lanes.

### `u8x32.reduce_max` · [L145](https://github.com/egoist/grace/blob/master/std/simd.grace#L145)

```grace
pub fn reduce_max(self) -> i64
```

Returns maximum byte across all 32 lanes.

### `u8x32.lane` · [L147](https://github.com/egoist/grace/blob/master/std/simd.grace#L147)

```grace
pub fn lane(self, idx: i64) -> i64
```

Extracts byte at lane `idx` (0..31).

### `u8x32.with_lane` · [L149](https://github.com/egoist/grace/blob/master/std/simd.grace#L149)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> u8x32
```

Returns a new vector with lane `idx` replaced by `val`.

### `u8x32.pack_i32x8` · [L151](https://github.com/egoist/grace/blob/master/std/simd.grace#L151)

```grace
pub fn pack_i32x8(a: i32x8, b: i32x8, c: i32x8, d: i32x8) -> u8x32
```

Packs four `i32x8` vectors (truncated to low 8 bits per lane) into 32 contiguous bytes.

### `u8x32.sum_i8` · [L153](https://github.com/egoist/grace/blob/master/std/simd.grace#L153)

```grace
pub fn sum_i8(self) -> i64
```

Signed sum of all 32 `i8` lanes.

### `u8x32.dot_i8` · [L155](https://github.com/egoist/grace/blob/master/std/simd.grace#L155)

```grace
pub fn dot_i8(self, other: u8x32) -> i64
```

Signed 32-lane int8×int8 dot product (`sum(sext(self[i]) * sext(other[i]))` -> AVX2/AVX-512 `vpmaddwd` / NEON `sdot`).

### `u8x32.dot_u8_i8` · [L157](https://github.com/egoist/grace/blob/master/std/simd.grace#L157)

```grace
pub fn dot_u8_i8(self, other: u8x32) -> i64
```

Unsigned×signed 32-lane dot product (`sum(zext(self[i]) * sext(other[i]))` -> AVX-512 VNNI `vpdpbusd` / NEON `usdot`).

### `u8x32.dot_i8_vec` · [L159](https://github.com/egoist/grace/blob/master/std/simd.grace#L159)

```grace
pub fn dot_i8_vec(self, other: u8x32) -> i32x8
```

Zero-hsum signed 32-lane dot product returning 8 partial `i32` sums (`i32x8`).

### `u8x32.dot_u8_i8_vec` · [L161](https://github.com/egoist/grace/blob/master/std/simd.grace#L161)

```grace
pub fn dot_u8_i8_vec(self, other: u8x32) -> i32x8
```

Zero-hsum unsigned×signed 32-lane dot product returning 8 partial `i32` sums (`i32x8`).

### `u8x32.dot_i8_vec16` · [L163](https://github.com/egoist/grace/blob/master/std/simd.grace#L163)

```grace
pub fn dot_i8_vec16(self, other: u8x32) -> i32x16
```

Zero-hsum signed 32-lane pairwise dot product returning 16 `i32` partial sums (`i32x16` -> single AVX-512 `vpmaddwd zmm`).

### `u8x32.dot_u8_i8_vec16` · [L165](https://github.com/egoist/grace/blob/master/std/simd.grace#L165)

```grace
pub fn dot_u8_i8_vec16(self, other: u8x32) -> i32x16
```

Zero-hsum unsigned×signed 32-lane pairwise dot product returning 16 `i32` partial sums (`i32x16` -> single AVX-512 `vpmaddwd zmm`).

### `u8x32.shuffle` · [L167](https://github.com/egoist/grace/blob/master/std/simd.grace#L167)

```grace
pub fn shuffle(self, idx: u8x32) -> u8x32
```

Permutes bytes in each 128-bit half according to lane indices in `idx` (`vpshufb`).

### `u8x32.as_i32x8` · [L169](https://github.com/egoist/grace/blob/master/std/simd.grace#L169)

```grace
pub fn as_i32x8(self) -> i32x8
```

Reinterprets raw 256-bit pattern as `i32x8` (zero-cost bitcast).

### `m8x32.bitmask` · [L174](https://github.com/egoist/grace/blob/master/std/simd.grace#L174)

```grace
pub fn bitmask(self) -> i64
```

Packs all 32 comparison mask bits into a 32-bit integer (`vpmovmskb`).

### `m8x32.any` · [L176](https://github.com/egoist/grace/blob/master/std/simd.grace#L176)

```grace
pub fn any(self) -> bool
```

Returns `true` if any lane is true (`umaxv` on ARM64 NEON, `vpmovmskb+test` on AVX2).

### `m8x32.all` · [L178](https://github.com/egoist/grace/blob/master/std/simd.grace#L178)

```grace
pub fn all(self) -> bool
```

Returns `true` if all 32 lanes are true.

### `m8x32.none` · [L180](https://github.com/egoist/grace/blob/master/std/simd.grace#L180)

```grace
pub fn none(self) -> bool
```

Returns `true` if no lane is true.

### `m8x32.count_ones` · [L182](https://github.com/egoist/grace/blob/master/std/simd.grace#L182)

```grace
pub fn count_ones(self) -> i64
```

Counts how many lanes are true (`popcnt`).

### `m8x32.first_set` · [L184](https://github.com/egoist/grace/blob/master/std/simd.grace#L184)

```grace
pub fn first_set(self) -> i64
```

Returns index of the first true lane (`ctz`), or `-1` if none.

### `m8x32.select` · [L186](https://github.com/egoist/grace/blob/master/std/simd.grace#L186)

```grace
pub fn select(self, a: u8x32, b: u8x32) -> u8x32
```

Selects lane-wise from `a` where true, else `b`.

### `m8x16.bitmask` · [L191](https://github.com/egoist/grace/blob/master/std/simd.grace#L191)

```grace
pub fn bitmask(self) -> i64
```

Packs all 16 comparison mask bits into a 16-bit integer.

### `m8x16.any` · [L193](https://github.com/egoist/grace/blob/master/std/simd.grace#L193)

```grace
pub fn any(self) -> bool
```

Returns `true` if any lane is true.

### `m8x16.all` · [L195](https://github.com/egoist/grace/blob/master/std/simd.grace#L195)

```grace
pub fn all(self) -> bool
```

Returns `true` if all 16 lanes are true.

### `m8x16.none` · [L197](https://github.com/egoist/grace/blob/master/std/simd.grace#L197)

```grace
pub fn none(self) -> bool
```

Returns `true` if no lane is true.

### `m8x16.count_ones` · [L199](https://github.com/egoist/grace/blob/master/std/simd.grace#L199)

```grace
pub fn count_ones(self) -> i64
```

Counts how many lanes are true.

### `m8x16.first_set` · [L201](https://github.com/egoist/grace/blob/master/std/simd.grace#L201)

```grace
pub fn first_set(self) -> i64
```

Returns index of the first true lane, or `-1` if none.

### `m8x16.select` · [L203](https://github.com/egoist/grace/blob/master/std/simd.grace#L203)

```grace
pub fn select(self, a: u8x16, b: u8x16) -> u8x16
```

Selects lane-wise from `a` where true, else `b`.

### `i32x4.splat` · [L207](https://github.com/egoist/grace/blob/master/std/simd.grace#L207)

```grace
pub fn splat(v: i64) -> i32x4
```

### `i32x4.zero` · [L208](https://github.com/egoist/grace/blob/master/std/simd.grace#L208)

```grace
pub fn zero() -> i32x4
```

### `i32x4.load` · [L209](https://github.com/egoist/grace/blob/master/std/simd.grace#L209)

```grace
pub fn load(buf: Bytes, off: i64) -> i32x4
```

### `i32x4.load_vec` · [L210](https://github.com/egoist/grace/blob/master/std/simd.grace#L210)

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x4
```

### `i32x4.load_i8` · [L212](https://github.com/egoist/grace/blob/master/std/simd.grace#L212)

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x4
```

Loads 4 signed `i8` bytes from `buf` at `off` and sign-extends to `i32x4`.

### `i32x4.load_u8` · [L214](https://github.com/egoist/grace/blob/master/std/simd.grace#L214)

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x4
```

Loads 4 unsigned `u8` bytes from `buf` at `off` and zero-extends to `i32x4`.

### `i32x4.load_i16` · [L216](https://github.com/egoist/grace/blob/master/std/simd.grace#L216)

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x4
```

Loads 4 signed `i16` values from `buf` at `off` and sign-extends to `i32x4`.

### `i32x4.load_u16` · [L218](https://github.com/egoist/grace/blob/master/std/simd.grace#L218)

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x4
```

Loads 4 unsigned `u16` values from `buf` at `off` and zero-extends to `i32x4`.

### `i32x4.store` · [L219](https://github.com/egoist/grace/blob/master/std/simd.grace#L219)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x4.store_vec` · [L220](https://github.com/egoist/grace/blob/master/std/simd.grace#L220)

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x4.to_f32x4` · [L222](https://github.com/egoist/grace/blob/master/std/simd.grace#L222)

```grace
pub fn to_f32x4(self) -> f32x4
```

Converts 4 signed `i32` lanes to `f32x4` (`cvtdq2ps` / `scvtf`).

### `i32x4.eq` · [L223](https://github.com/egoist/grace/blob/master/std/simd.grace#L223)

```grace
pub fn eq(self, other: i32x4) -> m32x4
```

### `i32x4.ne` · [L224](https://github.com/egoist/grace/blob/master/std/simd.grace#L224)

```grace
pub fn ne(self, other: i32x4) -> m32x4
```

### `i32x4.lt` · [L225](https://github.com/egoist/grace/blob/master/std/simd.grace#L225)

```grace
pub fn lt(self, other: i32x4) -> m32x4
```

### `i32x4.le` · [L226](https://github.com/egoist/grace/blob/master/std/simd.grace#L226)

```grace
pub fn le(self, other: i32x4) -> m32x4
```

### `i32x4.gt` · [L227](https://github.com/egoist/grace/blob/master/std/simd.grace#L227)

```grace
pub fn gt(self, other: i32x4) -> m32x4
```

### `i32x4.ge` · [L228](https://github.com/egoist/grace/blob/master/std/simd.grace#L228)

```grace
pub fn ge(self, other: i32x4) -> m32x4
```

### `i32x4.min` · [L229](https://github.com/egoist/grace/blob/master/std/simd.grace#L229)

```grace
pub fn min(self, other: i32x4) -> i32x4
```

### `i32x4.max` · [L230](https://github.com/egoist/grace/blob/master/std/simd.grace#L230)

```grace
pub fn max(self, other: i32x4) -> i32x4
```

### `i32x4.reduce_add` · [L231](https://github.com/egoist/grace/blob/master/std/simd.grace#L231)

```grace
pub fn reduce_add(self) -> i64
```

### `i32x4.reduce_min` · [L232](https://github.com/egoist/grace/blob/master/std/simd.grace#L232)

```grace
pub fn reduce_min(self) -> i64
```

### `i32x4.reduce_max` · [L233](https://github.com/egoist/grace/blob/master/std/simd.grace#L233)

```grace
pub fn reduce_max(self) -> i64
```

### `i32x4.lane` · [L234](https://github.com/egoist/grace/blob/master/std/simd.grace#L234)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x4.with_lane` · [L235](https://github.com/egoist/grace/blob/master/std/simd.grace#L235)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x4
```

### `i32x4.as_u8x16` · [L237](https://github.com/egoist/grace/blob/master/std/simd.grace#L237)

```grace
pub fn as_u8x16(self) -> u8x16
```

Reinterprets raw 128-bit pattern as `u8x16` (zero-cost bitcast).

### `i32x8.splat` · [L241](https://github.com/egoist/grace/blob/master/std/simd.grace#L241)

```grace
pub fn splat(v: i64) -> i32x8
```

### `i32x8.zero` · [L242](https://github.com/egoist/grace/blob/master/std/simd.grace#L242)

```grace
pub fn zero() -> i32x8
```

### `i32x8.load` · [L243](https://github.com/egoist/grace/blob/master/std/simd.grace#L243)

```grace
pub fn load(buf: Bytes, off: i64) -> i32x8
```

### `i32x8.load_vec` · [L244](https://github.com/egoist/grace/blob/master/std/simd.grace#L244)

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x8
```

### `i32x8.load_i8` · [L246](https://github.com/egoist/grace/blob/master/std/simd.grace#L246)

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x8
```

Loads 8 signed `i8` bytes from `buf` at `off` and sign-extends to `i32x8` (`vpmovsxbd` / `sxtl`).

### `i32x8.load_u8` · [L248](https://github.com/egoist/grace/blob/master/std/simd.grace#L248)

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x8
```

Loads 8 unsigned `u8` bytes from `buf` at `off` and zero-extends to `i32x8` (`vpmovzxbd` / `uxtl`).

### `i32x8.load_i16` · [L250](https://github.com/egoist/grace/blob/master/std/simd.grace#L250)

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x8
```

Loads 8 signed `i16` values from `buf` at `off` and sign-extends to `i32x8` (`vpmovsxwd`).

### `i32x8.load_u16` · [L252](https://github.com/egoist/grace/blob/master/std/simd.grace#L252)

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x8
```

Loads 8 unsigned `u16` values from `buf` at `off` and zero-extends to `i32x8` (`vpmovzxwd`).

### `i32x8.store` · [L253](https://github.com/egoist/grace/blob/master/std/simd.grace#L253)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x8.store_vec` · [L254](https://github.com/egoist/grace/blob/master/std/simd.grace#L254)

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x8.to_f32x8` · [L256](https://github.com/egoist/grace/blob/master/std/simd.grace#L256)

```grace
pub fn to_f32x8(self) -> f32x8
```

Converts 8 signed `i32` lanes to `f32x8` (`vcvtdq2ps` / `scvtf`).

### `i32x8.eq` · [L257](https://github.com/egoist/grace/blob/master/std/simd.grace#L257)

```grace
pub fn eq(self, other: i32x8) -> m32x8
```

### `i32x8.ne` · [L258](https://github.com/egoist/grace/blob/master/std/simd.grace#L258)

```grace
pub fn ne(self, other: i32x8) -> m32x8
```

### `i32x8.lt` · [L259](https://github.com/egoist/grace/blob/master/std/simd.grace#L259)

```grace
pub fn lt(self, other: i32x8) -> m32x8
```

### `i32x8.le` · [L260](https://github.com/egoist/grace/blob/master/std/simd.grace#L260)

```grace
pub fn le(self, other: i32x8) -> m32x8
```

### `i32x8.gt` · [L261](https://github.com/egoist/grace/blob/master/std/simd.grace#L261)

```grace
pub fn gt(self, other: i32x8) -> m32x8
```

### `i32x8.ge` · [L262](https://github.com/egoist/grace/blob/master/std/simd.grace#L262)

```grace
pub fn ge(self, other: i32x8) -> m32x8
```

### `i32x8.min` · [L263](https://github.com/egoist/grace/blob/master/std/simd.grace#L263)

```grace
pub fn min(self, other: i32x8) -> i32x8
```

### `i32x8.max` · [L264](https://github.com/egoist/grace/blob/master/std/simd.grace#L264)

```grace
pub fn max(self, other: i32x8) -> i32x8
```

### `i32x8.reduce_add` · [L265](https://github.com/egoist/grace/blob/master/std/simd.grace#L265)

```grace
pub fn reduce_add(self) -> i64
```

### `i32x8.reduce_min` · [L266](https://github.com/egoist/grace/blob/master/std/simd.grace#L266)

```grace
pub fn reduce_min(self) -> i64
```

### `i32x8.reduce_max` · [L267](https://github.com/egoist/grace/blob/master/std/simd.grace#L267)

```grace
pub fn reduce_max(self) -> i64
```

### `i32x8.lane` · [L268](https://github.com/egoist/grace/blob/master/std/simd.grace#L268)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x8.with_lane` · [L269](https://github.com/egoist/grace/blob/master/std/simd.grace#L269)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x8
```

### `i32x8.as_u8x32` · [L271](https://github.com/egoist/grace/blob/master/std/simd.grace#L271)

```grace
pub fn as_u8x32(self) -> u8x32
```

Reinterprets raw 256-bit pattern as `u8x32` (zero-cost bitcast).

### `i32x16.splat` · [L275](https://github.com/egoist/grace/blob/master/std/simd.grace#L275)

```grace
pub fn splat(v: i64) -> i32x16
```

### `i32x16.zero` · [L276](https://github.com/egoist/grace/blob/master/std/simd.grace#L276)

```grace
pub fn zero() -> i32x16
```

### `i32x16.load` · [L277](https://github.com/egoist/grace/blob/master/std/simd.grace#L277)

```grace
pub fn load(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_vec` · [L278](https://github.com/egoist/grace/blob/master/std/simd.grace#L278)

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x16
```

### `i32x16.load_i8` · [L279](https://github.com/egoist/grace/blob/master/std/simd.grace#L279)

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_u8` · [L280](https://github.com/egoist/grace/blob/master/std/simd.grace#L280)

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_i16` · [L281](https://github.com/egoist/grace/blob/master/std/simd.grace#L281)

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_u16` · [L282](https://github.com/egoist/grace/blob/master/std/simd.grace#L282)

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.store` · [L283](https://github.com/egoist/grace/blob/master/std/simd.grace#L283)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x16.store_vec` · [L284](https://github.com/egoist/grace/blob/master/std/simd.grace#L284)

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x16.to_f32x16` · [L286](https://github.com/egoist/grace/blob/master/std/simd.grace#L286)

```grace
pub fn to_f32x16(self) -> f32x16
```

Converts 16 signed `i32` lanes to `f32x16` (`vcvtdq2ps zmm` / 2x AVX2).

### `i32x16.as_f32x16` · [L288](https://github.com/egoist/grace/blob/master/std/simd.grace#L288)

```grace
pub fn as_f32x16(self) -> f32x16
```

Reinterprets the raw 32-bit patterns of 16 `i32` lanes as `f32x16` (zero-cost bitcast).

### `i32x16.eq` · [L289](https://github.com/egoist/grace/blob/master/std/simd.grace#L289)

```grace
pub fn eq(self, other: i32x16) -> m32x16
```

### `i32x16.ne` · [L290](https://github.com/egoist/grace/blob/master/std/simd.grace#L290)

```grace
pub fn ne(self, other: i32x16) -> m32x16
```

### `i32x16.lt` · [L291](https://github.com/egoist/grace/blob/master/std/simd.grace#L291)

```grace
pub fn lt(self, other: i32x16) -> m32x16
```

### `i32x16.le` · [L292](https://github.com/egoist/grace/blob/master/std/simd.grace#L292)

```grace
pub fn le(self, other: i32x16) -> m32x16
```

### `i32x16.gt` · [L293](https://github.com/egoist/grace/blob/master/std/simd.grace#L293)

```grace
pub fn gt(self, other: i32x16) -> m32x16
```

### `i32x16.ge` · [L294](https://github.com/egoist/grace/blob/master/std/simd.grace#L294)

```grace
pub fn ge(self, other: i32x16) -> m32x16
```

### `i32x16.min` · [L295](https://github.com/egoist/grace/blob/master/std/simd.grace#L295)

```grace
pub fn min(self, other: i32x16) -> i32x16
```

### `i32x16.max` · [L296](https://github.com/egoist/grace/blob/master/std/simd.grace#L296)

```grace
pub fn max(self, other: i32x16) -> i32x16
```

### `i32x16.reduce_add` · [L297](https://github.com/egoist/grace/blob/master/std/simd.grace#L297)

```grace
pub fn reduce_add(self) -> i64
```

### `i32x16.reduce_min` · [L298](https://github.com/egoist/grace/blob/master/std/simd.grace#L298)

```grace
pub fn reduce_min(self) -> i64
```

### `i32x16.reduce_max` · [L299](https://github.com/egoist/grace/blob/master/std/simd.grace#L299)

```grace
pub fn reduce_max(self) -> i64
```

### `i32x16.lane` · [L300](https://github.com/egoist/grace/blob/master/std/simd.grace#L300)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x16.with_lane` · [L301](https://github.com/egoist/grace/blob/master/std/simd.grace#L301)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x16
```

### `f32x4.splat` · [L305](https://github.com/egoist/grace/blob/master/std/simd.grace#L305)

```grace
pub fn splat(v: f64) -> f32x4
```

### `f32x4.zero` · [L306](https://github.com/egoist/grace/blob/master/std/simd.grace#L306)

```grace
pub fn zero() -> f32x4
```

### `f32x4.load` · [L307](https://github.com/egoist/grace/blob/master/std/simd.grace#L307)

```grace
pub fn load(buf: Bytes, off: i64) -> f32x4
```

### `f32x4.load_vec` · [L308](https://github.com/egoist/grace/blob/master/std/simd.grace#L308)

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x4
```

### `f32x4.store` · [L309](https://github.com/egoist/grace/blob/master/std/simd.grace#L309)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x4.store_vec` · [L310](https://github.com/egoist/grace/blob/master/std/simd.grace#L310)

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x4.fma` · [L312](https://github.com/egoist/grace/blob/master/std/simd.grace#L312)

```grace
pub fn fma(self, b: f32x4, c: f32x4) -> f32x4
```

Fused multiply-add `self * b + c` (`vfmadd231ps` / `fmla`).

### `f32x4.sqrt` · [L314](https://github.com/egoist/grace/blob/master/std/simd.grace#L314)

```grace
pub fn sqrt(self) -> f32x4
```

Lane-wise square root (`sqrtps` / `fsqrt`).

### `f32x4.abs` · [L316](https://github.com/egoist/grace/blob/master/std/simd.grace#L316)

```grace
pub fn abs(self) -> f32x4
```

Lane-wise absolute value.

### `f32x4.to_i32x4` · [L318](https://github.com/egoist/grace/blob/master/std/simd.grace#L318)

```grace
pub fn to_i32x4(self) -> i32x4
```

Truncating conversion from `f32x4` to `i32x4`.

### `f32x4.eq` · [L319](https://github.com/egoist/grace/blob/master/std/simd.grace#L319)

```grace
pub fn eq(self, other: f32x4) -> m32x4
```

### `f32x4.ne` · [L320](https://github.com/egoist/grace/blob/master/std/simd.grace#L320)

```grace
pub fn ne(self, other: f32x4) -> m32x4
```

### `f32x4.lt` · [L321](https://github.com/egoist/grace/blob/master/std/simd.grace#L321)

```grace
pub fn lt(self, other: f32x4) -> m32x4
```

### `f32x4.le` · [L322](https://github.com/egoist/grace/blob/master/std/simd.grace#L322)

```grace
pub fn le(self, other: f32x4) -> m32x4
```

### `f32x4.gt` · [L323](https://github.com/egoist/grace/blob/master/std/simd.grace#L323)

```grace
pub fn gt(self, other: f32x4) -> m32x4
```

### `f32x4.ge` · [L324](https://github.com/egoist/grace/blob/master/std/simd.grace#L324)

```grace
pub fn ge(self, other: f32x4) -> m32x4
```

### `f32x4.min` · [L325](https://github.com/egoist/grace/blob/master/std/simd.grace#L325)

```grace
pub fn min(self, other: f32x4) -> f32x4
```

### `f32x4.max` · [L326](https://github.com/egoist/grace/blob/master/std/simd.grace#L326)

```grace
pub fn max(self, other: f32x4) -> f32x4
```

### `f32x4.reduce_add` · [L327](https://github.com/egoist/grace/blob/master/std/simd.grace#L327)

```grace
pub fn reduce_add(self) -> f64
```

### `f32x4.reduce_min` · [L328](https://github.com/egoist/grace/blob/master/std/simd.grace#L328)

```grace
pub fn reduce_min(self) -> f64
```

### `f32x4.reduce_max` · [L329](https://github.com/egoist/grace/blob/master/std/simd.grace#L329)

```grace
pub fn reduce_max(self) -> f64
```

### `f32x4.lane` · [L330](https://github.com/egoist/grace/blob/master/std/simd.grace#L330)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x4.with_lane` · [L331](https://github.com/egoist/grace/blob/master/std/simd.grace#L331)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x4
```

### `f32x8.splat` · [L335](https://github.com/egoist/grace/blob/master/std/simd.grace#L335)

```grace
pub fn splat(v: f64) -> f32x8
```

### `f32x8.zero` · [L336](https://github.com/egoist/grace/blob/master/std/simd.grace#L336)

```grace
pub fn zero() -> f32x8
```

### `f32x8.load` · [L337](https://github.com/egoist/grace/blob/master/std/simd.grace#L337)

```grace
pub fn load(buf: Bytes, off: i64) -> f32x8
```

### `f32x8.load_vec` · [L338](https://github.com/egoist/grace/blob/master/std/simd.grace#L338)

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x8
```

### `f32x8.store` · [L339](https://github.com/egoist/grace/blob/master/std/simd.grace#L339)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x8.store_vec` · [L340](https://github.com/egoist/grace/blob/master/std/simd.grace#L340)

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x8.fma` · [L342](https://github.com/egoist/grace/blob/master/std/simd.grace#L342)

```grace
pub fn fma(self, b: f32x8, c: f32x8) -> f32x8
```

Fused multiply-add `self * b + c` (`vfmadd231ps ymm` / 2x NEON `fmla`).

### `f32x8.sqrt` · [L344](https://github.com/egoist/grace/blob/master/std/simd.grace#L344)

```grace
pub fn sqrt(self) -> f32x8
```

Lane-wise square root (`vsqrtps` / 2x NEON `fsqrt`).

### `f32x8.abs` · [L346](https://github.com/egoist/grace/blob/master/std/simd.grace#L346)

```grace
pub fn abs(self) -> f32x8
```

Lane-wise absolute value.

### `f32x8.to_i32x8` · [L348](https://github.com/egoist/grace/blob/master/std/simd.grace#L348)

```grace
pub fn to_i32x8(self) -> i32x8
```

Truncating conversion from `f32x8` to `i32x8` (`vcvttps2dq` / `fcvtzs`).

### `f32x8.eq` · [L349](https://github.com/egoist/grace/blob/master/std/simd.grace#L349)

```grace
pub fn eq(self, other: f32x8) -> m32x8
```

### `f32x8.ne` · [L350](https://github.com/egoist/grace/blob/master/std/simd.grace#L350)

```grace
pub fn ne(self, other: f32x8) -> m32x8
```

### `f32x8.lt` · [L351](https://github.com/egoist/grace/blob/master/std/simd.grace#L351)

```grace
pub fn lt(self, other: f32x8) -> m32x8
```

### `f32x8.le` · [L352](https://github.com/egoist/grace/blob/master/std/simd.grace#L352)

```grace
pub fn le(self, other: f32x8) -> m32x8
```

### `f32x8.gt` · [L353](https://github.com/egoist/grace/blob/master/std/simd.grace#L353)

```grace
pub fn gt(self, other: f32x8) -> m32x8
```

### `f32x8.ge` · [L354](https://github.com/egoist/grace/blob/master/std/simd.grace#L354)

```grace
pub fn ge(self, other: f32x8) -> m32x8
```

### `f32x8.min` · [L355](https://github.com/egoist/grace/blob/master/std/simd.grace#L355)

```grace
pub fn min(self, other: f32x8) -> f32x8
```

### `f32x8.max` · [L356](https://github.com/egoist/grace/blob/master/std/simd.grace#L356)

```grace
pub fn max(self, other: f32x8) -> f32x8
```

### `f32x8.reduce_add` · [L357](https://github.com/egoist/grace/blob/master/std/simd.grace#L357)

```grace
pub fn reduce_add(self) -> f64
```

### `f32x8.reduce_min` · [L358](https://github.com/egoist/grace/blob/master/std/simd.grace#L358)

```grace
pub fn reduce_min(self) -> f64
```

### `f32x8.reduce_max` · [L359](https://github.com/egoist/grace/blob/master/std/simd.grace#L359)

```grace
pub fn reduce_max(self) -> f64
```

### `f32x8.lane` · [L360](https://github.com/egoist/grace/blob/master/std/simd.grace#L360)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x8.with_lane` · [L361](https://github.com/egoist/grace/blob/master/std/simd.grace#L361)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x8
```

### `f32x8.concat` · [L363](https://github.com/egoist/grace/blob/master/std/simd.grace#L363)

```grace
pub fn concat(self, hi: f32x8) -> f32x16
```

Concatenates `self` (low 8 floats) and `hi` (high 8 floats) into a 16-lane `f32x16`.

### `f32x16.splat` · [L367](https://github.com/egoist/grace/blob/master/std/simd.grace#L367)

```grace
pub fn splat(v: f64) -> f32x16
```

### `f32x16.zero` · [L368](https://github.com/egoist/grace/blob/master/std/simd.grace#L368)

```grace
pub fn zero() -> f32x16
```

### `f32x16.load` · [L369](https://github.com/egoist/grace/blob/master/std/simd.grace#L369)

```grace
pub fn load(buf: Bytes, off: i64) -> f32x16
```

### `f32x16.load_vec` · [L370](https://github.com/egoist/grace/blob/master/std/simd.grace#L370)

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x16
```

### `f32x16.store` · [L371](https://github.com/egoist/grace/blob/master/std/simd.grace#L371)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x16.store_vec` · [L372](https://github.com/egoist/grace/blob/master/std/simd.grace#L372)

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x16.fma` · [L374](https://github.com/egoist/grace/blob/master/std/simd.grace#L374)

```grace
pub fn fma(self, b: f32x16, c: f32x16) -> f32x16
```

Fused multiply-add `self * b + c` (`vfmadd231ps zmm` / 2x AVX2 / 4x NEON).

### `f32x16.sqrt` · [L375](https://github.com/egoist/grace/blob/master/std/simd.grace#L375)

```grace
pub fn sqrt(self) -> f32x16
```

### `f32x16.abs` · [L376](https://github.com/egoist/grace/blob/master/std/simd.grace#L376)

```grace
pub fn abs(self) -> f32x16
```

### `f32x16.to_i32x16` · [L377](https://github.com/egoist/grace/blob/master/std/simd.grace#L377)

```grace
pub fn to_i32x16(self) -> i32x16
```

### `f32x16.eq` · [L378](https://github.com/egoist/grace/blob/master/std/simd.grace#L378)

```grace
pub fn eq(self, other: f32x16) -> m32x16
```

### `f32x16.ne` · [L379](https://github.com/egoist/grace/blob/master/std/simd.grace#L379)

```grace
pub fn ne(self, other: f32x16) -> m32x16
```

### `f32x16.lt` · [L380](https://github.com/egoist/grace/blob/master/std/simd.grace#L380)

```grace
pub fn lt(self, other: f32x16) -> m32x16
```

### `f32x16.le` · [L381](https://github.com/egoist/grace/blob/master/std/simd.grace#L381)

```grace
pub fn le(self, other: f32x16) -> m32x16
```

### `f32x16.gt` · [L382](https://github.com/egoist/grace/blob/master/std/simd.grace#L382)

```grace
pub fn gt(self, other: f32x16) -> m32x16
```

### `f32x16.ge` · [L383](https://github.com/egoist/grace/blob/master/std/simd.grace#L383)

```grace
pub fn ge(self, other: f32x16) -> m32x16
```

### `f32x16.min` · [L384](https://github.com/egoist/grace/blob/master/std/simd.grace#L384)

```grace
pub fn min(self, other: f32x16) -> f32x16
```

### `f32x16.max` · [L385](https://github.com/egoist/grace/blob/master/std/simd.grace#L385)

```grace
pub fn max(self, other: f32x16) -> f32x16
```

### `f32x16.reduce_add` · [L386](https://github.com/egoist/grace/blob/master/std/simd.grace#L386)

```grace
pub fn reduce_add(self) -> f64
```

### `f32x16.reduce_min` · [L387](https://github.com/egoist/grace/blob/master/std/simd.grace#L387)

```grace
pub fn reduce_min(self) -> f64
```

### `f32x16.reduce_max` · [L388](https://github.com/egoist/grace/blob/master/std/simd.grace#L388)

```grace
pub fn reduce_max(self) -> f64
```

### `f32x16.lane` · [L389](https://github.com/egoist/grace/blob/master/std/simd.grace#L389)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x16.with_lane` · [L390](https://github.com/egoist/grace/blob/master/std/simd.grace#L390)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x16
```

### `m32x4.bitmask` · [L394](https://github.com/egoist/grace/blob/master/std/simd.grace#L394)

```grace
pub fn bitmask(self) -> i64
```

### `m32x4.any` · [L395](https://github.com/egoist/grace/blob/master/std/simd.grace#L395)

```grace
pub fn any(self) -> bool
```

### `m32x4.all` · [L396](https://github.com/egoist/grace/blob/master/std/simd.grace#L396)

```grace
pub fn all(self) -> bool
```

### `m32x4.none` · [L397](https://github.com/egoist/grace/blob/master/std/simd.grace#L397)

```grace
pub fn none(self) -> bool
```

### `m32x4.count_ones` · [L398](https://github.com/egoist/grace/blob/master/std/simd.grace#L398)

```grace
pub fn count_ones(self) -> i64
```

### `m32x4.first_set` · [L399](https://github.com/egoist/grace/blob/master/std/simd.grace#L399)

```grace
pub fn first_set(self) -> i64
```

### `m32x4.select` · [L400](https://github.com/egoist/grace/blob/master/std/simd.grace#L400)

```grace
pub fn select(self, a: f32x4, b: f32x4) -> f32x4
```

### `m32x8.bitmask` · [L404](https://github.com/egoist/grace/blob/master/std/simd.grace#L404)

```grace
pub fn bitmask(self) -> i64
```

### `m32x8.any` · [L405](https://github.com/egoist/grace/blob/master/std/simd.grace#L405)

```grace
pub fn any(self) -> bool
```

### `m32x8.all` · [L406](https://github.com/egoist/grace/blob/master/std/simd.grace#L406)

```grace
pub fn all(self) -> bool
```

### `m32x8.none` · [L407](https://github.com/egoist/grace/blob/master/std/simd.grace#L407)

```grace
pub fn none(self) -> bool
```

### `m32x8.count_ones` · [L408](https://github.com/egoist/grace/blob/master/std/simd.grace#L408)

```grace
pub fn count_ones(self) -> i64
```

### `m32x8.first_set` · [L409](https://github.com/egoist/grace/blob/master/std/simd.grace#L409)

```grace
pub fn first_set(self) -> i64
```

### `m32x8.select` · [L410](https://github.com/egoist/grace/blob/master/std/simd.grace#L410)

```grace
pub fn select(self, a: f32x8, b: f32x8) -> f32x8
```

### `m32x16.bitmask` · [L414](https://github.com/egoist/grace/blob/master/std/simd.grace#L414)

```grace
pub fn bitmask(self) -> i64
```

### `m32x16.any` · [L415](https://github.com/egoist/grace/blob/master/std/simd.grace#L415)

```grace
pub fn any(self) -> bool
```

### `m32x16.all` · [L416](https://github.com/egoist/grace/blob/master/std/simd.grace#L416)

```grace
pub fn all(self) -> bool
```

### `m32x16.none` · [L417](https://github.com/egoist/grace/blob/master/std/simd.grace#L417)

```grace
pub fn none(self) -> bool
```

### `m32x16.count_ones` · [L418](https://github.com/egoist/grace/blob/master/std/simd.grace#L418)

```grace
pub fn count_ones(self) -> i64
```

### `m32x16.first_set` · [L419](https://github.com/egoist/grace/blob/master/std/simd.grace#L419)

```grace
pub fn first_set(self) -> i64
```

### `m32x16.select` · [L420](https://github.com/egoist/grace/blob/master/std/simd.grace#L420)

```grace
pub fn select(self, a: f32x16, b: f32x16) -> f32x16
```

### `i64x2.splat` · [L424](https://github.com/egoist/grace/blob/master/std/simd.grace#L424)

```grace
pub fn splat(v: i64) -> i64x2
```

### `i64x2.zero` · [L425](https://github.com/egoist/grace/blob/master/std/simd.grace#L425)

```grace
pub fn zero() -> i64x2
```

### `i64x2.load` · [L426](https://github.com/egoist/grace/blob/master/std/simd.grace#L426)

```grace
pub fn load(buf: Bytes, off: i64) -> i64x2
```

### `i64x2.load_vec` · [L427](https://github.com/egoist/grace/blob/master/std/simd.grace#L427)

```grace
pub fn load_vec(v: Vec, idx: i64) -> i64x2
```

### `i64x2.store` · [L428](https://github.com/egoist/grace/blob/master/std/simd.grace#L428)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i64x2.store_vec` · [L429](https://github.com/egoist/grace/blob/master/std/simd.grace#L429)

```grace
pub fn store_vec(self, mut v: Vec, idx: i64)
```

### `i64x2.eq` · [L430](https://github.com/egoist/grace/blob/master/std/simd.grace#L430)

```grace
pub fn eq(self, other: i64x2) -> m64x2
```

### `i64x2.ne` · [L431](https://github.com/egoist/grace/blob/master/std/simd.grace#L431)

```grace
pub fn ne(self, other: i64x2) -> m64x2
```

### `i64x2.lt` · [L432](https://github.com/egoist/grace/blob/master/std/simd.grace#L432)

```grace
pub fn lt(self, other: i64x2) -> m64x2
```

### `i64x2.le` · [L433](https://github.com/egoist/grace/blob/master/std/simd.grace#L433)

```grace
pub fn le(self, other: i64x2) -> m64x2
```

### `i64x2.gt` · [L434](https://github.com/egoist/grace/blob/master/std/simd.grace#L434)

```grace
pub fn gt(self, other: i64x2) -> m64x2
```

### `i64x2.ge` · [L435](https://github.com/egoist/grace/blob/master/std/simd.grace#L435)

```grace
pub fn ge(self, other: i64x2) -> m64x2
```

### `i64x2.min` · [L436](https://github.com/egoist/grace/blob/master/std/simd.grace#L436)

```grace
pub fn min(self, other: i64x2) -> i64x2
```

### `i64x2.max` · [L437](https://github.com/egoist/grace/blob/master/std/simd.grace#L437)

```grace
pub fn max(self, other: i64x2) -> i64x2
```

### `i64x2.reduce_add` · [L438](https://github.com/egoist/grace/blob/master/std/simd.grace#L438)

```grace
pub fn reduce_add(self) -> i64
```

### `i64x2.reduce_min` · [L439](https://github.com/egoist/grace/blob/master/std/simd.grace#L439)

```grace
pub fn reduce_min(self) -> i64
```

### `i64x2.reduce_max` · [L440](https://github.com/egoist/grace/blob/master/std/simd.grace#L440)

```grace
pub fn reduce_max(self) -> i64
```

### `i64x2.lane` · [L441](https://github.com/egoist/grace/blob/master/std/simd.grace#L441)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i64x2.with_lane` · [L442](https://github.com/egoist/grace/blob/master/std/simd.grace#L442)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i64x2
```

### `i64x4.splat` · [L446](https://github.com/egoist/grace/blob/master/std/simd.grace#L446)

```grace
pub fn splat(v: i64) -> i64x4
```

### `i64x4.zero` · [L447](https://github.com/egoist/grace/blob/master/std/simd.grace#L447)

```grace
pub fn zero() -> i64x4
```

### `i64x4.load` · [L448](https://github.com/egoist/grace/blob/master/std/simd.grace#L448)

```grace
pub fn load(buf: Bytes, off: i64) -> i64x4
```

### `i64x4.load_vec` · [L449](https://github.com/egoist/grace/blob/master/std/simd.grace#L449)

```grace
pub fn load_vec(v: Vec, idx: i64) -> i64x4
```

### `i64x4.store` · [L450](https://github.com/egoist/grace/blob/master/std/simd.grace#L450)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i64x4.store_vec` · [L451](https://github.com/egoist/grace/blob/master/std/simd.grace#L451)

```grace
pub fn store_vec(self, mut v: Vec, idx: i64)
```

### `i64x4.eq` · [L452](https://github.com/egoist/grace/blob/master/std/simd.grace#L452)

```grace
pub fn eq(self, other: i64x4) -> m64x4
```

### `i64x4.ne` · [L453](https://github.com/egoist/grace/blob/master/std/simd.grace#L453)

```grace
pub fn ne(self, other: i64x4) -> m64x4
```

### `i64x4.lt` · [L454](https://github.com/egoist/grace/blob/master/std/simd.grace#L454)

```grace
pub fn lt(self, other: i64x4) -> m64x4
```

### `i64x4.le` · [L455](https://github.com/egoist/grace/blob/master/std/simd.grace#L455)

```grace
pub fn le(self, other: i64x4) -> m64x4
```

### `i64x4.gt` · [L456](https://github.com/egoist/grace/blob/master/std/simd.grace#L456)

```grace
pub fn gt(self, other: i64x4) -> m64x4
```

### `i64x4.ge` · [L457](https://github.com/egoist/grace/blob/master/std/simd.grace#L457)

```grace
pub fn ge(self, other: i64x4) -> m64x4
```

### `i64x4.min` · [L458](https://github.com/egoist/grace/blob/master/std/simd.grace#L458)

```grace
pub fn min(self, other: i64x4) -> i64x4
```

### `i64x4.max` · [L459](https://github.com/egoist/grace/blob/master/std/simd.grace#L459)

```grace
pub fn max(self, other: i64x4) -> i64x4
```

### `i64x4.reduce_add` · [L460](https://github.com/egoist/grace/blob/master/std/simd.grace#L460)

```grace
pub fn reduce_add(self) -> i64
```

### `i64x4.reduce_min` · [L461](https://github.com/egoist/grace/blob/master/std/simd.grace#L461)

```grace
pub fn reduce_min(self) -> i64
```

### `i64x4.reduce_max` · [L462](https://github.com/egoist/grace/blob/master/std/simd.grace#L462)

```grace
pub fn reduce_max(self) -> i64
```

### `i64x4.lane` · [L463](https://github.com/egoist/grace/blob/master/std/simd.grace#L463)

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i64x4.with_lane` · [L464](https://github.com/egoist/grace/blob/master/std/simd.grace#L464)

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i64x4
```

### `f64x2.splat` · [L468](https://github.com/egoist/grace/blob/master/std/simd.grace#L468)

```grace
pub fn splat(v: f64) -> f64x2
```

### `f64x2.zero` · [L469](https://github.com/egoist/grace/blob/master/std/simd.grace#L469)

```grace
pub fn zero() -> f64x2
```

### `f64x2.load` · [L470](https://github.com/egoist/grace/blob/master/std/simd.grace#L470)

```grace
pub fn load(buf: Bytes, off: i64) -> f64x2
```

### `f64x2.load_vec` · [L471](https://github.com/egoist/grace/blob/master/std/simd.grace#L471)

```grace
pub fn load_vec(v: Vec[f64], idx: i64) -> f64x2
```

### `f64x2.store` · [L472](https://github.com/egoist/grace/blob/master/std/simd.grace#L472)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f64x2.store_vec` · [L473](https://github.com/egoist/grace/blob/master/std/simd.grace#L473)

```grace
pub fn store_vec(self, mut v: Vec[f64], idx: i64)
```

### `f64x2.fma` · [L474](https://github.com/egoist/grace/blob/master/std/simd.grace#L474)

```grace
pub fn fma(self, b: f64x2, c: f64x2) -> f64x2
```

### `f64x2.sqrt` · [L475](https://github.com/egoist/grace/blob/master/std/simd.grace#L475)

```grace
pub fn sqrt(self) -> f64x2
```

### `f64x2.abs` · [L476](https://github.com/egoist/grace/blob/master/std/simd.grace#L476)

```grace
pub fn abs(self) -> f64x2
```

### `f64x2.eq` · [L477](https://github.com/egoist/grace/blob/master/std/simd.grace#L477)

```grace
pub fn eq(self, other: f64x2) -> m64x2
```

### `f64x2.ne` · [L478](https://github.com/egoist/grace/blob/master/std/simd.grace#L478)

```grace
pub fn ne(self, other: f64x2) -> m64x2
```

### `f64x2.lt` · [L479](https://github.com/egoist/grace/blob/master/std/simd.grace#L479)

```grace
pub fn lt(self, other: f64x2) -> m64x2
```

### `f64x2.le` · [L480](https://github.com/egoist/grace/blob/master/std/simd.grace#L480)

```grace
pub fn le(self, other: f64x2) -> m64x2
```

### `f64x2.gt` · [L481](https://github.com/egoist/grace/blob/master/std/simd.grace#L481)

```grace
pub fn gt(self, other: f64x2) -> m64x2
```

### `f64x2.ge` · [L482](https://github.com/egoist/grace/blob/master/std/simd.grace#L482)

```grace
pub fn ge(self, other: f64x2) -> m64x2
```

### `f64x2.min` · [L483](https://github.com/egoist/grace/blob/master/std/simd.grace#L483)

```grace
pub fn min(self, other: f64x2) -> f64x2
```

### `f64x2.max` · [L484](https://github.com/egoist/grace/blob/master/std/simd.grace#L484)

```grace
pub fn max(self, other: f64x2) -> f64x2
```

### `f64x2.reduce_add` · [L485](https://github.com/egoist/grace/blob/master/std/simd.grace#L485)

```grace
pub fn reduce_add(self) -> f64
```

### `f64x2.reduce_min` · [L486](https://github.com/egoist/grace/blob/master/std/simd.grace#L486)

```grace
pub fn reduce_min(self) -> f64
```

### `f64x2.reduce_max` · [L487](https://github.com/egoist/grace/blob/master/std/simd.grace#L487)

```grace
pub fn reduce_max(self) -> f64
```

### `f64x2.lane` · [L488](https://github.com/egoist/grace/blob/master/std/simd.grace#L488)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f64x2.with_lane` · [L489](https://github.com/egoist/grace/blob/master/std/simd.grace#L489)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f64x2
```

### `f64x4.splat` · [L493](https://github.com/egoist/grace/blob/master/std/simd.grace#L493)

```grace
pub fn splat(v: f64) -> f64x4
```

### `f64x4.zero` · [L494](https://github.com/egoist/grace/blob/master/std/simd.grace#L494)

```grace
pub fn zero() -> f64x4
```

### `f64x4.load` · [L495](https://github.com/egoist/grace/blob/master/std/simd.grace#L495)

```grace
pub fn load(buf: Bytes, off: i64) -> f64x4
```

### `f64x4.load_vec` · [L496](https://github.com/egoist/grace/blob/master/std/simd.grace#L496)

```grace
pub fn load_vec(v: Vec[f64], idx: i64) -> f64x4
```

### `f64x4.store` · [L497](https://github.com/egoist/grace/blob/master/std/simd.grace#L497)

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f64x4.store_vec` · [L498](https://github.com/egoist/grace/blob/master/std/simd.grace#L498)

```grace
pub fn store_vec(self, mut v: Vec[f64], idx: i64)
```

### `f64x4.fma` · [L499](https://github.com/egoist/grace/blob/master/std/simd.grace#L499)

```grace
pub fn fma(self, b: f64x4, c: f64x4) -> f64x4
```

### `f64x4.sqrt` · [L500](https://github.com/egoist/grace/blob/master/std/simd.grace#L500)

```grace
pub fn sqrt(self) -> f64x4
```

### `f64x4.abs` · [L501](https://github.com/egoist/grace/blob/master/std/simd.grace#L501)

```grace
pub fn abs(self) -> f64x4
```

### `f64x4.eq` · [L502](https://github.com/egoist/grace/blob/master/std/simd.grace#L502)

```grace
pub fn eq(self, other: f64x4) -> m64x4
```

### `f64x4.ne` · [L503](https://github.com/egoist/grace/blob/master/std/simd.grace#L503)

```grace
pub fn ne(self, other: f64x4) -> m64x4
```

### `f64x4.lt` · [L504](https://github.com/egoist/grace/blob/master/std/simd.grace#L504)

```grace
pub fn lt(self, other: f64x4) -> m64x4
```

### `f64x4.le` · [L505](https://github.com/egoist/grace/blob/master/std/simd.grace#L505)

```grace
pub fn le(self, other: f64x4) -> m64x4
```

### `f64x4.gt` · [L506](https://github.com/egoist/grace/blob/master/std/simd.grace#L506)

```grace
pub fn gt(self, other: f64x4) -> m64x4
```

### `f64x4.ge` · [L507](https://github.com/egoist/grace/blob/master/std/simd.grace#L507)

```grace
pub fn ge(self, other: f64x4) -> m64x4
```

### `f64x4.min` · [L508](https://github.com/egoist/grace/blob/master/std/simd.grace#L508)

```grace
pub fn min(self, other: f64x4) -> f64x4
```

### `f64x4.max` · [L509](https://github.com/egoist/grace/blob/master/std/simd.grace#L509)

```grace
pub fn max(self, other: f64x4) -> f64x4
```

### `f64x4.reduce_add` · [L510](https://github.com/egoist/grace/blob/master/std/simd.grace#L510)

```grace
pub fn reduce_add(self) -> f64
```

### `f64x4.reduce_min` · [L511](https://github.com/egoist/grace/blob/master/std/simd.grace#L511)

```grace
pub fn reduce_min(self) -> f64
```

### `f64x4.reduce_max` · [L512](https://github.com/egoist/grace/blob/master/std/simd.grace#L512)

```grace
pub fn reduce_max(self) -> f64
```

### `f64x4.lane` · [L513](https://github.com/egoist/grace/blob/master/std/simd.grace#L513)

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f64x4.with_lane` · [L514](https://github.com/egoist/grace/blob/master/std/simd.grace#L514)

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f64x4
```

### `m64x2.bitmask` · [L518](https://github.com/egoist/grace/blob/master/std/simd.grace#L518)

```grace
pub fn bitmask(self) -> i64
```

### `m64x2.any` · [L519](https://github.com/egoist/grace/blob/master/std/simd.grace#L519)

```grace
pub fn any(self) -> bool
```

### `m64x2.all` · [L520](https://github.com/egoist/grace/blob/master/std/simd.grace#L520)

```grace
pub fn all(self) -> bool
```

### `m64x2.none` · [L521](https://github.com/egoist/grace/blob/master/std/simd.grace#L521)

```grace
pub fn none(self) -> bool
```

### `m64x2.count_ones` · [L522](https://github.com/egoist/grace/blob/master/std/simd.grace#L522)

```grace
pub fn count_ones(self) -> i64
```

### `m64x2.first_set` · [L523](https://github.com/egoist/grace/blob/master/std/simd.grace#L523)

```grace
pub fn first_set(self) -> i64
```

### `m64x2.select` · [L524](https://github.com/egoist/grace/blob/master/std/simd.grace#L524)

```grace
pub fn select(self, a: f64x2, b: f64x2) -> f64x2
```

### `m64x4.bitmask` · [L528](https://github.com/egoist/grace/blob/master/std/simd.grace#L528)

```grace
pub fn bitmask(self) -> i64
```

### `m64x4.any` · [L529](https://github.com/egoist/grace/blob/master/std/simd.grace#L529)

```grace
pub fn any(self) -> bool
```

### `m64x4.all` · [L530](https://github.com/egoist/grace/blob/master/std/simd.grace#L530)

```grace
pub fn all(self) -> bool
```

### `m64x4.none` · [L531](https://github.com/egoist/grace/blob/master/std/simd.grace#L531)

```grace
pub fn none(self) -> bool
```

### `m64x4.count_ones` · [L532](https://github.com/egoist/grace/blob/master/std/simd.grace#L532)

```grace
pub fn count_ones(self) -> i64
```

### `m64x4.first_set` · [L533](https://github.com/egoist/grace/blob/master/std/simd.grace#L533)

```grace
pub fn first_set(self) -> i64
```

### `m64x4.select` · [L534](https://github.com/egoist/grace/blob/master/std/simd.grace#L534)

```grace
pub fn select(self, a: f64x4, b: f64x4) -> f64x4
```

