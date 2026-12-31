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

/// Zero-copy 16-byte UTF-8 slice (`{ ptr, len }`) supporting O(1) slicing, trimming,
/// and interior NUL bytes without heap allocation.
pub copy struct StrSlice {
    pub ptr: i64,
    pub len: i64,
}

/// Returns a zero-copy `StrSlice` covering the entire UTF-8 string `s`.
pub fn as_slice(s: str) -> StrSlice {
    StrSlice { ptr: __mem.ptr_of(s), len: __rt.str_len(s) }
}

/// Returns a zero-copy `StrSlice` covering byte range `[start..end)` of `s`.
pub fn view(s: str, start: i64, end: i64) -> StrSlice {
    let n = __rt.str_len(s)
    let lo = if start < 0 { 0 } else if start > n { n } else { start }
    let hi = if end < lo { lo } else if end > n { n } else { end }
    StrSlice { ptr: __mem.ptr_of(s) + lo, len: hi - lo }
}

/// Returns a zero-copy `StrSlice` of `s` with leading and trailing ASCII whitespace trimmed.
pub fn trim_view(s: str) -> StrSlice {
    as_slice(s).trim()
}

/// Constructs a `StrSlice` from raw pointer and byte length (may contain interior `\0`).
pub fn slice_from_raw(ptr: i64, len: i64) -> StrSlice {
    StrSlice { ptr: ptr, len: if len > 0 { len } else { 0 } }
}

/// Constructs a zero-copy `StrSlice` over a `Bytes` buffer (may contain interior `\0`).
pub fn slice_from_bytes(b: Bytes) -> StrSlice {
    let hdr = __mem.ptr_of(b)
    StrSlice { ptr: __mem.load_i64(hdr, 0), len: __mem.load_i64(hdr, 8) }
}

impl StrSlice {
    pub fn len(self) -> i64 { self.len }
    pub fn is_empty(self) -> bool { self.len <= 0 }

    pub fn byte_at(self, idx: i64) -> i64 {
        if idx < 0 || idx >= self.len || self.ptr == 0 { return -1 }
        __mem.load_u8(self.ptr, idx)
    }

    pub fn slice(self, start: i64, end: i64) -> StrSlice {
        let lo = if start < 0 { 0 } else if start > self.len { self.len } else { start }
        let hi = if end < lo { lo } else if end > self.len { self.len } else { end }
        StrSlice { ptr: self.ptr + lo, len: hi - lo }
    }

    pub fn trim(self) -> StrSlice {
        var lo: i64 = 0
        var hi: i64 = self.len
        while lo < hi {
            let c = __mem.load_u8(self.ptr, lo)
            if c == 32 || c == 9 || c == 10 || c == 13 { lo += 1 } else { break }
        }
        while hi > lo {
            let c = __mem.load_u8(self.ptr, hi - 1)
            if c == 32 || c == 9 || c == 10 || c == 13 { hi -= 1 } else { break }
        }
        StrSlice { ptr: self.ptr + lo, len: hi - lo }
    }

    pub fn eq(self, other: StrSlice) -> bool {
        if self.len != other.len { return false }
        if self.len <= 0 || self.ptr == other.ptr { return true }
        __rt.str_memcmp_n(self.ptr, other.ptr, self.len) == 0
    }

    pub fn eq_str(self, other: str) -> bool {
        let olen = __rt.str_len(other)
        if self.len != olen { return false }
        if self.len <= 0 { return true }
        __rt.str_memcmp_n(self.ptr, __mem.ptr_of(other), self.len) == 0
    }

    pub fn cmp(self, other: StrSlice) -> i64 {
        let minl = if self.len < other.len { self.len } else { other.len }
        if minl > 0 {
            let c = __rt.str_memcmp_n(self.ptr, other.ptr, minl)
            if c != 0 { return if c < 0 { -1 } else { 1 } }
        }
        if self.len < other.len { return -1 }
        if self.len > other.len { return 1 }
        0
    }

    pub fn starts_with(self, prefix: str) -> bool {
        let plen = __rt.str_len(prefix)
        if plen > self.len { return false }
        if plen == 0 { return true }
        __rt.str_memcmp_n(self.ptr, __mem.ptr_of(prefix), plen) == 0
    }

    pub fn ends_with(self, suffix: str) -> bool {
        let slen = __rt.str_len(suffix)
        if slen > self.len { return false }
        if slen == 0 { return true }
        __rt.str_memcmp_n(self.ptr + self.len - slen, __mem.ptr_of(suffix), slen) == 0
    }

    pub fn find(self, needle: str) -> i64 {
        let nlen = __rt.str_len(needle)
        if nlen == 0 { return 0 }
        if nlen > self.len { return -1 }
        __rt.str_memmem_n(self.ptr, self.len, __mem.ptr_of(needle), nlen)
    }

    pub fn count_byte(self, ch: i64) -> i64 {
        __rt.str_count_byte_n(self.ptr, self.len, ch)
    }

    pub fn is_valid_utf8(self) -> bool {
        __rt.str_valid_utf8_n(self.ptr, self.len) != 0
    }

    pub fn to_str(self) -> str {
        __mem.str_from_ptr(__rt.str_copy_n(self.ptr, self.len))
    }
}

/// Owned 24-byte UTF-8 string with 23-byte Small String Optimization (SSO),
/// O(1) `.len()`, interior-NUL safety, zero-copy `.as_slice()`, and deterministic RAII `__drop`.
///
/// Layout (24 bytes, little-endian):
/// - Inline (`len <= 23`): bytes `[0..len)` hold UTF-8 inline; byte `[23] = 23 - len` (bit 7 = 0).
///   When `len == 23`, byte `[23]` is `0`, serving as both tag and NUL terminator.
/// - Heap (`len > 23`): `w0 = heap_ptr`, `w1 = len`, `w2 = cap | (1 << 63)` (bit 7 of byte `[23]` = 1).
pub struct Str {
    w0: i64,
    w1: i64,
    w2: i64,
}

const SSO_HEAP_BIT: i64 = -9223372036854775808 // 1 << 63
const SSO_CAP_MASK: i64 = 0x7FFFFFFFFFFFFFFF

impl Str {
    /// Creates an empty inline `Str` (zero heap allocation).
    pub fn new() -> Str {
        Str { w0: 0, w1: 0, w2: 23 << 56 }
    }

    /// Creates a `Str` from raw bytes `[ptr..ptr+len)` (inline if `len <= 23`, heap otherwise; NUL-safe).
    pub fn from_raw(ptr: i64, len0: i64) -> Str {
        let len = if len0 > 0 { len0 } else { 0 }
        if len <= 23 {
            var s = Str { w0: 0, w1: 0, w2: (23 - len) << 56 }
            if len > 0 && ptr != 0 {
                __mem.memcpy(__mem.ptr_of(s), ptr, len)
            }
            return s
        }
        let cap = len
        let buf = __rt.alloc(cap + 1)
        if ptr != 0 { __mem.memcpy(buf, ptr, len) }
        __mem.store_u8(buf, len, 0)
        Str { w0: buf, w1: len, w2: cap | SSO_HEAP_BIT }
    }

    /// Creates a `Str` from a UTF-8 `str` (zero heap allocation for strings up to 23 bytes).
    pub fn from(s: str) -> Str {
        Str.from_raw(__mem.ptr_of(s), __rt.str_len(s))
    }

    /// Creates a `Str` from a `Bytes` buffer (preserving any interior NUL bytes).
    pub fn from_bytes(b: Bytes) -> Str {
        let hdr = __mem.ptr_of(b)
        Str.from_raw(__mem.load_i64(hdr, 0), __mem.load_i64(hdr, 8))
    }

    /// Returns `true` if stored inline within the 24-byte SSO header (no heap buffer).
    pub fn is_inline(self) -> bool {
        (self.w2 & SSO_HEAP_BIT) == 0
    }

    /// Returns exact byte length in O(1) without scanning.
    pub fn len(self) -> i64 {
        if (self.w2 & SSO_HEAP_BIT) == 0 {
            return 23 - ((self.w2 >> 56) & 127)
        }
        self.w1
    }

    /// Returns `true` if byte length is 0.
    pub fn is_empty(self) -> bool {
        self.len() == 0
    }

    /// Returns raw pointer to the UTF-8 byte storage (inline or heap).
    pub fn data_ptr(self) -> i64 {
        if (self.w2 & SSO_HEAP_BIT) == 0 {
            return __mem.ptr_of(self)
        }
        self.w0
    }

    /// Returns a zero-copy `StrSlice` borrowing `self`.
    pub fn as_slice(self) -> StrSlice {
        StrSlice { ptr: self.data_ptr(), len: self.len() }
    }

    /// Returns a zero-copy `StrSlice` covering `[start..end)`.
    pub fn slice(self, start: i64, end: i64) -> StrSlice {
        self.as_slice().slice(start, end)
    }

    /// Returns a zero-copy trimmed `StrSlice`.
    pub fn trim(self) -> StrSlice {
        self.as_slice().trim()
    }

    /// Returns byte at `idx` (`0..255`), or `-1` if out of bounds.
    pub fn byte_at(self, idx: i64) -> i64 {
        let n = self.len()
        if idx < 0 || idx >= n { return -1 }
        __mem.load_u8(self.data_ptr(), idx)
    }

    /// Appends raw bytes `[src..src+add)` in place, promoting inline -> heap automatically past 23 bytes.
    pub fn push_raw(mut self, src: i64, add: i64) {
        if add <= 0 || src == 0 { return }
        let cur_len = self.len()
        let new_len = cur_len + add
        if (self.w2 & SSO_HEAP_BIT) == 0 {
            if new_len <= 23 {
                let p = __mem.ptr_of(self)
                __mem.memcpy(p + cur_len, src, add)
                __mem.store_u8(p, 23, 23 - new_len)
                if new_len < 23 { __mem.store_u8(p, new_len, 0) }
                return
            }
            var ncap: i64 = 32
            while ncap < new_len { ncap = ncap * 2 }
            let buf = __rt.alloc(ncap + 1)
            if cur_len > 0 { __mem.memcpy(buf, __mem.ptr_of(self), cur_len) }
            __mem.memcpy(buf + cur_len, src, add)
            __mem.store_u8(buf, new_len, 0)
            self.w0 = buf
            self.w1 = new_len
            self.w2 = ncap | SSO_HEAP_BIT
            return
        }
        let cap = self.w2 & SSO_CAP_MASK
        if new_len > cap {
            var ncap = if cap > 32 { cap } else { 32 }
            while ncap < new_len { ncap = ncap * 2 }
            let nbuf = __rt.realloc(self.w0, ncap + 1)
            self.w0 = nbuf
            self.w2 = ncap | SSO_HEAP_BIT
        }
        __mem.memcpy(self.w0 + cur_len, src, add)
        __mem.store_u8(self.w0, new_len, 0)
        self.w1 = new_len
    }

    /// Appends UTF-8 string `s` in place.
    pub fn push_str(mut self, s: str) {
        self.push_raw(__mem.ptr_of(s), __rt.str_len(s))
    }

    /// Appends a single byte `b` in place.
    pub fn push_byte(mut self, b: i64) {
        let cur_len = self.len()
        if (self.w2 & SSO_HEAP_BIT) == 0 && cur_len < 23 {
            let p = __mem.ptr_of(self)
            __mem.store_u8(p, cur_len, b & 255)
            let nl = cur_len + 1
            __mem.store_u8(p, 23, 23 - nl)
            if nl < 23 { __mem.store_u8(p, nl, 0) }
            return
        }
        let tmp = __mem.stack_alloc(8)
        __mem.store_u8(tmp, 0, b & 255)
        self.push_raw(tmp, 1)
    }

    /// Byte-wise equality with another `Str`.
    pub fn eq(self, other: Str) -> bool {
        self.as_slice().eq(other.as_slice())
    }

    /// Byte-wise equality with a `str`.
    pub fn eq_str(self, other: str) -> bool {
        self.as_slice().eq_str(other)
    }

    /// Explicit deep clone (inline strings clone without heap allocation).
    pub fn clone(self) -> Str {
        Str.from_raw(self.data_ptr(), self.len())
    }

    /// Copies contents into a NUL-terminated `str`.
    pub fn to_str(self) -> str {
        __mem.str_from_ptr(__rt.str_copy_n(self.data_ptr(), self.len()))
    }

    /// Frees heap storage when heap-allocated (no-op for 23B inline SSO strings).
    pub fn __drop(mut self) {
        if (self.w2 & SSO_HEAP_BIT) != 0 && self.w0 != 0 {
            __rt.free(self.w0)
            self.w0 = 0
            self.w1 = 0
            self.w2 = 23 << 56
        }
    }
}
