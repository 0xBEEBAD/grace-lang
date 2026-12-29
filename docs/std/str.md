# `str`

```grace
use str
```

Grace UTF-8 Strings & Zero-Copy Text Utilities (`std.str`).

Provides fast UTF-8 validation (SWAR/SIMD ASCII fast path), substring search,
ASCII case folding, integer/float parsing & formatting, and `StringBuilder`
for zero-churn string assembly.

## Functions

### `len`

```grace
pub fn len(s: str) -> i64
```

Returns byte length of `s`.

### `eq`

```grace
pub fn eq(a: str, b: str) -> bool
```

Returns `true` if `a` and `b` are byte-identical UTF-8 strings.

### `cmp`

```grace
pub fn cmp(a: str, b: str) -> i64
```

Lexicographical comparison: `< 0`, `0`, or `> 0`.

### `find`

```grace
pub fn find(haystack: str, needle: str) -> i64
```

Returns index of first occurrence of `needle` in `haystack`, or `-1`.

### `find_from`

```grace
pub fn find_from(haystack: str, needle: str, from: i64) -> i64
```

Returns index of `needle` in `haystack` starting from `from`, or `-1`.

### `rfind`

```grace
pub fn rfind(haystack: str, needle: str) -> i64
```

Returns index of the last occurrence of `needle` in `haystack`, or `-1`.

### `contains`

```grace
pub fn contains(haystack: str, needle: str) -> bool
```

Returns `true` if `haystack` contains `needle`.

### `starts_with`

```grace
pub fn starts_with(s: str, prefix: str) -> bool
```

Returns `true` if `s` starts with `prefix`.

### `ends_with`

```grace
pub fn ends_with(s: str, suffix: str) -> bool
```

Returns `true` if `s` ends with `suffix`.

### `count_byte`

```grace
pub fn count_byte(s: str, ch: i64) -> i64
```

Counts occurrences of ASCII byte `ch` in `s` (AVX2-accelerated).

### `is_valid_utf8`

```grace
pub fn is_valid_utf8(s: str) -> bool
```

Validates strict RFC 3629 UTF-8 with an 8-byte SWAR / AVX2 ASCII fast path.

### `is_empty`

```grace
pub fn is_empty(s: str) -> bool
```

Returns `true` if `s` has zero length.

### `parse_i64_or`

```grace
pub fn parse_i64_or(s: str, default_val: i64) -> i64
```

Parses a signed base-10 integer from `s` (returns `default_val` if invalid).

### `parse_f64_or`

```grace
pub fn parse_f64_or(s: str, default_val: f64) -> f64
```

Parses an `f64` from `s`, returning `default_val` if invalid.

### `parse_f64_bits`

```grace
pub fn parse_f64_bits(s: str) -> i64
```

Parses a decimal float string to its IEEE-754 f64 bit pattern as `i64`.

### `trim`

```grace
pub fn trim(s: str) -> str
```

Trims leading and trailing ASCII whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`).

### `to_lower`

```grace
pub fn to_lower(s: str) -> str
```

Returns an ASCII-lowercased copy of `s`.

### `to_upper`

```grace
pub fn to_upper(s: str) -> str
```

Returns an ASCII-uppercased copy of `s`.

### `from_i64`

```grace
pub fn from_i64(n: i64) -> str
```

Formats `n` as a decimal string.

### `from_f64`

```grace
pub fn from_f64(x: f64, prec: i64) -> str
```

Formats an `f64` value with `prec` decimal digits (or compact precision if `prec < 0`).

### `from_byte`

```grace
pub fn from_byte(b: i64) -> str
```

Returns a 1-byte string containing ASCII byte `b`.

### `byte_at`

```grace
pub fn byte_at(s: str, idx: i64) -> i64
```

Returns byte value (`0..255`) at `idx` in `s`, or `-1`.

### `slice`

```grace
pub fn slice(s: str, start: i64, end: i64) -> str
```

Returns substring slice `s[start..end]`.

### `concat`

```grace
pub fn concat(a: str, b: str) -> str
```

Concatenates two UTF-8 strings `a` and `b`.

### `replace_all`

```grace
pub fn replace_all(s: str, from: str, to: str) -> str
```

Replaces all occurrences of `from` with `to` in `s`.

### `split`

```grace
pub fn split(s: str, delim: str) -> StrVec
```

Splits `s` by `delim` into an owned `StrVec`.

### `lines`

```grace
pub fn lines(s: str) -> StrVec
```

Splits `s` into lines (handling `\n` and `\r\n`, omitting trailing empty newline).

### `repeat`

```grace
pub fn repeat(s: str, count: i64) -> str
```

Repeats `s` `count` times.

### `pad_left`

```grace
pub fn pad_left(s: str, width: i64, pad: str) -> str
```

Pads `s` on the left with `pad` up to `width` bytes.

### `pad_right`

```grace
pub fn pad_right(s: str, width: i64, pad: str) -> str
```

Pads `s` on the right with `pad` up to `width` bytes.

### `strip_prefix`

```grace
pub fn strip_prefix(s: str, prefix: str) -> str
```

Strips `prefix` from `s` if present, otherwise returns a copy of `s`.

### `strip_suffix`

```grace
pub fn strip_suffix(s: str, suffix: str) -> str
```

Strips `suffix` from `s` if present, otherwise returns a copy of `s`.

