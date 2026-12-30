//! Grace Pure-Grace RFC 9562 UUID (v4 & v7) and Crockford Base32 ULID (`std.uuid`).
//!
//! 100% pure Grace, zero external dependencies:
//! - `Uuid`: 128-bit RFC 9562 UUID supporting v4 (OS CSPRNG), v7 (48-bit Unix-ms
//!   timestamp + monotonic counter -> strictly lexicographically sortable), `nil()`,
//!   `max()`, raw 16-byte big-endian codecs, and flexible parsing (canonical 36-char,
//!   simple 32-char hex, `{braced}`, and `urn:uuid:` prefixes).
//! - `Ulid`: 128-bit Universally Unique Lexicographically Sortable Identifier
//!   (48-bit ms timestamp + 80-bit monotonic CSPRNG, 26-char Crockford Base32)
//!   with lossless 128-bit conversion to/from `Uuid`.

use std.str
use std.bits
use std.crypto
use std.time

/// NCS backward-compatibility UUID variant (MSB0 = 0).
pub const UUID_VARIANT_NCS: i64       = 0
/// RFC 4122 / RFC 9562 standard UUID variant (MSB0..1 = 10).
pub const UUID_VARIANT_RFC: i64       = 2
/// Microsoft COM backward-compatibility UUID variant (MSB0..2 = 110).
pub const UUID_VARIANT_MICROSOFT: i64 = 6
/// Reserved for future definition UUID variant (MSB0..2 = 111).
pub const UUID_VARIANT_FUTURE: i64    = 7

const HEX_LOWER: str = "0123456789abcdef"
const CROCKFORD: str = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

// Monotonic state for RFC 9562 UUIDv7 (Method 1: 12-bit rand_a counter)
static mut g_v7_last_ms: i64 = -1
static mut g_v7_seq: i64     = 0

// Monotonic state for ULID (80-bit random increment within same millisecond)
static mut g_ulid_last_ms: i64  = -1
static mut g_ulid_last_rhi: i64 = 0
static mut g_ulid_last_rlo: i64 = 0

@inline
fn uuid_hex_val(b: i64) -> i64 {
    if b >= 48 && b <= 57 { return b - 48 }
    if b >= 97 && b <= 102 { return b - 87 }
    if b >= 65 && b <= 70 { return b - 55 }
    -1
}

@inline
fn uuid_push_hex_byte(mut out: Bytes, b: i64) {
    let v = b & 255
    out.push(HEX_LOWER[(v >> 4) & 15])
    out.push(HEX_LOWER[v & 15])
}

@inline
fn uuid_push_hex_u64_slice(mut out: Bytes, word: i64, start_byte: i64, end_byte: i64) {
    var i = start_byte
    while i < end_byte {
        let shift = (7 - i) * 8
        let b = bits.lshr(word, shift) & 255
        uuid_push_hex_byte(mut out, b)
        i += 1
    }
}

@inline
fn uuid_parse_hex_run(s: str, off: i64, count: i64, mut ok: bool) -> i64 {
    var acc: i64 = 0
    var i: i64 = 0
    while i < count {
        let d = uuid_hex_val(s[off + i])
        if d < 0 {
            ok = false
            return 0
        }
        acc = (acc << 4) | d
        i += 1
    }
    acc
}

@inline
fn uuid_cmp_u128(ahi: i64, alo: i64, bhi: i64, blo: i64) -> i64 {
    if ahi != bhi {
        if bits.ult(ahi, bhi) { return -1 }
        return 1
    }
    if alo != blo {
        if bits.ult(alo, blo) { return -1 }
        return 1
    }
    0
}

@inline
fn uuid_has_urn_prefix(s: str) -> bool {
    if str.len(s) != 45 { return false }
    // Case-insensitive match against "urn:uuid:"
    let p0 = s[0] | 32
    let p1 = s[1] | 32
    let p2 = s[2] | 32
    let p3 = s[3]
    let p4 = s[4] | 32
    let p5 = s[5] | 32
    let p6 = s[6] | 32
    let p7 = s[7] | 32
    let p8 = s[8]
    p0 == 117 && p1 == 114 && p2 == 110 && p3 == 58 &&
        p4 == 117 && p5 == 117 && p6 == 105 && p7 == 100 && p8 == 58
}

/// 128-bit RFC 9562 Universally Unique Identifier (`hi` = bytes 0..7 BE, `lo` = bytes 8..15 BE).
pub struct Uuid {
    pub hi: i64,
    pub lo: i64,
    pub valid: bool,
}

impl Uuid {
    /// Generates a cryptographically random RFC 9562 UUIDv4 using the OS CSPRNG.
    pub fn v4() -> Uuid {
        var b = crypto.random_bytes(16)
        b[6] = (b[6] & 15) | 64   // version 4 (0100xxxx)
        b[8] = (b[8] & 63) | 128  // RFC variant (10xxxxxx)
        Uuid {
            hi: b.read_u64_be(0),
            lo: b.read_u64_be(8),
            valid: true,
        }
    }

    /// Generates a time-ordered, strictly monotonic RFC 9562 UUIDv7
    /// (48-bit Unix millisecond timestamp + 12-bit monotonic sequence + 62-bit CSPRNG).
    pub fn v7() -> Uuid {
        var ms = time.unix_ms()
        if ms < 0 { ms = 0 }
        var rnd = crypto.random_bytes(10)
        var seq: i64 = 0
        if ms > g_v7_last_ms {
            g_v7_last_ms = ms
            // Seed 11 random bits (0..2047) so >=2048 calls fit in the same ms without rolling
            seq = ((rnd[0] & 7) << 8) | rnd[1]
            g_v7_seq = seq
        } else {
            g_v7_seq += 1
            if g_v7_seq >= 4096 {
                g_v7_last_ms += 1
                g_v7_seq = 0
            }
            ms = g_v7_last_ms
            seq = g_v7_seq
        }
        let hi = ((ms & 0xFFFFFFFFFFFF) << 16) | 0x7000 | (seq & 0x0FFF)
        rnd[2] = (rnd[2] & 63) | 128 // RFC variant 10xx
        let lo = rnd.read_u64_be(2)
        Uuid { hi: hi, lo: lo, valid: true }
    }

    /// Generates an RFC 9562 UUIDv7 at an explicit 48-bit Unix millisecond timestamp `ms`.
    pub fn v7_from_ms(ms: i64) -> Uuid {
        var rnd = crypto.random_bytes(10)
        let seq = ((rnd[0] & 15) << 8) | rnd[1]
        let hi = ((ms & 0xFFFFFFFFFFFF) << 16) | 0x7000 | (seq & 0x0FFF)
        rnd[2] = (rnd[2] & 63) | 128
        let lo = rnd.read_u64_be(2)
        Uuid { hi: hi, lo: lo, valid: true }
    }

    /// Returns the Nil UUID (`00000000-0000-0000-0000-000000000000`).
    pub fn nil() -> Uuid {
        Uuid { hi: 0, lo: 0, valid: true }
    }

    /// Returns the Max UUID (`ffffffff-ffff-ffff-ffff-ffffffffffff`).
    pub fn max() -> Uuid {
        Uuid { hi: -1, lo: -1, valid: true }
    }

    /// Constructs a `Uuid` from exactly 16 big-endian bytes (invalid if `b.len() != 16`).
    pub fn from_bytes(b: Bytes) -> Uuid {
        if b.len() != 16 {
            return Uuid { hi: 0, lo: 0, valid: false }
        }
        Uuid {
            hi: b.read_u64_be(0),
            lo: b.read_u64_be(8),
            valid: true,
        }
    }

    /// Parses a UUID from canonical hyphenated (`36` chars), simple hex (`32` chars),
    /// braced (`{...}` `38` chars), or URN (`urn:uuid:...` `45` chars) form.
    pub fn parse(s: str) -> Uuid {
        let n = str.len(s)
        if n == 32 {
            var ok = true
            let hi = uuid_parse_hex_run(s, 0, 16, mut ok)
            let lo = uuid_parse_hex_run(s, 16, 16, mut ok)
            if !ok { return Uuid { hi: 0, lo: 0, valid: false } }
            return Uuid { hi: hi, lo: lo, valid: true }
        }
        var off: i64 = 0
        if n == 36 {
            off = 0
        } else if n == 38 && s[0] == 123 && s[37] == 125 {
            off = 1
        } else if n == 45 && uuid_has_urn_prefix(s) {
            off = 9
        } else {
            return Uuid { hi: 0, lo: 0, valid: false }
        }
        // Verify canonical hyphens at offsets 8, 13, 18, 23
        if s[off + 8] != 45 || s[off + 13] != 45 || s[off + 18] != 45 || s[off + 23] != 45 {
            return Uuid { hi: 0, lo: 0, valid: false }
        }
        var ok = true
        let p0 = uuid_parse_hex_run(s, off, 8, mut ok)
        let p1 = uuid_parse_hex_run(s, off + 9, 4, mut ok)
        let p2 = uuid_parse_hex_run(s, off + 14, 4, mut ok)
        let p3 = uuid_parse_hex_run(s, off + 19, 4, mut ok)
        let p4 = uuid_parse_hex_run(s, off + 24, 12, mut ok)
        if !ok { return Uuid { hi: 0, lo: 0, valid: false } }
        let hi = (p0 << 32) | (p1 << 16) | p2
        let lo = (p3 << 48) | p4
        Uuid { hi: hi, lo: lo, valid: true }
    }

    /// Returns `true` if this `Uuid` was constructed or parsed successfully.
    pub fn is_valid(self) -> bool {
        self.valid
    }

    /// Returns `true` if this is the Nil UUID (all 128 bits zero).
    pub fn is_nil(self) -> bool {
        self.valid && self.hi == 0 && self.lo == 0
    }

    /// Returns `true` if this is the Max UUID (all 128 bits set).
    pub fn is_max(self) -> bool {
        self.valid && self.hi == -1 && self.lo == -1
    }

    /// Returns the 4-bit UUID version field (`0..15`), or `-1` if invalid.
    pub fn version(self) -> i64 {
        if !self.valid { return -1 }
        bits.lshr(self.hi, 12) & 15
    }

    /// Returns the UUID variant (`UUID_VARIANT_NCS=0`, `UUID_VARIANT_RFC=2`,
    /// `UUID_VARIANT_MICROSOFT=6`, `UUID_VARIANT_FUTURE=7`), or `-1` if invalid.
    pub fn variant(self) -> i64 {
        if !self.valid { return -1 }
        let top3 = bits.lshr(self.lo, 61) & 7
        if (top3 & 4) == 0 { return UUID_VARIANT_NCS }
        if (top3 & 2) == 0 { return UUID_VARIANT_RFC }
        if (top3 & 1) == 0 { return UUID_VARIANT_MICROSOFT }
        UUID_VARIANT_FUTURE
    }

    /// Formats this UUID as a canonical 36-character lowercase hyphenated string.
    pub fn to_str(self) -> str {
        if !self.valid { return "" }
        var out = Bytes.with_capacity(36)
        uuid_push_hex_u64_slice(mut out, self.hi, 0, 4)
        out.push(45)
        uuid_push_hex_u64_slice(mut out, self.hi, 4, 6)
        out.push(45)
        uuid_push_hex_u64_slice(mut out, self.hi, 6, 8)
        out.push(45)
        uuid_push_hex_u64_slice(mut out, self.lo, 0, 2)
        out.push(45)
        uuid_push_hex_u64_slice(mut out, self.lo, 2, 8)
        out.to_str()
    }

    /// Formats this UUID as a 32-character lowercase hexadecimal string without hyphens.
    pub fn to_simple(self) -> str {
        if !self.valid { return "" }
        var out = Bytes.with_capacity(32)
        uuid_push_hex_u64_slice(mut out, self.hi, 0, 8)
        uuid_push_hex_u64_slice(mut out, self.lo, 0, 8)
        out.to_str()
    }

    /// Formats this UUID as an RFC 9562 URN (`urn:uuid:xxxxxxxx-...`).
    pub fn to_urn(self) -> str {
        if !self.valid { return "" }
        str.concat("urn:uuid:", self.to_str())
    }

    /// Encodes this UUID as 16 big-endian bytes (empty if invalid).
    pub fn to_bytes(self) -> Bytes {
        if !self.valid { return Bytes.new() }
        var out = Bytes.with_capacity(16)
        out.push_u64_be(self.hi)
        out.push_u64_be(self.lo)
        out
    }

    /// Returns `true` if both UUIDs are valid and have identical 128-bit values.
    pub fn eq(self, other: Uuid) -> bool {
        self.valid && other.valid && self.hi == other.hi && self.lo == other.lo
    }

    /// Unsigned 128-bit ordering comparison (`-1`, `0`, or `1`).
    pub fn cmp(self, other: Uuid) -> i64 {
        uuid_cmp_u128(self.hi, self.lo, other.hi, other.lo)
    }

    /// Extracts the 48-bit Unix millisecond timestamp for UUIDv7, or `-1` otherwise.
    pub fn timestamp_ms(self) -> i64 {
        if !self.valid || self.version() != 7 { return -1 }
        bits.lshr(self.hi, 16)
    }

    /// Losslessly reinterprets the 128 bits of this UUID as a `Ulid`.
    pub fn to_ulid(self) -> Ulid {
        Ulid { hi: self.hi, lo: self.lo, valid: self.valid }
    }
}

// ===========================================================================
// ULID (Universally Unique Lexicographically Sortable Identifier)
// ===========================================================================

@inline
fn crockford_decode_char(b: i64) -> i64 {
    if b >= 48 && b <= 57 { return b - 48 }
    let c = if b >= 97 && b <= 122 { b - 32 } else { b }
    // Ambiguous Crockford aliases: O->0, I/L->1
    if c == 79 { return 0 }
    if c == 73 || c == 76 { return 1 }
    if c >= 65 && c <= 72 { return c - 55 } // A..H -> 10..17
    if c == 74 || c == 75 { return c - 56 } // J,K  -> 18,19
    if c == 77 || c == 78 { return c - 57 } // M,N  -> 20,21
    if c >= 80 && c <= 84 { return c - 58 } // P..T -> 22..26
    if c >= 86 && c <= 90 { return c - 59 } // V..Z -> 27..31
    -1
}

/// 128-bit Universally Unique Lexicographically Sortable Identifier (48-bit Unix-ms
/// timestamp + 80-bit monotonic CSPRNG, 26-char Crockford Base32 encoding).
pub struct Ulid {
    pub hi: i64,
    pub lo: i64,
    pub valid: bool,
}

impl Ulid {
    /// Generates a new monotonic ULID using current Unix-ms time and OS CSPRNG.
    pub fn new() -> Ulid {
        var ms = time.unix_ms()
        if ms < 0 { ms = 0 }
        var rhi: i64 = 0
        var rlo: i64 = 0
        if ms > g_ulid_last_ms {
            let rnd = crypto.random_bytes(10)
            rhi = rnd.read_u16_be(0)
            rlo = rnd.read_u64_be(2)
            g_ulid_last_ms = ms
            g_ulid_last_rhi = rhi
            g_ulid_last_rlo = rlo
        } else {
            let nlo = bits.add_wrap(g_ulid_last_rlo, 1)
            var nhi = g_ulid_last_rhi
            if nlo == 0 {
                nhi = (nhi + 1) & 0xFFFF
                if nhi == 0 {
                    g_ulid_last_ms += 1
                }
            }
            g_ulid_last_rhi = nhi
            g_ulid_last_rlo = nlo
            ms = g_ulid_last_ms
            rhi = nhi
            rlo = nlo
        }
        let hi = ((ms & 0xFFFFFFFFFFFF) << 16) | (rhi & 0xFFFF)
        Ulid { hi: hi, lo: rlo, valid: true }
    }

    /// Generates a ULID at an explicit 48-bit Unix millisecond timestamp `ms` with fresh randomness.
    pub fn from_ms(ms: i64) -> Ulid {
        let rnd = crypto.random_bytes(10)
        let rhi = rnd.read_u16_be(0)
        let rlo = rnd.read_u64_be(2)
        let hi = ((ms & 0xFFFFFFFFFFFF) << 16) | (rhi & 0xFFFF)
        Ulid { hi: hi, lo: rlo, valid: true }
    }

    /// Constructs a ULID from explicit 48-bit timestamp and 80-bit random payload `(rhi16, rlo64)`.
    pub fn from_parts(ts_ms: i64, rhi16: i64, rlo64: i64) -> Ulid {
        let hi = ((ts_ms & 0xFFFFFFFFFFFF) << 16) | (rhi16 & 0xFFFF)
        Ulid { hi: hi, lo: rlo64, valid: true }
    }

    /// Constructs a ULID from 16 big-endian bytes (invalid if `b.len() != 16`).
    pub fn from_bytes(b: Bytes) -> Ulid {
        if b.len() != 16 {
            return Ulid { hi: 0, lo: 0, valid: false }
        }
        Ulid {
            hi: b.read_u64_be(0),
            lo: b.read_u64_be(8),
            valid: true,
        }
    }

    /// Parses a 26-character Crockford Base32 ULID string (case-insensitive, supports I/L/O aliases).
    pub fn parse(s: str) -> Ulid {
        if str.len(s) != 26 {
            return Ulid { hi: 0, lo: 0, valid: false }
        }
        let d0 = crockford_decode_char(s[0])
        if d0 < 0 || d0 > 7 {
            return Ulid { hi: 0, lo: 0, valid: false }
        }
        var ts: i64 = d0
        var i: i64 = 1
        while i < 10 {
            let d = crockford_decode_char(s[i])
            if d < 0 { return Ulid { hi: 0, lo: 0, valid: false } }
            ts = (ts << 5) | d
            i += 1
        }
        let d10 = crockford_decode_char(s[10])
        let d11 = crockford_decode_char(s[11])
        let d12 = crockford_decode_char(s[12])
        let d13 = crockford_decode_char(s[13])
        if d10 < 0 || d11 < 0 || d12 < 0 || d13 < 0 {
            return Ulid { hi: 0, lo: 0, valid: false }
        }
        let rhi = (d10 << 11) | (d11 << 6) | (d12 << 1) | ((d13 >> 4) & 1)
        var rlo: i64 = d13 & 15
        i = 14
        while i < 26 {
            let d = crockford_decode_char(s[i])
            if d < 0 { return Ulid { hi: 0, lo: 0, valid: false } }
            rlo = (rlo << 5) | d
            i += 1
        }
        let hi = ((ts & 0xFFFFFFFFFFFF) << 16) | (rhi & 0xFFFF)
        Ulid { hi: hi, lo: rlo, valid: true }
    }

    /// Returns `true` if this ULID is valid.
    pub fn is_valid(self) -> bool {
        self.valid
    }

    /// Encodes this ULID as a canonical 26-character uppercase Crockford Base32 string.
    pub fn to_str(self) -> str {
        if !self.valid { return "" }
        let hi = self.hi
        let lo = self.lo
        var out = Bytes.with_capacity(26)
        // 10 timestamp characters (bits 127..80, 2 leading zero bits + 48-bit timestamp)
        out.push(CROCKFORD[bits.lshr(hi, 61) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 56) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 51) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 46) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 41) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 36) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 31) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 26) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 21) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 16) & 31])
        // 16 random characters (bits 79..0)
        out.push(CROCKFORD[bits.lshr(hi, 11) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 6) & 31])
        out.push(CROCKFORD[bits.lshr(hi, 1) & 31])
        out.push(CROCKFORD[((hi & 1) << 4) | (bits.lshr(lo, 60) & 15)])
        out.push(CROCKFORD[bits.lshr(lo, 55) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 50) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 45) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 40) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 35) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 30) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 25) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 20) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 15) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 10) & 31])
        out.push(CROCKFORD[bits.lshr(lo, 5) & 31])
        out.push(CROCKFORD[lo & 31])
        out.to_str()
    }

    /// Extracts the 48-bit Unix millisecond timestamp, or `-1` if invalid.
    pub fn timestamp_ms(self) -> i64 {
        if !self.valid { return -1 }
        bits.lshr(self.hi, 16)
    }

    /// Encodes this ULID as 16 big-endian bytes (empty if invalid).
    pub fn to_bytes(self) -> Bytes {
        if !self.valid { return Bytes.new() }
        var out = Bytes.with_capacity(16)
        out.push_u64_be(self.hi)
        out.push_u64_be(self.lo)
        out
    }

    /// Losslessly converts this 128-bit ULID into a `Uuid`.
    pub fn to_uuid(self) -> Uuid {
        Uuid { hi: self.hi, lo: self.lo, valid: self.valid }
    }

    /// Returns `true` if both ULIDs are valid and equal.
    pub fn eq(self, other: Ulid) -> bool {
        self.valid && other.valid && self.hi == other.hi && self.lo == other.lo
    }

    /// Unsigned 128-bit ordering comparison (`-1`, `0`, or `1`).
    pub fn cmp(self, other: Ulid) -> i64 {
        uuid_cmp_u128(self.hi, self.lo, other.hi, other.lo)
    }
}

// ===========================================================================
// Module-level Convenience Functions
// ===========================================================================

/// Generates a random RFC 9562 UUIDv4.
pub fn v4() -> Uuid { Uuid.v4() }

/// Generates a time-ordered monotonic RFC 9562 UUIDv7.
pub fn v7() -> Uuid { Uuid.v7() }

/// Returns the Nil UUID (`00000000-0000-0000-0000-000000000000`).
pub fn nil() -> Uuid { Uuid.nil() }

/// Returns the Max UUID (`ffffffff-ffff-ffff-ffff-ffffffffffff`).
pub fn max() -> Uuid { Uuid.max() }

/// Parses a UUID string (canonical, simple, `{braced}`, or `urn:uuid:`).
pub fn parse(s: str) -> Uuid { Uuid.parse(s) }

/// Generates a new monotonic Crockford Base32 ULID.
pub fn ulid() -> Ulid { Ulid.new() }

/// Parses a 26-character Crockford Base32 ULID string.
pub fn parse_ulid(s: str) -> Ulid { Ulid.parse(s) }
