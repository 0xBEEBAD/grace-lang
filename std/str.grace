//! Grace UTF-8 Strings & Zero-Copy Text Utilities (`std.str`).
//!
//! Provides fast UTF-8 validation (SWAR/SIMD ASCII fast path), substring search,
//! ASCII case folding, integer/float parsing & formatting, and `StringBuilder`
//! for zero-churn string assembly.

/// Returns byte length of `s`.
pub fn len(s: str) -> i64 {
    __rt.str_len(s)
}

/// Returns `true` if `a` and `b` are byte-identical UTF-8 strings.
pub fn eq(a: str, b: str) -> bool {
    __rt.str_eq(a, b)
}

/// Lexicographical comparison: `< 0`, `0`, or `> 0`.
pub fn cmp(a: str, b: str) -> i64 {
    __rt.str_cmp(a, b)
}

/// Returns index of first occurrence of `needle` in `haystack`, or `-1`.
pub fn find(haystack: str, needle: str) -> i64 {
    __rt.str_find(haystack, needle)
}

/// Returns index of `needle` in `haystack` starting from `from`, or `-1`.
pub fn find_from(haystack: str, needle: str, from: i64) -> i64 {
    __rt.str_find_from(haystack, needle, from)
}

/// Returns index of the last occurrence of `needle` in `haystack`, or `-1`.
pub fn rfind(haystack: str, needle: str) -> i64 {
    __rt.str_rfind(haystack, needle)
}

/// Returns `true` if `haystack` contains `needle`.
pub fn contains(haystack: str, needle: str) -> bool {
    __rt.str_find(haystack, needle) >= 0
}

/// Returns `true` if `s` starts with `prefix`.
pub fn starts_with(s: str, prefix: str) -> bool {
    __rt.str_starts_with(s, prefix)
}

/// Returns `true` if `s` ends with `suffix`.
pub fn ends_with(s: str, suffix: str) -> bool {
    __rt.str_ends_with(s, suffix)
}

/// Counts occurrences of ASCII byte `ch` in `s` (AVX2-accelerated).
pub fn count_byte(s: str, ch: i64) -> i64 {
    __rt.str_count_byte(s, ch)
}

/// Validates strict RFC 3629 UTF-8 with an 8-byte SWAR / AVX2 ASCII fast path.
pub fn is_valid_utf8(s: str) -> bool {
    __rt.str_is_valid_utf8(s)
}

/// Returns `true` if `s` has zero length.
pub fn is_empty(s: str) -> bool {
    __rt.str_len(s) == 0
}

/// Parses a signed base-10 integer from `s` (returns `default_val` if invalid).
pub fn parse_i64_or(s: str, default_val: i64) -> i64 {
    __rt.str_parse_i64_or(s, default_val)
}

/// Parses an unsigned base-10 64-bit integer from `s` (returns `default_val` if invalid or out of range).
pub fn parse_u64_or(s: str, default_val: u64) -> u64 {
    __rt.str_parse_u64_or(s, default_val)
}

/// Parses an unsigned base-10 64-bit integer from `s` (returns `0` if invalid or out of range).
pub fn parse_u64(s: str) -> u64 {
    __rt.str_parse_u64(s)
}

/// Parses an `f64` from `s`, returning `default_val` if invalid.
pub fn parse_f64_or(s: str, default_val: f64) -> f64 {
    __rt.str_parse_f64_or(s, default_val)
}

/// Parses a decimal float string to its IEEE-754 f64 bit pattern as `i64`.
pub fn parse_f64_bits(s: str) -> i64 {
    __rt.str_parse_f64_bits(s)
}

/// Trims leading and trailing ASCII whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`).
pub fn trim(s: str) -> str {
    __rt.str_trim(s)
}

/// Returns an ASCII-lowercased copy of `s`.
pub fn to_lower(s: str) -> str {
    __rt.str_to_ascii_lower(s)
}

/// Returns an ASCII-uppercased copy of `s`.
pub fn to_upper(s: str) -> str {
    __rt.str_to_ascii_upper(s)
}

/// Formats `n` as a decimal string.
pub fn from_i64(n: i64) -> str {
    __rt.str_from_i64(n)
}

/// Formats unsigned 64-bit `n` as a decimal string.
pub fn from_u64(n: u64) -> str {
    __rt.str_from_u64(n)
}

/// Formats an `f64` value with `prec` decimal digits (or compact precision if `prec < 0`).
pub fn from_f64(x: f64, prec: i64) -> str {
    __rt.str_from_f64(x, prec)
}

/// Returns a 1-byte string containing ASCII byte `b`.
pub fn from_byte(b: i64) -> str {
    __rt.str_from_byte(b)
}

/// Returns byte value (`0..255`) at `idx` in `s`, or `-1`.
pub fn byte_at(s: str, idx: i64) -> i64 {
    __rt.str_byte_at(s, idx)
}

/// Returns substring slice `s[start..end]`.
pub fn slice(s: str, start: i64, end: i64) -> str {
    __rt.str_slice(s, start, end)
}

/// Concatenates two UTF-8 strings `a` and `b`.
pub fn concat(a: str, b: str) -> str {
    __rt.str_concat(a, b)
}

/// Replaces all occurrences of `from` with `to` in `s`.
pub fn replace_all(s: str, from: str, to: str) -> str {
    __rt.str_replace_all(s, from, to)
}

/// Splits `s` by `delim` into an owned `StrVec`.
pub fn split(s: str, delim: str) -> StrVec {
    __rt.str_split(s, delim)
}

/// Splits `s` into lines (handling `\n` and `\r\n`, omitting trailing empty newline).
pub fn lines(s: str) -> StrVec {
    __rt.str_lines(s)
}

/// Repeats `s` `count` times.
pub fn repeat(s: str, count: i64) -> str {
    __rt.str_repeat(s, count)
}

/// Pads `s` on the left with `pad` up to `width` bytes.
pub fn pad_left(s: str, width: i64, pad: str) -> str {
    __rt.str_pad_left(s, width, pad)
}

/// Pads `s` on the right with `pad` up to `width` bytes.
pub fn pad_right(s: str, width: i64, pad: str) -> str {
    __rt.str_pad_right(s, width, pad)
}

/// Strips `prefix` from `s` if present, otherwise returns a copy of `s`.
pub fn strip_prefix(s: str, prefix: str) -> str {
    __rt.str_strip_prefix(s, prefix)
}

/// Strips `suffix` from `s` if present, otherwise returns a copy of `s`.
pub fn strip_suffix(s: str, suffix: str) -> str {
    __rt.str_strip_suffix(s, suffix)
}
