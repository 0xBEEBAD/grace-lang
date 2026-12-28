//! Grace UTF-8 Strings & Zero-Copy Text Utilities (`std.str`).
//!
//! Provides fast UTF-8 validation (SWAR/SIMD ASCII fast path), substring search,
//! ASCII case folding, integer parsing/formatting, and `StringBuilder` for
//! zero-churn string assembly.

/// Returns byte length of `s`.
pub fn str_len(s: str) -> i64 {
    text.len(s)
}

/// Returns `true` if `a` and `b` are byte-identical UTF-8 strings.
pub fn str_eq(a: str, b: str) -> bool {
    text.eq(a, b)
}

/// Lexicographical comparison: `< 0`, `0`, or `> 0`.
pub fn str_cmp(a: str, b: str) -> i64 {
    text.cmp(a, b)
}

/// Returns index of first occurrence of `needle` in `haystack`, or `-1`.
pub fn str_find(haystack: str, needle: str) -> i64 {
    text.find(haystack, needle)
}

/// Returns `true` if `haystack` contains `needle`.
pub fn str_contains(haystack: str, needle: str) -> bool {
    text.find(haystack, needle) >= 0
}

/// Returns `true` if `s` starts with `prefix`.
pub fn str_starts_with(s: str, prefix: str) -> bool {
    text.starts_with(s, prefix)
}

/// Returns `true` if `s` ends with `suffix`.
pub fn str_ends_with(s: str, suffix: str) -> bool {
    text.ends_with(s, suffix)
}

/// Counts occurrences of ASCII byte `ch` in `s` (AVX2-accelerated).
pub fn str_count_byte(s: str, ch: i64) -> i64 {
    text.count_byte(s, ch)
}

/// Validates strict RFC 3629 UTF-8 with an 8-byte SWAR / AVX2 ASCII fast path.
pub fn is_valid_utf8(s: str) -> bool {
    text.is_valid_utf8(s)
}

/// Parses a signed base-10 integer from `s` (returns `default_val` if invalid).
pub fn parse_i64_or(s: str, default_val: i64) -> i64 {
    text.parse_i64_or(s, default_val)
}

/// Trims leading and trailing ASCII whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`).
pub fn str_trim(s: str) -> str {
    text.trim(s)
}

/// Returns an ASCII-lowercased copy of `s`.
pub fn to_ascii_lower(s: str) -> str {
    text.to_ascii_lower(s)
}

/// Returns an ASCII-uppercased copy of `s`.
pub fn to_ascii_upper(s: str) -> str {
    text.to_ascii_upper(s)
}

/// Formats `n` as a decimal string.
pub fn i64_to_str(n: i64) -> str {
    text.from_i64(n)
}

/// Returns byte value (`0..255`) at `idx` in `s`, or `-1`.
pub fn str_byte_at(s: str, idx: i64) -> i64 {
    text.byte_at(s, idx)
}

/// Returns substring slice `s[start..end]`.
pub fn str_slice(s: str, start: i64, end: i64) -> str {
    text.slice(s, start, end)
}

/// Concatenates two UTF-8 strings `a` and `b`.
pub fn str_concat(a: str, b: str) -> str {
    text.concat(a, b)
}

/// Returns a 1-byte string containing ASCII byte `b`.
pub fn str_from_byte(b: i64) -> str {
    text.from_byte(b)
}

/// Returns index of `needle` in `haystack` starting from `from`, or `-1`.
pub fn str_find_from(haystack: str, needle: str, from: i64) -> i64 {
    text.find_from(haystack, needle, from)
}

/// Replaces all occurrences of `from` with `to` in `s`.
pub fn str_replace_all(s: str, from: str, to: str) -> str {
    text.replace_all(s, from, to)
}

/// Parses a decimal float string to its IEEE-754 f64 bit pattern as `i64`.
pub fn str_parse_f64_bits(s: str) -> i64 {
    text.parse_f64_bits(s)
}

/// Returns `true` if `s` has zero length.
pub fn str_is_empty(s: str) -> bool {
    text.len(s) == 0
}

/// Splits `s` by `delim` into an owned `StrVec`.
pub fn str_split(s: str, delim: str) -> StrVec {
    text.split(s, delim)
}

/// Splits `s` into lines (handling `\n` and `\r\n`, omitting trailing empty newline).
pub fn str_lines(s: str) -> StrVec {
    text.lines(s)
}

/// Repeats `s` `count` times.
pub fn str_repeat(s: str, count: i64) -> str {
    text.repeat(s, count)
}

/// Pads `s` on the left with `pad` up to `width` bytes.
pub fn str_pad_left(s: str, width: i64, pad: str) -> str {
    text.pad_left(s, width, pad)
}

/// Pads `s` on the right with `pad` up to `width` bytes.
pub fn str_pad_right(s: str, width: i64, pad: str) -> str {
    text.pad_right(s, width, pad)
}

/// Returns index of the last occurrence of `needle` in `haystack`, or `-1`.
pub fn str_rfind(haystack: str, needle: str) -> i64 {
    text.rfind(haystack, needle)
}

/// Strips `prefix` from `s` if present, otherwise returns a copy of `s`.
pub fn str_strip_prefix(s: str, prefix: str) -> str {
    text.strip_prefix(s, prefix)
}

/// Strips `suffix` from `s` if present, otherwise returns a copy of `s`.
pub fn str_strip_suffix(s: str, suffix: str) -> str {
    text.strip_suffix(s, suffix)
}

/// Formats an `f64` value with `prec` decimal digits (or compact precision if `prec < 0`).
pub fn f64_to_str(x: f64, prec: i64) -> str {
    text.from_f64(x, prec)
}

/// Parses an `f64` from `s`, returning `default_val` if invalid.
pub fn parse_f64_or(s: str, default_val: f64) -> f64 {
    text.parse_f64_or(s, default_val)
}
