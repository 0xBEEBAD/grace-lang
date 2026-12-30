//! Grace Pure-Grace Compression & Checksum Suite (`std.compress`).
//!
//! 100% pure Grace, zero external C dependencies (`zlib`/`lz4` not required):
//! - **IEEE CRC-32** (hardware 8-lane PCLMULQDQ folding + raw-pointer slicing-by-8
//!   fallback) & **Adler-32** & **xxHash32**
//! - **RFC 1951 DEFLATE**:
//!   - Fast raw-pointer LZ77 4-byte hash matcher (32 KiB sliding window, 64-bit
//!     XOR+CTZ match length, packed tokens, branchless 64-bit bit-writer) with
//!     optimal Stored / Fixed / Dynamic Huffman block selection and Kraft-exact
//!     length-limited canonical Huffman trees.
//!   - Complete RFC 1951 decoder supporting Stored (`BTYPE=00`), Fixed Huffman
//!     (`BTYPE=01`), and Dynamic Huffman (`BTYPE=10`) with a 64-bit Variant-4
//!     bit reader, 10-bit pre-packed lookup tables, and 16-byte SIMD wild copy.
//! - **RFC 1950 Zlib** (`zlib_compress`, `zlib_decompress`) with Adler-32 verification.
//! - **RFC 1952 Gzip** (`gzip_compress`, `gzip_decompress`) with CRC-32 & ISIZE
//!   verification, full optional header support (`FEXTRA`, `FNAME`, `FCOMMENT`,
//!   `FHCRC`), and multi-member concatenation.
//! - **LZ4 Block & Standard Frame** (`lz4_compress_block`, `lz4_decompress_block`,
//!   `lz4_compress`, `lz4_decompress`) fully interoperable with official `lz4` v1.x
//!   (both independent and dependent blocks, xxHash32 header/block/content checksums).

use std.str
use std.bits
use std.rt_alloc.{grace_alloc, grace_calloc, grace_free}
use std.rt_core.{grace_bytes_reserve}
use std.rt_arch.{ARCH_X64}
use std.simd.{u8x16}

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
    DecompressResult { data: Bytes.new(), ok: false, error: str.concat(msg, "") }
}

// ===========================================================================
// 1. IEEE CRC-32 (PCLMULQDQ 8-lane + Slicing-by-8), Adler-32, and xxHash32
// ===========================================================================

static mut g_crc32_ready: i64 = 0
static mut g_crc32_tbl: i64   = 0 // flat 8x256 u32 slice-by-8 table (8192 bytes)
static mut g_crc32_k: i64     = 0 // 48-byte PCLMULQDQ folding constants (k8, k4, k1)
static mut g_crc32_hw: i64    = 0 // 0=unchecked, 1=sw, 2=pclmul

fn crc32_ensure_init() {
    if g_crc32_ready != 0 { return }
    let tbl = grace_alloc(8192)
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
        __mem.store_u32(tbl, i << 2, c & M32)
        i += 1
    }
    var t: i64 = 1
    while t < 8 {
        let prev_off = (t - 1) << 10
        let cur_off = t << 10
        i = 0
        while i < 256 {
            let prev = __mem.load_u32(tbl, prev_off + (i << 2))
            let next = (prev >> 8) ^ __mem.load_u32(tbl, (prev & 255) << 2)
            __mem.store_u32(tbl, cur_off + (i << 2), next & M32)
            i += 1
        }
        t += 1
    }
    g_crc32_tbl = tbl

    // Reflected IEEE 802.3 CRC-32 PCLMULQDQ fold constants (bitrev32(x^n mod P) << 1)
    let kp = grace_alloc(48)
    // k8: 1024-bit (128-byte) fold: lo = x^1056 mod P, hi = x^992 mod P
    __mem.store_i64(kp, 0,  0x1e88ef372)
    __mem.store_i64(kp, 8,  0x14a7fe880)
    // k4: 512-bit (64-byte) fold: lo = x^544 mod P, hi = x^480 mod P
    __mem.store_i64(kp, 16, 0x154442bd4)
    __mem.store_i64(kp, 24, 0x1c6e41596)
    // k1: 128-bit (16-byte) fold: lo = x^160 mod P, hi = x^96 mod P
    __mem.store_i64(kp, 32, 0x1751997d0)
    __mem.store_i64(kp, 40, 0x0ccaa009e)
    g_crc32_k = kp
    g_crc32_ready = 1
}

@hot
fn crc32_slice8_raw(raw_crc0: i64, ptr: i64, len: i64, tbl: i64) -> i64 {
    var crc = raw_crc0 & M32
    var p = ptr
    let end8 = ptr + (len & -8)
    let end = ptr + len
    while p < end8 {
        let w = __mem.load_i64(p, 0)
        let lo = (crc ^ w) & M32
        let hi = bits.lshr(w, 32)
        crc = __mem.load_u32(tbl + ((lo & 255) << 2), 7168) ^
              __mem.load_u32(tbl + (((lo >> 8) & 255) << 2), 6144) ^
              __mem.load_u32(tbl + (((lo >> 16) & 255) << 2), 5120) ^
              __mem.load_u32(tbl + ((lo >> 24) << 2), 4096) ^
              __mem.load_u32(tbl + ((hi & 255) << 2), 3072) ^
              __mem.load_u32(tbl + (((hi >> 8) & 255) << 2), 2048) ^
              __mem.load_u32(tbl + (((hi >> 16) & 255) << 2), 1024) ^
              __mem.load_u32(tbl + ((hi >> 24) << 2), 0)
        p += 8
    }
    while p < end {
        let b = __mem.load_u8(p, 0)
        crc = __mem.load_u32(tbl, ((crc ^ b) & 255) << 2) ^ (crc >> 8)
        p += 1
    }
    crc & M32
}

@hot
fn crc32_pclmul_raw(init_inv: i64, ptr: i64, len: i64, kp: i64, tbl: i64) -> i64 {
    let tmp = __mem.stack_alloc(16)
    __mem.store_i64(tmp, 0, init_inv & M32)
    __mem.store_i64(tmp, 8, 0)
    let iv = __mem.load_u8x16(tmp, 0)

    var p = ptr
    let end = ptr + len
    var acc = iv

    if len >= 128 {
        var x0 = __mem.load_u8x16(p, 0) ^ iv
        var x1 = __mem.load_u8x16(p, 16)
        var x2 = __mem.load_u8x16(p, 32)
        var x3 = __mem.load_u8x16(p, 48)
        var x4 = __mem.load_u8x16(p, 64)
        var x5 = __mem.load_u8x16(p, 80)
        var x6 = __mem.load_u8x16(p, 96)
        var x7 = __mem.load_u8x16(p, 112)
        p += 128

        let k8 = __mem.load_u8x16(kp, 0)
        let end128 = end - 128
        while p <= end128 {
            x0 = __cpu.pclmul(x0, k8, 0x00) ^ __cpu.pclmul(x0, k8, 0x11) ^ __mem.load_u8x16(p, 0)
            x1 = __cpu.pclmul(x1, k8, 0x00) ^ __cpu.pclmul(x1, k8, 0x11) ^ __mem.load_u8x16(p, 16)
            x2 = __cpu.pclmul(x2, k8, 0x00) ^ __cpu.pclmul(x2, k8, 0x11) ^ __mem.load_u8x16(p, 32)
            x3 = __cpu.pclmul(x3, k8, 0x00) ^ __cpu.pclmul(x3, k8, 0x11) ^ __mem.load_u8x16(p, 48)
            x4 = __cpu.pclmul(x4, k8, 0x00) ^ __cpu.pclmul(x4, k8, 0x11) ^ __mem.load_u8x16(p, 64)
            x5 = __cpu.pclmul(x5, k8, 0x00) ^ __cpu.pclmul(x5, k8, 0x11) ^ __mem.load_u8x16(p, 80)
            x6 = __cpu.pclmul(x6, k8, 0x00) ^ __cpu.pclmul(x6, k8, 0x11) ^ __mem.load_u8x16(p, 96)
            x7 = __cpu.pclmul(x7, k8, 0x00) ^ __cpu.pclmul(x7, k8, 0x11) ^ __mem.load_u8x16(p, 112)
            p += 128
        }

        // Fold 8 lanes -> 4 lanes (512-bit fold)
        let k4 = __mem.load_u8x16(kp, 16)
        x4 = __cpu.pclmul(x0, k4, 0x00) ^ __cpu.pclmul(x0, k4, 0x11) ^ x4
        x5 = __cpu.pclmul(x1, k4, 0x00) ^ __cpu.pclmul(x1, k4, 0x11) ^ x5
        x6 = __cpu.pclmul(x2, k4, 0x00) ^ __cpu.pclmul(x2, k4, 0x11) ^ x6
        x7 = __cpu.pclmul(x3, k4, 0x00) ^ __cpu.pclmul(x3, k4, 0x11) ^ x7

        // Fold 4 lanes -> 1 lane (128-bit fold)
        let k1 = __mem.load_u8x16(kp, 32)
        x5 = __cpu.pclmul(x4, k1, 0x00) ^ __cpu.pclmul(x4, k1, 0x11) ^ x5
        x6 = __cpu.pclmul(x5, k1, 0x00) ^ __cpu.pclmul(x5, k1, 0x11) ^ x6
        acc = __cpu.pclmul(x6, k1, 0x00) ^ __cpu.pclmul(x6, k1, 0x11) ^ x7
    } else {
        // 64 <= len < 128
        var x0 = __mem.load_u8x16(p, 0) ^ iv
        var x1 = __mem.load_u8x16(p, 16)
        var x2 = __mem.load_u8x16(p, 32)
        var x3 = __mem.load_u8x16(p, 48)
        p += 64
        let k1 = __mem.load_u8x16(kp, 32)
        x1 = __cpu.pclmul(x0, k1, 0x00) ^ __cpu.pclmul(x0, k1, 0x11) ^ x1
        x2 = __cpu.pclmul(x1, k1, 0x00) ^ __cpu.pclmul(x1, k1, 0x11) ^ x2
        acc = __cpu.pclmul(x2, k1, 0x00) ^ __cpu.pclmul(x2, k1, 0x11) ^ x3
    }

    let k1 = __mem.load_u8x16(kp, 32)
    let end16 = end - 16
    while p <= end16 {
        acc = __cpu.pclmul(acc, k1, 0x00) ^ __cpu.pclmul(acc, k1, 0x11) ^ __mem.load_u8x16(p, 0)
        p += 16
    }

    __mem.store_u8x16(tmp, 0, acc)
    var crc = crc32_slice8_raw(0, tmp, 16, tbl)
    if p < end {
        crc = crc32_slice8_raw(crc, p, end - p, tbl)
    }
    crc
}

fn crc32_raw(init_crc: i64, ptr: i64, len: i64) -> i64 {
    crc32_ensure_init()
    if ptr == 0 || len <= 0 { return init_crc & M32 }
    let init_inv = (init_crc ^ M32) & M32
    let tbl = g_crc32_tbl
    if ARCH_X64 != 0 && len >= 64 {
        var hw = g_crc32_hw
        if hw == 0 {
            let regs = __mem.stack_alloc(16)
            let max_leaf = __cpu.cpuid(0, 0, regs)
            hw = 1
            if max_leaf >= 1 {
                let _ = __cpu.cpuid(1, 0, regs)
                let ecx = __mem.load_u32(regs, 8)
                if ((ecx >> 1) & 1) != 0 { hw = 2 }
            }
            g_crc32_hw = hw
        }
        if hw == 2 {
            let crc = crc32_pclmul_raw(init_inv, ptr, len, g_crc32_k, tbl)
            return (crc ^ M32) & M32
        }
    }
    let crc = crc32_slice8_raw(init_inv, ptr, len, tbl)
    (crc ^ M32) & M32
}

/// Incrementally updates an IEEE CRC-32 checksum over `b[off..off+len]`.
pub fn crc32_update(init_crc: i64, b: Bytes, off: i64, len: i64) -> i64 {
    let blen = b.len()
    if len <= 0 || off < 0 || off >= blen { return init_crc & M32 }
    var end = off + len
    if end > blen { end = blen }
    let ptr = __mem.load_i64(__mem.ptr_of(b), 0)
    if ptr == 0 { return init_crc & M32 }
    crc32_raw(init_crc, ptr + off, end - off)
}

/// Computes the IEEE 802.3 CRC-32 checksum of `b` (returns unsigned 32-bit value in `i64`).
pub fn crc32_bytes(b: Bytes) -> i64 {
    let blen = b.len()
    if blen <= 0 { return 0 }
    let ptr = __mem.load_i64(__mem.ptr_of(b), 0)
    if ptr == 0 { return 0 }
    crc32_raw(0, ptr, blen)
}

/// Computes the IEEE 802.3 CRC-32 checksum of UTF-8 string `s`.
pub fn crc32_str(s: str) -> i64 {
    let n = str.len(s)
    if n <= 0 { return 0 }
    crc32_raw(0, __mem.ptr_of(s), n)
}

@hot
fn adler32_raw(adler: i64, ptr: i64, len: i64) -> i64 {
    if ptr == 0 || len <= 0 { return adler & M32 }
    var s1 = adler & 65535
    var s2 = (adler >> 16) & 65535
    var p = ptr
    let end = ptr + len
    while p < end {
        var chunk = end - p
        if chunk > 5552 { chunk = 5552 }
        let cend = p + chunk
        let cend8 = p + (chunk & -8)
        while p < cend8 {
            s1 += __mem.load_u8(p, 0); s2 += s1
            s1 += __mem.load_u8(p, 1); s2 += s1
            s1 += __mem.load_u8(p, 2); s2 += s1
            s1 += __mem.load_u8(p, 3); s2 += s1
            s1 += __mem.load_u8(p, 4); s2 += s1
            s1 += __mem.load_u8(p, 5); s2 += s1
            s1 += __mem.load_u8(p, 6); s2 += s1
            s1 += __mem.load_u8(p, 7); s2 += s1
            p += 8
        }
        while p < cend {
            s1 += __mem.load_u8(p, 0)
            s2 += s1
            p += 1
        }
        s1 = s1 % 65521
        s2 = s2 % 65521
    }
    ((s2 << 16) | s1) & M32
}

/// Incrementally updates an RFC 1950 Adler-32 checksum over `b[off..off+len]`.
pub fn adler32_update(adler: i64, b: Bytes, off: i64, len: i64) -> i64 {
    let blen = b.len()
    if len <= 0 || off < 0 || off >= blen { return adler & M32 }
    var end = off + len
    if end > blen { end = blen }
    let ptr = __mem.load_i64(__mem.ptr_of(b), 0)
    if ptr == 0 { return adler & M32 }
    adler32_raw(adler, ptr + off, end - off)
}

/// Computes the RFC 1950 Adler-32 checksum of `b`.
pub fn adler32_bytes(b: Bytes) -> i64 {
    let blen = b.len()
    if blen <= 0 { return 1 }
    let ptr = __mem.load_i64(__mem.ptr_of(b), 0)
    if ptr == 0 { return 1 }
    adler32_raw(1, ptr, blen)
}

/// Computes the RFC 1950 Adler-32 checksum of UTF-8 string `s`.
pub fn adler32_str(s: str) -> i64 {
    let n = str.len(s)
    if n <= 0 { return 1 }
    adler32_raw(1, __mem.ptr_of(s), n)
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
// 2. RFC 1951 DEFLATE Shared Flat Tables & Fast Canonical Huffman Engine
// ===========================================================================

const HUFF_FAST_BITS: i64 = 10
const HUFF_FAST_SIZE: i64 = 1024
const HUFF_FAST_MASK: i64 = 1023
const CL_FAST_BITS: i64   = 7
const CL_FAST_SIZE: i64   = 128
const CL_FAST_MASK: i64   = 127

static mut g_def_ready: i64        = 0
static mut g_rev8: i64             = 0 // 256 bytes (u8)
static mut g_len_base: i64         = 0 // 29 * u32
static mut g_len_extra: i64        = 0 // 29 * u32
static mut g_dist_base: i64        = 0 // 30 * u32
static mut g_dist_extra: i64       = 0 // 30 * u32
static mut g_cl_order: i64         = 0 // 19 * u32
static mut g_len_info: i64         = 0 // 259 * u32: (extra_val<<16) | (lex<<10) | (257+lidx)
static mut g_dist_lo: i64          = 0 // 256 bytes (u8)
static mut g_dist_hi: i64          = 0 // 256 bytes (u8)
static mut g_dist_info: i64        = 0 // 30 * u32: (dex<<16) | dist_base
static mut g_fix_lit_len: i64      = 0 // 288 * u32
static mut g_fix_lit_packed: i64   = 0 // 288 * u32: (rev_code<<5) | bl
static mut g_fix_dist_packed: i64  = 0 // 32 * u32: (rev_code<<5) | 5
static mut g_fix_dec_lit_fast: i64 = 0 // 1024 * u32
static mut g_fix_dec_lit_meta: i64 = 0 // cnt[16]+fcode[16]+fsym[16]+syms[288] (1344 bytes)
static mut g_fix_dec_dist_fast: i64 = 0 // 1024 * u32
static mut g_fix_dec_dist_meta: i64 = 0 // cnt[16]+fcode[16]+fsym[16]+syms[32] (320 bytes)

@inline
fn rev_bits_raw(code: i64, nbits: i64) -> i64 {
    let rev8 = g_rev8
    let r = (__mem.load_u8(rev8, code & 255) << 8) | __mem.load_u8(rev8, (code >> 8) & 255)
    r >> (16 - nbits)
}

// kind: 0 = cl (no extra), 1 = lit/len (embed lex in bits 24..28 for 257..285), 2 = dist (embed dex in bits 24..28 for 0..29)
fn huff_build_canonical_packed_raw(lens_ptr: i64, n: i64, kind: i64, out_packed: i64) {
    let bl_count = __mem.stack_alloc(64)
    let next_code = __mem.stack_alloc(64)
    __mem.memset(bl_count, 0, 64)
    __mem.memset(next_code, 0, 64)

    var i: i64 = 0
    while i < n {
        let L = __mem.load_u32(lens_ptr, i << 2)
        if L > 0 && L <= 15 {
            __mem.store_u32(bl_count, L << 2, __mem.load_u32(bl_count, L << 2) + 1)
        }
        i += 1
    }
    var code: i64 = 0
    var bits_i: i64 = 1
    while bits_i <= 15 {
        code = (code + __mem.load_u32(bl_count, (bits_i - 1) << 2)) << 1
        __mem.store_u32(next_code, bits_i << 2, code)
        bits_i += 1
    }
    let len_extra = g_len_extra
    let dist_extra = g_dist_extra
    i = 0
    while i < n {
        let L = __mem.load_u32(lens_ptr, i << 2)
        if L > 0 {
            let c = __mem.load_u32(next_code, L << 2)
            __mem.store_u32(next_code, L << 2, c + 1)
            var pk = (rev_bits_raw(c, L) << 5) | L
            if kind == 1 && i >= 257 && i <= 285 {
                pk = pk | (__mem.load_u32(len_extra, (i - 257) << 2) << 24)
            } else if kind == 2 && i < 30 {
                pk = pk | (__mem.load_u32(dist_extra, i << 2) << 24)
            }
            __mem.store_u32(out_packed, i << 2, pk)
        } else {
            __mem.store_u32(out_packed, i << 2, 0)
        }
        i += 1
    }
}

// Builds flat raw canonical Huffman decode tables.
// kind: 0 = code-length (7-bit fast), 1 = lit/len (10-bit pre-packed fast), 2 = dist (10-bit pre-packed fast)
// meta_ptr layout (all u32): [0..64) cnt[16], [64..128) fcode[16], [128..192) fsym[16], [192..) syms[n]
// Returns (max_b << 16) | num_syms on success, or -1 on invalid tree.
fn huff_build_dec_raw(
    lens_ptr: i64, off: i64, n: i64, kind: i64,
    fast_ptr: i64, meta_ptr: i64
) -> i64 {
    let fast_bits = if kind == 0 { CL_FAST_BITS } else { HUFF_FAST_BITS }
    let fast_size = 1 << fast_bits
    __mem.memset(meta_ptr, 0, 192)
    __mem.memset(fast_ptr, 0, fast_size << 2)

    var max_b: i64 = 0
    var total: i64 = 0
    var i: i64 = 0
    while i < n {
        let L = __mem.load_i32(lens_ptr, (off + i) << 2)
        if L < 0 || L > 15 { return -1 }
        if L > 0 {
            __mem.store_u32(meta_ptr, L << 2, __mem.load_u32(meta_ptr, L << 2) + 1)
            if L > max_b { max_b = L }
            total += 1
        }
        i += 1
    }
    if total == 0 {
        if kind == 2 { return 0 }
        return -1
    }

    // Validate Kraft inequality
    var left: i64 = 1
    var L: i64 = 1
    while L <= 15 {
        left = (left << 1) - __mem.load_u32(meta_ptr, L << 2)
        if left < 0 { return -1 }
        L += 1
    }
    if left > 0 && kind != 2 && total != 1 {
        return -1
    }

    let offs = __mem.stack_alloc(64)
    var code: i64 = 0
    var sidx: i64 = 0
    L = 1
    while L <= 15 {
        __mem.store_u32(meta_ptr, 64 + (L << 2), code)
        __mem.store_u32(meta_ptr, 128 + (L << 2), sidx)
        __mem.store_u32(offs, L << 2, sidx)
        let cL = __mem.load_u32(meta_ptr, L << 2)
        code = (code + cL) << 1
        sidx += cL
        L += 1
    }

    let len_base = g_len_base
    let len_extra = g_len_extra
    let dist_base = g_dist_base
    let dist_extra = g_dist_extra

    i = 0
    while i < n {
        let bl = __mem.load_u32(lens_ptr, (off + i) << 2)
        if bl > 0 {
            let idx = __mem.load_u32(offs, bl << 2)
            __mem.store_u32(offs, bl << 2, idx + 1)
            __mem.store_u32(meta_ptr, 192 + (idx << 2), i)
            if bl <= fast_bits {
                var entry: i64 = 0
                if kind == 0 {
                    entry = (i << 4) | bl
                } else if kind == 1 {
                    if i < 256 {
                        entry = (i << 8) | bl
                    } else if i == 256 {
                        entry = 65536 | bl
                    } else if i <= 285 {
                        let lidx = i - 257
                        let base = __mem.load_u32(len_base, lidx << 2)
                        let lex = __mem.load_u32(len_extra, lidx << 2)
                        entry = 131072 | (lex << 20) | (base << 4) | bl
                    }
                } else {
                    if i < 30 {
                        let base = __mem.load_u32(dist_base, i << 2)
                        let dex = __mem.load_u32(dist_extra, i << 2)
                        entry = (dex << 20) | (base << 4) | bl
                    }
                }
                if entry != 0 {
                    let c = __mem.load_u32(meta_ptr, 64 + (bl << 2)) + (idx - __mem.load_u32(meta_ptr, 128 + (bl << 2)))
                    let rev = rev_bits_raw(c, bl)
                    let step = 1 << bl
                    var slot = rev
                    while slot < fast_size {
                        __mem.store_u32(fast_ptr, slot << 2, entry)
                        slot += step
                    }
                }
            }
        }
        i += 1
    }
    (max_b << 16) | total
}

fn deflate_ensure_tables() {
    if g_def_ready != 0 { return }

    // 8-bit bit reversal table
    let rev8 = grace_alloc(256)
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
        __mem.store_u8(rev8, i, r)
        i += 1
    }
    g_rev8 = rev8

    // RFC 1951 §3.2.5 length base & extra bits (29 entries for symbols 257..285)
    let lb = grace_alloc(128)
    let le = grace_alloc(128)
    __mem.store_u32(lb, 0, 3);    __mem.store_u32(lb, 4, 4);    __mem.store_u32(lb, 8, 5);    __mem.store_u32(lb, 12, 6)
    __mem.store_u32(lb, 16, 7);   __mem.store_u32(lb, 20, 8);   __mem.store_u32(lb, 24, 9);   __mem.store_u32(lb, 28, 10)
    __mem.store_u32(lb, 32, 11);  __mem.store_u32(lb, 36, 13);  __mem.store_u32(lb, 40, 15);  __mem.store_u32(lb, 44, 17)
    __mem.store_u32(lb, 48, 19);  __mem.store_u32(lb, 52, 23);  __mem.store_u32(lb, 56, 27);  __mem.store_u32(lb, 60, 31)
    __mem.store_u32(lb, 64, 35);  __mem.store_u32(lb, 68, 43);  __mem.store_u32(lb, 72, 51);  __mem.store_u32(lb, 76, 59)
    __mem.store_u32(lb, 80, 67);  __mem.store_u32(lb, 84, 83);  __mem.store_u32(lb, 88, 99);  __mem.store_u32(lb, 92, 115)
    __mem.store_u32(lb, 96, 131); __mem.store_u32(lb, 100, 163); __mem.store_u32(lb, 104, 195); __mem.store_u32(lb, 108, 227)
    __mem.store_u32(lb, 112, 258)

    i = 0
    while i < 8 { __mem.store_u32(le, i << 2, 0); i += 1 }
    while i < 28 { __mem.store_u32(le, i << 2, (i - 4) >> 2); i += 1 }
    __mem.store_u32(le, 112, 0)
    g_len_base = lb
    g_len_extra = le

    // RFC 1951 §3.2.5 distance base & extra bits (30 entries for symbols 0..29)
    let db = grace_alloc(128)
    let de = grace_alloc(128)
    let di = grace_alloc(128)
    __mem.store_u32(db, 0, 1);      __mem.store_u32(db, 4, 2);      __mem.store_u32(db, 8, 3);      __mem.store_u32(db, 12, 4)
    __mem.store_u32(db, 16, 5);     __mem.store_u32(db, 20, 7);     __mem.store_u32(db, 24, 9);     __mem.store_u32(db, 28, 13)
    __mem.store_u32(db, 32, 17);    __mem.store_u32(db, 36, 25);    __mem.store_u32(db, 40, 33);    __mem.store_u32(db, 44, 49)
    __mem.store_u32(db, 48, 65);    __mem.store_u32(db, 52, 97);    __mem.store_u32(db, 56, 129);   __mem.store_u32(db, 60, 193)
    __mem.store_u32(db, 64, 257);   __mem.store_u32(db, 68, 385);   __mem.store_u32(db, 72, 513);   __mem.store_u32(db, 76, 769)
    __mem.store_u32(db, 80, 1025);  __mem.store_u32(db, 84, 1537);  __mem.store_u32(db, 88, 2049);  __mem.store_u32(db, 92, 3073)
    __mem.store_u32(db, 96, 4097);  __mem.store_u32(db, 100, 6145); __mem.store_u32(db, 104, 8193); __mem.store_u32(db, 108, 12289)
    __mem.store_u32(db, 112, 16385); __mem.store_u32(db, 116, 24577)

    i = 0
    while i < 30 {
        let ex = if i < 4 { 0 } else { (i - 2) >> 1 }
        __mem.store_u32(de, i << 2, ex)
        __mem.store_u32(di, i << 2, (ex << 16) | __mem.load_u32(db, i << 2))
        i += 1
    }
    g_dist_base = db
    g_dist_extra = de
    g_dist_info = di

    // RFC 1951 §3.2.7 code-length alphabet permutation order
    let clo = grace_alloc(80)
    __mem.store_u32(clo, 0, 16);  __mem.store_u32(clo, 4, 17);  __mem.store_u32(clo, 8, 18);  __mem.store_u32(clo, 12, 0)
    __mem.store_u32(clo, 16, 8);  __mem.store_u32(clo, 20, 7);  __mem.store_u32(clo, 24, 9);  __mem.store_u32(clo, 28, 6)
    __mem.store_u32(clo, 32, 10); __mem.store_u32(clo, 36, 5);  __mem.store_u32(clo, 40, 11); __mem.store_u32(clo, 44, 4)
    __mem.store_u32(clo, 48, 12); __mem.store_u32(clo, 52, 3);  __mem.store_u32(clo, 56, 13); __mem.store_u32(clo, 60, 2)
    __mem.store_u32(clo, 64, 14); __mem.store_u32(clo, 68, 1);  __mem.store_u32(clo, 72, 15)
    g_cl_order = clo

    // O(1) match length (3..258) -> packed (extra_val<<16) | (lex<<10) | (257+lidx)
    let li = grace_calloc(260, 4)
    var si: i64 = 0
    while si < 28 {
        let lo = __mem.load_u32(lb, si << 2)
        let hi = __mem.load_u32(lb, (si + 1) << 2)
        let lex = __mem.load_u32(le, si << 2)
        var L = lo
        while L < hi {
            __mem.store_u32(li, L << 2, ((L - lo) << 16) | (lex << 10) | (257 + si))
            L += 1
        }
        si += 1
    }
    __mem.store_u32(li, 258 << 2, 285) // lidx=28, lex=0, extra_val=0
    g_len_info = li

    // O(1) distance (1..32768) -> distance symbol (0..29)
    let dlo = grace_calloc(256, 1)
    let dhi = grace_calloc(256, 1)
    si = 0
    while si < 30 {
        let lo = __mem.load_u32(db, si << 2) - 1
        let hi = if si + 1 < 30 { __mem.load_u32(db, (si + 1) << 2) - 1 } else { 32768 }
        if lo < 256 {
            var d = lo
            while d < hi && d < 256 {
                __mem.store_u8(dlo, d, si)
                d += 1
            }
        } else {
            var d = lo >> 7
            let dhi_lim = hi >> 7
            while d < dhi_lim {
                __mem.store_u8(dhi, d, si)
                d += 1
            }
        }
        si += 1
    }
    g_dist_lo = dlo
    g_dist_hi = dhi

    // Fixed Huffman encoder tables (RFC 1951 §3.2.6)
    let fl_len = grace_alloc(288 << 2)
    let fl_pk = grace_alloc(288 << 2)
    i = 0
    while i <= 143 { __mem.store_u32(fl_len, i << 2, 8); i += 1 }
    while i <= 255 { __mem.store_u32(fl_len, i << 2, 9); i += 1 }
    while i <= 279 { __mem.store_u32(fl_len, i << 2, 7); i += 1 }
    while i <= 287 { __mem.store_u32(fl_len, i << 2, 8); i += 1 }
    huff_build_canonical_packed_raw(fl_len, 288, 1, fl_pk)
    g_fix_lit_len = fl_len
    g_fix_lit_packed = fl_pk

    let fd_len = __mem.stack_alloc(128)
    let fd_pk = grace_alloc(32 << 2)
    i = 0
    while i < 32 { __mem.store_u32(fd_len, i << 2, 5); i += 1 }
    huff_build_canonical_packed_raw(fd_len, 32, 2, fd_pk)
    g_fix_dist_packed = fd_pk

    // Pre-build fixed Huffman decode tables (10-bit pre-packed fast tables)
    let fdl_fast = grace_alloc(HUFF_FAST_SIZE << 2)
    let fdl_meta = grace_alloc(1344)
    let _ = huff_build_dec_raw(fl_len, 0, 288, 1, fdl_fast, fdl_meta)
    g_fix_dec_lit_fast = fdl_fast
    g_fix_dec_lit_meta = fdl_meta

    let fdd_fast = grace_alloc(HUFF_FAST_SIZE << 2)
    let fdd_meta = grace_alloc(320)
    let _ = huff_build_dec_raw(fd_len, 0, 32, 2, fdd_fast, fdd_meta)
    g_fix_dec_dist_fast = fdd_fast
    g_fix_dec_dist_meta = fdd_meta

    g_def_ready = 1
}

// ===========================================================================
// 3. RFC 1951 DEFLATE Decoder (64-bit Bit-Buffer + 10-bit Pre-Packed LUT + Wild Copy)
// ===========================================================================

@inline
fn inflate_copy_match_raw(out_ptr: i64, out_pos: i64, dist: i64, mlen: i64) {
    let d = out_ptr + out_pos
    let s = d - dist
    if dist >= 16 {
        __mem.store_u8x16(d, 0, __mem.load_u8x16(s, 0))
        if mlen > 16 {
            __mem.store_u8x16(d, 16, __mem.load_u8x16(s, 16))
            if mlen > 32 {
                var k: i64 = 32
                while k < mlen {
                    __mem.store_u8x16(d + k, 0, __mem.load_u8x16(s + k, 0))
                    k += 16
                }
            }
        }
    } else if dist >= 8 {
        __mem.store_i64(d, 0, __mem.load_i64(s, 0))
        if mlen > 8 {
            __mem.store_i64(d, 8, __mem.load_i64(s, 8))
            if mlen > 16 {
                var k: i64 = 16
                while k < mlen {
                    __mem.store_i64(d + k, 0, __mem.load_i64(s + k, 0))
                    __mem.store_i64(d + k, 8, __mem.load_i64(s + k, 8))
                    k += 16
                }
            }
        }
    } else if dist == 1 {
        let b = __mem.load_u8(s, 0)
        let w = b * 72340172838076673 // 0x0101010101010101
        var k: i64 = 0
        while k < mlen {
            __mem.store_i64(d + k, 0, w)
            k += 8
        }
    } else if dist == 4 {
        let u = __mem.load_u32(s, 0)
        let w = u | (u << 32)
        var k: i64 = 0
        while k < mlen {
            __mem.store_i64(d + k, 0, w)
            k += 8
        }
    } else {
        var k: i64 = 0
        while k < mlen {
            __mem.store_u8(d + k, 0, __mem.load_u8(s + k, 0))
            k += 1
        }
    }
}

@hot
fn deflate_inflate_core(
    src: Bytes, start_pos: i64, max_end: i64,
    mut out: Bytes, mut out_end_pos: i64, mut err: str
) -> bool {
    deflate_ensure_tables()
    if start_pos < 0 || start_pos > max_end || max_end > src.len() {
        err = "invalid deflate slice bounds"
        return false
    }
    let src_ptr = __mem.load_i64(__mem.ptr_of(src), 0)
    let out_hdr = __mem.ptr_of(out)
    var out_ptr = __mem.load_i64(out_hdr, 0)
    var out_pos = __mem.load_i64(out_hdr, 8)
    var out_cap = __mem.load_i64(out_hdr, 16)

    var pos: i64 = start_pos
    var bit_buf: i64 = 0
    var bit_cnt: i64 = 0

    // Lazily allocated reusable arena for dynamic Huffman blocks (12288 bytes)
    var dyn_arena: i64 = 0
    defer {
        if dyn_arena != 0 { grace_free(dyn_arena) }
    }

    let len_base = g_len_base
    let len_extra = g_len_extra
    let dist_base = g_dist_base
    let dist_extra = g_dist_extra
    let cl_order = g_cl_order

    var bfinal: i64 = 0
    while bfinal == 0 {
        while bit_cnt < 3 && pos < max_end {
            bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
            bit_cnt += 8
            pos += 1
        }
        if bit_cnt < 3 {
            err = "truncated deflate block header"
            return false
        }
        let hdr = bit_buf & 7
        bit_buf = bits.lshr(bit_buf, 3)
        bit_cnt -= 3
        bfinal = hdr & 1
        let btype = (hdr >> 1) & 3

        if btype == 0 {
            // Stored (uncompressed) block
            let skip = bit_cnt & 7
            if skip > 0 {
                bit_buf = bits.lshr(bit_buf, skip)
                bit_cnt -= skip
            }
            pos -= bit_cnt >> 3
            bit_buf = 0
            bit_cnt = 0

            if pos + 4 > max_end {
                err = "truncated stored block header"
                return false
            }
            let slen = __mem.load_u16(src_ptr + pos, 0)
            let nlen = __mem.load_u16(src_ptr + pos, 2)
            pos += 4
            if ((slen ^ nlen) & 65535) != 65535 {
                err = "stored block LEN/NLEN mismatch"
                return false
            }
            if pos + slen > max_end {
                err = "truncated stored block payload"
                return false
            }
            if slen > 0 {
                if out_pos + slen > out_cap {
                    __mem.store_i64(out_hdr, 8, out_pos)
                    grace_bytes_reserve(out_hdr, slen + 288)
                    out_ptr = __mem.load_i64(out_hdr, 0)
                    out_cap = __mem.load_i64(out_hdr, 16)
                }
                __mem.memcpy(out_ptr + out_pos, src_ptr + pos, slen)
                out_pos += slen
                pos += slen
            }
        } else if btype == 1 || btype == 2 {
            var lit_fast = g_fix_dec_lit_fast
            var lit_meta = g_fix_dec_lit_meta
            var lit_max_b: i64 = 9

            var dist_fast = g_fix_dec_dist_fast
            var dist_meta = g_fix_dec_dist_meta
            var dist_max_b: i64 = 5
            var dist_num_syms: i64 = 32

            if btype == 2 {
                if dyn_arena == 0 {
                    dyn_arena = grace_alloc(12288)
                }
                let cl_lens = dyn_arena
                let cl_fast = dyn_arena + 128
                let cl_meta = dyn_arena + 640
                let all_lens = dyn_arena + 1024
                let dyn_lit_fast = dyn_arena + 2304
                let dyn_lit_meta = dyn_arena + 6400
                let dyn_dist_fast = dyn_arena + 7808
                let dyn_dist_meta = dyn_arena + 11904

                while bit_cnt < 14 && pos < max_end {
                    bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                    bit_cnt += 8
                    pos += 1
                }
                if bit_cnt < 14 {
                    err = "truncated dynamic header"
                    return false
                }
                let hlit = (bit_buf & 31) + 257
                let hdist = ((bit_buf >> 5) & 31) + 1
                let hclen = ((bit_buf >> 10) & 15) + 4
                bit_buf = bits.lshr(bit_buf, 14)
                bit_cnt -= 14
                if hlit > 286 || hdist > 32 {
                    err = "invalid HLIT/HDIST count"
                    return false
                }

                __mem.memset(cl_lens, 0, 76)
                var i: i64 = 0
                while i < hclen {
                    if bit_cnt < 3 {
                        while bit_cnt <= 56 && pos < max_end {
                            bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                            bit_cnt += 8
                            pos += 1
                        }
                        if bit_cnt < 3 { err = "truncated code-length table"; return false }
                    }
                    let v = bit_buf & 7
                    bit_buf = bits.lshr(bit_buf, 3)
                    bit_cnt -= 3
                    __mem.store_u32(cl_lens, __mem.load_u32(cl_order, i << 2) << 2, v)
                    i += 1
                }

                let cl_info = huff_build_dec_raw(cl_lens, 0, 19, 0, cl_fast, cl_meta)
                if cl_info < 0 {
                    err = "invalid code-length Huffman tree"
                    return false
                }

                let total_codes = hlit + hdist
                var idx: i64 = 0
                while idx < total_codes {
                    if bit_cnt < 14 {
                        while bit_cnt <= 56 && pos < max_end {
                            bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                            bit_cnt += 8
                            pos += 1
                        }
                    }
                    let ce = __mem.load_u32(cl_fast, (bit_buf & CL_FAST_MASK) << 2)
                    if ce == 0 { err = "invalid code-length symbol"; return false }
                    let cbl = ce & 15
                    if cbl > bit_cnt { err = "invalid code-length symbol"; return false }
                    let sym = ce >> 4
                    bit_buf = bits.lshr(bit_buf, cbl)
                    bit_cnt -= cbl

                    if sym < 16 {
                        __mem.store_u32(all_lens, idx << 2, sym)
                        idx += 1
                    } else if sym == 16 {
                        if idx == 0 { err = "repeat-prev at index 0"; return false }
                        if bit_cnt < 2 { err = "truncated repeat-16"; return false }
                        let rep = (bit_buf & 3) + 3
                        bit_buf = bits.lshr(bit_buf, 2)
                        bit_cnt -= 2
                        if idx + rep > total_codes { err = "code-length repeat overflow"; return false }
                        let prev_v = __mem.load_u32(all_lens, (idx - 1) << 2)
                        var k: i64 = 0
                        while k < rep { __mem.store_u32(all_lens, idx << 2, prev_v); idx += 1; k += 1 }
                    } else if sym == 17 {
                        if bit_cnt < 3 { err = "truncated repeat-17"; return false }
                        let rep = (bit_buf & 7) + 3
                        bit_buf = bits.lshr(bit_buf, 3)
                        bit_cnt -= 3
                        if idx + rep > total_codes { err = "code-length zero overflow"; return false }
                        var k: i64 = 0
                        while k < rep { __mem.store_u32(all_lens, idx << 2, 0); idx += 1; k += 1 }
                    } else if sym == 18 {
                        if bit_cnt < 7 { err = "truncated repeat-18"; return false }
                        let rep = (bit_buf & 127) + 11
                        bit_buf = bits.lshr(bit_buf, 7)
                        bit_cnt -= 7
                        if idx + rep > total_codes { err = "code-length zero overflow"; return false }
                        var k: i64 = 0
                        while k < rep { __mem.store_u32(all_lens, idx << 2, 0); idx += 1; k += 1 }
                    } else {
                        err = "unknown code-length symbol"
                        return false
                    }
                }

                if __mem.load_u32(all_lens, 256 << 2) == 0 {
                    err = "missing EOB symbol 256 in dynamic tree"
                    return false
                }

                let lit_info = huff_build_dec_raw(all_lens, 0, hlit, 1, dyn_lit_fast, dyn_lit_meta)
                if lit_info < 0 {
                    err = "invalid dynamic literal/length Huffman tree"
                    return false
                }
                let dist_info_r = huff_build_dec_raw(all_lens, hlit, hdist, 2, dyn_dist_fast, dyn_dist_meta)
                if dist_info_r < 0 {
                    err = "invalid dynamic distance Huffman tree"
                    return false
                }

                lit_fast = dyn_lit_fast
                lit_meta = dyn_lit_meta
                lit_max_b = lit_info >> 16

                dist_fast = dyn_dist_fast
                dist_meta = dyn_dist_meta
                dist_max_b = dist_info_r >> 16
                dist_num_syms = dist_info_r & 65535
            }

            // Convert safe (pos, bit_buf, bit_cnt) -> Variant-4 (pos, bit_off) for fast 64-bit loop
            pos -= bit_cnt >> 3
            let rem_bits = bit_cnt & 7
            var bit_off: i64 = 0
            if rem_bits > 0 {
                pos -= 1
                bit_off = 8 - rem_bits
            }
            var hit_eob: i64 = 0

            // Fast 64-bit unaligned refill + 10-bit pre-packed LUT + 16B SIMD wild-copy decode loop
            while true {
                pos += bit_off >> 3
                bit_off = bit_off & 7
                if pos + 8 > max_end { break }
                var bbuf = bits.lshr(__mem.load_i64(src_ptr + pos, 0), bit_off)

                if out_pos + 288 > out_cap {
                    __mem.store_i64(out_hdr, 8, out_pos)
                    let grow = if out_cap < 4096 { 4096 } else { out_cap }
                    grace_bytes_reserve(out_hdr, if grow < 288 { 288 } else { grow })
                    out_ptr = __mem.load_i64(out_hdr, 0)
                    out_cap = __mem.load_i64(out_hdr, 16)
                }

                // Fast literal drain: since bit_off starts in 0..7 (57..64 valid bits),
                // decode literal 1, and if the next symbol is also a literal or match with bit_off <= 16, handle immediately!
                var entry = __mem.load_u32(lit_fast, (bbuf & HUFF_FAST_MASK) << 2)
                if entry != 0 && entry < 65536 {
                    let bl = entry & 15
                    bbuf = bits.lshr(bbuf, bl)
                    bit_off += bl
                    __mem.store_u8(out_ptr + out_pos, 0, entry >> 8)
                    out_pos += 1
                    entry = __mem.load_u32(lit_fast, (bbuf & HUFF_FAST_MASK) << 2)
                    if entry != 0 && entry < 65536 {
                        let bl2 = entry & 15
                        bbuf = bits.lshr(bbuf, bl2)
                        bit_off += bl2
                        __mem.store_u8(out_ptr + out_pos, 0, entry >> 8)
                        out_pos += 1
                        entry = __mem.load_u32(lit_fast, (bbuf & HUFF_FAST_MASK) << 2)
                        if entry != 0 && entry < 65536 {
                            let bl3 = entry & 15
                            bbuf = bits.lshr(bbuf, bl3)
                            bit_off += bl3
                            __mem.store_u8(out_ptr + out_pos, 0, entry >> 8)
                            out_pos += 1
                            entry = __mem.load_u32(lit_fast, (bbuf & HUFF_FAST_MASK) << 2)
                            if entry != 0 && entry < 65536 {
                                let bl4 = entry & 15
                                bbuf = bits.lshr(bbuf, bl4)
                                bit_off += bl4
                                __mem.store_u8(out_ptr + out_pos, 0, entry >> 8)
                                out_pos += 1
                            }
                        }
                        continue
                    }
                    // If entry is a match AND bit_off <= 16 (still >= 48 valid bits!), fall straight into match!
                    if bit_off > 16 { continue }
                }

                    var mlen: i64 = 0
                    if entry >= 131072 {
                        // Fast match length (entry = 0x20000 | (lex<<20) | (base<<4) | bl)
                        let bl = entry & 15
                        bbuf = bits.lshr(bbuf, bl)
                        let lex = entry >> 20
                        mlen = ((entry >> 4) & 511) + (bbuf & ((1 << lex) - 1))
                        bbuf = bits.lshr(bbuf, lex)
                        bit_off += bl + lex
                    } else if entry >= 65536 {
                        // EOB (symbol 256)
                        bit_off += entry & 15
                        hit_eob = 1
                        break
                    } else {
                        // Slow >10-bit canonical literal/length decode directly from bbuf (>= 48 valid bits!)
                        var code: i64 = 0
                        var L: i64 = 1
                        var sym: i64 = -1
                        while L <= lit_max_b {
                            code = (code << 1) | (bbuf & 1)
                            bbuf = bits.lshr(bbuf, 1)
                            bit_off += 1
                            let diff = code - __mem.load_i32(lit_meta, 64 + (L << 2))
                            let cL = __mem.load_i32(lit_meta, L << 2)
                            if diff >= 0 && diff < cL {
                                let fs = __mem.load_i32(lit_meta, 128 + (L << 2))
                                sym = __mem.load_u32(lit_meta, 192 + ((fs + diff) << 2))
                                break
                            }
                            L += 1
                        }
                        if sym < 0 {
                            err = "invalid literal/length Huffman code"
                            return false
                        }
                        if sym < 256 {
                            __mem.store_u8(out_ptr + out_pos, 0, sym)
                            out_pos += 1
                            continue
                        }
                        if sym == 256 {
                            hit_eob = 1
                            break
                        }
                        let lidx = sym - 257
                        if lidx < 0 || lidx >= 29 {
                            err = "invalid length symbol"
                            return false
                        }
                        let lex = __mem.load_u32(len_extra, lidx << 2)
                        mlen = __mem.load_u32(len_base, lidx << 2) + (bbuf & ((1 << lex) - 1))
                        bbuf = bits.lshr(bbuf, lex)
                        bit_off += lex
                    }

                    // Decode distance
                    let dentry = __mem.load_u32(dist_fast, (bbuf & HUFF_FAST_MASK) << 2)
                    var dist: i64 = 0
                    if dentry != 0 {
                        let dbl = dentry & 15
                        bbuf = bits.lshr(bbuf, dbl)
                        let dex = dentry >> 20
                        dist = ((dentry >> 4) & 32767) + (bbuf & ((1 << dex) - 1))
                        bbuf = bits.lshr(bbuf, dex)
                        bit_off += dbl + dex
                    } else {
                        if dist_num_syms == 0 {
                            err = "match encountered with empty distance tree"
                            return false
                        }
                        var dcode: i64 = 0
                        var dL: i64 = 1
                        var dsym: i64 = -1
                        while dL <= dist_max_b {
                            dcode = (dcode << 1) | (bbuf & 1)
                            bbuf = bits.lshr(bbuf, 1)
                            bit_off += 1
                            let ddiff = dcode - __mem.load_i32(dist_meta, 64 + (dL << 2))
                            let dcL = __mem.load_i32(dist_meta, dL << 2)
                            if ddiff >= 0 && ddiff < dcL {
                                let dfs = __mem.load_i32(dist_meta, 128 + (dL << 2))
                                dsym = __mem.load_u32(dist_meta, 192 + ((dfs + ddiff) << 2))
                                break
                            }
                            dL += 1
                        }
                        if dsym < 0 || dsym >= 30 {
                            err = "invalid distance Huffman symbol"
                            return false
                        }
                        let dex = __mem.load_u32(dist_extra, dsym << 2)
                        dist = __mem.load_u32(dist_base, dsym << 2) + (bbuf & ((1 << dex) - 1))
                        bbuf = bits.lshr(bbuf, dex)
                        bit_off += dex
                    }

                    if dist <= 0 || dist > out_pos {
                        err = "match distance exceeds output window"
                        return false
                    }
                    inflate_copy_match_raw(out_ptr, out_pos, dist, mlen)
                    out_pos += mlen
            }

            // Convert Variant-4 (pos, bit_off) back to safe (pos, bit_buf, bit_cnt)
            pos += bit_off >> 3
            bit_off = bit_off & 7
            if bit_off > 0 && pos < max_end {
                bit_buf = __mem.load_u8(src_ptr + pos, 0) >> bit_off
                bit_cnt = 8 - bit_off
                pos += 1
            } else {
                bit_buf = 0
                bit_cnt = 0
            }

            // Safe byte-by-byte tail loop (final <= 7 bytes of stream)
            while hit_eob == 0 {
                if bit_cnt < 15 {
                    while bit_cnt <= 56 && pos < max_end {
                        bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                        bit_cnt += 8
                        pos += 1
                    }
                }
                if out_pos + 280 > out_cap {
                    __mem.store_i64(out_hdr, 8, out_pos)
                    grace_bytes_reserve(out_hdr, 4096)
                    out_ptr = __mem.load_i64(out_hdr, 0)
                    out_cap = __mem.load_i64(out_hdr, 16)
                }

                let entry = __mem.load_u32(lit_fast, (bit_buf & HUFF_FAST_MASK) << 2)
                var mlen: i64 = 0
                if entry != 0 {
                    let bl = entry & 15
                    if bl > bit_cnt { err = "invalid literal/length Huffman code"; return false }
                    bit_buf = bits.lshr(bit_buf, bl)
                    bit_cnt -= bl
                    if entry < 65536 {
                        __mem.store_u8(out_ptr + out_pos, 0, entry >> 8)
                        out_pos += 1
                        continue
                    }
                    if entry < 131072 {
                        hit_eob = 1
                        break
                    }
                    let lex = entry >> 20
                    if lex > 0 {
                        while bit_cnt < lex && pos < max_end {
                            bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                            bit_cnt += 8
                            pos += 1
                        }
                        if bit_cnt < lex { err = "truncated length extra bits"; return false }
                    }
                    mlen = ((entry >> 4) & 511) + (bit_buf & ((1 << lex) - 1))
                    bit_buf = bits.lshr(bit_buf, lex)
                    bit_cnt -= lex
                } else {
                    var code: i64 = 0
                    var L: i64 = 1
                    var sym: i64 = -1
                    while L <= lit_max_b {
                        if bit_cnt < 1 {
                            if pos >= max_end { err = "invalid literal/length Huffman code"; return false }
                            bit_buf = __mem.load_u8(src_ptr + pos, 0)
                            bit_cnt = 8
                            pos += 1
                        }
                        code = (code << 1) | (bit_buf & 1)
                        bit_buf = bits.lshr(bit_buf, 1)
                        bit_cnt -= 1
                        let diff = code - __mem.load_i32(lit_meta, 64 + (L << 2))
                        let cL = __mem.load_i32(lit_meta, L << 2)
                        if diff >= 0 && diff < cL {
                            let fs = __mem.load_i32(lit_meta, 128 + (L << 2))
                            sym = __mem.load_u32(lit_meta, 192 + ((fs + diff) << 2))
                            break
                        }
                        L += 1
                    }
                    if sym < 0 { err = "invalid literal/length Huffman code"; return false }
                    if sym < 256 {
                        __mem.store_u8(out_ptr + out_pos, 0, sym)
                        out_pos += 1
                        continue
                    }
                    if sym == 256 { hit_eob = 1; break }
                    let lidx = sym - 257
                    if lidx < 0 || lidx >= 29 { err = "invalid length symbol"; return false }
                    let lex = __mem.load_u32(len_extra, lidx << 2)
                    if lex > 0 {
                        while bit_cnt < lex && pos < max_end {
                            bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                            bit_cnt += 8
                            pos += 1
                        }
                        if bit_cnt < lex { err = "truncated length extra bits"; return false }
                    }
                    mlen = __mem.load_u32(len_base, lidx << 2) + (bit_buf & ((1 << lex) - 1))
                    bit_buf = bits.lshr(bit_buf, lex)
                    bit_cnt -= lex
                }

                // Distance decode in safe tail
                if bit_cnt < 15 {
                    while bit_cnt <= 56 && pos < max_end {
                        bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                        bit_cnt += 8
                        pos += 1
                    }
                }
                if dist_num_syms == 0 {
                    err = "match encountered with empty distance tree"
                    return false
                }
                let dentry = __mem.load_u32(dist_fast, (bit_buf & HUFF_FAST_MASK) << 2)
                var dist: i64 = 0
                if dentry != 0 {
                    let dbl = dentry & 15
                    if dbl > bit_cnt { err = "invalid distance Huffman symbol"; return false }
                    bit_buf = bits.lshr(bit_buf, dbl)
                    bit_cnt -= dbl
                    let dex = dentry >> 20
                    if dex > 0 {
                        while bit_cnt < dex && pos < max_end {
                            bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                            bit_cnt += 8
                            pos += 1
                        }
                        if bit_cnt < dex { err = "truncated distance extra bits"; return false }
                    }
                    dist = ((dentry >> 4) & 32767) + (bit_buf & ((1 << dex) - 1))
                    bit_buf = bits.lshr(bit_buf, dex)
                    bit_cnt -= dex
                } else {
                    var dcode: i64 = 0
                    var dL: i64 = 1
                    var dsym: i64 = -1
                    while dL <= dist_max_b {
                        if bit_cnt < 1 {
                            if pos >= max_end { err = "invalid distance Huffman symbol"; return false }
                            bit_buf = __mem.load_u8(src_ptr + pos, 0)
                            bit_cnt = 8
                            pos += 1
                        }
                        dcode = (dcode << 1) | (bit_buf & 1)
                        bit_buf = bits.lshr(bit_buf, 1)
                        bit_cnt -= 1
                        let ddiff = dcode - __mem.load_i32(dist_meta, 64 + (dL << 2))
                        let dcL = __mem.load_i32(dist_meta, dL << 2)
                        if ddiff >= 0 && ddiff < dcL {
                            let dfs = __mem.load_i32(dist_meta, 128 + (dL << 2))
                            dsym = __mem.load_u32(dist_meta, 192 + ((dfs + ddiff) << 2))
                            break
                        }
                        dL += 1
                    }
                    if dsym < 0 || dsym >= 30 { err = "invalid distance Huffman symbol"; return false }
                    let dex = __mem.load_u32(dist_extra, dsym << 2)
                    if dex > 0 {
                        while bit_cnt < dex && pos < max_end {
                            bit_buf = bit_buf | (__mem.load_u8(src_ptr + pos, 0) << bit_cnt)
                            bit_cnt += 8
                            pos += 1
                        }
                        if bit_cnt < dex { err = "truncated distance extra bits"; return false }
                    }
                    dist = __mem.load_u32(dist_base, dsym << 2) + (bit_buf & ((1 << dex) - 1))
                    bit_buf = bits.lshr(bit_buf, dex)
                    bit_cnt -= dex
                }

                if dist <= 0 || dist > out_pos {
                    err = "match distance exceeds output window"
                    return false
                }
                inflate_copy_match_raw(out_ptr, out_pos, dist, mlen)
                out_pos += mlen
            }
        } else {
            err = "reserved deflate block type 3"
            return false
        }
    }

    // Align to byte boundary and sync out length
    let tail_skip = bit_cnt & 7
    if tail_skip > 0 {
        bit_cnt -= tail_skip
    }
    pos -= bit_cnt >> 3
    __mem.store_i64(out_hdr, 8, out_pos)
    out_end_pos = pos
    true
}

// ===========================================================================
// 4. RFC 1951 DEFLATE Encoder (Raw 2-Way 4B Hash + 64-bit CTZ + Dynamic/Fixed/Stored)
// ===========================================================================

// Kraft-exact length-limited canonical Huffman code length builder (max_bits <= 15)
// work_ptr: >= 12288 bytes scratch (zero heap allocations)
fn build_huff_lengths_raw(freqs_ptr: i64, n: i64, max_bits: i64, out_lens: i64, work_ptr: i64) {
    __mem.memset(out_lens, 0, n << 2)

    let active_sym = work_ptr             // 288 * u32 (1152)
    let active_freq = work_ptr + 1152     // 288 * u32 (1152)
    let n_wt = work_ptr + 2304            // 576 * u32 (2304)
    let n_left = work_ptr + 4608          // 576 * i32 (2304)
    let n_right = work_ptr + 6912         // 576 * i32 (2304)
    let n_depth = work_ptr + 9216         // 576 * u32 (2304)
    let heap = work_ptr + 11520           // 292 * u32 (1168) -> total 12688 <= 13312

    var m: i64 = 0
    var i: i64 = 0
    while i < n {
        let f = __mem.load_u32(freqs_ptr, i << 2)
        if f > 0 {
            __mem.store_u32(active_sym, m << 2, i)
            __mem.store_u32(active_freq, m << 2, f)
            m += 1
        }
        i += 1
    }
    if m == 0 { return }
    if m == 1 {
        __mem.store_u32(out_lens, __mem.load_u32(active_sym, 0) << 2, 1)
        return
    }

    var hsize: i64 = 0
    i = 0
    while i < m {
        __mem.store_u32(n_wt, i << 2, __mem.load_u32(active_freq, i << 2))
        __mem.store_i32(n_left, i << 2, -1)
        __mem.store_i32(n_right, i << 2, -1)
        hsize += 1
        var cur = hsize
        __mem.store_u32(heap, cur << 2, i)
        while cur > 1 {
            let par = cur >> 1
            let hc = __mem.load_u32(heap, cur << 2)
            let hp = __mem.load_u32(heap, par << 2)
            if __mem.load_u32(n_wt, hc << 2) < __mem.load_u32(n_wt, hp << 2) {
                __mem.store_u32(heap, cur << 2, hp)
                __mem.store_u32(heap, par << 2, hc)
                cur = par
            } else { break }
        }
        i += 1
    }

    var next_node = m
    while hsize > 1 {
        // Pop min 1
        let a = __mem.load_u32(heap, 4)
        __mem.store_u32(heap, 4, __mem.load_u32(heap, hsize << 2))
        hsize -= 1
        var cur: i64 = 1
        while true {
            let l = cur << 1
            if l > hsize { break }
            var sm = l
            if l + 1 <= hsize &&
                __mem.load_u32(n_wt, __mem.load_u32(heap, (l + 1) << 2) << 2) <
                __mem.load_u32(n_wt, __mem.load_u32(heap, l << 2) << 2)
            {
                sm = l + 1
            }
            let hc = __mem.load_u32(heap, cur << 2)
            let hs = __mem.load_u32(heap, sm << 2)
            if __mem.load_u32(n_wt, hs << 2) < __mem.load_u32(n_wt, hc << 2) {
                __mem.store_u32(heap, cur << 2, hs)
                __mem.store_u32(heap, sm << 2, hc)
                cur = sm
            } else { break }
        }

        // Pop min 2
        let b = __mem.load_u32(heap, 4)
        __mem.store_u32(heap, 4, __mem.load_u32(heap, hsize << 2))
        hsize -= 1
        cur = 1
        while true {
            let l = cur << 1
            if l > hsize { break }
            var sm = l
            if l + 1 <= hsize &&
                __mem.load_u32(n_wt, __mem.load_u32(heap, (l + 1) << 2) << 2) <
                __mem.load_u32(n_wt, __mem.load_u32(heap, l << 2) << 2)
            {
                sm = l + 1
            }
            let hc = __mem.load_u32(heap, cur << 2)
            let hs = __mem.load_u32(heap, sm << 2)
            if __mem.load_u32(n_wt, hs << 2) < __mem.load_u32(n_wt, hc << 2) {
                __mem.store_u32(heap, cur << 2, hs)
                __mem.store_u32(heap, sm << 2, hc)
                cur = sm
            } else { break }
        }

        let par_id = next_node
        next_node += 1
        __mem.store_u32(n_wt, par_id << 2, __mem.load_u32(n_wt, a << 2) + __mem.load_u32(n_wt, b << 2))
        __mem.store_i32(n_left, par_id << 2, a)
        __mem.store_i32(n_right, par_id << 2, b)

        hsize += 1
        cur = hsize
        __mem.store_u32(heap, cur << 2, par_id)
        while cur > 1 {
            let p = cur >> 1
            let hc = __mem.load_u32(heap, cur << 2)
            let hp = __mem.load_u32(heap, p << 2)
            if __mem.load_u32(n_wt, hc << 2) < __mem.load_u32(n_wt, hp << 2) {
                __mem.store_u32(heap, cur << 2, hp)
                __mem.store_u32(heap, p << 2, hc)
                cur = p
            } else { break }
        }
    }

    let root = next_node - 1
    __mem.store_u32(n_depth, root << 2, 0)
    var nid = root
    while nid >= m {
        let d = __mem.load_u32(n_depth, nid << 2) + 1
        __mem.store_u32(n_depth, __mem.load_i32(n_left, nid << 2) << 2, d)
        __mem.store_u32(n_depth, __mem.load_i32(n_right, nid << 2) << 2, d)
        nid -= 1
    }

    let bl_count = __mem.stack_alloc(64)
    __mem.memset(bl_count, 0, 64)
    i = 0
    while i < m {
        var d = __mem.load_u32(n_depth, i << 2)
        if d > max_bits { d = max_bits }
        if d < 1 { d = 1 }
        __mem.store_u32(bl_count, d << 2, __mem.load_u32(bl_count, d << 2) + 1)
        i += 1
    }

    let target = 1 << max_bits
    var kraft: i64 = 0
    var L: i64 = 1
    while L <= max_bits {
        kraft += __mem.load_u32(bl_count, L << 2) << (max_bits - L)
        L += 1
    }
    while kraft > target {
        var b = max_bits - 1
        while b >= 1 && __mem.load_u32(bl_count, b << 2) == 0 { b -= 1 }
        if b < 1 { break }
        __mem.store_u32(bl_count, b << 2, __mem.load_u32(bl_count, b << 2) - 1)
        __mem.store_u32(bl_count, (b + 1) << 2, __mem.load_u32(bl_count, (b + 1) << 2) + 1)
        kraft -= 1 << (max_bits - b - 1)
    }
    while kraft < target {
        let deficit = target - kraft
        var b: i64 = 2
        while b <= max_bits {
            let gain = 1 << (max_bits - b)
            if __mem.load_u32(bl_count, b << 2) > 0 && gain <= deficit {
                __mem.store_u32(bl_count, b << 2, __mem.load_u32(bl_count, b << 2) - 1)
                __mem.store_u32(bl_count, (b - 1) << 2, __mem.load_u32(bl_count, (b - 1) << 2) + 1)
                kraft += gain
                break
            }
            b += 1
        }
        if b > max_bits { break }
    }

    // Insertion sort active symbols by frequency descending (m <= 286)
    i = 1
    while i < m {
        let kf = __mem.load_u32(active_freq, i << 2)
        let ks = __mem.load_u32(active_sym, i << 2)
        var j = i - 1
        while j >= 0 && __mem.load_u32(active_freq, j << 2) < kf {
            __mem.store_u32(active_freq, (j + 1) << 2, __mem.load_u32(active_freq, j << 2))
            __mem.store_u32(active_sym, (j + 1) << 2, __mem.load_u32(active_sym, j << 2))
            j -= 1
        }
        __mem.store_u32(active_freq, (j + 1) << 2, kf)
        __mem.store_u32(active_sym, (j + 1) << 2, ks)
        i += 1
    }

    var pos: i64 = 0
    L = 1
    while L <= max_bits {
        var c = __mem.load_u32(bl_count, L << 2)
        while c > 0 && pos < m {
            __mem.store_u32(out_lens, __mem.load_u32(active_sym, pos << 2) << 2, L)
            pos += 1
            c -= 1
        }
        L += 1
    }
}

@hot
fn emit_tokens_raw(
    tok_ptr: i64, ntok: i64,
    lit_packed: i64, dist_packed: i64,
    out_ptr: i64, out_pos0: i64, bw_state: i64
) -> i64 {
    var out_pos = out_pos0
    var bit_buf = __mem.load_i64(bw_state, 0)
    var bit_cnt = __mem.load_i64(bw_state, 8)
    // Normalize bit_cnt into 0..7 so every token fits in 64 bits (7 + 48 = 55 < 64)
    let nb0 = bit_cnt >> 3
    if nb0 > 0 {
        __mem.store_i64(out_ptr + out_pos, 0, bit_buf)
        out_pos += nb0
        bit_buf = bits.lshr(bit_buf, nb0 << 3)
        bit_cnt = bit_cnt & 7
    }

    var i: i64 = 0
    while i < ntok {
        let tok = __mem.load_u32(tok_ptr, i << 2)
        if tok < 256 {
            let cl = __mem.load_u32(lit_packed, tok << 2)
            bit_buf = bit_buf | ((cl >> 5) << bit_cnt)
            bit_cnt += cl & 31
        } else {
            let lcl = __mem.load_u32(lit_packed, (256 + (tok >> 23)) << 2)
            bit_buf = bit_buf | (((lcl >> 5) & 32767) << bit_cnt)
            bit_cnt += lcl & 31
            bit_buf = bit_buf | (((tok >> 18) & 31) << bit_cnt)
            bit_cnt += lcl >> 24
            let dcl = __mem.load_u32(dist_packed, ((tok >> 13) & 31) << 2)
            bit_buf = bit_buf | (((dcl >> 5) & 32767) << bit_cnt)
            bit_cnt += dcl & 31
            bit_buf = bit_buf | ((tok & 8191) << bit_cnt)
            bit_cnt += dcl >> 24
        }
        // Single branchless 64-bit flush leaving bit_cnt in 0..7!
        __mem.store_i64(out_ptr + out_pos, 0, bit_buf)
        let nb = bit_cnt >> 3
        out_pos += nb
        bit_buf = bits.lshr(bit_buf, nb << 3)
        bit_cnt = bit_cnt & 7
        i += 1
    }
    // Emit EOB (symbol 256)
    let eob = __mem.load_u32(lit_packed, 256 << 2)
    bit_buf = bit_buf | ((eob >> 5) << bit_cnt)
    bit_cnt += eob & 31
    __mem.store_i64(out_ptr + out_pos, 0, bit_buf)
    let nbe = bit_cnt >> 3
    out_pos += nbe
    bit_buf = bits.lshr(bit_buf, nbe << 3)
    bit_cnt = bit_cnt & 7

    __mem.store_i64(bw_state, 0, bit_buf)
    __mem.store_i64(bw_state, 8, bit_cnt)
    out_pos
}

fn flush_deflate_block_raw(
    src_ptr: i64, blk_start: i64, blk_end: i64, is_final: bool,
    tok_ptr: i64, ntok: i64, extra_bits: i64,
    out_hdr: i64, bw_state: i64, scratch: i64
) {
    let raw_len = blk_end - blk_start
    let bf = if is_final { 1 } else { 0 }

    // Scratch layout (22 KiB total; lit_freq & dist_freq already populated on the fly!):
    let lit_freq       = scratch         // 288 * u32 (1152)
    let dist_freq      = scratch + 1152  // 32 * u32  (128)
    let dyn_lit_len    = scratch + 1280  // 288 * u32 (1152)
    let dyn_dist_len   = scratch + 2432  // 32 * u32  (128)
    let dyn_lit_pk     = scratch + 2560  // 288 * u32 (1152)
    let dyn_dist_pk    = scratch + 3712  // 32 * u32  (128)
    let cl_freq        = scratch + 3840  // 32 * u32  (128)
    let cl_len         = scratch + 3968  // 32 * u32  (128)
    let cl_pk          = scratch + 4096  // 32 * u32  (128)
    let comb           = scratch + 4224  // 320 * u32 (1280)
    let rle_sym        = scratch + 5504  // 320 * u32 (1280)
    let rle_ex         = scratch + 6784  // 320 * u32 (1280)
    let huff_work      = scratch + 8064  // 13312 bytes -> ends 21376

    __mem.store_u32(lit_freq, 256 << 2, 1) // EOB

    // 1. Stored block bit cost
    let cur_bc = __mem.load_i64(bw_state, 8)
    let nchunks = if raw_len == 0 { 1 } else { (raw_len + 65534) / 65535 }
    let pad_bits = (8 - ((cur_bc + 3) & 7)) & 7
    let stored_bits = pad_bits + nchunks * 35 + raw_len * 8

    // 2. Fixed Huffman block bit cost
    let fix_ll = g_fix_lit_len
    var fixed_bits: i64 = 3 + extra_bits
    var i: i64 = 0
    while i < 286 {
        let f = __mem.load_u32(lit_freq, i << 2)
        if f > 0 { fixed_bits += f * __mem.load_u32(fix_ll, i << 2) }
        i += 1
    }
    i = 0
    while i < 30 {
        fixed_bits += __mem.load_u32(dist_freq, i << 2) * 5
        i += 1
    }

    // 3. Dynamic Huffman trees & exact bit cost
    build_huff_lengths_raw(lit_freq, 286, 15, dyn_lit_len, huff_work)
    build_huff_lengths_raw(dist_freq, 30, 15, dyn_dist_len, huff_work)

    var hlit: i64 = 286
    while hlit > 257 && __mem.load_u32(dyn_lit_len, (hlit - 1) << 2) == 0 { hlit -= 1 }
    var hdist: i64 = 30
    while hdist > 1 && __mem.load_u32(dyn_dist_len, (hdist - 1) << 2) == 0 { hdist -= 1 }

    let comb_len = hlit + hdist
    __mem.memcpy(comb, dyn_lit_len, hlit << 2)
    __mem.memcpy(comb + (hlit << 2), dyn_dist_len, hdist << 2)

    __mem.memset(cl_freq, 0, 76)
    var nrle: i64 = 0
    i = 0
    while i < comb_len {
        let v = __mem.load_u32(comb, i << 2)
        var run: i64 = 1
        while i + run < comb_len && __mem.load_u32(comb, (i + run) << 2) == v { run += 1 }
        if v == 0 {
            var rem = run
            while rem >= 11 {
                let take_n = if rem > 138 { 138 } else { rem }
                __mem.store_u32(rle_sym, nrle << 2, 18)
                __mem.store_u32(rle_ex, nrle << 2, take_n - 11)
                nrle += 1
                __mem.store_u32(cl_freq, 18 << 2, __mem.load_u32(cl_freq, 18 << 2) + 1)
                rem -= take_n
            }
            if rem >= 3 {
                __mem.store_u32(rle_sym, nrle << 2, 17)
                __mem.store_u32(rle_ex, nrle << 2, rem - 3)
                nrle += 1
                __mem.store_u32(cl_freq, 17 << 2, __mem.load_u32(cl_freq, 17 << 2) + 1)
                rem = 0
            }
            while rem > 0 {
                __mem.store_u32(rle_sym, nrle << 2, 0)
                __mem.store_u32(rle_ex, nrle << 2, 0)
                nrle += 1
                __mem.store_u32(cl_freq, 0, __mem.load_u32(cl_freq, 0) + 1)
                rem -= 1
            }
        } else {
            __mem.store_u32(rle_sym, nrle << 2, v)
            __mem.store_u32(rle_ex, nrle << 2, 0)
            nrle += 1
            __mem.store_u32(cl_freq, v << 2, __mem.load_u32(cl_freq, v << 2) + 1)
            var rem = run - 1
            while rem >= 3 {
                let take_n = if rem > 6 { 6 } else { rem }
                __mem.store_u32(rle_sym, nrle << 2, 16)
                __mem.store_u32(rle_ex, nrle << 2, take_n - 3)
                nrle += 1
                __mem.store_u32(cl_freq, 16 << 2, __mem.load_u32(cl_freq, 16 << 2) + 1)
                rem -= take_n
            }
            while rem > 0 {
                __mem.store_u32(rle_sym, nrle << 2, v)
                __mem.store_u32(rle_ex, nrle << 2, 0)
                nrle += 1
                __mem.store_u32(cl_freq, v << 2, __mem.load_u32(cl_freq, v << 2) + 1)
                rem -= 1
            }
        }
        i += run
    }

    build_huff_lengths_raw(cl_freq, 19, 7, cl_len, huff_work)
    let cl_order = g_cl_order
    var hclen: i64 = 19
    while hclen > 4 && __mem.load_u32(cl_len, __mem.load_u32(cl_order, (hclen - 1) << 2) << 2) == 0 {
        hclen -= 1
    }

    var dyn_bits: i64 = 17 + hclen * 3 + extra_bits
    i = 0
    while i < 19 {
        let f = __mem.load_u32(cl_freq, i << 2)
        if f > 0 {
            dyn_bits += f * __mem.load_u32(cl_len, i << 2)
            if i == 16 { dyn_bits += f * 2 }
            else if i == 17 { dyn_bits += f * 3 }
            else if i == 18 { dyn_bits += f * 7 }
        }
        i += 1
    }
    i = 0
    while i < 286 {
        let f = __mem.load_u32(lit_freq, i << 2)
        if f > 0 { dyn_bits += f * __mem.load_u32(dyn_lit_len, i << 2) }
        i += 1
    }
    i = 0
    while i < 30 {
        let f = __mem.load_u32(dist_freq, i << 2)
        if f > 0 { dyn_bits += f * __mem.load_u32(dyn_dist_len, i << 2) }
        i += 1
    }

    // Reserve exact required output bytes once for this entire block (+64 slack)
    var best_bits = dyn_bits
    if fixed_bits < best_bits { best_bits = fixed_bits }
    if stored_bits < best_bits { best_bits = stored_bits }
    grace_bytes_reserve(out_hdr, (best_bits >> 3) + 64)
    let out_ptr = __mem.load_i64(out_hdr, 0)
    var out_pos = __mem.load_i64(out_hdr, 8)
    var bit_buf = __mem.load_i64(bw_state, 0)
    var bit_cnt = __mem.load_i64(bw_state, 8)

    if stored_bits <= fixed_bits && stored_bits <= dyn_bits {
        // Emit Stored block(s)
        var p = blk_start
        if p == blk_end {
            bit_buf = bit_buf | (bf << bit_cnt)
            bit_cnt += 3
            while bit_cnt >= 8 {
                __mem.store_u8(out_ptr + out_pos, 0, bit_buf & 255)
                out_pos += 1
                bit_buf = bits.lshr(bit_buf, 8)
                bit_cnt -= 8
            }
            if bit_cnt > 0 {
                __mem.store_u8(out_ptr + out_pos, 0, bit_buf & 255)
                out_pos += 1
                bit_buf = 0
                bit_cnt = 0
            }
            __mem.store_u16(out_ptr + out_pos, 0, 0)
            __mem.store_u16(out_ptr + out_pos, 2, 65535)
            out_pos += 4
        } else {
            while p < blk_end {
                var chunk = blk_end - p
                if chunk > 65535 { chunk = 65535 }
                let last_c = is_final && (p + chunk >= blk_end)
                let cbf = if last_c { 1 } else { 0 }
                bit_buf = bit_buf | (cbf << bit_cnt)
                bit_cnt += 3
                while bit_cnt >= 8 {
                    __mem.store_u8(out_ptr + out_pos, 0, bit_buf & 255)
                    out_pos += 1
                    bit_buf = bits.lshr(bit_buf, 8)
                    bit_cnt -= 8
                }
                if bit_cnt > 0 {
                    __mem.store_u8(out_ptr + out_pos, 0, bit_buf & 255)
                    out_pos += 1
                    bit_buf = 0
                    bit_cnt = 0
                }
                __mem.store_u16(out_ptr + out_pos, 0, chunk)
                __mem.store_u16(out_ptr + out_pos, 2, (chunk ^ 65535) & 65535)
                out_pos += 4
                __mem.memcpy(out_ptr + out_pos, src_ptr + p, chunk)
                out_pos += chunk
                p += chunk
            }
        }
        __mem.store_i64(bw_state, 0, bit_buf)
        __mem.store_i64(bw_state, 8, bit_cnt)
        __mem.store_i64(out_hdr, 8, out_pos)
        return
    }

    if fixed_bits <= dyn_bits {
        bit_buf = bit_buf | ((bf | 2) << bit_cnt)
        bit_cnt += 3
        __mem.store_i64(bw_state, 0, bit_buf)
        __mem.store_i64(bw_state, 8, bit_cnt)
        out_pos = emit_tokens_raw(tok_ptr, ntok, g_fix_lit_packed, g_fix_dist_packed, out_ptr, out_pos, bw_state)
        __mem.store_i64(out_hdr, 8, out_pos)
        return
    }

    // Emit Dynamic Huffman block (BTYPE = 10)
    huff_build_canonical_packed_raw(cl_len, 19, 0, cl_pk)
    huff_build_canonical_packed_raw(dyn_lit_len, 286, 1, dyn_lit_pk)
    huff_build_canonical_packed_raw(dyn_dist_len, 30, 2, dyn_dist_pk)

    let hdr17 = (bf | 4) | ((hlit - 257) << 3) | ((hdist - 1) << 8) | ((hclen - 4) << 13)
    bit_buf = bit_buf | (hdr17 << bit_cnt)
    bit_cnt += 17
    if bit_cnt >= 32 {
        __mem.store_u32(out_ptr + out_pos, 0, bit_buf)
        out_pos += 4
        bit_buf = bits.lshr(bit_buf, 32)
        bit_cnt -= 32
    }
    i = 0
    while i < hclen {
        let v = __mem.load_u32(cl_len, __mem.load_u32(cl_order, i << 2) << 2)
        bit_buf = bit_buf | (v << bit_cnt)
        bit_cnt += 3
        if bit_cnt >= 32 {
            __mem.store_u32(out_ptr + out_pos, 0, bit_buf)
            out_pos += 4
            bit_buf = bits.lshr(bit_buf, 32)
            bit_cnt -= 32
        }
        i += 1
    }
    i = 0
    while i < nrle {
        let s = __mem.load_u32(rle_sym, i << 2)
        let cl = __mem.load_u32(cl_pk, s << 2)
        bit_buf = bit_buf | ((cl >> 5) << bit_cnt)
        bit_cnt += cl & 31
        if s == 16 {
            bit_buf = bit_buf | (__mem.load_u32(rle_ex, i << 2) << bit_cnt)
            bit_cnt += 2
        } else if s == 17 {
            bit_buf = bit_buf | (__mem.load_u32(rle_ex, i << 2) << bit_cnt)
            bit_cnt += 3
        } else if s == 18 {
            bit_buf = bit_buf | (__mem.load_u32(rle_ex, i << 2) << bit_cnt)
            bit_cnt += 7
        }
        if bit_cnt >= 32 {
            __mem.store_u32(out_ptr + out_pos, 0, bit_buf)
            out_pos += 4
            bit_buf = bits.lshr(bit_buf, 32)
            bit_cnt -= 32
        }
        i += 1
    }

    __mem.store_i64(bw_state, 0, bit_buf)
    __mem.store_i64(bw_state, 8, bit_cnt)
    out_pos = emit_tokens_raw(tok_ptr, ntok, dyn_lit_pk, dyn_dist_pk, out_ptr, out_pos, bw_state)
    __mem.store_i64(out_hdr, 8, out_pos)
}

@inline
fn lz77_match_len_raw(src_ptr: i64, cpos: i64, pos: i64, max_len: i64) -> i64 {
    var k: i64 = 4
    while k + 8 <= max_len {
        let diff = __mem.load_i64(src_ptr + cpos + k, 0) ^ __mem.load_i64(src_ptr + pos + k, 0)
        if diff != 0 {
            return k + (bits.ctz(diff) >> 3)
        }
        k += 8
    }
    while k < max_len && __mem.load_u8(src_ptr + cpos + k, 0) == __mem.load_u8(src_ptr + pos + k, 0) {
        k += 1
    }
    k
}

/// Compresses `src` into a raw RFC 1951 DEFLATE stream into `out`.
@hot
fn deflate_compress_into(src: Bytes, mut out: Bytes) {
    deflate_ensure_tables()
    let n = src.len()
    let out_hdr = __mem.ptr_of(out)

    if n == 0 {
        // Canonical empty final Fixed Huffman block (EOB only -> 0x03, 0x00)
        out.push(3)
        out.push(0)
        return
    }

    let src_ptr = __mem.load_i64(__mem.ptr_of(src), 0)
    let bw_state = __mem.stack_alloc(16)
    __mem.store_i64(bw_state, 0, 0)
    __mem.store_i64(bw_state, 8, 0)

    let blk_limit: i64 = 65536
    let tok_cap = if n < blk_limit { n + 32 } else { blk_limit + 32 }
    let tok_bytes = tok_cap << 2
    let ht_shift = if n >= 4096 { 17 } else { 22 }
    let ht_bytes = if n >= 4096 { 131072 } else if n >= 4 { 4096 } else { 0 }
    let work_arena = grace_alloc(tok_bytes + 22528 + ht_bytes)
    defer { grace_free(work_arena) }
    let tok_ptr = work_arena
    let flush_scratch = work_arena + tok_bytes
    let ht_ptr = flush_scratch + 22528
    if ht_bytes > 0 { __mem.memset(ht_ptr, 0, ht_bytes) }

    let lit_freq = flush_scratch
    let dist_freq = flush_scratch + 1152
    let len_info = g_len_info
    let dist_lo = g_dist_lo
    let dist_hi = g_dist_hi
    let dist_info = g_dist_info
    __mem.memset(lit_freq, 0, 1280)

    var ntok: i64 = 0
    var extra_bits: i64 = 0
    var blk_start: i64 = 0
    var pos: i64 = 0
    var miss: i64 = 0
    let match_end = n - 4

    while pos < n {
        var mlen: i64 = 0
        var mdist: i64 = 0

        if pos <= match_end {
            let v = __mem.load_u32(src_ptr + pos, 0)
            let h = bits.lshr(bits.mul_wrap(v, 2654435761) & M32, ht_shift)
            let prev_p1 = __mem.load_u32(ht_ptr, h << 2)
            __mem.store_u32(ht_ptr, h << 2, pos + 1)

            if prev_p1 > 0 {
                let cand = prev_p1 - 1
                let dist = pos - cand
                if dist > 0 && dist <= 32768 && __mem.load_u32(src_ptr + cand, 0) == v {
                    var max_len = n - pos
                    if max_len > 258 { max_len = 258 }
                    mlen = lz77_match_len_raw(src_ptr, cand, pos, max_len)
                    mdist = dist
                }
            }
        }

        if mlen >= 4 {
            let linfo = __mem.load_u32(len_info, mlen << 2)
            let lsym = linfo & 1023
            let lex = (linfo >> 10) & 63
            let lex_val = linfo >> 16
            let d = mdist - 1
            let dsym = if d < 256 { __mem.load_u8(dist_lo, d) } else { __mem.load_u8(dist_hi, d >> 7) }
            let dinfo = __mem.load_u32(dist_info, dsym << 2)
            let dex = dinfo >> 16
            let dex_val = mdist - (dinfo & 65535)
            __mem.store_u32(tok_ptr, ntok << 2, ((lsym - 256) << 23) | (lex_val << 18) | (dsym << 13) | dex_val)
            ntok += 1
            __mem.store_u32(lit_freq, lsym << 2, __mem.load_u32(lit_freq, lsym << 2) + 1)
            __mem.store_u32(dist_freq, dsym << 2, __mem.load_u32(dist_freq, dsym << 2) + 1)
            extra_bits += lex + dex
            miss = 0
            // Update 1 anchor near match end for chained matches
            let ip = pos + mlen - 2
            if ip > pos && ip <= match_end {
                let vi = __mem.load_u32(src_ptr + ip, 0)
                let hi = bits.lshr(bits.mul_wrap(vi, 2654435761) & M32, ht_shift)
                __mem.store_u32(ht_ptr, hi << 2, ip + 1)
            }
            pos += mlen
        } else {
            let b = __mem.load_u8(src_ptr + pos, 0)
            __mem.store_u32(tok_ptr, ntok << 2, b)
            ntok += 1
            __mem.store_u32(lit_freq, b << 2, __mem.load_u32(lit_freq, b << 2) + 1)
            pos += 1
            miss += 1
            if miss >= 64 {
                var extra = miss >> 5
                if extra > 8 { extra = 8 }
                let rem_n = n - pos
                if extra > rem_n { extra = rem_n }
                let rem_t = blk_limit - ntok
                if extra > rem_t { extra = rem_t }
                var k: i64 = 0
                while k < extra {
                    let bk = __mem.load_u8(src_ptr + pos, 0)
                    __mem.store_u32(tok_ptr, ntok << 2, bk)
                    ntok += 1
                    __mem.store_u32(lit_freq, bk << 2, __mem.load_u32(lit_freq, bk << 2) + 1)
                    pos += 1
                    k += 1
                }
            }
        }

        if ntok >= blk_limit {
            let is_last = pos >= n
            flush_deflate_block_raw(src_ptr, blk_start, pos, is_last, tok_ptr, ntok, extra_bits, out_hdr, bw_state, flush_scratch)
            ntok = 0
            extra_bits = 0
            blk_start = pos
            if pos < n { __mem.memset(lit_freq, 0, 1280) }
        }
    }

    if ntok > 0 {
        flush_deflate_block_raw(src_ptr, blk_start, n, true, tok_ptr, ntok, extra_bits, out_hdr, bw_state, flush_scratch)
    }

    // Flush remaining bits in bit_buf
    var bit_buf = __mem.load_i64(bw_state, 0)
    var bit_cnt = __mem.load_i64(bw_state, 8)
    if bit_cnt > 0 {
        grace_bytes_reserve(out_hdr, 16)
        let out_ptr = __mem.load_i64(out_hdr, 0)
        var out_pos = __mem.load_i64(out_hdr, 8)
        while bit_cnt >= 8 {
            __mem.store_u8(out_ptr + out_pos, 0, bit_buf & 255)
            out_pos += 1
            bit_buf = bits.lshr(bit_buf, 8)
            bit_cnt -= 8
        }
        if bit_cnt > 0 {
            __mem.store_u8(out_ptr + out_pos, 0, bit_buf & 255)
            out_pos += 1
        }
        __mem.store_i64(out_hdr, 8, out_pos)
    }
}

/// Compresses `src` into a raw RFC 1951 DEFLATE byte stream.
pub fn deflate_compress(src: Bytes) -> Bytes {
    let cap = if src.len() > 4096 { src.len() / 4 + 256 } else { src.len() + 64 }
    var out = Bytes.with_capacity(cap)
    deflate_compress_into(src, mut out)
    out
}

/// Decompresses a raw RFC 1951 DEFLATE stream, returning detailed `DecompressResult`.
pub fn deflate_decompress_checked(src: Bytes) -> DecompressResult {
    var out = Bytes.with_capacity(src.len() * 2 + 288)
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
    let cap = if src.len() > 4096 { src.len() / 4 + 264 } else { src.len() + 72 }
    var out = Bytes.with_capacity(cap)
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
    var out = Bytes.with_capacity(n * 2 + 288)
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
    let cap = if src.len() > 4096 { src.len() / 4 + 288 } else { src.len() + 80 }
    var out = Bytes.with_capacity(cap)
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
    // Use trailer ISIZE as safe pre-allocation hint (capped to prevent OOM on corrupt inputs)
    var init_cap = n * 4 + 288
    let isize_hint = src.read_u32_le(n - 4)
    if isize_hint > init_cap && isize_hint <= 16777216 && isize_hint <= n * 64 + 65536 {
        init_cap = isize_hint + 288
    }
    var out = Bytes.with_capacity(init_cap)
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
