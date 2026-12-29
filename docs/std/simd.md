# `simd`

```grace
use simd
```

Grace Portable Hardware SIMD Vectors (`std.simd`).

First-class SSA LLVM vector types lowering directly to native hardware SIMD:
- **x86-64 (`-march=x86-64-v3`)**: AVX2 256-bit YMM (`vmovdqu`, `vpcmpeqb`, `vpmovmskb`, `tzcnt`)
- **ARM64 / Apple Silicon**: NEON 128-bit Q (`ldp`/`ld1`, `cmeq`, `umaxv`, `rbit`+`clz`)

All `.load` and `.store` methods are memory-safe by default and automatically
bounds-check-elided by Grace's DBM verifier inside loops like `while i + 32 <= n`.

## Types & Structs

### `u8x16`

```grace
pub struct u8x16
```

16-lane unsigned 8-bit vector (128-bit SSE2 / NEON).

### `u8x32`

```grace
pub struct u8x32
```

32-lane unsigned 8-bit vector (256-bit AVX2 / 2x NEON).

### `i32x4`

```grace
pub struct i32x4
```

4-lane signed 32-bit integer vector (128-bit).

### `i32x8`

```grace
pub struct i32x8
```

8-lane signed 32-bit integer vector (256-bit).

### `i32x16`

```grace
pub struct i32x16
```

16-lane signed 32-bit integer vector (512-bit AVX-512 / 2x AVX2 / 4x NEON).

### `i64x2`

```grace
pub struct i64x2
```

2-lane signed 64-bit integer vector (128-bit).

### `i64x4`

```grace
pub struct i64x4
```

4-lane signed 64-bit integer vector (256-bit).

### `f32x4`

```grace
pub struct f32x4
```

4-lane 32-bit float vector (128-bit).

### `f32x8`

```grace
pub struct f32x8
```

8-lane 32-bit float vector (256-bit).

### `f32x16`

```grace
pub struct f32x16
```

16-lane 32-bit float vector (512-bit AVX-512 / 2x AVX2 / 4x NEON).

### `f64x2`

```grace
pub struct f64x2
```

2-lane 64-bit float vector (128-bit).

### `f64x4`

```grace
pub struct f64x4
```

4-lane 64-bit float vector (256-bit).

### `m8x16`

```grace
pub struct m8x16
```

16-lane hardware comparison mask (`<16 x i1>`).

### `m8x32`

```grace
pub struct m8x32
```

32-lane hardware comparison mask (`<32 x i1>`).

### `m32x4`

```grace
pub struct m32x4
```

4-lane hardware comparison mask (`<4 x i1>`).

### `m32x8`

```grace
pub struct m32x8
```

8-lane hardware comparison mask (`<8 x i1>`).

### `m32x16`

```grace
pub struct m32x16
```

16-lane hardware comparison mask (`<16 x i1>`).

### `m64x2`

```grace
pub struct m64x2
```

2-lane hardware comparison mask (`<2 x i1>`).

### `m64x4`

```grace
pub struct m64x4
```

4-lane hardware comparison mask (`<4 x i1>`).

## Methods

### `u8x16.splat`

```grace
pub fn splat(v: i64) -> u8x16
```

Broadcasts scalar byte `v & 0xFF` to all 16 lanes.

### `u8x16.zero`

```grace
pub fn zero() -> u8x16
```

Returns an all-zero 16-byte vector.

### `u8x16.load`

```grace
pub fn load(buf: Bytes, off: i64) -> u8x16
```

Loads 16 unaligned bytes from `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x16.load_str`

```grace
pub fn load_str(s: str, off: i64) -> u8x16
```

Loads 16 unaligned bytes from string `s` at byte offset `off`.

### `u8x16.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

Stores 16 unaligned bytes into `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x16.eq`

```grace
pub fn eq(self, other: u8x16) -> m8x16
```

Lane-wise equality comparison returning a hardware 16-bit mask.

### `u8x16.ne`

```grace
pub fn ne(self, other: u8x16) -> m8x16
```

Lane-wise inequality comparison.

### `u8x16.lt`

```grace
pub fn lt(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `<` comparison.

### `u8x16.le`

```grace
pub fn le(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `<=` comparison.

### `u8x16.gt`

```grace
pub fn gt(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `>` comparison.

### `u8x16.ge`

```grace
pub fn ge(self, other: u8x16) -> m8x16
```

Unsigned lane-wise `>=` comparison.

### `u8x16.movemask`

```grace
pub fn movemask(self) -> i64
```

Extracts the MSB of each byte lane into a 16-bit integer mask (`pmovmskb`).

### `u8x16.min`

```grace
pub fn min(self, other: u8x16) -> u8x16
```

Lane-wise unsigned minimum.

### `u8x16.max`

```grace
pub fn max(self, other: u8x16) -> u8x16
```

Lane-wise unsigned maximum.

### `u8x16.sat_add`

```grace
pub fn sat_add(self, other: u8x16) -> u8x16
```

Unsigned saturating lane-wise addition.

### `u8x16.sat_sub`

```grace
pub fn sat_sub(self, other: u8x16) -> u8x16
```

Unsigned saturating lane-wise subtraction.

### `u8x16.reduce_add`

```grace
pub fn reduce_add(self) -> i64
```

Sums all 16 lanes without 8-bit overflow (widened to 32-bit).

### `u8x16.reduce_min`

```grace
pub fn reduce_min(self) -> i64
```

Returns minimum byte across all 16 lanes.

### `u8x16.reduce_max`

```grace
pub fn reduce_max(self) -> i64
```

Returns maximum byte across all 16 lanes.

### `u8x16.lane`

```grace
pub fn lane(self, idx: i64) -> i64
```

Extracts byte at lane `idx` (0..15).

### `u8x16.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: i64) -> u8x16
```

Returns a new vector with lane `idx` replaced by `val`.

### `u8x16.dot_i8`

```grace
pub fn dot_i8(self, other: u8x16) -> i64
```

Signed 16-lane int8×int8 dot product (`sum(sext(self[i]) * sext(other[i]))`).

### `u8x16.concat`

```grace
pub fn concat(self, hi: u8x16) -> u8x32
```

Concatenates `self` (low 16 bytes) and `hi` (high 16 bytes) into a `u8x32` (`vinserti128`).

### `u8x32.splat`

```grace
pub fn splat(v: i64) -> u8x32
```

Broadcasts scalar byte `v & 0xFF` to all 32 lanes (`vpbroadcastb`).

### `u8x32.zero`

```grace
pub fn zero() -> u8x32
```

Returns an all-zero 32-byte vector.

### `u8x32.load`

```grace
pub fn load(buf: Bytes, off: i64) -> u8x32
```

Loads 32 unaligned bytes from `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x32.load_str`

```grace
pub fn load_str(s: str, off: i64) -> u8x32
```

Loads 32 unaligned bytes from string `s` at byte offset `off`.

### `u8x32.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

Stores 32 unaligned bytes into `buf` at byte offset `off` (DBM bounds-elidable).

### `u8x32.eq`

```grace
pub fn eq(self, other: u8x32) -> m8x32
```

Lane-wise equality comparison (`vpcmpeqb` / `cmeq`).

### `u8x32.ne`

```grace
pub fn ne(self, other: u8x32) -> m8x32
```

Lane-wise inequality comparison.

### `u8x32.lt`

```grace
pub fn lt(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `<` comparison.

### `u8x32.le`

```grace
pub fn le(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `<=` comparison.

### `u8x32.gt`

```grace
pub fn gt(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `>` comparison.

### `u8x32.ge`

```grace
pub fn ge(self, other: u8x32) -> m8x32
```

Unsigned lane-wise `>=` comparison.

### `u8x32.movemask`

```grace
pub fn movemask(self) -> i64
```

Extracts the MSB of each byte lane into a 32-bit integer mask (`vpmovmskb`).

### `u8x32.min`

```grace
pub fn min(self, other: u8x32) -> u8x32
```

Lane-wise unsigned minimum.

### `u8x32.max`

```grace
pub fn max(self, other: u8x32) -> u8x32
```

Lane-wise unsigned maximum.

### `u8x32.sat_add`

```grace
pub fn sat_add(self, other: u8x32) -> u8x32
```

Unsigned saturating lane-wise addition.

### `u8x32.sat_sub`

```grace
pub fn sat_sub(self, other: u8x32) -> u8x32
```

Unsigned saturating lane-wise subtraction.

### `u8x32.reduce_add`

```grace
pub fn reduce_add(self) -> i64
```

Sums all 32 lanes without 8-bit overflow (widened to 32-bit).

### `u8x32.reduce_min`

```grace
pub fn reduce_min(self) -> i64
```

Returns minimum byte across all 32 lanes.

### `u8x32.reduce_max`

```grace
pub fn reduce_max(self) -> i64
```

Returns maximum byte across all 32 lanes.

### `u8x32.lane`

```grace
pub fn lane(self, idx: i64) -> i64
```

Extracts byte at lane `idx` (0..31).

### `u8x32.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: i64) -> u8x32
```

Returns a new vector with lane `idx` replaced by `val`.

### `u8x32.pack_i32x8`

```grace
pub fn pack_i32x8(a: i32x8, b: i32x8, c: i32x8, d: i32x8) -> u8x32
```

Packs four `i32x8` vectors (truncated to low 8 bits per lane) into 32 contiguous bytes.

### `u8x32.sum_i8`

```grace
pub fn sum_i8(self) -> i64
```

Signed sum of all 32 `i8` lanes.

### `u8x32.dot_i8`

```grace
pub fn dot_i8(self, other: u8x32) -> i64
```

Signed 32-lane int8×int8 dot product (`sum(sext(self[i]) * sext(other[i]))` -> AVX2/AVX-512 `vpmaddwd` / NEON `sdot`).

### `u8x32.dot_u8_i8`

```grace
pub fn dot_u8_i8(self, other: u8x32) -> i64
```

Unsigned×signed 32-lane dot product (`sum(zext(self[i]) * sext(other[i]))` -> AVX-512 VNNI `vpdpbusd` / NEON `usdot`).

### `u8x32.dot_i8_vec`

```grace
pub fn dot_i8_vec(self, other: u8x32) -> i32x8
```

Zero-hsum signed 32-lane dot product returning 8 partial `i32` sums (`i32x8`).

### `u8x32.dot_u8_i8_vec`

```grace
pub fn dot_u8_i8_vec(self, other: u8x32) -> i32x8
```

Zero-hsum unsigned×signed 32-lane dot product returning 8 partial `i32` sums (`i32x8`).

### `u8x32.dot_i8_vec16`

```grace
pub fn dot_i8_vec16(self, other: u8x32) -> i32x16
```

Zero-hsum signed 32-lane pairwise dot product returning 16 `i32` partial sums (`i32x16` -> single AVX-512 `vpmaddwd zmm`).

### `u8x32.dot_u8_i8_vec16`

```grace
pub fn dot_u8_i8_vec16(self, other: u8x32) -> i32x16
```

Zero-hsum unsigned×signed 32-lane pairwise dot product returning 16 `i32` partial sums (`i32x16` -> single AVX-512 `vpmaddwd zmm`).

### `m8x32.bitmask`

```grace
pub fn bitmask(self) -> i64
```

Packs all 32 comparison mask bits into a 32-bit integer (`vpmovmskb`).

### `m8x32.any`

```grace
pub fn any(self) -> bool
```

Returns `true` if any lane is true (`umaxv` on ARM64 NEON, `vpmovmskb+test` on AVX2).

### `m8x32.all`

```grace
pub fn all(self) -> bool
```

Returns `true` if all 32 lanes are true.

### `m8x32.none`

```grace
pub fn none(self) -> bool
```

Returns `true` if no lane is true.

### `m8x32.count_ones`

```grace
pub fn count_ones(self) -> i64
```

Counts how many lanes are true (`popcnt`).

### `m8x32.first_set`

```grace
pub fn first_set(self) -> i64
```

Returns index of the first true lane (`ctz`), or `-1` if none.

### `m8x32.select`

```grace
pub fn select(self, a: u8x32, b: u8x32) -> u8x32
```

Selects lane-wise from `a` where true, else `b`.

### `m8x16.bitmask`

```grace
pub fn bitmask(self) -> i64
```

Packs all 16 comparison mask bits into a 16-bit integer.

### `m8x16.any`

```grace
pub fn any(self) -> bool
```

Returns `true` if any lane is true.

### `m8x16.all`

```grace
pub fn all(self) -> bool
```

Returns `true` if all 16 lanes are true.

### `m8x16.none`

```grace
pub fn none(self) -> bool
```

Returns `true` if no lane is true.

### `m8x16.count_ones`

```grace
pub fn count_ones(self) -> i64
```

Counts how many lanes are true.

### `m8x16.first_set`

```grace
pub fn first_set(self) -> i64
```

Returns index of the first true lane, or `-1` if none.

### `m8x16.select`

```grace
pub fn select(self, a: u8x16, b: u8x16) -> u8x16
```

Selects lane-wise from `a` where true, else `b`.

### `i32x4.splat`

```grace
pub fn splat(v: i64) -> i32x4
```

### `i32x4.zero`

```grace
pub fn zero() -> i32x4
```

### `i32x4.load`

```grace
pub fn load(buf: Bytes, off: i64) -> i32x4
```

### `i32x4.load_vec`

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x4
```

### `i32x4.load_i8`

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x4
```

Loads 4 signed `i8` bytes from `buf` at `off` and sign-extends to `i32x4`.

### `i32x4.load_u8`

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x4
```

Loads 4 unsigned `u8` bytes from `buf` at `off` and zero-extends to `i32x4`.

### `i32x4.load_i16`

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x4
```

Loads 4 signed `i16` values from `buf` at `off` and sign-extends to `i32x4`.

### `i32x4.load_u16`

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x4
```

Loads 4 unsigned `u16` values from `buf` at `off` and zero-extends to `i32x4`.

### `i32x4.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x4.store_vec`

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x4.to_f32x4`

```grace
pub fn to_f32x4(self) -> f32x4
```

Converts 4 signed `i32` lanes to `f32x4` (`cvtdq2ps` / `scvtf`).

### `i32x4.eq`

```grace
pub fn eq(self, other: i32x4) -> m32x4
```

### `i32x4.lt`

```grace
pub fn lt(self, other: i32x4) -> m32x4
```

### `i32x4.gt`

```grace
pub fn gt(self, other: i32x4) -> m32x4
```

### `i32x4.min`

```grace
pub fn min(self, other: i32x4) -> i32x4
```

### `i32x4.max`

```grace
pub fn max(self, other: i32x4) -> i32x4
```

### `i32x4.reduce_add`

```grace
pub fn reduce_add(self) -> i64
```

### `i32x4.reduce_min`

```grace
pub fn reduce_min(self) -> i64
```

### `i32x4.reduce_max`

```grace
pub fn reduce_max(self) -> i64
```

### `i32x4.lane`

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x4.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x4
```

### `i32x8.splat`

```grace
pub fn splat(v: i64) -> i32x8
```

### `i32x8.zero`

```grace
pub fn zero() -> i32x8
```

### `i32x8.load`

```grace
pub fn load(buf: Bytes, off: i64) -> i32x8
```

### `i32x8.load_vec`

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x8
```

### `i32x8.load_i8`

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x8
```

Loads 8 signed `i8` bytes from `buf` at `off` and sign-extends to `i32x8` (`vpmovsxbd` / `sxtl`).

### `i32x8.load_u8`

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x8
```

Loads 8 unsigned `u8` bytes from `buf` at `off` and zero-extends to `i32x8` (`vpmovzxbd` / `uxtl`).

### `i32x8.load_i16`

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x8
```

Loads 8 signed `i16` values from `buf` at `off` and sign-extends to `i32x8` (`vpmovsxwd`).

### `i32x8.load_u16`

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x8
```

Loads 8 unsigned `u16` values from `buf` at `off` and zero-extends to `i32x8` (`vpmovzxwd`).

### `i32x8.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x8.store_vec`

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x8.to_f32x8`

```grace
pub fn to_f32x8(self) -> f32x8
```

Converts 8 signed `i32` lanes to `f32x8` (`vcvtdq2ps` / `scvtf`).

### `i32x8.eq`

```grace
pub fn eq(self, other: i32x8) -> m32x8
```

### `i32x8.lt`

```grace
pub fn lt(self, other: i32x8) -> m32x8
```

### `i32x8.gt`

```grace
pub fn gt(self, other: i32x8) -> m32x8
```

### `i32x8.min`

```grace
pub fn min(self, other: i32x8) -> i32x8
```

### `i32x8.max`

```grace
pub fn max(self, other: i32x8) -> i32x8
```

### `i32x8.reduce_add`

```grace
pub fn reduce_add(self) -> i64
```

### `i32x8.reduce_min`

```grace
pub fn reduce_min(self) -> i64
```

### `i32x8.reduce_max`

```grace
pub fn reduce_max(self) -> i64
```

### `i32x8.lane`

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x8.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x8
```

### `i32x16.splat`

```grace
pub fn splat(v: i64) -> i32x16
```

### `i32x16.zero`

```grace
pub fn zero() -> i32x16
```

### `i32x16.load`

```grace
pub fn load(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_vec`

```grace
pub fn load_vec(v: Vec[i32], idx: i64) -> i32x16
```

### `i32x16.load_i8`

```grace
pub fn load_i8(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_u8`

```grace
pub fn load_u8(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_i16`

```grace
pub fn load_i16(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.load_u16`

```grace
pub fn load_u16(buf: Bytes, off: i64) -> i32x16
```

### `i32x16.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i32x16.store_vec`

```grace
pub fn store_vec(self, mut v: Vec[i32], idx: i64)
```

### `i32x16.to_f32x16`

```grace
pub fn to_f32x16(self) -> f32x16
```

Converts 16 signed `i32` lanes to `f32x16` (`vcvtdq2ps zmm` / 2x AVX2).

### `i32x16.as_f32x16`

```grace
pub fn as_f32x16(self) -> f32x16
```

Reinterprets the raw 32-bit patterns of 16 `i32` lanes as `f32x16` (zero-cost bitcast).

### `i32x16.eq`

```grace
pub fn eq(self, other: i32x16) -> m32x16
```

### `i32x16.lt`

```grace
pub fn lt(self, other: i32x16) -> m32x16
```

### `i32x16.gt`

```grace
pub fn gt(self, other: i32x16) -> m32x16
```

### `i32x16.min`

```grace
pub fn min(self, other: i32x16) -> i32x16
```

### `i32x16.max`

```grace
pub fn max(self, other: i32x16) -> i32x16
```

### `i32x16.reduce_add`

```grace
pub fn reduce_add(self) -> i64
```

### `i32x16.reduce_min`

```grace
pub fn reduce_min(self) -> i64
```

### `i32x16.reduce_max`

```grace
pub fn reduce_max(self) -> i64
```

### `i32x16.lane`

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i32x16.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i32x16
```

### `f32x4.splat`

```grace
pub fn splat(v: f64) -> f32x4
```

### `f32x4.zero`

```grace
pub fn zero() -> f32x4
```

### `f32x4.load`

```grace
pub fn load(buf: Bytes, off: i64) -> f32x4
```

### `f32x4.load_vec`

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x4
```

### `f32x4.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x4.store_vec`

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x4.fma`

```grace
pub fn fma(self, b: f32x4, c: f32x4) -> f32x4
```

Fused multiply-add `self * b + c` (`vfmadd231ps` / `fmla`).

### `f32x4.sqrt`

```grace
pub fn sqrt(self) -> f32x4
```

Lane-wise square root (`sqrtps` / `fsqrt`).

### `f32x4.abs`

```grace
pub fn abs(self) -> f32x4
```

Lane-wise absolute value.

### `f32x4.to_i32x4`

```grace
pub fn to_i32x4(self) -> i32x4
```

Truncating conversion from `f32x4` to `i32x4`.

### `f32x4.eq`

```grace
pub fn eq(self, other: f32x4) -> m32x4
```

### `f32x4.lt`

```grace
pub fn lt(self, other: f32x4) -> m32x4
```

### `f32x4.gt`

```grace
pub fn gt(self, other: f32x4) -> m32x4
```

### `f32x4.min`

```grace
pub fn min(self, other: f32x4) -> f32x4
```

### `f32x4.max`

```grace
pub fn max(self, other: f32x4) -> f32x4
```

### `f32x4.reduce_add`

```grace
pub fn reduce_add(self) -> f64
```

### `f32x4.reduce_min`

```grace
pub fn reduce_min(self) -> f64
```

### `f32x4.reduce_max`

```grace
pub fn reduce_max(self) -> f64
```

### `f32x4.lane`

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x4.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x4
```

### `f32x8.splat`

```grace
pub fn splat(v: f64) -> f32x8
```

### `f32x8.zero`

```grace
pub fn zero() -> f32x8
```

### `f32x8.load`

```grace
pub fn load(buf: Bytes, off: i64) -> f32x8
```

### `f32x8.load_vec`

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x8
```

### `f32x8.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x8.store_vec`

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x8.fma`

```grace
pub fn fma(self, b: f32x8, c: f32x8) -> f32x8
```

Fused multiply-add `self * b + c` (`vfmadd231ps ymm` / 2x NEON `fmla`).

### `f32x8.sqrt`

```grace
pub fn sqrt(self) -> f32x8
```

Lane-wise square root (`vsqrtps` / 2x NEON `fsqrt`).

### `f32x8.abs`

```grace
pub fn abs(self) -> f32x8
```

Lane-wise absolute value.

### `f32x8.to_i32x8`

```grace
pub fn to_i32x8(self) -> i32x8
```

Truncating conversion from `f32x8` to `i32x8` (`vcvttps2dq` / `fcvtzs`).

### `f32x8.eq`

```grace
pub fn eq(self, other: f32x8) -> m32x8
```

### `f32x8.lt`

```grace
pub fn lt(self, other: f32x8) -> m32x8
```

### `f32x8.gt`

```grace
pub fn gt(self, other: f32x8) -> m32x8
```

### `f32x8.min`

```grace
pub fn min(self, other: f32x8) -> f32x8
```

### `f32x8.max`

```grace
pub fn max(self, other: f32x8) -> f32x8
```

### `f32x8.reduce_add`

```grace
pub fn reduce_add(self) -> f64
```

### `f32x8.reduce_min`

```grace
pub fn reduce_min(self) -> f64
```

### `f32x8.reduce_max`

```grace
pub fn reduce_max(self) -> f64
```

### `f32x8.lane`

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x8.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x8
```

### `f32x8.concat`

```grace
pub fn concat(self, hi: f32x8) -> f32x16
```

Concatenates `self` (low 8 floats) and `hi` (high 8 floats) into a 16-lane `f32x16`.

### `f32x16.splat`

```grace
pub fn splat(v: f64) -> f32x16
```

### `f32x16.zero`

```grace
pub fn zero() -> f32x16
```

### `f32x16.load`

```grace
pub fn load(buf: Bytes, off: i64) -> f32x16
```

### `f32x16.load_vec`

```grace
pub fn load_vec(v: Vec[f32], idx: i64) -> f32x16
```

### `f32x16.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f32x16.store_vec`

```grace
pub fn store_vec(self, mut v: Vec[f32], idx: i64)
```

### `f32x16.fma`

```grace
pub fn fma(self, b: f32x16, c: f32x16) -> f32x16
```

Fused multiply-add `self * b + c` (`vfmadd231ps zmm` / 2x AVX2 / 4x NEON).

### `f32x16.sqrt`

```grace
pub fn sqrt(self) -> f32x16
```

### `f32x16.abs`

```grace
pub fn abs(self) -> f32x16
```

### `f32x16.to_i32x16`

```grace
pub fn to_i32x16(self) -> i32x16
```

### `f32x16.eq`

```grace
pub fn eq(self, other: f32x16) -> m32x16
```

### `f32x16.lt`

```grace
pub fn lt(self, other: f32x16) -> m32x16
```

### `f32x16.gt`

```grace
pub fn gt(self, other: f32x16) -> m32x16
```

### `f32x16.min`

```grace
pub fn min(self, other: f32x16) -> f32x16
```

### `f32x16.max`

```grace
pub fn max(self, other: f32x16) -> f32x16
```

### `f32x16.reduce_add`

```grace
pub fn reduce_add(self) -> f64
```

### `f32x16.reduce_min`

```grace
pub fn reduce_min(self) -> f64
```

### `f32x16.reduce_max`

```grace
pub fn reduce_max(self) -> f64
```

### `f32x16.lane`

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f32x16.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f32x16
```

### `m32x4.bitmask`

```grace
pub fn bitmask(self) -> i64
```

### `m32x4.any`

```grace
pub fn any(self) -> bool
```

### `m32x4.all`

```grace
pub fn all(self) -> bool
```

### `m32x4.none`

```grace
pub fn none(self) -> bool
```

### `m32x4.count_ones`

```grace
pub fn count_ones(self) -> i64
```

### `m32x4.first_set`

```grace
pub fn first_set(self) -> i64
```

### `m32x4.select`

```grace
pub fn select(self, a: f32x4, b: f32x4) -> f32x4
```

### `m32x8.bitmask`

```grace
pub fn bitmask(self) -> i64
```

### `m32x8.any`

```grace
pub fn any(self) -> bool
```

### `m32x8.all`

```grace
pub fn all(self) -> bool
```

### `m32x8.none`

```grace
pub fn none(self) -> bool
```

### `m32x8.count_ones`

```grace
pub fn count_ones(self) -> i64
```

### `m32x8.first_set`

```grace
pub fn first_set(self) -> i64
```

### `m32x8.select`

```grace
pub fn select(self, a: f32x8, b: f32x8) -> f32x8
```

### `m32x16.bitmask`

```grace
pub fn bitmask(self) -> i64
```

### `m32x16.any`

```grace
pub fn any(self) -> bool
```

### `m32x16.all`

```grace
pub fn all(self) -> bool
```

### `m32x16.none`

```grace
pub fn none(self) -> bool
```

### `m32x16.count_ones`

```grace
pub fn count_ones(self) -> i64
```

### `m32x16.first_set`

```grace
pub fn first_set(self) -> i64
```

### `m32x16.select`

```grace
pub fn select(self, a: f32x16, b: f32x16) -> f32x16
```

### `i64x4.splat`

```grace
pub fn splat(v: i64) -> i64x4
```

### `i64x4.zero`

```grace
pub fn zero() -> i64x4
```

### `i64x4.load`

```grace
pub fn load(buf: Bytes, off: i64) -> i64x4
```

### `i64x4.load_vec`

```grace
pub fn load_vec(v: Vec, idx: i64) -> i64x4
```

### `i64x4.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `i64x4.store_vec`

```grace
pub fn store_vec(self, mut v: Vec, idx: i64)
```

### `i64x4.eq`

```grace
pub fn eq(self, other: i64x4) -> m64x4
```

### `i64x4.lt`

```grace
pub fn lt(self, other: i64x4) -> m64x4
```

### `i64x4.gt`

```grace
pub fn gt(self, other: i64x4) -> m64x4
```

### `i64x4.min`

```grace
pub fn min(self, other: i64x4) -> i64x4
```

### `i64x4.max`

```grace
pub fn max(self, other: i64x4) -> i64x4
```

### `i64x4.reduce_add`

```grace
pub fn reduce_add(self) -> i64
```

### `i64x4.reduce_min`

```grace
pub fn reduce_min(self) -> i64
```

### `i64x4.reduce_max`

```grace
pub fn reduce_max(self) -> i64
```

### `i64x4.lane`

```grace
pub fn lane(self, idx: i64) -> i64
```

### `i64x4.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: i64) -> i64x4
```

### `f64x4.splat`

```grace
pub fn splat(v: f64) -> f64x4
```

### `f64x4.zero`

```grace
pub fn zero() -> f64x4
```

### `f64x4.load`

```grace
pub fn load(buf: Bytes, off: i64) -> f64x4
```

### `f64x4.load_vec`

```grace
pub fn load_vec(v: Vec[f64], idx: i64) -> f64x4
```

### `f64x4.store`

```grace
pub fn store(self, mut buf: Bytes, off: i64)
```

### `f64x4.store_vec`

```grace
pub fn store_vec(self, mut v: Vec[f64], idx: i64)
```

### `f64x4.fma`

```grace
pub fn fma(self, b: f64x4, c: f64x4) -> f64x4
```

### `f64x4.sqrt`

```grace
pub fn sqrt(self) -> f64x4
```

### `f64x4.abs`

```grace
pub fn abs(self) -> f64x4
```

### `f64x4.eq`

```grace
pub fn eq(self, other: f64x4) -> m64x4
```

### `f64x4.lt`

```grace
pub fn lt(self, other: f64x4) -> m64x4
```

### `f64x4.gt`

```grace
pub fn gt(self, other: f64x4) -> m64x4
```

### `f64x4.min`

```grace
pub fn min(self, other: f64x4) -> f64x4
```

### `f64x4.max`

```grace
pub fn max(self, other: f64x4) -> f64x4
```

### `f64x4.reduce_add`

```grace
pub fn reduce_add(self) -> f64
```

### `f64x4.reduce_min`

```grace
pub fn reduce_min(self) -> f64
```

### `f64x4.reduce_max`

```grace
pub fn reduce_max(self) -> f64
```

### `f64x4.lane`

```grace
pub fn lane(self, idx: i64) -> f64
```

### `f64x4.with_lane`

```grace
pub fn with_lane(self, idx: i64, val: f64) -> f64x4
```

