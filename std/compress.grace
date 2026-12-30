//! Grace Pure-Grace Compression & Checksum Suite (`std.compress`).
//!
//! 100% pure Grace, zero external C dependencies (`zlib`/`lz4` not required):
//! - **IEEE CRC-32** (slicing-by-4 lookup tables) & **Adler-32** & **xxHash32**
//! - **RFC 1951 DEFLATE**:
//!   - Real LZ77 3-byte hash-chain matcher (32 KiB sliding window, lazy matching,
//!     min match 3, max match 258) with optimal Stored / Fixed / Dynamic Huffman
//!     block selection and Kraft-exact length-limited canonical Huffman trees.
//!   - Complete RFC 1951 decoder supporting Stored (`BTYPE=00`), Fixed Huffman
//!     (`BTYPE=01`), and Dynamic Huffman (`BTYPE=10`) with a 9-bit fast lookup table.
//! - **RFC 1950 Zlib** (`zlib_compress`, `zlib_decompress`) with Adler-32 verification.
//! - **RFC 1952 Gzip** (`gzip_compress`, `gzip_decompress`) with CRC-32 & ISIZE
//!   verification, full optional header support (`FEXTRA`, `FNAME`, `FCOMMENT`,
//!   `FHCRC`), and multi-member concatenation.
//! - **LZ4 Block & Standard Frame** (`lz4_compress_block`, `lz4_decompress_block`,
//!   `lz4_compress`, `lz4_decompress`) fully interoperable with official `lz4` v1.x
//!   (both independent and dependent blocks, xxHash32 header/block/content checksums).

use std.str
use std.bits

const M32: i64 = 4294967295 // 0xFFFFFFFF

/// Result of a checked decompression call (distinguishes valid empty output from errors).
pub struct DecompressResult {
    pub data: Bytes,
    pub ok: bool,
    pub error: str,
}

impl DecompressResult {
    /// Returns `true` if decompression and all checksums succeeded.
    pub fn is_valid(self) -> bool { self.ok }
}

fn decomp_err(msg: str) -> DecompressResult {
    DecompressResult { data: Bytes.new(), ok: false, error: msg }
}

// ===========================================================================
// 1. IEEE CRC-32 (Slicing-by-4), Adler-32, and xxHash32
// ===========================================================================

static mut g_crc32_ready: i64 = 0
static mut g_crc32_t0: Vec    = 0
static mut g_crc32_t1: Vec    = 0
static mut g_crc32_t2: Vec    = 0
static mut g_crc32_t3: Vec    = 0

fn crc32_ensure_init() {
    if g_crc32_ready != 0 { return }
    g_crc32_t0 = Vec.zeroed(256)
    g_crc32_t1 = Vec.zeroed(256)
    g_crc32_t2 = Vec.zeroed(256)
    g_crc32_t3 = Vec.zeroed(256)
    var i: i64 = 0
    while i < 256 {
        var c = i
        var b: i64 = 0
        while b < 8 {
            if (c & 1) != 0 {
                c = 3988292384 ^ (c >> 1) // 0xEDB88320
            } else {
                c = c >> 1
            }
            b += 1
        }
        g_crc32_t0[i] = c & M32
        i += 1
    }
    i = 0
    while i < 256 {
        let c0 = g_crc32_t0[i]
        let c1 = (c0 >> 8) ^ g_crc32_t0[c0 & 255]
        let c2 = (c1 >> 8) ^ g_crc32_t0[c1 & 255]
        let c3 = (c2 >> 8) ^ g_crc32_t0[c2 & 255]
        g_crc32_t1[i] = c1 & M32
        g_crc32_t2[i] = c2 & M32
        g_crc32_t3[i] = c3 & M32
        i += 1
    }
    g_crc32_ready = 1
}

/// Incrementally updates an IEEE CRC-32 checksum over `b[off..off+len]` using slicing-by-4.
pub fn crc32_update(init_crc: i64, b: Bytes, off: i64, len: i64) -> i64 {
    crc32_ensure_init()
    if len <= 0 || off < 0 || off >= b.len() { return init_crc & M32 }
    var end = off + len
    if end > b.len() { end = b.len() }
    var crc = (init_crc ^ M32) & M32
    var p = off
    while p + 4 <= end {
        let c = (crc ^ b.read_u32_le(p)) & M32
        crc = g_crc32_t3[c & 255] ^
            g_crc32_t2[(c >> 8) & 255] ^
            g_crc32_t1[(c >> 16) & 255] ^
            g_crc32_t0[(c >> 24) & 255]
        p += 4
    }
    while p < end {
        crc = g_crc32_t0[(crc ^ b[p]) & 255] ^ (crc >> 8)
        p += 1
    }
    (crc ^ M32) & M32
}

/// Computes the IEEE 802.3 CRC-32 checksum of `b` (returns unsigned 32-bit value in `i64`).
pub fn crc32_bytes(b: Bytes) -> i64 {
    crc32_update(0, b, 0, b.len())
}

/// Computes the IEEE 802.3 CRC-32 checksum of UTF-8 string `s`.
pub fn crc32_str(s: str) -> i64 {
    crc32_ensure_init()
    let n = str.len(s)
    var crc = M32
    var p: i64 = 0
    while p + 4 <= n {
        let w = s[p] | (s[p + 1] << 8) | (s[p + 2] << 16) | (s[p + 3] << 24)
        let c = (crc ^ w) & M32
        crc = g_crc32_t3[c & 255] ^
            g_crc32_t2[(c >> 8) & 255] ^
            g_crc32_t1[(c >> 16) & 255] ^
            g_crc32_t0[(c >> 24) & 255]
        p += 4
    }
    while p < n {
        crc = g_crc32_t0[(crc ^ s[p]) & 255] ^ (crc >> 8)
        p += 1
    }
    (crc ^ M32) & M32
}

/// Incrementally updates an RFC 1950 Adler-32 checksum over `b[off..off+len]`.
pub fn adler32_update(adler: i64, b: Bytes, off: i64, len: i64) -> i64 {
    if len <= 0 || off < 0 || off >= b.len() { return adler & M32 }
    var end = off + len
    if end > b.len() { end = b.len() }
    var s1 = adler & 65535
    var s2 = (adler >> 16) & 65535
    var p = off
    while p < end {
        var chunk = end - p
        if chunk > 5552 { chunk = 5552 }
        let cend = p + chunk
        while p + 4 <= cend {
            s1 += b[p];     s2 += s1
            s1 += b[p + 1]; s2 += s1
            s1 += b[p + 2]; s2 += s1
            s1 += b[p + 3]; s2 += s1
            p += 4
        }
        while p < cend {
            s1 += b[p]
            s2 += s1
            p += 1
        }
        s1 = s1 % 65521
        s2 = s2 % 65521
    }
    ((s2 << 16) | s1) & M32
}

/// Computes the RFC 1950 Adler-32 checksum of `b`.
pub fn adler32_bytes(b: Bytes) -> i64 {
    adler32_update(1, b, 0, b.len())
}

/// Computes the RFC 1950 Adler-32 checksum of UTF-8 string `s`.
pub fn adler32_str(s: str) -> i64 {
    let n = str.len(s)
    var s1: i64 = 1
    var s2: i64 = 0
    var p: i64 = 0
    while p < n {
        var chunk = n - p
        if chunk > 5552 { chunk = 5552 }
        let cend = p + chunk
        while p < cend {
            s1 += s[p]
            s2 += s1
            p += 1
        }
        s1 = s1 % 65521
        s2 = s2 % 65521
    }
    ((s2 << 16) | s1) & M32
}

// xxHash32 (used by official LZ4 Standard Frame format)
const XXH32_P1: i64 = 2654435761 // 0x9E3779B1
const XXH32_P2: i64 = 2246822519 // 0x85EBCA77
const XXH32_P3: i64 = 3266489917 // 0xC2B2AE3D
const XXH32_P4: i64 = 668265263  // 0x27D4EB2F
const XXH32_P5: i64 = 374761393  // 0x165667B1

@inline
fn xxh32_round(acc: i64, inp: i64) -> i64 {
    let a = (acc + bits.mul_wrap(inp, XXH32_P2)) & M32
    let r = bits.rotl32(a, 13) & M32
    bits.mul_wrap(r, XXH32_P1) & M32
}

/// Computes the 32-bit xxHash32 checksum of `b[off..off+len]` with `seed`.
pub fn xxh32_slice(b: Bytes, off: i64, len: i64, seed: i64) -> i64 {
    var p = off
    let end = off + len
    var h32: i64 = 0
    if len >= 16 {
        var v1 = (seed + XXH32_P1 + XXH32_P2) & M32
        var v2 = (seed + XXH32_P2) & M32
        var v3 = seed & M32
        var v4 = (seed - XXH32_P1) & M32
        while p + 16 <= end {
            v1 = xxh32_round(v1, b.read_u32_le(p))
            v2 = xxh32_round(v2, b.read_u32_le(p + 4))
            v3 = xxh32_round(v3, b.read_u32_le(p + 8))
            v4 = xxh32_round(v4, b.read_u32_le(p + 12))
            p += 16
        }
        h32 = ((bits.rotl32(v1, 1) & M32) +
            (bits.rotl32(v2, 7) & M32) +
            (bits.rotl32(v3, 12) & M32) +
            (bits.rotl32(v4, 18) & M32)) & M32
    } else {
        h32 = (seed + XXH32_P5) & M32
    }
    h32 = (h32 + len) & M32
    while p + 4 <= end {
        h32 = (h32 + bits.mul_wrap(b.read_u32_le(p), XXH32_P3)) & M32
        h32 = bits.mul_wrap(bits.rotl32(h32, 17) & M32, XXH32_P4) & M32
        p += 4
    }
    while p < end {
        h32 = (h32 + bits.mul_wrap(b[p], XXH32_P5)) & M32
        h32 = bits.mul_wrap(bits.rotl32(h32, 11) & M32, XXH32_P1) & M32
        p += 1
    }
    h32 = (h32 ^ (h32 >> 15)) & M32
    h32 = bits.mul_wrap(h32, XXH32_P2) & M32
    h32 = (h32 ^ (h32 >> 13)) & M32
    h32 = bits.mul_wrap(h32, XXH32_P3) & M32
    (h32 ^ (h32 >> 16)) & M32
}

/// Computes the 32-bit xxHash32 checksum of `b` with `seed = 0`.
pub fn xxh32_bytes(b: Bytes, seed: i64) -> i64 {
    xxh32_slice(b, 0, b.len(), seed)
}

// ===========================================================================
// 2. RFC 1951 DEFLATE Shared Tables & Fast Canonical Huffman Engine
// ===========================================================================

const HUFF_FAST_BITS: i64 = 9
const HUFF_FAST_SIZE: i64 = 512
const HUFF_FAST_MASK: i64 = 511

static mut g_def_ready: i64       = 0
static mut g_rev8: Vec            = 0
static mut g_len_base: Vec        = 0
static mut g_len_extra: Vec       = 0
static mut g_dist_base: Vec       = 0
static mut g_dist_extra: Vec      = 0
static mut g_cl_order: Vec        = 0
static mut g_len_to_sym: Vec      = 0
static mut g_dist_lo: Vec         = 0
static mut g_dist_hi: Vec         = 0
static mut g_fix_lit_code: Vec    = 0
static mut g_fix_lit_len: Vec     = 0
static mut g_fix_dist_code: Vec   = 0
static mut g_fix_dist_len: Vec    = 0
static mut g_fix_dec_lit_fast: Vec       = 0
static mut g_fix_dec_lit_cnt: Vec        = 0
static mut g_fix_dec_lit_fcode: Vec      = 0
static mut g_fix_dec_lit_fsym: Vec       = 0
static mut g_fix_dec_lit_syms: Vec       = 0
static mut g_fix_dec_dist_fast: Vec      = 0
static mut g_fix_dec_dist_cnt: Vec       = 0
static mut g_fix_dec_dist_fcode: Vec     = 0
static mut g_fix_dec_dist_fsym: Vec      = 0
static mut g_fix_dec_dist_syms: Vec      = 0

@inline
fn rev_bits(code: i64, nbits: i64) -> i64 {
    let r = (g_rev8[code & 255] << 8) | g_rev8[(code >> 8) & 255]
    r >> (16 - nbits)
}

fn huff_build_canonical_enc(lens: Vec, n: i64, mut codes: Vec) {
    var bl_count = Vec.zeroed(16)
    var i: i64 = 0
    while i < n {
        let L = lens[i]
        if L > 0 && L <= 15 { bl_count[L] = bl_count[L] + 1 }
        i += 1
    }
    var next_code = Vec.zeroed(16)
    var code: i64 = 0
    var bits_i: i64 = 1
    while bits_i <= 15 {
        code = (code + bl_count[bits_i - 1]) << 1
        next_code[bits_i] = code
        bits_i += 1
    }
    i = 0
    while i < n {
        let L = lens[i]
        if L > 0 {
            let c = next_code[L]
            next_code[L] = c + 1
            codes[i] = rev_bits(c, L)
        } else {
            codes[i] = 0
        }
        i += 1
    }
}

fn huff_build_dec_tables(
    lens: Vec, off: i64, n: i64, allow_empty: bool,
    mut fast: Vec, mut cnt: Vec, mut fcode: Vec, mut fsym: Vec, mut syms: Vec,
    mut out_max_bits: i64, mut out_num_syms: i64
) -> bool {
    var i: i64 = 0
    while i < 16 {
        cnt[i] = 0
        fcode[i] = 0
        fsym[i] = 0
        i += 1
    }
    i = 0
    while i < HUFF_FAST_SIZE {
        fast[i] = 0
        i += 1
    }

    var max_b: i64 = 0
    var total: i64 = 0
    i = 0
    while i < n {
        let L = lens[off + i]
        if L < 0 || L > 15 { return false }
        if L > 0 {
            cnt[L] = cnt[L] + 1
            if L > max_b { max_b = L }
            total += 1
        }
        i += 1
    }
    out_max_bits = max_b
    out_num_syms = total
    if total == 0 {
        return allow_empty
    }

    // Validate Kraft inequality
    var left: i64 = 1
    var L: i64 = 1
    while L <= 15 {
        left = (left << 1) - cnt[L]
        if left < 0 { return false } // oversubscribed
        L += 1
    }
    if left > 0 && !allow_empty && total != 1 {
        return false // incomplete non-trivial literal/code-length tree
    }

    var offs = Vec.zeroed(16)
    var code: i64 = 0
    var sidx: i64 = 0
    L = 1
    while L <= 15 {
        fcode[L] = code
        fsym[L] = sidx
        offs[L] = sidx
        code = (code + cnt[L]) << 1
        sidx += cnt[L]
        L += 1
    }

    i = 0
    while i < n {
        let bl = lens[off + i]
        if bl > 0 {
            let idx = offs[bl]
            offs[bl] = idx + 1
            syms[idx] = i
            if bl <= HUFF_FAST_BITS {
                let c = fcode[bl] + (idx - fsym[bl])
                let rev = rev_bits(c, bl)
                let entry = (i << 5) | bl
                let step = 1 << bl
                var slot = rev
                while slot < HUFF_FAST_SIZE {
                    fast[slot] = entry
                    slot += step
                }
            }
        }
        i += 1
    }
    true
}

fn deflate_ensure_tables() {
    if g_def_ready != 0 { return }

    // 8-bit reversal table
    g_rev8 = Vec.zeroed(256)
    var i: i64 = 0
    while i < 256 {
        var x = i
        var r: i64 = 0
        var k: i64 = 0
        while k < 8 {
            r = (r << 1) | (x & 1)
            x = x >> 1
            k += 1
        }
        g_rev8[i] = r
        i += 1
    }

    // RFC 1951 §3.2.5 length base & extra bits (29 entries for symbols 257..285)
    g_len_base = Vec.with_capacity(29)
    g_len_base.push(3);   g_len_base.push(4);   g_len_base.push(5);   g_len_base.push(6)
    g_len_base.push(7);   g_len_base.push(8);   g_len_base.push(9);   g_len_base.push(10)
    g_len_base.push(11);  g_len_base.push(13);  g_len_base.push(15);  g_len_base.push(17)
    g_len_base.push(19);  g_len_base.push(23);  g_len_base.push(27);  g_len_base.push(31)
    g_len_base.push(35);  g_len_base.push(43);  g_len_base.push(51);  g_len_base.push(59)
    g_len_base.push(67);  g_len_base.push(83);  g_len_base.push(99);  g_len_base.push(115)
    g_len_base.push(131); g_len_base.push(163); g_len_base.push(195); g_len_base.push(227)
    g_len_base.push(258)

    g_len_extra = Vec.with_capacity(29)
    g_len_extra.push(0); g_len_extra.push(0); g_len_extra.push(0); g_len_extra.push(0)
    g_len_extra.push(0); g_len_extra.push(0); g_len_extra.push(0); g_len_extra.push(0)
    g_len_extra.push(1); g_len_extra.push(1); g_len_extra.push(1); g_len_extra.push(1)
    g_len_extra.push(2); g_len_extra.push(2); g_len_extra.push(2); g_len_extra.push(2)
    g_len_extra.push(3); g_len_extra.push(3); g_len_extra.push(3); g_len_extra.push(3)
    g_len_extra.push(4); g_len_extra.push(4); g_len_extra.push(4); g_len_extra.push(4)
    g_len_extra.push(5); g_len_extra.push(5); g_len_extra.push(5); g_len_extra.push(5)
    g_len_extra.push(0)

    // RFC 1951 §3.2.5 distance base & extra bits (30 entries for symbols 0..29)
    g_dist_base = Vec.with_capacity(30)
    g_dist_base.push(1);     g_dist_base.push(2);     g_dist_base.push(3);     g_dist_base.push(4)
    g_dist_base.push(5);     g_dist_base.push(7);     g_dist_base.push(9);     g_dist_base.push(13)
    g_dist_base.push(17);    g_dist_base.push(25);    g_dist_base.push(33);    g_dist_base.push(49)
    g_dist_base.push(65);    g_dist_base.push(97);    g_dist_base.push(129);   g_dist_base.push(193)
    g_dist_base.push(257);   g_dist_base.push(385);   g_dist_base.push(513);   g_dist_base.push(769)
    g_dist_base.push(1025);  g_dist_base.push(1537);  g_dist_base.push(2049);  g_dist_base.push(3073)
    g_dist_base.push(4097);  g_dist_base.push(6145);  g_dist_base.push(8193);  g_dist_base.push(12289)
    g_dist_base.push(16385); g_dist_base.push(24577)

    g_dist_extra = Vec.with_capacity(30)
    g_dist_extra.push(0);  g_dist_extra.push(0);  g_dist_extra.push(0);  g_dist_extra.push(0)
    g_dist_extra.push(1);  g_dist_extra.push(1);  g_dist_extra.push(2);  g_dist_extra.push(2)
    g_dist_extra.push(3);  g_dist_extra.push(3);  g_dist_extra.push(4);  g_dist_extra.push(4)
    g_dist_extra.push(5);  g_dist_extra.push(5);  g_dist_extra.push(6);  g_dist_extra.push(6)
    g_dist_extra.push(7);  g_dist_extra.push(7);  g_dist_extra.push(8);  g_dist_extra.push(8)
    g_dist_extra.push(9);  g_dist_extra.push(9);  g_dist_extra.push(10); g_dist_extra.push(10)
    g_dist_extra.push(11); g_dist_extra.push(11); g_dist_extra.push(12); g_dist_extra.push(12)
    g_dist_extra.push(13); g_dist_extra.push(13)

    // RFC 1951 §3.2.7 code-length alphabet permutation order
    g_cl_order = Vec.with_capacity(19)
    g_cl_order.push(16); g_cl_order.push(17); g_cl_order.push(18); g_cl_order.push(0)
    g_cl_order.push(8);  g_cl_order.push(7);  g_cl_order.push(9);  g_cl_order.push(6)
    g_cl_order.push(10); g_cl_order.push(5);  g_cl_order.push(11); g_cl_order.push(4)
    g_cl_order.push(12); g_cl_order.push(3);  g_cl_order.push(13); g_cl_order.push(2)
    g_cl_order.push(14); g_cl_order.push(1);  g_cl_order.push(15)

    // O(1) match length (3..258) -> symbol index (0..28, add 257 for litlen symbol)
    g_len_to_sym = Vec.zeroed(259)
    var si: i64 = 0
    while si < 28 {
        let lo = g_len_base[si]
        let hi = g_len_base[si + 1]
        var L = lo
        while L < hi {
            g_len_to_sym[L] = si
            L += 1
        }
        si += 1
    }
    g_len_to_sym[258] = 28

    // O(1) distance (1..32768) -> distance symbol (0..29)
    g_dist_lo = Vec.zeroed(256)
    g_dist_hi = Vec.zeroed(256)
    si = 0
    while si < 30 {
        let lo = g_dist_base[si] - 1
        let hi = if si + 1 < 30 { g_dist_base[si + 1] - 1 } else { 32768 }
        if lo < 256 {
            var d = lo
            while d < hi && d < 256 {
                g_dist_lo[d] = si
                d += 1
            }
        } else {
            var d = lo >> 7
            let dhi = hi >> 7
            while d < dhi {
                g_dist_hi[d] = si
                d += 1
            }
        }
        si += 1
    }

    // Fixed Huffman tables (RFC 1951 §3.2.6)
    g_fix_lit_len = Vec.zeroed(288)
    g_fix_lit_code = Vec.zeroed(288)
    i = 0
    while i <= 143 { g_fix_lit_len[i] = 8; i += 1 }
    while i <= 255 { g_fix_lit_len[i] = 9; i += 1 }
    while i <= 279 { g_fix_lit_len[i] = 7; i += 1 }
    while i <= 287 { g_fix_lit_len[i] = 8; i += 1 }
    huff_build_canonical_enc(g_fix_lit_len, 288, mut g_fix_lit_code)

    g_fix_dist_len = Vec.zeroed(32)
    g_fix_dist_code = Vec.zeroed(32)
    i = 0
    while i < 32 { g_fix_dist_len[i] = 5; i += 1 }
    huff_build_canonical_enc(g_fix_dist_len, 32, mut g_fix_dist_code)

    // Pre-build fixed Huffman decode tables
    g_fix_dec_lit_fast = Vec.zeroed(HUFF_FAST_SIZE)
    g_fix_dec_lit_cnt = Vec.zeroed(16)
    g_fix_dec_lit_fcode = Vec.zeroed(16)
    g_fix_dec_lit_fsym = Vec.zeroed(16)
    g_fix_dec_lit_syms = Vec.zeroed(288)
    var mb_tmp: i64 = 0
    var ns_tmp: i64 = 0
    let _ = huff_build_dec_tables(
        g_fix_lit_len, 0, 288, false,
        mut g_fix_dec_lit_fast, mut g_fix_dec_lit_cnt,
        mut g_fix_dec_lit_fcode, mut g_fix_dec_lit_fsym, mut g_fix_dec_lit_syms,
        mut mb_tmp, mut ns_tmp
    )

    g_fix_dec_dist_fast = Vec.zeroed(HUFF_FAST_SIZE)
    g_fix_dec_dist_cnt = Vec.zeroed(16)
    g_fix_dec_dist_fcode = Vec.zeroed(16)
    g_fix_dec_dist_fsym = Vec.zeroed(16)
    g_fix_dec_dist_syms = Vec.zeroed(32)
    let _ = huff_build_dec_tables(
        g_fix_dist_len, 0, 32, true,
        mut g_fix_dec_dist_fast, mut g_fix_dec_dist_cnt,
        mut g_fix_dec_dist_fcode, mut g_fix_dec_dist_fsym, mut g_fix_dec_dist_syms,
        mut mb_tmp, mut ns_tmp
    )

    g_def_ready = 1
}

@inline
fn dist_to_sym(dist: i64) -> i64 {
    let d = dist - 1
    if d < 256 { return g_dist_lo[d] }
    g_dist_hi[d >> 7]
}

// ===========================================================================
// 3. RFC 1951 DEFLATE Decoder (Stored, Fixed Huffman, Dynamic Huffman)
// ===========================================================================

struct InflateReader {
    pos: i64,
    end: i64,
    bit_buf: i64,
    bit_cnt: i64,
}

@inline
fn br_refill(src: Bytes, mut r: InflateReader) {
    while r.bit_cnt <= 56 && r.pos < r.end {
        r.bit_buf = r.bit_buf | (src[r.pos] << r.bit_cnt)
        r.bit_cnt += 8
        r.pos += 1
    }
}

@inline
fn br_read_bits(src: Bytes, mut r: InflateReader, nbits: i64) -> i64 {
    if nbits == 0 { return 0 }
    if r.bit_cnt < nbits { br_refill(src, mut r) }
    if r.bit_cnt < nbits { return -1 }
    let val = r.bit_buf & ((1 << nbits) - 1)
    r.bit_buf = bits.lshr(r.bit_buf, nbits)
    r.bit_cnt -= nbits
    val
}

@inline
fn br_align_byte(mut r: InflateReader) {
    let skip = r.bit_cnt & 7
    if skip > 0 {
        r.bit_buf = bits.lshr(r.bit_buf, skip)
        r.bit_cnt -= skip
    }
    let whole = r.bit_cnt >> 3
    r.pos -= whole
    r.bit_buf = 0
    r.bit_cnt = 0
}

@inline
fn huff_decode_sym(
    src: Bytes, mut r: InflateReader,
    fast: Vec, cnt: Vec, fcode: Vec, fsym: Vec, syms: Vec, max_b: i64
) -> i64 {
    if r.bit_cnt < 15 { br_refill(src, mut r) }
    let entry = fast[r.bit_buf & HUFF_FAST_MASK]
    if entry != 0 {
        let bl = entry & 31
        if bl > r.bit_cnt { return -1 }
        r.bit_buf = bits.lshr(r.bit_buf, bl)
        r.bit_cnt -= bl
        return entry >> 5
    }
    var code: i64 = 0
    var L: i64 = 1
    while L <= max_b {
        if r.bit_cnt < 1 {
            br_refill(src, mut r)
            if r.bit_cnt < 1 { return -1 }
        }
        code = (code << 1) | (r.bit_buf & 1)
        r.bit_buf = bits.lshr(r.bit_buf, 1)
        r.bit_cnt -= 1
        let diff = code - fcode[L]
        if diff >= 0 && diff < cnt[L] {
            return syms[fsym[L] + diff]
        }
        L += 1
    }
    -1
}

fn deflate_inflate_core(
    src: Bytes, start_pos: i64, max_end: i64,
    mut out: Bytes, mut out_end_pos: i64, mut err: str
) -> bool {
    deflate_ensure_tables()
    if start_pos < 0 || start_pos > max_end || max_end > src.len() {
        err = "invalid deflate slice bounds"
        return false
    }
    var r = InflateReader { pos: start_pos, end: max_end, bit_buf: 0, bit_cnt: 0 }

    // Reusable buffers for dynamic Huffman blocks (zero re-allocation across blocks)
    var cl_lens = Vec.zeroed(19)
    var cl_fast = Vec.zeroed(HUFF_FAST_SIZE)
    var cl_cnt = Vec.zeroed(16)
    var cl_fcode = Vec.zeroed(16)
    var cl_fsym = Vec.zeroed(16)
    var cl_syms = Vec.zeroed(19)

    var all_lens = Vec.zeroed(320)
    var dyn_lit_fast = Vec.zeroed(HUFF_FAST_SIZE)
    var dyn_lit_cnt = Vec.zeroed(16)
    var dyn_lit_fcode = Vec.zeroed(16)
    var dyn_lit_fsym = Vec.zeroed(16)
    var dyn_lit_syms = Vec.zeroed(288)

    var dyn_dist_fast = Vec.zeroed(HUFF_FAST_SIZE)
    var dyn_dist_cnt = Vec.zeroed(16)
    var dyn_dist_fcode = Vec.zeroed(16)
    var dyn_dist_fsym = Vec.zeroed(16)
    var dyn_dist_syms = Vec.zeroed(32)

    var bfinal: i64 = 0
    while bfinal == 0 {
        let hdr = br_read_bits(src, mut r, 3)
        if hdr < 0 {
            err = "truncated deflate block header"
            return false
        }
        bfinal = hdr & 1
        let btype = (hdr >> 1) & 3

        if btype == 0 {
            // Stored (uncompressed) block
            br_align_byte(mut r)
            if r.pos + 4 > r.end {
                err = "truncated stored block header"
                return false
            }
            let len = src.read_u16_le(r.pos)
            let nlen = src.read_u16_le(r.pos + 2)
            r.pos += 4
            if ((len ^ nlen) & 65535) != 65535 {
                err = "stored block LEN/NLEN mismatch"
                return false
            }
            if r.pos + len > r.end {
                err = "truncated stored block payload"
                return false
            }
            if len > 0 {
                out.push_bytes_slice(src, r.pos, len)
                r.pos += len
            }
        } else if btype == 1 || btype == 2 {
            var lit_fast = g_fix_dec_lit_fast
            var lit_cnt = g_fix_dec_lit_cnt
            var lit_fcode = g_fix_dec_lit_fcode
            var lit_fsym = g_fix_dec_lit_fsym
            var lit_syms = g_fix_dec_lit_syms
            var lit_max_b: i64 = 9

            var dist_fast = g_fix_dec_dist_fast
            var dist_cnt = g_fix_dec_dist_cnt
            var dist_fcode = g_fix_dec_dist_fcode
            var dist_fsym = g_fix_dec_dist_fsym
            var dist_syms = g_fix_dec_dist_syms
            var dist_max_b: i64 = 5
            var dist_num_syms: i64 = 32

            if btype == 2 {
                // Dynamic Huffman block (RFC 1951 §3.2.7)
                let hlit_raw = br_read_bits(src, mut r, 5)
                let hdist_raw = br_read_bits(src, mut r, 5)
                let hclen_raw = br_read_bits(src, mut r, 4)
                if hlit_raw < 0 || hdist_raw < 0 || hclen_raw < 0 {
                    err = "truncated dynamic header"
                    return false
                }
                let hlit = hlit_raw + 257
                let hdist = hdist_raw + 1
                let hclen = hclen_raw + 4
                if hlit > 286 || hdist > 30 {
                    // RFC 1951 allows up to 32 in HDIST header field (30/31 unused)
                    if hlit > 286 || hdist > 32 {
                        err = "invalid HLIT/HDIST count"
                        return false
                    }
                }

                var i: i64 = 0
                while i < 19 { cl_lens[i] = 0; i += 1 }
                i = 0
                while i < hclen {
                    let v = br_read_bits(src, mut r, 3)
                    if v < 0 { err = "truncated code-length table"; return false }
                    cl_lens[g_cl_order[i]] = v
                    i += 1
                }

                var cl_max_b: i64 = 0
                var cl_ns: i64 = 0
                if !huff_build_dec_tables(
                    cl_lens, 0, 19, false,
                    mut cl_fast, mut cl_cnt, mut cl_fcode, mut cl_fsym, mut cl_syms,
                    mut cl_max_b, mut cl_ns
                ) {
                    err = "invalid code-length Huffman tree"
                    return false
                }

                let total_codes = hlit + hdist
                var idx: i64 = 0
                while idx < total_codes {
                    let sym = huff_decode_sym(src, mut r, cl_fast, cl_cnt, cl_fcode, cl_fsym, cl_syms, cl_max_b)
                    if sym < 0 { err = "invalid code-length symbol"; return false }
                    if sym < 16 {
                        all_lens[idx] = sym
                        idx += 1
                    } else if sym == 16 {
                        if idx == 0 { err = "repeat-prev at index 0"; return false }
                        let rep_ex = br_read_bits(src, mut r, 2)
                        if rep_ex < 0 { err = "truncated repeat-16"; return false }
                        let rep = rep_ex + 3
                        if idx + rep > total_codes { err = "code-length repeat overflow"; return false }
                        let prev_v = all_lens[idx - 1]
                        var k: i64 = 0
                        while k < rep { all_lens[idx] = prev_v; idx += 1; k += 1 }
                    } else if sym == 17 {
                        let rep_ex = br_read_bits(src, mut r, 3)
                        if rep_ex < 0 { err = "truncated repeat-17"; return false }
                        let rep = rep_ex + 3
                        if idx + rep > total_codes { err = "code-length zero overflow"; return false }
                        var k: i64 = 0
                        while k < rep { all_lens[idx] = 0; idx += 1; k += 1 }
                    } else if sym == 18 {
                        let rep_ex = br_read_bits(src, mut r, 7)
                        if rep_ex < 0 { err = "truncated repeat-18"; return false }
                        let rep = rep_ex + 11
                        if idx + rep > total_codes { err = "code-length zero overflow"; return false }
                        var k: i64 = 0
                        while k < rep { all_lens[idx] = 0; idx += 1; k += 1 }
                    } else {
                        err = "unknown code-length symbol"
                        return false
                    }
                }

                if all_lens[256] == 0 {
                    err = "missing EOB symbol 256 in dynamic tree"
                    return false
                }

                var lit_ns: i64 = 0
                if !huff_build_dec_tables(
                    all_lens, 0, hlit, false,
                    mut dyn_lit_fast, mut dyn_lit_cnt, mut dyn_lit_fcode, mut dyn_lit_fsym, mut dyn_lit_syms,
                    mut lit_max_b, mut lit_ns
                ) {
                    err = "invalid dynamic literal/length Huffman tree"
                    return false
                }
                if !huff_build_dec_tables(
                    all_lens, hlit, hdist, true,
                    mut dyn_dist_fast, mut dyn_dist_cnt, mut dyn_dist_fcode, mut dyn_dist_fsym, mut dyn_dist_syms,
                    mut dist_max_b, mut dist_num_syms
                ) {
                    err = "invalid dynamic distance Huffman tree"
                    return false
                }

                lit_fast = dyn_lit_fast
                lit_cnt = dyn_lit_cnt
                lit_fcode = dyn_lit_fcode
                lit_fsym = dyn_lit_fsym
                lit_syms = dyn_lit_syms

                dist_fast = dyn_dist_fast
                dist_cnt = dyn_dist_cnt
                dist_fcode = dyn_dist_fcode
                dist_fsym = dyn_dist_fsym
                dist_syms = dyn_dist_syms
            }

            // Decode Huffman symbols until EOB (256)
            while true {
                let sym = huff_decode_sym(src, mut r, lit_fast, lit_cnt, lit_fcode, lit_fsym, lit_syms, lit_max_b)
                if sym < 0 {
                    err = "invalid literal/length Huffman code"
                    return false
                }
                if sym < 256 {
                    out.push(sym)
                } else if sym == 256 {
                    break
                } else {
                    let lidx = sym - 257
                    if lidx < 0 || lidx >= 29 {
                        err = "invalid length symbol"
                        return false
                    }
                    let lex = g_len_extra[lidx]
                    var mlen = g_len_base[lidx]
                    if lex > 0 {
                        let ev = br_read_bits(src, mut r, lex)
                        if ev < 0 { err = "truncated length extra bits"; return false }
                        mlen += ev
                    }

                    if dist_num_syms == 0 {
                        err = "match encountered with empty distance tree"
                        return false
                    }
                    let dsym = huff_decode_sym(src, mut r, dist_fast, dist_cnt, dist_fcode, dist_fsym, dist_syms, dist_max_b)
                    if dsym < 0 || dsym >= 30 {
                        err = "invalid distance Huffman symbol"
                        return false
                    }
                    let dex = g_dist_extra[dsym]
                    var dist = g_dist_base[dsym]
                    if dex > 0 {
                        let dv = br_read_bits(src, mut r, dex)
                        if dv < 0 { err = "truncated distance extra bits"; return false }
                        dist += dv
                    }
                    let cur_len = out.len()
                    if dist <= 0 || dist > cur_len {
                        err = "match distance exceeds output window"
                        return false
                    }
                    let src_off = cur_len - dist
                    if dist == 1 {
                        let b = out[src_off]
                        var k: i64 = 0
                        while k < mlen { out.push(b); k += 1 }
                    } else {
                        var k: i64 = 0
                        while k < mlen {
                            out.push(out[src_off + k])
                            k += 1
                        }
                    }
                }
            }
        } else {
            err = "reserved deflate block type 3"
            return false
        }
    }

    br_align_byte(mut r)
    out_end_pos = r.pos
    true
}

// ===========================================================================
// 4. RFC 1951 DEFLATE Encoder (LZ77 Hash-Chain + Lazy Match + Dynamic/Fixed/Stored)
// ===========================================================================

struct BitWriter {
    bit_buf: i64,
    bit_cnt: i64,
}

@inline
fn bw_put_bits(mut out: Bytes, mut bw: BitWriter, val: i64, nbits: i64) {
    bw.bit_buf = bw.bit_buf | ((val & ((1 << nbits) - 1)) << bw.bit_cnt)
    bw.bit_cnt += nbits
    while bw.bit_cnt >= 8 {
        out.push(bw.bit_buf & 255)
        bw.bit_buf = bits.lshr(bw.bit_buf, 8)
        bw.bit_cnt -= 8
    }
}

@inline
fn bw_flush_byte(mut out: Bytes, mut bw: BitWriter) {
    if bw.bit_cnt > 0 {
        out.push(bw.bit_buf & 255)
        bw.bit_buf = 0
        bw.bit_cnt = 0
    }
}

// Kraft-exact length-limited canonical Huffman code length builder (max_bits <= 15)
fn build_huff_lengths(freqs: Vec, n: i64, max_bits: i64, mut out_lens: Vec) {
    var i: i64 = 0
    while i < n { out_lens[i] = 0; i += 1 }

    // Collect active symbols (freq > 0)
    var active_sym = Vec.with_capacity(n)
    var active_freq = Vec.with_capacity(n)
    i = 0
    while i < n {
        if freqs[i] > 0 {
            active_sym.push(i)
            active_freq.push(freqs[i])
        }
        i += 1
    }

    let m = active_sym.len()
    if m == 0 { return }
    if m == 1 {
        out_lens[active_sym[0]] = 1
        return
    }

    // Build standard binary Huffman tree using an array min-heap (m <= 286)
    let total_nodes = 2 * m - 1
    var n_wt = Vec.zeroed(total_nodes)
    var n_left = Vec.zeroed(total_nodes)
    var n_right = Vec.zeroed(total_nodes)
    var n_depth = Vec.zeroed(total_nodes)

    // Min-heap of node indices (1-based heap indexing in heap[1..hsize])
    var heap = Vec.zeroed(m + 2)
    var hsize: i64 = 0

    i = 0
    while i < m {
        n_wt[i] = active_freq[i]
        n_left[i] = -1
        n_right[i] = -1
        // Heap push
        hsize += 1
        var cur = hsize
        heap[cur] = i
        while cur > 1 {
            let par = cur >> 1
            if n_wt[heap[cur]] < n_wt[heap[par]] {
                let tmp = heap[cur]
                heap[cur] = heap[par]
                heap[par] = tmp
                cur = par
            } else {
                break
            }
        }
        i += 1
    }

    var next_node = m
    while hsize > 1 {
        // Pop min 1
        let a = heap[1]
        heap[1] = heap[hsize]
        hsize -= 1
        var cur: i64 = 1
        while true {
            let l = cur << 1
            if l > hsize { break }
            var sm = l
            if l + 1 <= hsize && n_wt[heap[l + 1]] < n_wt[heap[l]] { sm = l + 1 }
            if n_wt[heap[sm]] < n_wt[heap[cur]] {
                let tmp = heap[cur]; heap[cur] = heap[sm]; heap[sm] = tmp
                cur = sm
            } else { break }
        }

        // Pop min 2
        let b = heap[1]
        heap[1] = heap[hsize]
        hsize -= 1
        cur = 1
        while true {
            let l = cur << 1
            if l > hsize { break }
            var sm = l
            if l + 1 <= hsize && n_wt[heap[l + 1]] < n_wt[heap[l]] { sm = l + 1 }
            if n_wt[heap[sm]] < n_wt[heap[cur]] {
                let tmp = heap[cur]; heap[cur] = heap[sm]; heap[sm] = tmp
                cur = sm
            } else { break }
        }

        // Merge into parent node
        let par_id = next_node
        next_node += 1
        n_wt[par_id] = n_wt[a] + n_wt[b]
        n_left[par_id] = a
        n_right[par_id] = b

        // Push parent
        hsize += 1
        cur = hsize
        heap[cur] = par_id
        while cur > 1 {
            let p = cur >> 1
            if n_wt[heap[cur]] < n_wt[heap[p]] {
                let tmp = heap[cur]; heap[cur] = heap[p]; heap[p] = tmp
                cur = p
            } else { break }
        }
    }

    // Compute exact tree depths iteratively from root down to leaves
    let root = next_node - 1
    n_depth[root] = 0
    var nid = root
    while nid >= m {
        let d = n_depth[nid] + 1
        n_depth[n_left[nid]] = d
        n_depth[n_right[nid]] = d
        nid -= 1
    }

    // Count bit lengths clamped to max_bits
    var bl_count = Vec.zeroed(max_bits + 1)
    i = 0
    while i < m {
        var d = n_depth[i]
        if d > max_bits { d = max_bits }
        if d < 1 { d = 1 }
        bl_count[d] = bl_count[d] + 1
        i += 1
    }

    // Enforce exact Kraft equality: sum(bl_count[L] * 2^(max_bits - L)) == 2^max_bits
    let target = 1 << max_bits
    var kraft: i64 = 0
    var L: i64 = 1
    while L <= max_bits {
        kraft += bl_count[L] << (max_bits - L)
        L += 1
    }
    while kraft > target {
        var b = max_bits - 1
        while b >= 1 && bl_count[b] == 0 { b -= 1 }
        if b < 1 { break }
        bl_count[b] = bl_count[b] - 1
        bl_count[b + 1] = bl_count[b + 1] + 1
        kraft -= 1 << (max_bits - b - 1)
    }
    while kraft < target {
        let deficit = target - kraft
        var b: i64 = 2
        while b <= max_bits {
            let gain = 1 << (max_bits - b)
            if bl_count[b] > 0 && gain <= deficit {
                bl_count[b] = bl_count[b] - 1
                bl_count[b - 1] = bl_count[b - 1] + 1
                kraft += gain
                break
            }
            b += 1
        }
        if b > max_bits { break }
    }

    // Sort active symbols by frequency descending (insertion sort, m <= 286)
    i = 1
    while i < m {
        let kf = active_freq[i]
        let ks = active_sym[i]
        var j = i - 1
        while j >= 0 && active_freq[j] < kf {
            active_freq[j + 1] = active_freq[j]
            active_sym[j + 1] = active_sym[j]
            j -= 1
        }
        active_freq[j + 1] = kf
        active_sym[j + 1] = ks
        i += 1
    }

    // Assign shortest codes to highest-frequency symbols
    var pos: i64 = 0
    L = 1
    while L <= max_bits {
        var c = bl_count[L]
        while c > 0 && pos < m {
            out_lens[active_sym[pos]] = L
            pos += 1
            c -= 1
        }
        L += 1
    }
}

fn emit_stored_chunks(
    src: Bytes, start: i64, end: i64, is_final: bool,
    mut out: Bytes, mut bw: BitWriter
) {
    var p = start
    if p == end {
        let bf = if is_final { 1 } else { 0 }
        bw_put_bits(mut out, mut bw, bf, 3) // BFINAL + BTYPE=00
        bw_flush_byte(mut out, mut bw)
        out.push_u16_le(0)
        out.push_u16_le(65535)
        return
    }
    while p < end {
        var chunk = end - p
        if chunk > 65535 { chunk = 65535 }
        let last_chunk = is_final && (p + chunk >= end)
        let bf = if last_chunk { 1 } else { 0 }
        bw_put_bits(mut out, mut bw, bf, 3) // BFINAL + BTYPE=00
        bw_flush_byte(mut out, mut bw)
        out.push_u16_le(chunk)
        out.push_u16_le((chunk ^ 65535) & 65535)
        out.push_bytes_slice(src, p, chunk)
        p += chunk
    }
}

fn emit_tokens_with_codes(
    tok_ll: Vec, tok_dist: Vec, ntok: i64,
    lit_code: Vec, lit_len: Vec, dist_code: Vec, dist_len: Vec,
    mut out: Bytes, mut bw: BitWriter
) {
    var i: i64 = 0
    while i < ntok {
        let d = tok_dist[i]
        if d == 0 {
            let lit = tok_ll[i]
            bw_put_bits(mut out, mut bw, lit_code[lit], lit_len[lit])
        } else {
            let mlen = tok_ll[i]
            let lidx = g_len_to_sym[mlen]
            let lsym = 257 + lidx
            bw_put_bits(mut out, mut bw, lit_code[lsym], lit_len[lsym])
            let lex = g_len_extra[lidx]
            if lex > 0 {
                bw_put_bits(mut out, mut bw, mlen - g_len_base[lidx], lex)
            }
            let dsym = dist_to_sym(d)
            bw_put_bits(mut out, mut bw, dist_code[dsym], dist_len[dsym])
            let dex = g_dist_extra[dsym]
            if dex > 0 {
                bw_put_bits(mut out, mut bw, d - g_dist_base[dsym], dex)
            }
        }
        i += 1
    }
    // Emit EOB (symbol 256)
    bw_put_bits(mut out, mut bw, lit_code[256], lit_len[256])
}

fn flush_deflate_block(
    src: Bytes, blk_start: i64, blk_end: i64, is_final: bool,
    tok_ll: Vec, tok_dist: Vec,
    mut out: Bytes, mut bw: BitWriter
) {
    let ntok = tok_ll.len()
    let raw_len = blk_end - blk_start
    let bf = if is_final { 1 } else { 0 }

    // Count symbol frequencies & exact extra bit cost
    var lit_freq = Vec.zeroed(286)
    var dist_freq = Vec.zeroed(30)
    var extra_bits: i64 = 0
    var i: i64 = 0
    while i < ntok {
        let d = tok_dist[i]
        if d == 0 {
            let lit = tok_ll[i]
            lit_freq[lit] = lit_freq[lit] + 1
        } else {
            let mlen = tok_ll[i]
            let lidx = g_len_to_sym[mlen]
            let lsym = 257 + lidx
            lit_freq[lsym] = lit_freq[lsym] + 1
            extra_bits += g_len_extra[lidx]
            let dsym = dist_to_sym(d)
            dist_freq[dsym] = dist_freq[dsym] + 1
            extra_bits += g_dist_extra[dsym]
        }
        i += 1
    }
    lit_freq[256] = 1 // EOB

    // 1. Stored block bit cost
    let nchunks = if raw_len == 0 { 1 } else { (raw_len + 65534) / 65535 }
    let pad_bits = (8 - ((bw.bit_cnt + 3) & 7)) & 7
    let stored_bits = pad_bits + nchunks * (3 + 32) + raw_len * 8

    // 2. Fixed Huffman block bit cost
    var fixed_bits: i64 = 3 + extra_bits
    i = 0
    while i < 286 {
        let f = lit_freq[i]
        if f > 0 { fixed_bits += f * g_fix_lit_len[i] }
        i += 1
    }
    i = 0
    while i < 30 {
        let f = dist_freq[i]
        if f > 0 { fixed_bits += f * 5 }
        i += 1
    }

    // 3. Dynamic Huffman trees & exact bit cost
    var dyn_lit_len = Vec.zeroed(286)
    var dyn_dist_len = Vec.zeroed(30)
    build_huff_lengths(lit_freq, 286, 15, mut dyn_lit_len)
    build_huff_lengths(dist_freq, 30, 15, mut dyn_dist_len)

    var hlit: i64 = 286
    while hlit > 257 && dyn_lit_len[hlit - 1] == 0 { hlit -= 1 }
    var hdist: i64 = 30
    while hdist > 1 && dyn_dist_len[hdist - 1] == 0 { hdist -= 1 }

    // Combine lengths and RLE encode using symbols 0..18
    let comb_len = hlit + hdist
    var comb = Vec.zeroed(comb_len)
    i = 0
    while i < hlit { comb[i] = dyn_lit_len[i]; i += 1 }
    i = 0
    while i < hdist { comb[hlit + i] = dyn_dist_len[i]; i += 1 }

    var rle_sym = Vec.with_capacity(comb_len)
    var rle_ex = Vec.with_capacity(comb_len)
    var cl_freq = Vec.zeroed(19)
    i = 0
    while i < comb_len {
        let v = comb[i]
        var run: i64 = 1
        while i + run < comb_len && comb[i + run] == v { run += 1 }
        if v == 0 {
            var rem = run
            while rem >= 11 {
                let take_n = if rem > 138 { 138 } else { rem }
                rle_sym.push(18); rle_ex.push(take_n - 11)
                cl_freq[18] = cl_freq[18] + 1
                rem -= take_n
            }
            if rem >= 3 {
                rle_sym.push(17); rle_ex.push(rem - 3)
                cl_freq[17] = cl_freq[17] + 1
                rem = 0
            }
            while rem > 0 {
                rle_sym.push(0); rle_ex.push(0)
                cl_freq[0] = cl_freq[0] + 1
                rem -= 1
            }
        } else {
            rle_sym.push(v); rle_ex.push(0)
            cl_freq[v] = cl_freq[v] + 1
            var rem = run - 1
            while rem >= 3 {
                let take_n = if rem > 6 { 6 } else { rem }
                rle_sym.push(16); rle_ex.push(take_n - 3)
                cl_freq[16] = cl_freq[16] + 1
                rem -= take_n
            }
            while rem > 0 {
                rle_sym.push(v); rle_ex.push(0)
                cl_freq[v] = cl_freq[v] + 1
                rem -= 1
            }
        }
        i += run
    }

    var cl_len = Vec.zeroed(19)
    build_huff_lengths(cl_freq, 19, 7, mut cl_len)
    var hclen: i64 = 19
    while hclen > 4 && cl_len[g_cl_order[hclen - 1]] == 0 { hclen -= 1 }

    var dyn_bits: i64 = 3 + 5 + 5 + 4 + hclen * 3 + extra_bits
    i = 0
    while i < 19 {
        let f = cl_freq[i]
        if f > 0 {
            dyn_bits += f * cl_len[i]
            if i == 16 { dyn_bits += f * 2 }
            else if i == 17 { dyn_bits += f * 3 }
            else if i == 18 { dyn_bits += f * 7 }
        }
        i += 1
    }
    i = 0
    while i < 286 {
        let f = lit_freq[i]
        if f > 0 { dyn_bits += f * dyn_lit_len[i] }
        i += 1
    }
    i = 0
    while i < 30 {
        let f = dist_freq[i]
        if f > 0 { dyn_bits += f * dyn_dist_len[i] }
        i += 1
    }

    // Choose optimal block type: Stored vs Fixed vs Dynamic
    if stored_bits <= fixed_bits && stored_bits <= dyn_bits {
        emit_stored_chunks(src, blk_start, blk_end, is_final, mut out, mut bw)
        return
    }
    if fixed_bits <= dyn_bits {
        bw_put_bits(mut out, mut bw, bf | 2, 3) // BTYPE = 01 (Fixed)
        emit_tokens_with_codes(
            tok_ll, tok_dist, ntok,
            g_fix_lit_code, g_fix_lit_len, g_fix_dist_code, g_fix_dist_len,
            mut out, mut bw
        )
        return
    }

    // Emit Dynamic Huffman block (BTYPE = 10)
    var cl_code = Vec.zeroed(19)
    huff_build_canonical_enc(cl_len, 19, mut cl_code)
    var dyn_lit_code = Vec.zeroed(286)
    huff_build_canonical_enc(dyn_lit_len, 286, mut dyn_lit_code)
    var dyn_dist_code = Vec.zeroed(30)
    huff_build_canonical_enc(dyn_dist_len, 30, mut dyn_dist_code)

    bw_put_bits(mut out, mut bw, bf | 4, 3) // BTYPE = 10 (Dynamic)
    bw_put_bits(mut out, mut bw, hlit - 257, 5)
    bw_put_bits(mut out, mut bw, hdist - 1, 5)
    bw_put_bits(mut out, mut bw, hclen - 4, 4)
    i = 0
    while i < hclen {
        bw_put_bits(mut out, mut bw, cl_len[g_cl_order[i]], 3)
        i += 1
    }
    let nrle = rle_sym.len()
    i = 0
    while i < nrle {
        let s = rle_sym[i]
        bw_put_bits(mut out, mut bw, cl_code[s], cl_len[s])
        if s == 16 { bw_put_bits(mut out, mut bw, rle_ex[i], 2) }
        else if s == 17 { bw_put_bits(mut out, mut bw, rle_ex[i], 3) }
        else if s == 18 { bw_put_bits(mut out, mut bw, rle_ex[i], 7) }
        i += 1
    }
    emit_tokens_with_codes(
        tok_ll, tok_dist, ntok,
        dyn_lit_code, dyn_lit_len, dyn_dist_code, dyn_dist_len,
        mut out, mut bw
    )
}

@inline
fn lz77_hash3(b0: i64, b1: i64, b2: i64) -> i64 {
    let v = b0 | (b1 << 8) | (b2 << 16)
    bits.lshr(bits.mul_wrap(v, 506832829) & M32, 17) & 32767
}

fn lz77_find_match(
    src: Bytes, pos: i64, end: i64, head_pos: i64, prev: Vec,
    min_best: i64, max_chain: i64, mut out_dist: i64
) -> i64 {
    var max_len = end - pos
    if max_len > 258 { max_len = 258 }
    if max_len < 3 || max_len <= min_best { return 0 }

    var best_len = min_best
    var best_dist: i64 = 0
    let nice_len = if max_len < 128 { max_len } else { 128 }
    let s0 = src[pos]
    let s1 = src[pos + 1]
    var sb = src[pos + best_len]

    var cand = head_pos
    var chain: i64 = 0
    while cand >= 0 && chain < max_chain {
        let dist = pos - cand
        if dist <= 0 || dist > 32768 { break }
        if src[cand + best_len] == sb && src[cand] == s0 && src[cand + 1] == s1 {
            var k: i64 = 2
            while k + 8 <= max_len && src.read_u64_le(cand + k) == src.read_u64_le(pos + k) {
                k += 8
            }
            while k < max_len && src[cand + k] == src[pos + k] {
                k += 1
            }
            if k > best_len {
                best_len = k
                best_dist = dist
                if best_len >= nice_len { break }
                sb = src[pos + best_len]
            }
        }
        let nxt = prev[cand & 32767] - 1
        if nxt >= cand { break }
        cand = nxt
        chain += 1
    }
    if best_dist > 0 {
        out_dist = best_dist
        return best_len
    }
    0
}

/// Compresses `src` into a raw RFC 1951 DEFLATE stream into `out`.
fn deflate_compress_into(src: Bytes, mut out: Bytes) {
    deflate_ensure_tables()
    let n = src.len()
    var bw = BitWriter { bit_buf: 0, bit_cnt: 0 }

    if n == 0 {
        // Canonical empty final Fixed Huffman block (EOB only -> 0x03, 0x00)
        bw_put_bits(mut out, mut bw, 3, 3)
        bw_put_bits(mut out, mut bw, g_fix_lit_code[256], g_fix_lit_len[256])
        bw_flush_byte(mut out, mut bw)
        return
    }

    // 32 KiB 3-byte hash chain (stores pos + 1 so 0 means empty!)
    var head = Vec.zeroed(32768)
    var prev = Vec.zeroed(32768)
    var tok_ll = Vec.with_capacity(32768)
    var tok_dist = Vec.with_capacity(32768)

    var blk_start: i64 = 0
    var pos: i64 = 0
    while pos < n {
        var mlen: i64 = 0
        var mdist: i64 = 0
        if pos + 2 < n {
            let h = lz77_hash3(src[pos], src[pos + 1], src[pos + 2])
            let cur_head = head[h] - 1
            prev[pos & 32767] = head[h]
            head[h] = pos + 1
            if cur_head >= 0 {
                mlen = lz77_find_match(src, pos, n, cur_head, prev, 2, 64, mut mdist)
            }
        }

        // Lazy matching: check if pos + 1 yields a strictly longer match
        if mlen >= 3 && mlen < 32 && pos + 3 < n {
            let h2 = lz77_hash3(src[pos + 1], src[pos + 2], src[pos + 3])
            let cur_head2 = head[h2] - 1
            var mdist2: i64 = 0
            let mlen2 = if cur_head2 >= 0 {
                lz77_find_match(src, pos + 1, n, cur_head2, prev, mlen, 32, mut mdist2)
            } else { 0 }

            if mlen2 > mlen {
                // Emit literal at pos and take the better match at pos + 1
                tok_ll.push(src[pos])
                tok_dist.push(0)
                pos += 1
                prev[pos & 32767] = head[h2]
                head[h2] = pos + 1
                mlen = mlen2
                mdist = mdist2
            }
        }

        if mlen >= 3 {
            tok_ll.push(mlen)
            tok_dist.push(mdist)
            // Insert interior positions into hash chain for future matches
            var step: i64 = 1
            let ins_limit = if mlen <= 64 { mlen } else { 16 }
            while step < ins_limit && pos + step + 2 < n {
                let ip = pos + step
                let hi = lz77_hash3(src[ip], src[ip + 1], src[ip + 2])
                prev[ip & 32767] = head[hi]
                head[hi] = ip + 1
                step += 1
            }
            pos += mlen
        } else {
            tok_ll.push(src[pos])
            tok_dist.push(0)
            pos += 1
        }

        if tok_ll.len() >= 32768 {
            let is_last = pos >= n
            flush_deflate_block(src, blk_start, pos, is_last, tok_ll, tok_dist, mut out, mut bw)
            tok_ll.clear()
            tok_dist.clear()
            blk_start = pos
        }
    }

    if tok_ll.len() > 0 {
        flush_deflate_block(src, blk_start, n, true, tok_ll, tok_dist, mut out, mut bw)
    }
    bw_flush_byte(mut out, mut bw)
}

/// Compresses `src` into a raw RFC 1951 DEFLATE byte stream.
pub fn deflate_compress(src: Bytes) -> Bytes {
    var out = Bytes.with_capacity(src.len() / 2 + 32)
    deflate_compress_into(src, mut out)
    out
}

/// Decompresses a raw RFC 1951 DEFLATE stream, returning detailed `DecompressResult`.
pub fn deflate_decompress_checked(src: Bytes) -> DecompressResult {
    var out = Bytes.with_capacity(src.len() * 2 + 64)
    var end_pos: i64 = 0
    var err: str = ""
    let ok = deflate_inflate_core(src, 0, src.len(), mut out, mut end_pos, mut err)
    if !ok { return decomp_err(err) }
    DecompressResult { data: out, ok: true, error: "" }
}

/// Decompresses a raw RFC 1951 DEFLATE stream (returns empty `Bytes` on corrupt input).
pub fn deflate_decompress(src: Bytes) -> Bytes {
    let res = deflate_decompress_checked(src)
    if !res.ok { return Bytes.new() }
    res.data
}

// ===========================================================================
// 5. RFC 1950 Zlib Container (Header + DEFLATE + Adler-32 Trailer)
// ===========================================================================

/// Compresses `src` into an RFC 1950 Zlib stream (with Adler-32 checksum).
pub fn zlib_compress(src: Bytes) -> Bytes {
    var out = Bytes.with_capacity(src.len() / 2 + 38)
    // CMF=0x78 (Deflate, 32 KiB window), FLG=0x9C (default level, FCHECK valid: 0x789C % 31 == 0)
    out.push(120)
    out.push(156)
    deflate_compress_into(src, mut out)
    out.push_u32_be(adler32_bytes(src))
    out
}

/// Decompresses and verifies an RFC 1950 Zlib stream, returning `DecompressResult`.
pub fn zlib_decompress_checked(src: Bytes) -> DecompressResult {
    let n = src.len()
    if n < 6 { return decomp_err("zlib stream too short") }
    let cmf = src[0]
    let flg = src[1]
    if ((cmf << 8) | flg) % 31 != 0 {
        return decomp_err("invalid zlib FCHECK header")
    }
    if (cmf & 15) != 8 {
        return decomp_err("unsupported zlib compression method")
    }
    if (cmf >> 4) > 7 {
        return decomp_err("invalid zlib window size")
    }
    if (flg & 32) != 0 {
        return decomp_err("zlib preset dictionary (FDICT) not supported")
    }
    var out = Bytes.with_capacity(n * 2 + 64)
    var end_pos: i64 = 0
    var err: str = ""
    let ok = deflate_inflate_core(src, 2, n - 4, mut out, mut end_pos, mut err)
    if !ok { return decomp_err(err) }
    if end_pos + 4 > n {
        return decomp_err("truncated zlib Adler-32 trailer")
    }
    let expected = src.read_u32_be(end_pos)
    let actual = adler32_bytes(out)
    if expected != actual {
        return decomp_err("zlib Adler-32 checksum mismatch")
    }
    DecompressResult { data: out, ok: true, error: "" }
}

/// Decompresses an RFC 1950 Zlib stream with Adler-32 verification (empty `Bytes` on error).
pub fn zlib_decompress(src: Bytes) -> Bytes {
    let res = zlib_decompress_checked(src)
    if !res.ok { return Bytes.new() }
    res.data
}

// ===========================================================================
// 6. RFC 1952 Gzip Container (Header Flags + DEFLATE + CRC-32 + ISIZE)
// ===========================================================================

/// Compresses `src` into an RFC 1952 Gzip stream (with CRC-32 & ISIZE verification).
pub fn gzip_compress(src: Bytes) -> Bytes {
    var out = Bytes.with_capacity(src.len() / 2 + 48)
    // RFC 1952 10-byte header: ID1=0x1F, ID2=0x8B, CM=8, FLG=0, MTIME=0, XFL=0, OS=255
    out.push(31)
    out.push(139)
    out.push(8)
    out.push(0)
    out.push_u32_le(0)
    out.push(0)
    out.push(255)
    deflate_compress_into(src, mut out)
    out.push_u32_le(crc32_bytes(src))
    out.push_u32_le(src.len() & M32)
    out
}

/// Decompresses an RFC 1952 Gzip stream (supporting FEXTRA/FNAME/FCOMMENT/FHCRC
/// and concatenated multi-member streams), returning `DecompressResult`.
pub fn gzip_decompress_checked(src: Bytes) -> DecompressResult {
    let n = src.len()
    if n < 18 { return decomp_err("gzip stream too short") }
    var out = Bytes.with_capacity(n * 2 + 64)
    var pos: i64 = 0

    while pos < n {
        let member_start = pos
        if pos + 18 > n { return decomp_err("truncated gzip member") }
        if src[pos] != 31 || src[pos + 1] != 139 {
            return decomp_err("invalid gzip magic bytes")
        }
        if src[pos + 2] != 8 {
            return decomp_err("unsupported gzip compression method")
        }
        let flg = src[pos + 3]
        if (flg & 224) != 0 {
            return decomp_err("reserved gzip header flags set")
        }
        pos += 10

        // FEXTRA (bit 2)
        if (flg & 4) != 0 {
            if pos + 2 > n { return decomp_err("truncated gzip FEXTRA length") }
            let xlen = src.read_u16_le(pos)
            pos += 2
            if pos + xlen > n { return decomp_err("truncated gzip FEXTRA payload") }
            pos += xlen
        }
        // FNAME (bit 3): NUL-terminated original file name
        if (flg & 8) != 0 {
            while pos < n && src[pos] != 0 { pos += 1 }
            if pos >= n { return decomp_err("unterminated gzip FNAME") }
            pos += 1
        }
        // FCOMMENT (bit 4): NUL-terminated comment
        if (flg & 16) != 0 {
            while pos < n && src[pos] != 0 { pos += 1 }
            if pos >= n { return decomp_err("unterminated gzip FCOMMENT") }
            pos += 1
        }
        // FHCRC (bit 1): low 16 bits of CRC-32 of header up to this point
        if (flg & 2) != 0 {
            if pos + 2 > n { return decomp_err("truncated gzip FHCRC") }
            let expected_hcrc = src.read_u16_le(pos)
            let actual_hcrc = crc32_update(0, src, member_start, pos - member_start) & 65535
            if expected_hcrc != actual_hcrc {
                return decomp_err("gzip header CRC16 mismatch")
            }
            pos += 2
        }

        let out_member_start = out.len()
        var end_pos: i64 = 0
        var err: str = ""
        let ok = deflate_inflate_core(src, pos, n - 8, mut out, mut end_pos, mut err)
        if !ok { return decomp_err(err) }
        if end_pos + 8 > n {
            return decomp_err("truncated gzip trailer")
        }
        let expected_crc = src.read_u32_le(end_pos)
        let expected_isize = src.read_u32_le(end_pos + 4)
        let member_len = out.len() - out_member_start
        let actual_crc = crc32_update(0, out, out_member_start, member_len)
        if expected_crc != actual_crc {
            return decomp_err("gzip CRC-32 mismatch")
        }
        if expected_isize != (member_len & M32) {
            return decomp_err("gzip ISIZE mismatch")
        }
        pos = end_pos + 8
    }

    DecompressResult { data: out, ok: true, error: "" }
}

/// Decompresses an RFC 1952 Gzip stream with CRC-32 & ISIZE verification (empty `Bytes` on error).
pub fn gzip_decompress(src: Bytes) -> Bytes {
    let res = gzip_decompress_checked(src)
    if !res.ok { return Bytes.new() }
    res.data
}

// ===========================================================================
// 7. LZ4 Raw Block & Standard Frame Codec (Official LZ4 Format v1.6.1)
// ===========================================================================

const LZ4_HASH_LOG: i64    = 14
const LZ4_HASH_SIZE: i64   = 16384
const LZ4_HASH_MASK: i64   = 16383
const LZ4_FRAME_MAGIC: i64 = 407708164 // 0x184D2204
const LZ4_SKIP_LO: i64     = 407710288 // 0x184D2A50
const LZ4_SKIP_HI: i64     = 407710303 // 0x184D2A5F

@inline
fn lz4_hash4(u32_val: i64) -> i64 {
    bits.lshr(bits.mul_wrap(u32_val, 2654435761) & M32, 32 - LZ4_HASH_LOG) & LZ4_HASH_MASK
}

@inline
fn lz4_push_ext_len(mut out: Bytes, rem0: i64) {
    var rem = rem0
    while rem >= 255 {
        out.push(255)
        rem -= 255
    }
    out.push(rem)
}

fn lz4_compress_block_slice(src: Bytes, start: i64, len: i64, mut out: Bytes) {
    if len <= 0 { return }
    let end = start + len

    // Too short for any LZ4 match (MFLIMIT = 12)
    if len < 13 {
        let tok = if len >= 15 { 240 } else { len << 4 }
        out.push(tok)
        if len >= 15 { lz4_push_ext_len(mut out, len - 15) }
        out.push_bytes_slice(src, start, len)
        return
    }

    // 4-byte hash table storing (pos - start + 1) so 0 means empty
    var ht = Vec.zeroed(LZ4_HASH_SIZE)
    let mflimit = end - 12
    let matchlimit = end - 5
    var anchor = start
    var ip = start + 1

    // Seed first position
    ht[lz4_hash4(src.read_u32_le(start))] = 1

    while ip < mflimit {
        var step: i64 = 1
        var search_nb: i64 = 64
        var ref_pos: i64 = -1

        while ip < mflimit {
            let v = src.read_u32_le(ip)
            let h = lz4_hash4(v)
            let slot = ht[h]
            ht[h] = (ip - start) + 1
            if slot > 0 {
                let cand = start + slot - 1
                let dist = ip - cand
                if dist > 0 && dist <= 65535 && src.read_u32_le(cand) == v {
                    ref_pos = cand
                    break
                }
            }
            ip += step
            search_nb += 1
            step = search_nb >> 6
        }
        if ref_pos < 0 { break }

        // Extend match backwards into pending literals
        while ip > anchor && ref_pos > start && src[ip - 1] == src[ref_pos - 1] {
            ip -= 1
            ref_pos -= 1
        }

        // Extend match forwards up to matchlimit (8-byte fast path + tail)
        var mlen: i64 = 4
        while ip + mlen + 8 <= matchlimit &&
            src.read_u64_le(ref_pos + mlen) == src.read_u64_le(ip + mlen)
        {
            mlen += 8
        }
        while ip + mlen < matchlimit && src[ref_pos + mlen] == src[ip + mlen] {
            mlen += 1
        }

        // Emit sequence: token, ext lit len, literals, 2-byte LE offset, ext match len
        let lit_len = ip - anchor
        let ml_code = mlen - 4
        let tok_hi = if lit_len >= 15 { 15 } else { lit_len }
        let tok_lo = if ml_code >= 15 { 15 } else { ml_code }
        out.push((tok_hi << 4) | tok_lo)
        if lit_len >= 15 { lz4_push_ext_len(mut out, lit_len - 15) }
        if lit_len > 0 { out.push_bytes_slice(src, anchor, lit_len) }
        out.push_u16_le(ip - ref_pos)
        if ml_code >= 15 { lz4_push_ext_len(mut out, ml_code - 15) }

        ip += mlen
        anchor = ip
        if ip < mflimit {
            ht[lz4_hash4(src.read_u32_le(ip - 2))] = (ip - 2 - start) + 1
        }
    }

    // Final literals sequence (always ends with literals, no offset/match)
    let last_lits = end - anchor
    let tok_hi = if last_lits >= 15 { 15 } else { last_lits }
    out.push(tok_hi << 4)
    if last_lits >= 15 { lz4_push_ext_len(mut out, last_lits - 15) }
    if last_lits > 0 { out.push_bytes_slice(src, anchor, last_lits) }
}

/// Compresses `src` into a raw LZ4 block.
pub fn lz4_compress_block(src: Bytes) -> Bytes {
    if src.len() == 0 { return Bytes.new() }
    var out = Bytes.with_capacity(src.len() + src.len() / 255 + 16)
    lz4_compress_block_slice(src, 0, src.len(), mut out)
    out
}

fn lz4_decompress_block_into(
    src: Bytes, start: i64, blk_len: i64, history_floor: i64,
    mut out: Bytes, mut err: str
) -> bool {
    let end = start + blk_len
    if start < 0 || blk_len < 0 || end > src.len() {
        err = "invalid LZ4 block bounds"
        return false
    }
    var ip = start
    while ip < end {
        let token = src[ip]
        ip += 1

        // Decode literal length
        var lit_len = (token >> 4) & 15
        if lit_len == 15 {
            while true {
                if ip >= end { err = "truncated LZ4 literal length"; return false }
                let b = src[ip]
                ip += 1
                lit_len += b
                if b != 255 { break }
            }
        }
        if ip + lit_len > end {
            err = "truncated LZ4 literal bytes"
            return false
        }
        if lit_len > 0 {
            out.push_bytes_slice(src, ip, lit_len)
            ip += lit_len
        }

        // End of block cleanly occurs right after the final literals
        if ip == end { break }

        // Read 16-bit little-endian match offset
        if ip + 2 > end {
            err = "truncated LZ4 match offset"
            return false
        }
        let offset = src.read_u16_le(ip)
        ip += 2
        let cur_out = out.len()
        if offset == 0 || cur_out - offset < history_floor {
            err = "invalid LZ4 match offset"
            return false
        }

        // Decode match length (+4 minimum)
        var mlen = (token & 15) + 4
        if (token & 15) == 15 {
            while true {
                if ip >= end { err = "truncated LZ4 match length"; return false }
                let b = src[ip]
                ip += 1
                mlen += b
                if b != 255 { break }
            }
        }

        // Copy match bytes (safe for overlapping offsets including offset == 1)
        let ref_off = cur_out - offset
        if offset == 1 {
            let b = out[ref_off]
            var k: i64 = 0
            while k < mlen { out.push(b); k += 1 }
        } else {
            var k: i64 = 0
            while k < mlen {
                out.push(out[ref_off + k])
                k += 1
            }
        }
    }
    true
}

/// Decompresses a raw LZ4 block, returning `DecompressResult`.
pub fn lz4_decompress_block_checked(src: Bytes) -> DecompressResult {
    if src.len() == 0 {
        return DecompressResult { data: Bytes.new(), ok: true, error: "" }
    }
    var out = Bytes.with_capacity(src.len() * 2 + 64)
    var err: str = ""
    let ok = lz4_decompress_block_into(src, 0, src.len(), 0, mut out, mut err)
    if !ok { return decomp_err(err) }
    DecompressResult { data: out, ok: true, error: "" }
}

/// Decompresses a raw LZ4 block (returns empty `Bytes` on corrupt input).
pub fn lz4_decompress_block(src: Bytes) -> Bytes {
    let res = lz4_decompress_block_checked(src)
    if !res.ok { return Bytes.new() }
    res.data
}

/// Compresses `src` into an official LZ4 Standard Frame (v1.6.1, 64 KiB independent
/// blocks + xxHash32 header & content checksums — interoperable with `lz4` CLI).
pub fn lz4_compress(src: Bytes) -> Bytes {
    let n = src.len()
    var out = Bytes.with_capacity(n + n / 255 + 32)

    // Frame header: Magic (4B) + FLG (0x64) + BD (0x40 = 64 KiB max block) + HC (1B)
    out.push_u32_le(LZ4_FRAME_MAGIC)
    out.push(100) // FLG: version=01, B.Indep=1, B.Checksum=0, C.Size=0, C.Checksum=1
    out.push(64)  // BD:  max block size = 64 KiB (code 4 << 4)
    let hc = (xxh32_slice(out, 4, 2, 0) >> 8) & 255
    out.push(hc)

    var blk_buf = Bytes.with_capacity(65536 + 512)
    var pos: i64 = 0
    while pos < n {
        var chunk = n - pos
        if chunk > 65536 { chunk = 65536 }
        blk_buf.clear()
        lz4_compress_block_slice(src, pos, chunk, mut blk_buf)
        if blk_buf.len() < chunk {
            out.push_u32_le(blk_buf.len())
            out.push_bytes(blk_buf)
        } else {
            // Store uncompressed block (bit 31 set) when compression does not shrink
            out.push_u32_le(chunk | 2147483648)
            out.push_bytes_slice(src, pos, chunk)
        }
        pos += chunk
    }

    // EndMark (0x00000000) + Content Checksum (xxHash32 with seed 0)
    out.push_u32_le(0)
    out.push_u32_le(xxh32_bytes(src, 0))
    out
}

/// Decompresses an official LZ4 Standard Frame (supporting independent & dependent blocks,
/// skippable frames, concatenated frames, content size, block & content checksums).
pub fn lz4_decompress_checked(src: Bytes) -> DecompressResult {
    let n = src.len()
    if n < 7 { return decomp_err("LZ4 frame too short") }
    var out = Bytes.with_capacity(n * 2 + 64)
    var pos: i64 = 0

    while pos < n {
        if pos + 4 > n { return decomp_err("truncated LZ4 magic") }
        let magic = src.read_u32_le(pos)
        pos += 4

        // Skippable frame (0x184D2A50..0x184D2A5F)
        if magic >= LZ4_SKIP_LO && magic <= LZ4_SKIP_HI {
            if pos + 4 > n { return decomp_err("truncated LZ4 skippable frame size") }
            let skip_sz = src.read_u32_le(pos)
            pos += 4
            if pos + skip_sz > n { return decomp_err("truncated LZ4 skippable frame body") }
            pos += skip_sz
            continue
        }

        if magic != LZ4_FRAME_MAGIC {
            return decomp_err("invalid LZ4 frame magic")
        }

        let desc_start = pos
        if pos + 3 > n { return decomp_err("truncated LZ4 frame descriptor") }
        let flg = src[pos]
        let bd = src[pos + 1]
        pos += 2

        if ((flg >> 6) & 3) != 1 {
            return decomp_err("unsupported LZ4 frame version")
        }
        if (flg & 2) != 0 {
            return decomp_err("reserved LZ4 FLG bit set")
        }
        let b_indep = (flg & 32) != 0
        let b_checksum = (flg & 16) != 0
        let has_csize = (flg & 8) != 0
        let c_checksum = (flg & 4) != 0
        let has_dict_id = (flg & 1) != 0

        let bd_code = (bd >> 4) & 7
        if bd_code < 4 || bd_code > 7 || (bd & 143) != 0 {
            return decomp_err("invalid LZ4 BD byte")
        }

        var expected_csize: i64 = -1
        if has_csize {
            if pos + 8 > n { return decomp_err("truncated LZ4 content size") }
            expected_csize = src.read_u64_le(pos)
            pos += 8
        }
        if has_dict_id {
            if pos + 4 > n { return decomp_err("truncated LZ4 dict ID") }
            pos += 4
        }

        if pos >= n { return decomp_err("truncated LZ4 header checksum") }
        let hc_byte = src[pos]
        let calc_hc = (xxh32_slice(src, desc_start, pos - desc_start, 0) >> 8) & 255
        if hc_byte != calc_hc {
            return decomp_err("LZ4 header checksum mismatch")
        }
        pos += 1

        let frame_out_start = out.len()
        while true {
            if pos + 4 > n { return decomp_err("truncated LZ4 block header") }
            let blk_hdr = src.read_u32_le(pos)
            pos += 4
            if blk_hdr == 0 { break } // EndMark

            let is_uncomp = (blk_hdr & 2147483648) != 0
            let blk_sz = blk_hdr & 2147483647
            if pos + blk_sz > n { return decomp_err("truncated LZ4 block payload") }

            if b_checksum {
                if pos + blk_sz + 4 > n { return decomp_err("truncated LZ4 block checksum") }
                let expected_bc = src.read_u32_le(pos + blk_sz)
                let actual_bc = xxh32_slice(src, pos, blk_sz, 0)
                if expected_bc != actual_bc {
                    return decomp_err("LZ4 block checksum mismatch")
                }
            }

            if is_uncomp {
                if blk_sz > 0 {
                    out.push_bytes_slice(src, pos, blk_sz)
                }
            } else {
                let floor = if b_indep { out.len() } else { frame_out_start }
                var err: str = ""
                if !lz4_decompress_block_into(src, pos, blk_sz, floor, mut out, mut err) {
                    return decomp_err(err)
                }
            }

            pos += blk_sz
            if b_checksum { pos += 4 }
        }

        let frame_out_len = out.len() - frame_out_start
        if has_csize && frame_out_len != expected_csize {
            return decomp_err("LZ4 content size mismatch")
        }
        if c_checksum {
            if pos + 4 > n { return decomp_err("truncated LZ4 content checksum") }
            let expected_cc = src.read_u32_le(pos)
            let actual_cc = xxh32_slice(out, frame_out_start, frame_out_len, 0)
            if expected_cc != actual_cc {
                return decomp_err("LZ4 content checksum mismatch")
            }
            pos += 4
        }
    }

    DecompressResult { data: out, ok: true, error: "" }
}

/// Decompresses an official LZ4 Standard Frame (returns empty `Bytes` on error).
pub fn lz4_decompress(src: Bytes) -> Bytes {
    let res = lz4_decompress_checked(src)
    if !res.ok { return Bytes.new() }
    res.data
}

// ===========================================================================
// 8. String Convenience Helpers
// ===========================================================================

/// Compresses UTF-8 string `s` using RFC 1951 DEFLATE.
pub fn deflate_compress_str(s: str) -> Bytes { deflate_compress(Bytes.from_str(s)) }

/// Compresses UTF-8 string `s` using RFC 1950 Zlib.
pub fn zlib_compress_str(s: str) -> Bytes { zlib_compress(Bytes.from_str(s)) }

/// Compresses UTF-8 string `s` using RFC 1952 Gzip.
pub fn gzip_compress_str(s: str) -> Bytes { gzip_compress(Bytes.from_str(s)) }

/// Compresses UTF-8 string `s` using LZ4 Standard Frame.
pub fn lz4_compress_str(s: str) -> Bytes { lz4_compress(Bytes.from_str(s)) }
