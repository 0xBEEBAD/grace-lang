# `std.str`

```grace
use std.str
```

Grace UTF-8 Strings & Zero-Copy Text Utilities (`std.str`).

Provides fast UTF-8 validation (SWAR/SIMD ASCII fast path), substring search,
ASCII case folding, integer/float parsing & formatting, and `StringBuilder`
for zero-churn string assembly.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/str.grace)

## Types & Structs

### `StrSlice` · [L184](https://github.com/egoist/grace/blob/master/std/str.grace#L184)

```grace
pub copy struct StrSlice {
    pub ptr: i64,
    pub len: i64,
}
```

Zero-copy 16-byte UTF-8 slice (`{ ptr, len }`) supporting O(1) slicing, trimming,
and interior NUL bytes without heap allocation.

### `Str` · [L312](https://github.com/egoist/grace/blob/master/std/str.grace#L312)

```grace
pub struct Str {
    w0: i64,
    w1: i64,
    w2: i64,
}
```

Owned 24-byte UTF-8 string with 23-byte Small String Optimization (SSO),
O(1) `.len()`, interior-NUL safety, zero-copy `.as_slice()`, and deterministic RAII `__drop`.

Layout (24 bytes, little-endian):
- Inline (`len <= 23`): bytes `[0..len)` hold UTF-8 inline; byte `[23] = 23 - len` (bit 7 = 0).
  When `len == 23`, byte `[23]` is `0`, serving as both tag and NUL terminator.
- Heap (`len > 23`): `w0 = heap_ptr`, `w1 = len`, `w2 = cap | (1 << 63)` (bit 7 of byte `[23]` = 1).

## Functions

### `len` · [L8](https://github.com/egoist/grace/blob/master/std/str.grace#L8)

```grace
pub fn len(s: str) -> i64
```

Returns byte length of `s`.

### `eq` · [L13](https://github.com/egoist/grace/blob/master/std/str.grace#L13)

```grace
pub fn eq(a: str, b: str) -> bool
```

Returns `true` if `a` and `b` are byte-identical UTF-8 strings.

### `cmp` · [L18](https://github.com/egoist/grace/blob/master/std/str.grace#L18)

```grace
pub fn cmp(a: str, b: str) -> i64
```

Lexicographical comparison: `< 0`, `0`, or `> 0`.

### `find` · [L23](https://github.com/egoist/grace/blob/master/std/str.grace#L23)

```grace
pub fn find(haystack: str, needle: str) -> i64
```

Returns index of first occurrence of `needle` in `haystack`, or `-1`.

### `find_from` · [L28](https://github.com/egoist/grace/blob/master/std/str.grace#L28)

```grace
pub fn find_from(haystack: str, needle: str, from: i64) -> i64
```

Returns index of `needle` in `haystack` starting from `from`, or `-1`.

### `rfind` · [L33](https://github.com/egoist/grace/blob/master/std/str.grace#L33)

```grace
pub fn rfind(haystack: str, needle: str) -> i64
```

Returns index of the last occurrence of `needle` in `haystack`, or `-1`.

### `contains` · [L38](https://github.com/egoist/grace/blob/master/std/str.grace#L38)

```grace
pub fn contains(haystack: str, needle: str) -> bool
```

Returns `true` if `haystack` contains `needle`.

### `starts_with` · [L43](https://github.com/egoist/grace/blob/master/std/str.grace#L43)

```grace
pub fn starts_with(s: str, prefix: str) -> bool
```

Returns `true` if `s` starts with `prefix`.

### `ends_with` · [L48](https://github.com/egoist/grace/blob/master/std/str.grace#L48)

```grace
pub fn ends_with(s: str, suffix: str) -> bool
```

Returns `true` if `s` ends with `suffix`.

### `count_byte` · [L53](https://github.com/egoist/grace/blob/master/std/str.grace#L53)

```grace
pub fn count_byte(s: str, ch: i64) -> i64
```

Counts occurrences of ASCII byte `ch` in `s` (AVX2-accelerated).

### `is_valid_utf8` · [L58](https://github.com/egoist/grace/blob/master/std/str.grace#L58)

```grace
pub fn is_valid_utf8(s: str) -> bool
```

Validates strict RFC 3629 UTF-8 with an 8-byte SWAR / AVX2 ASCII fast path.

### `is_empty` · [L63](https://github.com/egoist/grace/blob/master/std/str.grace#L63)

```grace
pub fn is_empty(s: str) -> bool
```

Returns `true` if `s` has zero length.

### `parse_i64_or` · [L68](https://github.com/egoist/grace/blob/master/std/str.grace#L68)

```grace
pub fn parse_i64_or(s: str, default_val: i64) -> i64
```

Parses a signed base-10 integer from `s` (returns `default_val` if invalid).

### `parse_u64_or` · [L73](https://github.com/egoist/grace/blob/master/std/str.grace#L73)

```grace
pub fn parse_u64_or(s: str, default_val: u64) -> u64
```

Parses an unsigned base-10 64-bit integer from `s` (returns `default_val` if invalid or out of range).

### `parse_u64` · [L78](https://github.com/egoist/grace/blob/master/std/str.grace#L78)

```grace
pub fn parse_u64(s: str) -> u64
```

Parses an unsigned base-10 64-bit integer from `s` (returns `0` if invalid or out of range).

### `parse_f64_or` · [L83](https://github.com/egoist/grace/blob/master/std/str.grace#L83)

```grace
pub fn parse_f64_or(s: str, default_val: f64) -> f64
```

Parses an `f64` from `s`, returning `default_val` if invalid.

### `parse_f64_bits` · [L88](https://github.com/egoist/grace/blob/master/std/str.grace#L88)

```grace
pub fn parse_f64_bits(s: str) -> i64
```

Parses a decimal float string to its IEEE-754 f64 bit pattern as `i64`.

### `trim` · [L93](https://github.com/egoist/grace/blob/master/std/str.grace#L93)

```grace
pub fn trim(s: str) -> str
```

Trims leading and trailing ASCII whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`).

### `to_lower` · [L98](https://github.com/egoist/grace/blob/master/std/str.grace#L98)

```grace
pub fn to_lower(s: str) -> str
```

Returns an ASCII-lowercased copy of `s`.

### `to_upper` · [L103](https://github.com/egoist/grace/blob/master/std/str.grace#L103)

```grace
pub fn to_upper(s: str) -> str
```

Returns an ASCII-uppercased copy of `s`.

### `from_i64` · [L108](https://github.com/egoist/grace/blob/master/std/str.grace#L108)

```grace
pub fn from_i64(n: i64) -> str
```

Formats `n` as a decimal string.

### `from_u64` · [L113](https://github.com/egoist/grace/blob/master/std/str.grace#L113)

```grace
pub fn from_u64(n: u64) -> str
```

Formats unsigned 64-bit `n` as a decimal string.

### `from_f64` · [L118](https://github.com/egoist/grace/blob/master/std/str.grace#L118)

```grace
pub fn from_f64(x: f64, prec: i64) -> str
```

Formats an `f64` value with `prec` decimal digits (or compact precision if `prec < 0`).

### `from_byte` · [L123](https://github.com/egoist/grace/blob/master/std/str.grace#L123)

```grace
pub fn from_byte(b: i64) -> str
```

Returns a 1-byte string containing ASCII byte `b`.

### `byte_at` · [L128](https://github.com/egoist/grace/blob/master/std/str.grace#L128)

```grace
pub fn byte_at(s: str, idx: i64) -> i64
```

Returns byte value (`0..255`) at `idx` in `s`, or `-1`.

### `slice` · [L133](https://github.com/egoist/grace/blob/master/std/str.grace#L133)

```grace
pub fn slice(s: str, start: i64, end: i64) -> str
```

Returns substring slice `s[start..end]`.

### `concat` · [L138](https://github.com/egoist/grace/blob/master/std/str.grace#L138)

```grace
pub fn concat(a: str, b: str) -> str
```

Concatenates two UTF-8 strings `a` and `b`.

### `replace_all` · [L143](https://github.com/egoist/grace/blob/master/std/str.grace#L143)

```grace
pub fn replace_all(s: str, from: str, to: str) -> str
```

Replaces all occurrences of `from` with `to` in `s`.

### `split` · [L148](https://github.com/egoist/grace/blob/master/std/str.grace#L148)

```grace
pub fn split(s: str, delim: str) -> StrVec
```

Splits `s` by `delim` into an owned `StrVec`.

### `lines` · [L153](https://github.com/egoist/grace/blob/master/std/str.grace#L153)

```grace
pub fn lines(s: str) -> StrVec
```

Splits `s` into lines (handling `\n` and `\r\n`, omitting trailing empty newline).

### `repeat` · [L158](https://github.com/egoist/grace/blob/master/std/str.grace#L158)

```grace
pub fn repeat(s: str, count: i64) -> str
```

Repeats `s` `count` times.

### `pad_left` · [L163](https://github.com/egoist/grace/blob/master/std/str.grace#L163)

```grace
pub fn pad_left(s: str, width: i64, pad: str) -> str
```

Pads `s` on the left with `pad` up to `width` bytes.

### `pad_right` · [L168](https://github.com/egoist/grace/blob/master/std/str.grace#L168)

```grace
pub fn pad_right(s: str, width: i64, pad: str) -> str
```

Pads `s` on the right with `pad` up to `width` bytes.

### `strip_prefix` · [L173](https://github.com/egoist/grace/blob/master/std/str.grace#L173)

```grace
pub fn strip_prefix(s: str, prefix: str) -> str
```

Strips `prefix` from `s` if present, otherwise returns a copy of `s`.

### `strip_suffix` · [L178](https://github.com/egoist/grace/blob/master/std/str.grace#L178)

```grace
pub fn strip_suffix(s: str, suffix: str) -> str
```

Strips `suffix` from `s` if present, otherwise returns a copy of `s`.

### `as_slice` · [L190](https://github.com/egoist/grace/blob/master/std/str.grace#L190)

```grace
pub fn as_slice(s: str) -> StrSlice
```

Returns a zero-copy `StrSlice` covering the entire UTF-8 string `s`.

### `view` · [L195](https://github.com/egoist/grace/blob/master/std/str.grace#L195)

```grace
pub fn view(s: str, start: i64, end: i64) -> StrSlice
```

Returns a zero-copy `StrSlice` covering byte range `[start..end)` of `s`.

### `trim_view` · [L203](https://github.com/egoist/grace/blob/master/std/str.grace#L203)

```grace
pub fn trim_view(s: str) -> StrSlice
```

Returns a zero-copy `StrSlice` of `s` with leading and trailing ASCII whitespace trimmed.

### `slice_from_raw` · [L208](https://github.com/egoist/grace/blob/master/std/str.grace#L208)

```grace
pub fn slice_from_raw(ptr: i64, len: i64) -> StrSlice
```

Constructs a `StrSlice` from raw pointer and byte length (may contain interior `\0`).

### `slice_from_bytes` · [L213](https://github.com/egoist/grace/blob/master/std/str.grace#L213)

```grace
pub fn slice_from_bytes(b: Bytes) -> StrSlice
```

Constructs a zero-copy `StrSlice` over a `Bytes` buffer (may contain interior `\0`).

## Methods

### `StrSlice.len` · [L219](https://github.com/egoist/grace/blob/master/std/str.grace#L219)

```grace
pub fn len(self) -> i64
```

### `StrSlice.is_empty` · [L220](https://github.com/egoist/grace/blob/master/std/str.grace#L220)

```grace
pub fn is_empty(self) -> bool
```

### `StrSlice.byte_at` · [L222](https://github.com/egoist/grace/blob/master/std/str.grace#L222)

```grace
pub fn byte_at(self, idx: i64) -> i64
```

### `StrSlice.slice` · [L227](https://github.com/egoist/grace/blob/master/std/str.grace#L227)

```grace
pub fn slice(self, start: i64, end: i64) -> StrSlice
```

### `StrSlice.trim` · [L233](https://github.com/egoist/grace/blob/master/std/str.grace#L233)

```grace
pub fn trim(self) -> StrSlice
```

### `StrSlice.eq` · [L247](https://github.com/egoist/grace/blob/master/std/str.grace#L247)

```grace
pub fn eq(self, other: StrSlice) -> bool
```

### `StrSlice.eq_str` · [L253](https://github.com/egoist/grace/blob/master/std/str.grace#L253)

```grace
pub fn eq_str(self, other: str) -> bool
```

### `StrSlice.cmp` · [L260](https://github.com/egoist/grace/blob/master/std/str.grace#L260)

```grace
pub fn cmp(self, other: StrSlice) -> i64
```

### `StrSlice.starts_with` · [L271](https://github.com/egoist/grace/blob/master/std/str.grace#L271)

```grace
pub fn starts_with(self, prefix: str) -> bool
```

### `StrSlice.ends_with` · [L278](https://github.com/egoist/grace/blob/master/std/str.grace#L278)

```grace
pub fn ends_with(self, suffix: str) -> bool
```

### `StrSlice.find` · [L285](https://github.com/egoist/grace/blob/master/std/str.grace#L285)

```grace
pub fn find(self, needle: str) -> i64
```

### `StrSlice.count_byte` · [L292](https://github.com/egoist/grace/blob/master/std/str.grace#L292)

```grace
pub fn count_byte(self, ch: i64) -> i64
```

### `StrSlice.is_valid_utf8` · [L296](https://github.com/egoist/grace/blob/master/std/str.grace#L296)

```grace
pub fn is_valid_utf8(self) -> bool
```

### `StrSlice.to_str` · [L300](https://github.com/egoist/grace/blob/master/std/str.grace#L300)

```grace
pub fn to_str(self) -> str
```

### `Str.new` · [L323](https://github.com/egoist/grace/blob/master/std/str.grace#L323)

```grace
pub fn new() -> Str
```

Creates an empty inline `Str` (zero heap allocation).

### `Str.from_raw` · [L328](https://github.com/egoist/grace/blob/master/std/str.grace#L328)

```grace
pub fn from_raw(ptr: i64, len0: i64) -> Str
```

Creates a `Str` from raw bytes `[ptr..ptr+len)` (inline if `len <= 23`, heap otherwise; NUL-safe).

### `Str.from` · [L345](https://github.com/egoist/grace/blob/master/std/str.grace#L345)

```grace
pub fn from(s: str) -> Str
```

Creates a `Str` from a UTF-8 `str` (zero heap allocation for strings up to 23 bytes).

### `Str.from_bytes` · [L350](https://github.com/egoist/grace/blob/master/std/str.grace#L350)

```grace
pub fn from_bytes(b: Bytes) -> Str
```

Creates a `Str` from a `Bytes` buffer (preserving any interior NUL bytes).

### `Str.is_inline` · [L356](https://github.com/egoist/grace/blob/master/std/str.grace#L356)

```grace
pub fn is_inline(self) -> bool
```

Returns `true` if stored inline within the 24-byte SSO header (no heap buffer).

### `Str.len` · [L361](https://github.com/egoist/grace/blob/master/std/str.grace#L361)

```grace
pub fn len(self) -> i64
```

Returns exact byte length in O(1) without scanning.

### `Str.is_empty` · [L369](https://github.com/egoist/grace/blob/master/std/str.grace#L369)

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if byte length is 0.

### `Str.data_ptr` · [L374](https://github.com/egoist/grace/blob/master/std/str.grace#L374)

```grace
pub fn data_ptr(self) -> i64
```

Returns raw pointer to the UTF-8 byte storage (inline or heap).

### `Str.as_slice` · [L382](https://github.com/egoist/grace/blob/master/std/str.grace#L382)

```grace
pub fn as_slice(self) -> StrSlice
```

Returns a zero-copy `StrSlice` borrowing `self`.

### `Str.slice` · [L387](https://github.com/egoist/grace/blob/master/std/str.grace#L387)

```grace
pub fn slice(self, start: i64, end: i64) -> StrSlice
```

Returns a zero-copy `StrSlice` covering `[start..end)`.

### `Str.trim` · [L392](https://github.com/egoist/grace/blob/master/std/str.grace#L392)

```grace
pub fn trim(self) -> StrSlice
```

Returns a zero-copy trimmed `StrSlice`.

### `Str.byte_at` · [L397](https://github.com/egoist/grace/blob/master/std/str.grace#L397)

```grace
pub fn byte_at(self, idx: i64) -> i64
```

Returns byte at `idx` (`0..255`), or `-1` if out of bounds.

### `Str.push_raw` · [L404](https://github.com/egoist/grace/blob/master/std/str.grace#L404)

```grace
pub fn push_raw(mut self, src: i64, add: i64)
```

Appends raw bytes `[src..src+add)` in place, promoting inline -> heap automatically past 23 bytes.

### `Str.push_str` · [L441](https://github.com/egoist/grace/blob/master/std/str.grace#L441)

```grace
pub fn push_str(mut self, s: str)
```

Appends UTF-8 string `s` in place.

### `Str.push_byte` · [L446](https://github.com/egoist/grace/blob/master/std/str.grace#L446)

```grace
pub fn push_byte(mut self, b: i64)
```

Appends a single byte `b` in place.

### `Str.eq` · [L462](https://github.com/egoist/grace/blob/master/std/str.grace#L462)

```grace
pub fn eq(self, other: Str) -> bool
```

Byte-wise equality with another `Str`.

### `Str.eq_str` · [L467](https://github.com/egoist/grace/blob/master/std/str.grace#L467)

```grace
pub fn eq_str(self, other: str) -> bool
```

Byte-wise equality with a `str`.

### `Str.clone` · [L472](https://github.com/egoist/grace/blob/master/std/str.grace#L472)

```grace
pub fn clone(self) -> Str
```

Explicit deep clone (inline strings clone without heap allocation).

### `Str.to_str` · [L477](https://github.com/egoist/grace/blob/master/std/str.grace#L477)

```grace
pub fn to_str(self) -> str
```

Copies contents into a NUL-terminated `str`.

