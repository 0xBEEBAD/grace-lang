# `prelude`

```grace
use prelude
```

Grace Standard Library Prelude (`std.prelude`).

Automatically available in every Grace module without an explicit `use`:
- Core containers & scoped region allocator: `Vec`, `Bytes`, `StrVec`, `StringBuilder`, `Arena`
- Core algebraic sum types: `Option`, `Result`, `Ordering`
- Core traits: `Eq`, `Ord`, `Hash`, `Display`, `Clone`, `Default`, `Close`

## Traits

### `Eq`

```grace
pub trait Eq {
    fn eq(self, other: Self) -> bool
}
```

Structural value equality (`==` and `!=`).

### `Ord`

```grace
pub trait Ord: Eq {
    fn cmp(self, other: Self) -> Ordering
}
```

Total ordering comparison (`<`, `<=`, `>`, `>=`).

### `Hash`

```grace
pub trait Hash {
    fn hash_u64(self) -> u64
}
```

Deterministic 64-bit hashing for use as `HashMap` / `HashSet` keys.

### `Display`

```grace
pub trait Display {
    fn fmt(self) -> str
}
```

User-facing string formatting for interpolation and printing.

### `Clone`

```grace
pub trait Clone {
    fn clone(self) -> Self
}
```

Explicit value duplication (Grace never inserts hidden clones).

### `Default`

```grace
pub trait Default {
    fn default() -> Self
}
```

Default zero/empty value constructor for a type.

### `Close`

```grace
pub trait Close {
    type Error
    fn close(take self)
}
```

Linear resource finalizer consumed by value (`take self`).

## Types & Structs

### `Vec`

```grace
pub struct Vec[T]
```

Stack-unboxed 24-byte `{ ptr, len, cap }` growable array with RAII scope-exit drops and DBM bounds elision.

### `Bytes`

```grace
pub struct Bytes
```

Compact owned byte buffer (`u8` elements) with SIMD scanning and binary endian codecs.

### `StrVec`

```grace
pub struct StrVec
```

Owned growable vector of UTF-8 strings (`["a", "b"]` literal type, RAII-freed at scope exit).

### `StringBuilder`

```grace
pub struct StringBuilder
```

Zero-churn mutable UTF-8 string builder (RAII-freed at scope exit).

### `Arena`

```grace
pub struct Arena
```

Scoped bump-pointer memory arena (`with Arena.new() { ... }`), reclaimed in O(1) at scope exit.

## Enums

### `Option`

```grace
pub enum Option[T] {
    None,
    Some(T),
}
```

Represents an optional value: either `Some(T)` or `None` (niche-optimized to a single pointer word).

### `Result`

```grace
pub enum Result[T, E] {
    Ok(T),
    Err(E),
}
```

Represents either success (`Ok(T)`) or failure (`Err(E)`).

### `Ordering`

```grace
pub copy enum Ordering {
    Less,
    Equal,
    Greater,
}
```

Result of a total ordering comparison between two values.

## Functions

### `identity_i64`

```grace
pub fn identity_i64(x: i64) -> i64
```

Returns `x` unchanged (identity combinator for `i64`).

## Methods

### `Vec.new`

```grace
pub fn new() -> Vec
```

Creates an empty `Vec`.

### `Vec.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> Vec
```

Creates an empty `Vec` pre-allocated for at least `cap` elements.

### `Vec.zeroed`

```grace
pub fn zeroed(count: i64) -> Vec
```

Creates a `Vec` of `count` zero-initialized elements.

### `Vec.push`

```grace
pub fn push(mut self, val: i64)
```

Appends `val` to the end of the vector (inline 6-instruction fast path).

### `Vec.pop`

```grace
pub fn pop(mut self) -> i64
```

Removes and returns the last element (or `0` if empty).

### `Vec.len`

```grace
pub fn len(self) -> i64
```

Returns the number of elements in the vector.

### `Vec.is_empty`

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if `len() == 0`.

### `Vec.clear`

```grace
pub fn clear(mut self)
```

Clears all elements without freeing capacity.

### `Bytes.new`

```grace
pub fn new() -> Bytes
```

Creates an empty `Bytes` buffer.

### `Bytes.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> Bytes
```

Creates an empty `Bytes` buffer pre-allocated for `cap` bytes.

### `Bytes.zeroed`

```grace
pub fn zeroed(count: i64) -> Bytes
```

Creates a zeroed `Bytes` buffer of `count` bytes.

### `Bytes.push`

```grace
pub fn push(mut self, b: i64)
```

Appends a single byte (`b & 0xFF`).

### `Bytes.push_byte`

```grace
pub fn push_byte(mut self, b: i64)
```

Appends a single byte (`b & 0xFF`).

### `Bytes.push_str`

```grace
pub fn push_str(mut self, s: str)
```

Appends all UTF-8 bytes of `s`.

### `Bytes.push_bytes`

```grace
pub fn push_bytes(mut self, other: Bytes)
```

Appends all bytes of `other`.

### `Bytes.push_bytes_slice`

```grace
pub fn push_bytes_slice(mut self, src: Bytes, off: i64, len: i64)
```

Appends `len` bytes starting at `off` from `src`.

### `Bytes.push_u16_le`

```grace
pub fn push_u16_le(mut self, v: i64)
```

Appends a 16-bit little-endian integer.

### `Bytes.push_u16_be`

```grace
pub fn push_u16_be(mut self, v: i64)
```

Appends a 16-bit big-endian integer.

### `Bytes.push_u24_be`

```grace
pub fn push_u24_be(mut self, v: i64)
```

Appends a 24-bit big-endian integer.

### `Bytes.push_u32_le`

```grace
pub fn push_u32_le(mut self, v: i64)
```

Appends a 32-bit little-endian integer.

### `Bytes.push_u32_be`

```grace
pub fn push_u32_be(mut self, v: i64)
```

Appends a 32-bit big-endian integer.

### `Bytes.push_u64_le`

```grace
pub fn push_u64_le(mut self, v: i64)
```

Appends a 64-bit little-endian integer.

### `Bytes.push_u64_be`

```grace
pub fn push_u64_be(mut self, v: i64)
```

Appends a 64-bit big-endian integer.

### `Bytes.read_u16_le`

```grace
pub fn read_u16_le(self, off: i64) -> i64
```

Reads a 16-bit little-endian unsigned integer at byte offset `off`.

### `Bytes.read_u16_be`

```grace
pub fn read_u16_be(self, off: i64) -> i64
```

Reads a 16-bit big-endian unsigned integer at byte offset `off`.

### `Bytes.read_u32_le`

```grace
pub fn read_u32_le(self, off: i64) -> i64
```

Reads a 32-bit little-endian unsigned integer at byte offset `off`.

### `Bytes.read_u32_be`

```grace
pub fn read_u32_be(self, off: i64) -> i64
```

Reads a 32-bit big-endian unsigned integer at byte offset `off`.

### `Bytes.read_u64_le`

```grace
pub fn read_u64_le(self, off: i64) -> i64
```

Reads a 64-bit little-endian integer at byte offset `off`.

### `Bytes.read_u64_be`

```grace
pub fn read_u64_be(self, off: i64) -> i64
```

Reads a 64-bit big-endian integer at byte offset `off`.

### `Bytes.write_u16_le`

```grace
pub fn write_u16_le(mut self, off: i64, v: i64)
```

Writes a 16-bit little-endian integer at byte offset `off`.

### `Bytes.write_u16_be`

```grace
pub fn write_u16_be(mut self, off: i64, v: i64)
```

Writes a 16-bit big-endian integer at byte offset `off`.

### `Bytes.write_u32_le`

```grace
pub fn write_u32_le(mut self, off: i64, v: i64)
```

Writes a 32-bit little-endian integer at byte offset `off`.

### `Bytes.write_u32_be`

```grace
pub fn write_u32_be(mut self, off: i64, v: i64)
```

Writes a 32-bit big-endian integer at byte offset `off`.

### `Bytes.write_u64_le`

```grace
pub fn write_u64_le(mut self, off: i64, v: i64)
```

Writes a 64-bit little-endian integer at byte offset `off`.

### `Bytes.write_u64_be`

```grace
pub fn write_u64_be(mut self, off: i64, v: i64)
```

Writes a 64-bit big-endian integer at byte offset `off`.

### `Bytes.shift_front`

```grace
pub fn shift_front(mut self, n: i64)
```

Removes the first `n` bytes in place, shifting remaining bytes to index 0.

### `Bytes.truncate`

```grace
pub fn truncate(mut self, new_len: i64)
```

Truncates the buffer to at most `new_len` bytes.

### `Bytes.slice_copy`

```grace
pub fn slice_copy(self, off: i64, len: i64) -> Bytes
```

Returns a newly owned `Bytes` copy of `[off..off+len]`.

### `Bytes.find_byte`

```grace
pub fn find_byte(self, byte: i64, from: i64) -> i64
```

Finds first index `>= from` equal to `byte`, or `-1`.

### `Bytes.count_byte`

```grace
pub fn count_byte(self, byte: i64) -> i64
```

Counts occurrences of `byte` using SIMD vector scans.

### `Bytes.fill`

```grace
pub fn fill(mut self, byte: i64)
```

Fills every byte in the buffer with `byte`.

### `Bytes.to_str`

```grace
pub fn to_str(self) -> str
```

Copies the buffer contents into a newly owned UTF-8 `str`.

### `Bytes.len`

```grace
pub fn len(self) -> i64
```

Returns byte length.

### `Bytes.clear`

```grace
pub fn clear(mut self)
```

Clears all bytes without releasing capacity.

### `StrVec.new`

```grace
pub fn new() -> StrVec
```

Creates an empty `StrVec`.

### `StrVec.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> StrVec
```

Creates an empty `StrVec` pre-allocated for `cap` strings.

### `StrVec.push`

```grace
pub fn push(mut self, s: str)
```

Appends a copy of `s` to the end.

### `StrVec.get`

```grace
pub fn get(self, idx: i64) -> str
```

Returns the string at `idx` (also accessible via `v[idx]`).

### `StrVec.set`

```grace
pub fn set(mut self, idx: i64, s: str)
```

Replaces the string at `idx` with `s`.

### `StrVec.pop`

```grace
pub fn pop(mut self) -> str
```

Removes and returns the last string.

### `StrVec.len`

```grace
pub fn len(self) -> i64
```

Returns the number of strings.

### `StrVec.is_empty`

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if `len() == 0`.

### `StrVec.sort`

```grace
pub fn sort(mut self)
```

Sorts all strings lexicographically in place.

### `StrVec.join`

```grace
pub fn join(self, sep: str) -> str
```

Joins all strings with `sep` into a new `str`.

### `StrVec.clear`

```grace
pub fn clear(mut self)
```

Clears all strings without releasing buffer capacity.

### `StringBuilder.new`

```grace
pub fn new() -> StringBuilder
```

Creates an empty `StringBuilder`.

### `StringBuilder.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> StringBuilder
```

Creates a `StringBuilder` pre-allocated with `cap` bytes.

### `StringBuilder.push_str`

```grace
pub fn push_str(mut self, s: str)
```

Appends string `s`.

### `StringBuilder.push_slice`

```grace
pub fn push_slice(mut self, s: str, start: i64, end: i64)
```

Appends byte slice `s[start..end]`.

### `StringBuilder.push_byte`

```grace
pub fn push_byte(mut self, b: i64)
```

Appends a single byte `b`.

### `StringBuilder.push_i64`

```grace
pub fn push_i64(mut self, v: i64)
```

Appends decimal representation of `v`.

### `StringBuilder.push_f64`

```grace
pub fn push_f64(mut self, v: f64)
```

Appends formatted `f64` representation of `v`.

### `StringBuilder.len`

```grace
pub fn len(self) -> i64
```

Returns current byte length.

### `StringBuilder.clear`

```grace
pub fn clear(mut self)
```

Resets builder length to 0 while retaining allocated buffer.

### `StringBuilder.finish`

```grace
pub fn finish(self) -> str
```

Returns the built string as an owned `str`.

### `Arena.new`

```grace
pub fn new() -> Arena
```

Creates a new slab-backed bump arena.

### `Arena.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> Arena
```

Creates a new bump arena sized for `cap` bytes.

