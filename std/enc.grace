//! Hexadecimal, Base64, Base64URL and Base32 codecs.
//!
//! String inputs are UTF-8 bytes. Decoders return empty Bytes on invalid input.
//! The standard Base64 decoder accepts both alphabets. Base64URL rejects
//! standard-only characters. Both variants accept padded and unpadded inputs.

use std.str

const B64_STD: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
const B64_URL: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
const B32_STD: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

// Immutable inverse alphabets, indexed by input byte. Encode the digit as
// '0' + value so zero is representable in a string literal. '~' decodes to
// 78, outside both alphabets. Each decoder takes one local Bytes copy of its
// table, avoiding both shared initialization and strlen in the hot loop.
const B64_DEC: str = "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~n~n~odefghijklm~~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~o~JKLMNOPQRSTUVWXYZ[\\]^_`abc~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
const URL_DEC: str = "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~n~~defghijklm~~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~o~JKLMNOPQRSTUVWXYZ[\\]^_`abc~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
const B32_DEC: str = "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~JKLMNO~~~~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"

// Pack both nibbles into separate byte lanes. Adding six carries into bit 4
// exactly for digits 10..15, which need the extra 'a' - '0' - 10 adjustment.
@inline
fn hex_pair(b: i64) -> i64 {
    let nibbles = (b >> 4) | ((b & 15) << 8)
    nibbles + 0x3030 + (((nibbles + 0x0606) & 0x1010) >> 4) * 39
}

@inline
fn hex_digit(c: i64) -> i64 {
    if c >= 48 && c <= 57 { return c - 48 }
    let lower = c | 32
    if lower >= 97 && lower <= 102 { return lower - 87 }
    -1
}

/// Encodes raw `Bytes` as a lowercase hexadecimal string.
pub fn hex_encode_bytes(b: Bytes) -> str {
    let n = b.len()
    if n <= 0 { return "" }
    var out = Bytes.zeroed(n << 1)
    var i: i64 = 0
    var o: i64 = 0
    while i + 4 <= n {
        let p0 = hex_pair(b[i])
        let p1 = hex_pair(b[i + 1])
        let p2 = hex_pair(b[i + 2])
        let p3 = hex_pair(b[i + 3])
        let w = p0 | (p1 << 16) | (p2 << 32) | (p3 << 48)
        out.write_u64_le(o, w)
        i += 4
        o += 8
    }
    while i < n {
        out.write_u16_le(o, hex_pair(b[i]))
        i += 1
        o += 2
    }
    out.to_str()
}

/// Encodes UTF-8 bytes of `s` directly as a lowercase hexadecimal string.
pub fn hex_encode_str(s: str) -> str {
    let n = str.len(s)
    if n <= 0 { return "" }
    var out = Bytes.zeroed(n << 1)
    var i: i64 = 0
    var o: i64 = 0
    while i + 4 <= n {
        let p0 = hex_pair(s[i])
        let p1 = hex_pair(s[i + 1])
        let p2 = hex_pair(s[i + 2])
        let p3 = hex_pair(s[i + 3])
        let w = p0 | (p1 << 16) | (p2 << 32) | (p3 << 48)
        out.write_u64_le(o, w)
        i += 4
        o += 8
    }
    while i < n {
        out.write_u16_le(o, hex_pair(s[i]))
        i += 1
        o += 2
    }
    out.to_str()
}

/// Checks for an even number of hexadecimal digits, accepting either case.
pub fn hex_decode_valid(s: str) -> bool {
    if (str.len(s) & 1) != 0 { return false }
    for c in s {
        if hex_digit(c) < 0 { return false }
    }
    true
}

/// Decodes hexadecimal digits into owned bytes.
pub fn hex_decode(s: str) -> Bytes {
    let n = str.len(s)
    if n == 0 || (n & 1) != 0 { return Bytes.new() }
    var out = Bytes.zeroed(n >> 1)
    var i = 0
    while i + 2 <= n {
        let hi = hex_digit(s[i])
        let lo = hex_digit(s[i + 1])
        if (hi | lo) < 0 {
            out.clear()
            return out
        }
        out[i >> 1] = (hi << 4) | lo
        i += 2
    }
    out
}

fn b64_encode(b: Bytes, alphabet: str, padded: bool) -> str {
    let n = b.len()
    if n <= 0 { return "" }
    let tbl = Bytes.from_str(alphabet)
    let full = n / 3
    let rem = n - full * 3
    let tail_len = if rem == 0 {
        0
    } else if padded {
        4
    } else if rem == 1 {
        2
    } else {
        3
    }
    var out = Bytes.zeroed(full * 4 + tail_len)
    var i: i64 = 0
    var o: i64 = 0
    // Unrolled 6-byte -> 8-char fast loop (single 64-bit store per 6 bytes)
    while i + 6 <= n {
        let v0 = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2]
        let v1 = (b[i + 3] << 16) | (b[i + 4] << 8) | b[i + 5]
        let w0 = tbl[(v0 >> 18) & 63] |
                 (tbl[(v0 >> 12) & 63] << 8) |
                 (tbl[(v0 >> 6) & 63] << 16) |
                 (tbl[v0 & 63] << 24)
        let w1 = tbl[(v1 >> 18) & 63] |
                 (tbl[(v1 >> 12) & 63] << 8) |
                 (tbl[(v1 >> 6) & 63] << 16) |
                 (tbl[v1 & 63] << 24)
        out.write_u64_le(o, w0 | (w1 << 32))
        i += 6
        o += 8
    }
    while i + 3 <= n {
        let v = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2]
        let w = tbl[(v >> 18) & 63] |
                (tbl[(v >> 12) & 63] << 8) |
                (tbl[(v >> 6) & 63] << 16) |
                (tbl[v & 63] << 24)
        out.write_u32_le(o, w)
        i += 3
        o += 4
    }
    if rem == 1 {
        let b0 = b[i]
        out[o] = tbl[(b0 >> 2) & 63]
        out[o + 1] = tbl[(b0 & 3) << 4]
        if padded {
            out[o + 2] = 61 // '='
            out[o + 3] = 61
        }
    } else if rem == 2 {
        let b0 = b[i]
        let b1 = b[i + 1]
        out[o] = tbl[(b0 >> 2) & 63]
        out[o + 1] = tbl[((b0 & 3) << 4) | ((b1 >> 4) & 15)]
        out[o + 2] = tbl[(b1 & 15) << 2]
        if padded {
            out[o + 3] = 61 // '='
        }
    }
    out.to_str()
}

// Share the unrolled encoding loops for byte buffers and UTF-8 strings.
/// Encodes `b` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).
pub fn base64_encode_bytes(b: Bytes) -> str {
    b64_encode(b, B64_STD, true)
}

/// Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).
pub fn base64_encode_str(s: str) -> str {
    let input = Bytes.from_str(s)
    b64_encode(input, B64_STD, true)
}

/// Decodes padded or unpadded Base64 with the standard or URL-safe alphabet.
/// Returns empty `Bytes` on invalid input.
pub fn base64_decode(s: str) -> Bytes {
    decode(s, B64_DEC, 6)
}

/// Encodes `b` with RFC 4648 Base64URL (`-_` alphabet, unpadded).
pub fn base64url_encode_bytes(b: Bytes) -> str {
    b64_encode(b, B64_URL, false)
}

/// Encodes UTF-8 bytes of `s` with RFC 4648 Base64URL (`-_` alphabet, unpadded).
pub fn base64url_encode_str(s: str) -> str {
    let input = Bytes.from_str(s)
    b64_encode(input, B64_URL, false)
}

/// Decodes RFC 4648 Base64URL (`-_` alphabet, accepts both padded & unpadded).
/// Returns empty `Bytes` on invalid input.
pub fn base64url_decode(s: str) -> Bytes {
    decode(s, URL_DEC, 6)
}

// ===========================================================================
// 4. RFC 4648 §6 Base32 Codec
// ===========================================================================

/// Encodes `b` with RFC 4648 standard Base32 (`A-Z`, `2-7`, `=` padded).
pub fn base32_encode_bytes(b: Bytes) -> str {
    let n = b.len()
    if n <= 0 { return "" }
    let tbl = Bytes.from_str(B32_STD)
    let blocks = (n + 4) / 5
    var out = Bytes.zeroed(blocks * 8)
    var i: i64 = 0
    var o: i64 = 0
    while i + 5 <= n {
        let b0 = b[i]
        let b1 = b[i + 1]
        let b2 = b[i + 2]
        let b3 = b[i + 3]
        let b4 = b[i + 4]
        let c0 = tbl[(b0 >> 3) & 31]
        let c1 = tbl[((b0 & 7) << 2) | ((b1 >> 6) & 3)]
        let c2 = tbl[(b1 >> 1) & 31]
        let c3 = tbl[((b1 & 1) << 4) | ((b2 >> 4) & 15)]
        let c4 = tbl[((b2 & 15) << 1) | ((b3 >> 7) & 1)]
        let c5 = tbl[(b3 >> 2) & 31]
        let c6 = tbl[((b3 & 3) << 3) | ((b4 >> 5) & 7)]
        let c7 = tbl[b4 & 31]
        let lo4 = c0 | (c1 << 8) | (c2 << 16) | (c3 << 24)
        let hi4 = c4 | (c5 << 8) | (c6 << 16) | (c7 << 24)
        out.write_u64_le(o, lo4 | (hi4 << 32))
        i += 5
        o += 8
    }
    let rem = n - i
    if rem == 1 {
        let b0 = b[i]
        out[o]     = tbl[(b0 >> 3) & 31]
        out[o + 1] = tbl[(b0 & 7) << 2]
        out[o + 2] = 61
        out[o + 3] = 61
        out[o + 4] = 61
        out[o + 5] = 61
        out[o + 6] = 61
        out[o + 7] = 61
    } else if rem == 2 {
        let b0 = b[i]
        let b1 = b[i + 1]
        out[o]     = tbl[(b0 >> 3) & 31]
        out[o + 1] = tbl[((b0 & 7) << 2) | ((b1 >> 6) & 3)]
        out[o + 2] = tbl[(b1 >> 1) & 31]
        out[o + 3] = tbl[(b1 & 1) << 4]
        out[o + 4] = 61
        out[o + 5] = 61
        out[o + 6] = 61
        out[o + 7] = 61
    } else if rem == 3 {
        let b0 = b[i]
        let b1 = b[i + 1]
        let b2 = b[i + 2]
        out[o]     = tbl[(b0 >> 3) & 31]
        out[o + 1] = tbl[((b0 & 7) << 2) | ((b1 >> 6) & 3)]
        out[o + 2] = tbl[(b1 >> 1) & 31]
        out[o + 3] = tbl[((b1 & 1) << 4) | ((b2 >> 4) & 15)]
        out[o + 4] = tbl[(b2 & 15) << 1]
        out[o + 5] = 61
        out[o + 6] = 61
        out[o + 7] = 61
    } else if rem == 4 {
        let b0 = b[i]
        let b1 = b[i + 1]
        let b2 = b[i + 2]
        let b3 = b[i + 3]
        out[o]     = tbl[(b0 >> 3) & 31]
        out[o + 1] = tbl[((b0 & 7) << 2) | ((b1 >> 6) & 3)]
        out[o + 2] = tbl[(b1 >> 1) & 31]
        out[o + 3] = tbl[((b1 & 1) << 4) | ((b2 >> 4) & 15)]
        out[o + 4] = tbl[((b2 & 15) << 1) | ((b3 >> 7) & 1)]
        out[o + 5] = tbl[(b3 >> 2) & 31]
        out[o + 6] = tbl[(b3 & 3) << 3]
        out[o + 7] = 61
    }
    out.to_str()
}

/// Encodes UTF-8 bytes as padded Base32.
pub fn base32_encode_str(s: str) -> str {
    let input = Bytes.from_str(s)
    base32_encode_bytes(input)
}

/// Decodes case-insensitive Base32, with or without padding.
pub fn base32_decode(s: str) -> Bytes {
    decode(s, B32_DEC, 5)
}

// Eight complete digits encode exactly six or five bytes. Bound accesses by
// the original string length so the checker can prove every source byte load.
// The final partial or padded block is handled in a single forward traversal.
fn decode(s: str, alphabet: str, width: i64) -> Bytes {
    let n = str.len(s)
    if n == 0 { return Bytes.new() }
    let lut = Bytes.from_str(alphabet)
    let limit = 1 << width
    var out = Bytes.zeroed((n * width) >> 3)
    var i = 0
    var o = 0
    while i + 8 <= n {
        if s[i + 7] == 61 { break }
        let c0 = lut[s[i]] - 48
        let c1 = lut[s[i + 1]] - 48
        let c2 = lut[s[i + 2]] - 48
        let c3 = lut[s[i + 3]] - 48
        let c4 = lut[s[i + 4]] - 48
        let c5 = lut[s[i + 5]] - 48
        let c6 = lut[s[i + 6]] - 48
        let c7 = lut[s[i + 7]] - 48
        if (c0 | c1 | c2 | c3 | c4 | c5 | c6 | c7) >= limit {
            out.clear()
            return out
        }
        if width == 6 {
            let b0 = (c0 << 2) | (c1 >> 4)
            let b1 = ((c1 & 15) << 4) | (c2 >> 2)
            let b2 = ((c2 & 3) << 6) | c3
            let b3 = (c4 << 2) | (c5 >> 4)
            let b4 = ((c5 & 15) << 4) | (c6 >> 2)
            let b5 = ((c6 & 3) << 6) | c7
            out.write_u32_le(o, b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
            out.write_u16_le(o + 4, b4 | (b5 << 8))
            o += 6
        } else {
            let b0 = (c0 << 3) | (c1 >> 2)
            let b1 = ((c1 & 3) << 6) | (c2 << 1) | (c3 >> 4)
            let b2 = ((c3 & 15) << 4) | (c4 >> 1)
            let b3 = ((c4 & 1) << 7) | (c5 << 2) | (c6 >> 3)
            let b4 = ((c6 & 7) << 5) | c7
            out.write_u32_le(o, b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
            out[o + 4] = b4
            o += 5
        }
        i += 8
    }

    var acc = 0
    var pending = 0
    var pad = 0
    while i < n {
        let ch = s[i]
        if ch == 61 {
            pad += 1
        } else {
            let digit = lut[ch] - 48
            if pad != 0 || digit >= limit {
                out.clear()
                return out
            }
            acc = (acc << width) | digit
            pending += width
            if pending >= 8 {
                pending -= 8
                out[o] = (acc >> pending) & 255
                o += 1
            }
        }
        i += 1
    }

    // A valid tail leaves fewer than one digit of unused bits. Padding may
    // only complete a single quantum, never a whole extra one.
    let quantum = if width == 6 { 4 } else { 8 }
    if pending >= width || pad >= quantum || (pad > 0 && n % quantum != 0) {
        out.clear()
    } else if o < out.len() {
        out.truncate(o)
    }
    out
}
