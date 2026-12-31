//! Hexadecimal, Base64, Base64URL and Base32 codecs.
//!
//! String inputs are UTF-8 bytes. Decoders return empty Bytes on invalid input.
//! The standard Base64 decoder accepts both alphabets. Base64URL rejects
//! standard-only characters. Both variants accept padded and unpadded inputs.

use std.str
use std.rt_alloc.{grace_alloc, rt_str_cache_put}
use std.rt_arch.{ARCH_X64, ARCH_ARM64, rt_b64_encode_fast, rt_b64_decode_fast}
use std.simd.{u8x16, u8x32, i32x4, i32x8}

const B64_STD: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
const B64_URL: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
const B32_STD: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
const HEX_LOW: str = "0123456789abcdef"

static mut g_hex_lut_ready: i64 = 0
static mut g_hex_simd_tbl: i64 = 0
static mut g_hex_dec_lut: i64 = 0

static mut g_b64_lut_ready: i64 = 0
static mut g_b64_enc12_std: i64 = 0
static mut g_b64_enc12_url: i64 = 0
static mut g_b64_dec_std: i64 = 0
static mut g_b64_dec_url: i64 = 0
static mut g_b64_d4_std: i64 = 0
static mut g_b64_d4_url: i64 = 0
static mut g_b64_simd_tbl: i64 = 0
static mut g_b64_dec_simd_tbl: i64 = 0
static mut g_b64_dec_avx2_tbl: i64 = 0

fn ensure_b64_luts() {
    if g_b64_lut_ready != 0 { return }
    let e_std = grace_alloc(8192)
    let e_url = grace_alloc(8192)
    let p_std = __mem.ptr_of(B64_STD)
    let p_url = __mem.ptr_of(B64_URL)
    var i: i64 = 0
    while i < 4096 {
        let hi = i >> 6
        let lo = i & 63
        __mem.store_u16(e_std, i << 1, __mem.load_u8(p_std, hi) | (__mem.load_u8(p_std, lo) << 8))
        __mem.store_u16(e_url, i << 1, __mem.load_u8(p_url, hi) | (__mem.load_u8(p_url, lo) << 8))
        i += 1
    }
    let d_std = grace_alloc(256)
    let d_url = grace_alloc(256)
    __mem.memset(d_std, 255, 256)
    __mem.memset(d_url, 255, 256)
    i = 0
    while i < 64 {
        __mem.store_u8(d_std, __mem.load_u8(p_std, i), i)
        __mem.store_u8(d_url, __mem.load_u8(p_url, i), i)
        i += 1
    }
    // Standard decoder accepts both standard (+/) and URL-safe (-_) alphabets.
    __mem.store_u8(d_std, 45, 62)
    __mem.store_u8(d_std, 95, 63)

    // Pre-shifted 4x256x4B decode tables (4096B each): single OR validates & packs 3 bytes!
    let d4_std = grace_alloc(4096)
    let d4_url = grace_alloc(4096)
    i = 0
    while i < 256 {
        let vs = __mem.load_u8(d_std, i)
        let vu = __mem.load_u8(d_url, i)
        if vs < 64 {
            __mem.store_u32(d4_std, i << 2, vs << 2)
            __mem.store_u32(d4_std, 1024 + (i << 2), (vs >> 4) | ((vs & 15) << 12))
            __mem.store_u32(d4_std, 2048 + (i << 2), ((vs >> 2) << 8) | ((vs & 3) << 22))
            __mem.store_u32(d4_std, 3072 + (i << 2), vs << 16)
        } else {
            __mem.store_u32(d4_std, i << 2, 0x80000000)
            __mem.store_u32(d4_std, 1024 + (i << 2), 0x80000000)
            __mem.store_u32(d4_std, 2048 + (i << 2), 0x80000000)
            __mem.store_u32(d4_std, 3072 + (i << 2), 0x80000000)
        }
        if vu < 64 {
            __mem.store_u32(d4_url, i << 2, vu << 2)
            __mem.store_u32(d4_url, 1024 + (i << 2), (vu >> 4) | ((vu & 15) << 12))
            __mem.store_u32(d4_url, 2048 + (i << 2), ((vu >> 2) << 8) | ((vu & 3) << 22))
            __mem.store_u32(d4_url, 3072 + (i << 2), vu << 16)
        } else {
            __mem.store_u32(d4_url, i << 2, 0x80000000)
            __mem.store_u32(d4_url, 1024 + (i << 2), 0x80000000)
            __mem.store_u32(d4_url, 2048 + (i << 2), 0x80000000)
            __mem.store_u32(d4_url, 3072 + (i << 2), 0x80000000)
        }
        i += 1
    }

    // 128-byte SIMD Muła-Lemire Base64 encode tables (4 x 32-byte vectors):
    //   +0:  shuf_in (12B -> 4x24-bit big-endian dwords per 128-bit lane)
    //   +32: offset_lut_std
    //   +64: offset_lut_url
    //   +96: shuf_avx2 (Muła-Lemire [1,0,2,1, 4,3,5,4, 7,6,8,7, 10,9,11,10] x2)
    let stbl = grace_alloc(128)
    var lane: i64 = 0
    while lane < 2 {
        let base = lane * 16
        var g: i64 = 0
        while g < 4 {
            let b = g * 3
            __mem.store_u8(stbl, base + g * 4 + 0, b + 2)
            __mem.store_u8(stbl, base + g * 4 + 1, b + 1)
            __mem.store_u8(stbl, base + g * 4 + 2, b + 0)
            __mem.store_u8(stbl, base + g * 4 + 3, 0x80)
            __mem.store_u8(stbl, 96 + base + g * 4 + 0, b + 1)
            __mem.store_u8(stbl, 96 + base + g * 4 + 1, b + 0)
            __mem.store_u8(stbl, 96 + base + g * 4 + 2, b + 2)
            __mem.store_u8(stbl, 96 + base + g * 4 + 3, b + 1)
            g += 1
        }
        // Standard offsets: [0]=71, [1..10]=252 (-4), [11]=237 (-19), [12]=240 (-16), [13]=65
        let so = 32 + base
        __mem.store_u8(stbl, so + 0, 71)
        var k: i64 = 1
        while k <= 10 { __mem.store_u8(stbl, so + k, 252); k += 1 }
        __mem.store_u8(stbl, so + 11, 237)
        __mem.store_u8(stbl, so + 12, 240)
        __mem.store_u8(stbl, so + 13, 65)
        __mem.store_u8(stbl, so + 14, 0)
        __mem.store_u8(stbl, so + 15, 0)
        // URL offsets: [0]=71, [1..10]=252 (-4), [11]=239 (-17), [12]=32 (+32), [13]=65
        let uo = 64 + base
        __mem.store_u8(stbl, uo + 0, 71)
        k = 1
        while k <= 10 { __mem.store_u8(stbl, uo + k, 252); k += 1 }
        __mem.store_u8(stbl, uo + 11, 239)
        __mem.store_u8(stbl, uo + 12, 32)
        __mem.store_u8(stbl, uo + 13, 65)
        __mem.store_u8(stbl, uo + 14, 0)
        __mem.store_u8(stbl, uo + 15, 0)
        lane += 1
    }

    // 112-byte SIMD Muła-Lemire Base64 decode tables (7 x 16-byte u8x16 vectors):
    //   +0:  lo_lut         (bitmask by low nibble 0..15)
    //   +16: hi_lut_std     (pure standard alphabet: A-Z, a-z, 0-9, +, /)
    //   +32: hi_lut_url     (pure URL alphabet: A-Z, a-z, 0-9, -, _)
    //   +48: hi_off_lut_std (hi=2 -> +19 for '+', '/' adjusted by -3)
    //   +64: hi_off_lut_url (hi=2 -> +17 for '-', '_' adjusted by +33)
    //   +80: shuf_pack      (compacts 4x3 bytes from 4x4 i32 lanes -> 12 contiguous bytes)
    let dtbl = grace_alloc(112)
    __mem.memset(dtbl, 0, 112)
    // lo_lut: bit0='/', bit1='+', bit2='-', bit3='_', bit4='0..9', bit5='A..O/a..o', bit6='P..Z/p..z'
    var lo: i64 = 0
    while lo < 16 {
        var mask: i64 = 0
        if lo == 15 { mask = mask | 0x01 | 0x08 } // '/' (0x2F) and '_' (0x5F)
        if lo == 11 { mask = mask | 0x02 }        // '+' (0x2B)
        if lo == 13 { mask = mask | 0x04 }        // '-' (0x2D)
        if lo <= 9  { mask = mask | 0x10 }        // '0'..'9'
        if lo >= 1  { mask = mask | 0x20 }        // 'A'..'O', 'a'..'o'
        if lo <= 10 { mask = mask | 0x40 }        // 'P'..'Z', 'p'..'z'
        __mem.store_u8(dtbl, lo, mask)
        lo += 1
    }
    // hi_lut_std (+16): pure standard (+/); mixed -_ cleanly falls back to 4-LUT scalar
    __mem.store_u8(dtbl, 16 + 2, 0x03) // '/', '+'
    __mem.store_u8(dtbl, 16 + 3, 0x10) // '0'..'9'
    __mem.store_u8(dtbl, 16 + 4, 0x20) // 'A'..'O'
    __mem.store_u8(dtbl, 16 + 5, 0x40) // 'P'..'Z'
    __mem.store_u8(dtbl, 16 + 6, 0x20) // 'a'..'o'
    __mem.store_u8(dtbl, 16 + 7, 0x40) // 'p'..'z'
    // hi_lut_url (+32): pure URL-safe (-_)
    __mem.store_u8(dtbl, 32 + 2, 0x04) // '-'
    __mem.store_u8(dtbl, 32 + 3, 0x10) // '0'..'9'
    __mem.store_u8(dtbl, 32 + 4, 0x20) // 'A'..'O'
    __mem.store_u8(dtbl, 32 + 5, 0x48) // 'P'..'Z', '_'
    __mem.store_u8(dtbl, 32 + 6, 0x20) // 'a'..'o'
    __mem.store_u8(dtbl, 32 + 7, 0x40) // 'p'..'z'
    // hi_off_lut_std (+48): hi=2 -> +19 ('+'=62), hi=3 -> +4, hi=4/5 -> -65 (191), hi=6/7 -> -71 (185)
    __mem.store_u8(dtbl, 48 + 2, 19)
    __mem.store_u8(dtbl, 48 + 3, 4)
    __mem.store_u8(dtbl, 48 + 4, 191)
    __mem.store_u8(dtbl, 48 + 5, 191)
    __mem.store_u8(dtbl, 48 + 6, 185)
    __mem.store_u8(dtbl, 48 + 7, 185)
    // hi_off_lut_url (+64): hi=2 -> +17 ('-'=62), hi=3 -> +4, hi=4/5 -> -65 (191), hi=6/7 -> -71 (185)
    __mem.store_u8(dtbl, 64 + 2, 17)
    __mem.store_u8(dtbl, 64 + 3, 4)
    __mem.store_u8(dtbl, 64 + 4, 191)
    __mem.store_u8(dtbl, 64 + 5, 191)
    __mem.store_u8(dtbl, 64 + 6, 185)
    __mem.store_u8(dtbl, 64 + 7, 185)
    // shuf_pack (+80): [0,1,2, 4,5,6, 8,9,10, 12,13,14, 0x80,0x80,0x80,0x80]
    __mem.store_u8(dtbl, 80 + 0, 0);  __mem.store_u8(dtbl, 80 + 1, 1);  __mem.store_u8(dtbl, 80 + 2, 2)
    __mem.store_u8(dtbl, 80 + 3, 4);  __mem.store_u8(dtbl, 80 + 4, 5);  __mem.store_u8(dtbl, 80 + 5, 6)
    __mem.store_u8(dtbl, 80 + 6, 8);  __mem.store_u8(dtbl, 80 + 7, 9);  __mem.store_u8(dtbl, 80 + 8, 10)
    __mem.store_u8(dtbl, 80 + 9, 12); __mem.store_u8(dtbl, 80 + 10, 13); __mem.store_u8(dtbl, 80 + 11, 14)
    __mem.store_u8(dtbl, 80 + 12, 0x80); __mem.store_u8(dtbl, 80 + 13, 0x80)
    __mem.store_u8(dtbl, 80 + 14, 0x80); __mem.store_u8(dtbl, 80 + 15, 0x80)

    // 192-byte AVX2 Muła-Lemire 256-bit decode tables (6 x 32-byte vectors):
    //   +0: lo_lut, +32: hi_lut_std, +64: hi_lut_url,
    //   +96: hi_off_std, +128: hi_off_url, +160: pack_shuf ([2,1,0, 6,5,4, 10,9,8, 14,13,12, -1,-1,-1,-1] x2)
    let dtbl2 = grace_alloc(192)
    var t_idx: i64 = 0
    while t_idx < 5 {
        __mem.memcpy(dtbl2 + t_idx * 32, dtbl + t_idx * 16, 16)
        __mem.memcpy(dtbl2 + t_idx * 32 + 16, dtbl + t_idx * 16, 16)
        t_idx += 1
    }
    lane = 0
    while lane < 2 {
        let pbase = 160 + lane * 16
        __mem.store_u8(dtbl2, pbase + 0, 2);  __mem.store_u8(dtbl2, pbase + 1, 1);  __mem.store_u8(dtbl2, pbase + 2, 0)
        __mem.store_u8(dtbl2, pbase + 3, 6);  __mem.store_u8(dtbl2, pbase + 4, 5);  __mem.store_u8(dtbl2, pbase + 5, 4)
        __mem.store_u8(dtbl2, pbase + 6, 10); __mem.store_u8(dtbl2, pbase + 7, 9);  __mem.store_u8(dtbl2, pbase + 8, 8)
        __mem.store_u8(dtbl2, pbase + 9, 14); __mem.store_u8(dtbl2, pbase + 10, 13); __mem.store_u8(dtbl2, pbase + 11, 12)
        __mem.store_u8(dtbl2, pbase + 12, 0x80); __mem.store_u8(dtbl2, pbase + 13, 0x80)
        __mem.store_u8(dtbl2, pbase + 14, 0x80); __mem.store_u8(dtbl2, pbase + 15, 0x80)
        lane += 1
    }

    g_b64_enc12_std = e_std
    g_b64_enc12_url = e_url
    g_b64_dec_std = d_std
    g_b64_dec_url = d_url
    g_b64_d4_std = d4_std
    g_b64_d4_url = d4_url
    g_b64_simd_tbl = stbl
    g_b64_dec_simd_tbl = dtbl
    g_b64_dec_avx2_tbl = dtbl2
    g_b64_lut_ready = 1
}

// Immutable inverse alphabets, indexed by input byte. Encode the digit as
// '0' + value so zero is representable in a string literal. '~' decodes to
// 78, outside both alphabets. Each decoder takes one local Bytes copy of its
// table, avoiding both shared initialization and strlen in the hot loop.
const B64_DEC: str = "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~n~n~odefghijklm~~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~o~JKLMNOPQRSTUVWXYZ[\\]^_`abc~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
const URL_DEC: str = "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~n~~defghijklm~~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~o~JKLMNOPQRSTUVWXYZ[\\]^_`abc~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
const B32_DEC: str = "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~JKLMNO~~~~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~~~0123456789:;<=>?@ABCDEFGHI~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"

fn ensure_hex_luts() {
    if g_hex_lut_ready != 0 { return }
    // 192-byte portable 256-bit SIMD Hex encode & decode tables (6 x 32-byte vectors):
    //   +0:   enc_shuf_dup  ([0,0..7,7] in lane 0, [8,8..15,15] in lane 1)
    //   +32:  enc_hex_lut   ("0123456789abcdef" x2)
    //   +64:  dec_lo_lut    (0x10 for '0'/'7..9', 0x19 for '1..6', 0 for others)
    //   +96:  dec_hi_lut    (hi=3 -> 0x10, hi=4/6 -> 0x09; ok = lo&hi -> 0=bad, 0x10=dig, 9=alpha)
    //   +128: dec_pack_lo   ([0,2,4,6,8,10,12,14, 0x80 x8] x2)
    //   +160: dec_pack_hi   ([0x80 x8, 0,2,4,6,8,10,12,14] x2)
    let tbl = grace_alloc(192)
    __mem.memset(tbl, 0, 192)
    var k: i64 = 0
    while k < 8 {
        __mem.store_u8(tbl, k * 2, k)
        __mem.store_u8(tbl, k * 2 + 1, k)
        __mem.store_u8(tbl, 16 + k * 2, k + 8)
        __mem.store_u8(tbl, 16 + k * 2 + 1, k + 8)
        k += 1
    }
    let p_hex = __mem.ptr_of(HEX_LOW)
    __mem.memcpy(tbl + 32, p_hex, 16)
    __mem.memcpy(tbl + 48, p_hex, 16)

    var lane: i64 = 0
    while lane < 2 {
        let lo_b = 64 + lane * 16
        __mem.store_u8(tbl, lo_b + 0, 0x10)
        var d: i64 = 1
        while d <= 6 { __mem.store_u8(tbl, lo_b + d, 0x19); d += 1 }
        while d <= 9 { __mem.store_u8(tbl, lo_b + d, 0x10); d += 1 }

        let hi_b = 96 + lane * 16
        __mem.store_u8(tbl, hi_b + 3, 0x10)
        __mem.store_u8(tbl, hi_b + 4, 0x09)
        __mem.store_u8(tbl, hi_b + 6, 0x09)

        let pl_b = 128 + lane * 16
        let ph_b = 160 + lane * 16
        k = 0
        while k < 8 {
            __mem.store_u8(tbl, pl_b + k, k * 2)
            __mem.store_u8(tbl, pl_b + 8 + k, 0x80)
            __mem.store_u8(tbl, ph_b + k, 0x80)
            __mem.store_u8(tbl, ph_b + 8 + k, k * 2)
            k += 1
        }
        lane += 1
    }

    let dlut = grace_alloc(256)
    __mem.memset(dlut, 255, 256)
    var c: i64 = 0
    while c < 10 { __mem.store_u8(dlut, 48 + c, c); c += 1 }
    c = 0
    while c < 6 {
        __mem.store_u8(dlut, 65 + c, 10 + c)
        __mem.store_u8(dlut, 97 + c, 10 + c)
        c += 1
    }

    g_hex_simd_tbl = tbl
    g_hex_dec_lut = dlut
    g_hex_lut_ready = 1
}

// Pack both nibbles into separate byte lanes. Adding six carries into bit 4
// exactly for digits 10..15, which need the extra 'a' - '0' - 10 adjustment.
@inline
fn hex_pair(b: i64) -> i64 {
    let nibbles = (b >> 4) | ((b & 15) << 8)
    nibbles + 0x3030 + (((nibbles + 0x0606) & 0x1010) >> 4) * 39
}

@hot
fn hex_encode_raw(src_ptr: i64, n: i64) -> str {
    if n <= 0 { return str.slice("", 0, 0) }
    let out_len = n << 1
    let dst_ptr = grace_alloc(out_len + 1)
    var i: i64 = 0
    var o: i64 = 0
    if n >= 16 {
        ensure_hex_luts()
        let tbl = g_hex_simd_tbl
        let shuf_dup  = __mem.load_u8x32(tbl, 0)
        let hex_lut   = __mem.load_u8x32(tbl, 32)
        let mask_even = i32x8.splat(0x000F000F).as_u8x32()
        let mask_odd  = i32x8.splat(0x0F000F00).as_u8x32()
        while i + 32 <= n {
            let in0 = __mem.load_u8x16(src_ptr + i, 0)
            let in1 = __mem.load_u8x16(src_ptr + i, 16)
            let d0 = in0.concat(in0).shuffle(shuf_dup)
            let d1 = in1.concat(in1).shuffle(shuf_dup)
            let nib0 = (d0.as_i32x8().shr(4).as_u8x32() & mask_even) | (d0 & mask_odd)
            let nib1 = (d1.as_i32x8().shr(4).as_u8x32() & mask_even) | (d1 & mask_odd)
            __mem.store_u8x32(dst_ptr + o, hex_lut.shuffle(nib0))
            __mem.store_u8x32(dst_ptr + o + 32, hex_lut.shuffle(nib1))
            i += 32
            o += 64
        }
        if i + 16 <= n {
            let in0 = __mem.load_u8x16(src_ptr + i, 0)
            let d0 = in0.concat(in0).shuffle(shuf_dup)
            let nib0 = (d0.as_i32x8().shr(4).as_u8x32() & mask_even) | (d0 & mask_odd)
            __mem.store_u8x32(dst_ptr + o, hex_lut.shuffle(nib0))
            i += 16
            o += 32
        }
    }
    while i + 4 <= n {
        let p0 = hex_pair(__mem.load_u8(src_ptr, i))
        let p1 = hex_pair(__mem.load_u8(src_ptr, i + 1))
        let p2 = hex_pair(__mem.load_u8(src_ptr, i + 2))
        let p3 = hex_pair(__mem.load_u8(src_ptr, i + 3))
        __mem.store_i64(dst_ptr, o, p0 | (p1 << 16) | (p2 << 32) | (p3 << 48))
        i += 4
        o += 8
    }
    while i < n {
        __mem.store_u16(dst_ptr, o, hex_pair(__mem.load_u8(src_ptr, i)))
        i += 1
        o += 2
    }
    __mem.store_u8(dst_ptr, out_len, 0)
    if out_len > 32 { rt_str_cache_put(dst_ptr, out_len) }
    __mem.str_from_ptr(dst_ptr)
}

/// Encodes raw `Bytes` as a lowercase hexadecimal string.
pub fn hex_encode_bytes(b: Bytes) -> str {
    let n = b.len()
    if n <= 0 { return str.slice("", 0, 0) }
    hex_encode_raw(__mem.load_i64(__mem.ptr_of(b), 0), n)
}

/// Encodes UTF-8 bytes of `s` directly as a lowercase hexadecimal string.
pub fn hex_encode_str(s: str) -> str {
    let n = str.len(s)
    if n <= 0 { return str.slice("", 0, 0) }
    hex_encode_raw(__mem.ptr_of(s), n)
}

/// Checks for an even number of hexadecimal digits, accepting either case.
@hot
pub fn hex_decode_valid(s: str) -> bool {
    let n = str.len(s)
    if (n & 1) != 0 { return false }
    if n == 0 { return true }
    ensure_hex_luts()
    let src_ptr = __mem.ptr_of(s)
    var i: i64 = 0
    if n >= 32 {
        let tbl = g_hex_simd_tbl
        let lo_lut = __mem.load_u8x32(tbl, 64)
        let hi_lut = __mem.load_u8x32(tbl, 96)
        let v0f = u8x32.splat(15)
        let v0 = u8x32.zero()
        while i + 32 <= n {
            let inp = __mem.load_u8x32(src_ptr + i, 0)
            let lo = inp & v0f
            let hi = inp.as_i32x8().shr(4).as_u8x32() & v0f
            let ok = lo_lut.shuffle(lo) & hi_lut.shuffle(hi)
            if ok.eq(v0).any() { return false }
            i += 32
        }
    }
    let dec_lut = g_hex_dec_lut
    while i < n {
        if (__mem.load_u8(dec_lut, __mem.load_u8(src_ptr, i)) & 0x80) != 0 { return false }
        i += 1
    }
    true
}

/// Decodes hexadecimal digits into owned bytes.
@hot
pub fn hex_decode(s: str) -> Bytes {
    let n = str.len(s)
    if n == 0 || (n & 1) != 0 { return Bytes.new() }
    ensure_hex_luts()
    let src_ptr = __mem.ptr_of(s)
    let out_len = n >> 1
    var out = Bytes.with_capacity(out_len)
    let out_hdr = __mem.ptr_of(out)
    let dst_ptr = __mem.load_i64(out_hdr, 0)
    var i: i64 = 0
    var o: i64 = 0

    if n >= 64 {
        let tbl = g_hex_simd_tbl
        let lo_lut  = __mem.load_u8x32(tbl, 64)
        let hi_lut  = __mem.load_u8x32(tbl, 96)
        let pack_lo = __mem.load_u8x32(tbl, 128)
        let pack_hi = __mem.load_u8x32(tbl, 160)
        let v0f     = u8x32.splat(15)
        let v0      = u8x32.zero()

        while i + 64 <= n {
            let a0 = __mem.load_u8x16(src_ptr + i, 0)
            let b0 = __mem.load_u8x16(src_ptr + i, 32)
            let v0_in = a0.concat(b0)
            let lo0 = v0_in & v0f
            let hi0 = v0_in.as_i32x8().shr(4).as_u8x32() & v0f
            let ok0 = lo_lut.shuffle(lo0) & hi_lut.shuffle(hi0)
            let nib0 = (lo0 + (ok0 & v0f)).as_i32x8()
            let pk0 = (nib0.shl(4) | nib0.shr(8)).as_u8x32().shuffle(pack_lo)

            let a1 = __mem.load_u8x16(src_ptr + i, 16)
            let b1 = __mem.load_u8x16(src_ptr + i, 48)
            let v1_in = a1.concat(b1)
            let lo1 = v1_in & v0f
            let hi1 = v1_in.as_i32x8().shr(4).as_u8x32() & v0f
            let ok1 = lo_lut.shuffle(lo1) & hi_lut.shuffle(hi1)
            if ok0.min(ok1).eq(v0).any() {
                return out
            }
            let nib1 = (lo1 + (ok1 & v0f)).as_i32x8()
            let pk1 = (nib1.shl(4) | nib1.shr(8)).as_u8x32().shuffle(pack_hi)

            __mem.store_u8x32(dst_ptr + o, pk0 | pk1)
            i += 64
            o += 32
        }
    }

    if i + 32 <= n {
        let tbl = g_hex_simd_tbl
        let lo_lut  = __mem.load_u8x16(tbl, 64)
        let hi_lut  = __mem.load_u8x16(tbl, 96)
        let pack_lo = __mem.load_u8x16(tbl, 128)
        let pack_hi = __mem.load_u8x16(tbl, 160)
        let v0f     = u8x16.splat(15)
        let v0      = u8x16.zero()
        let a0 = __mem.load_u8x16(src_ptr + i, 0)
        let a1 = __mem.load_u8x16(src_ptr + i, 16)
        let lo0 = a0 & v0f
        let hi0 = a0.as_i32x4().shr(4).as_u8x16() & v0f
        let ok0 = lo_lut.shuffle(lo0) & hi_lut.shuffle(hi0)
        let lo1 = a1 & v0f
        let hi1 = a1.as_i32x4().shr(4).as_u8x16() & v0f
        let ok1 = lo_lut.shuffle(lo1) & hi_lut.shuffle(hi1)
        if ok0.min(ok1).eq(v0).any() {
            return out
        }
        let nib0 = (lo0 + (ok0 & v0f)).as_i32x4()
        let nib1 = (lo1 + (ok1 & v0f)).as_i32x4()
        let pk0 = (nib0.shl(4) | nib0.shr(8)).as_u8x16().shuffle(pack_lo)
        let pk1 = (nib1.shl(4) | nib1.shr(8)).as_u8x16().shuffle(pack_hi)
        __mem.store_u8x16(dst_ptr + o, pk0 | pk1)
        i += 32
        o += 16
    }

    let dec_lut = g_hex_dec_lut
    while i + 2 <= n {
        let hi = __mem.load_u8(dec_lut, __mem.load_u8(src_ptr, i))
        let lo = __mem.load_u8(dec_lut, __mem.load_u8(src_ptr, i + 1))
        if ((hi | lo) & 0x80) != 0 {
            return out
        }
        __mem.store_u8(dst_ptr, o, (hi << 4) | lo)
        i += 2
        o += 1
    }
    __mem.store_i64(out_hdr, 8, o)
    out
}

@hot
fn b64_encode_simd_loop(src_ptr: i64, dst_ptr: i64, simd_end: i64, is_url: bool) -> i64 {
    let stbl = g_b64_simd_tbl
    let shuf_in = __mem.load_u8x32(stbl, 0)
    let off_lut = __mem.load_u8x32(stbl, if is_url { 64 } else { 32 })
    let m63 = i32x8.splat(63)
    let v51 = u8x32.splat(51)
    let v26 = u8x32.splat(26)
    let v13 = u8x32.splat(13)
    let v0  = u8x32.zero()

    var i: i64 = 0
    var o: i64 = 0
    while i <= simd_end {
        let lo16 = __mem.load_u8x16(src_ptr + i, 0)
        let hi16 = __mem.load_u8x16(src_ptr + i, 12)
        let w = lo16.concat(hi16).shuffle(shuf_in).as_i32x8()
        let s0 = w.shr(18)
        let s1 = (w.shr(12) & m63).shl(8)
        let s2 = (w.shr(6) & m63).shl(16)
        let s3 = (w & m63).shl(24)
        let idx = (s0 | s1 | s2 | s3).as_u8x32()
        let r = idx.sat_sub(v51) + idx.lt(v26).select(v13, v0)
        let ascii = idx + off_lut.shuffle(r)
        __mem.store_u8x32(dst_ptr + o, ascii)
        i += 24
        o += 32
    }
    i
}

@hot
fn b64_encode_raw(src_ptr: i64, n: i64, is_url: bool, padded: bool) -> str {
    if n <= 0 { return str.slice("", 0, 0) }
    ensure_b64_luts()
    let lut12 = if is_url { g_b64_enc12_url } else { g_b64_enc12_std }
    let tbl_ptr = __mem.ptr_of(if is_url { B64_URL } else { B64_STD })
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
    let out_len = full * 4 + tail_len
    let dst_ptr = grace_alloc(out_len + 1)

    var i: i64 = 0
    var o: i64 = 0
    // Align destination pointer to 64-byte cache line for large x64 ZMM stores:
    // `grace_alloc` returns `base + 16`; 36 input bytes -> 48 output bytes reaches `base + 64`.
    if ARCH_X64 != 0 && n >= 256 && (dst_ptr & 63) == 16 {
        while i < 36 {
            let raw = __cpu.bswap64(__mem.load_i64(src_ptr + i))
            let p0 = __mem.load_u16(lut12 + (((raw >> 52) & 4095) << 1))
            let p1 = __mem.load_u16(lut12 + (((raw >> 40) & 4095) << 1))
            let p2 = __mem.load_u16(lut12 + (((raw >> 28) & 4095) << 1))
            let p3 = __mem.load_u16(lut12 + (((raw >> 16) & 4095) << 1))
            __mem.store_i64(dst_ptr + o, p0 | (p1 << 16) | (p2 << 32) | (p3 << 48))
            i += 6
            o += 8
        }
    }
    // Hardware SIMD fast loop: AVX-512 VBMI / AVX2 on x64, NEON ld3+tbl4+st4 on ARM64!
    if ARCH_X64 != 0 || ARCH_ARM64 != 0 {
        let rem_n = n - i
        if rem_n >= 28 {
            let done_i = rt_b64_encode_fast(src_ptr + i, dst_ptr + o, rem_n, g_b64_simd_tbl, is_url)
            i += done_i
            o += (done_i / 3) * 4
        }
    } else if n >= 28 {
        i = b64_encode_simd_loop(src_ptr, dst_ptr, n - 28, is_url)
        o = (i / 3) * 4
    }
    let fast_end = n - 8
    while i <= fast_end {
        let raw = __cpu.bswap64(__mem.load_i64(src_ptr + i))
        let p0 = __mem.load_u16(lut12 + (((raw >> 52) & 4095) << 1))
        let p1 = __mem.load_u16(lut12 + (((raw >> 40) & 4095) << 1))
        let p2 = __mem.load_u16(lut12 + (((raw >> 28) & 4095) << 1))
        let p3 = __mem.load_u16(lut12 + (((raw >> 16) & 4095) << 1))
        __mem.store_i64(dst_ptr + o, p0 | (p1 << 16) | (p2 << 32) | (p3 << 48))
        i += 6
        o += 8
    }
    while i + 3 <= n {
        let v = (__mem.load_u8(src_ptr + i) << 16) |
                (__mem.load_u8(src_ptr + i + 1) << 8) |
                __mem.load_u8(src_ptr + i + 2)
        let p0 = __mem.load_u16(lut12 + (((v >> 12) & 4095) << 1))
        let p1 = __mem.load_u16(lut12 + ((v & 4095) << 1))
        __mem.store_u32(dst_ptr + o, p0 | (p1 << 16))
        i += 3
        o += 4
    }
    if rem == 1 {
        let b0 = __mem.load_u8(src_ptr + i)
        __mem.store_u8(dst_ptr + o, __mem.load_u8(tbl_ptr, (b0 >> 2) & 63))
        __mem.store_u8(dst_ptr + o + 1, __mem.load_u8(tbl_ptr, (b0 & 3) << 4))
        if padded {
            __mem.store_u8(dst_ptr + o + 2, 61)
            __mem.store_u8(dst_ptr + o + 3, 61)
        }
    } else if rem == 2 {
        let b0 = __mem.load_u8(src_ptr + i)
        let b1 = __mem.load_u8(src_ptr + i + 1)
        __mem.store_u8(dst_ptr + o, __mem.load_u8(tbl_ptr, (b0 >> 2) & 63))
        __mem.store_u8(dst_ptr + o + 1, __mem.load_u8(tbl_ptr, ((b0 & 3) << 4) | ((b1 >> 4) & 15)))
        __mem.store_u8(dst_ptr + o + 2, __mem.load_u8(tbl_ptr, (b1 & 15) << 2))
        if padded {
            __mem.store_u8(dst_ptr + o + 3, 61)
        }
    }
    __mem.store_u8(dst_ptr, out_len, 0)
    if out_len > 32 { rt_str_cache_put(dst_ptr, out_len) }
    __mem.str_from_ptr(dst_ptr)
}

@hot
fn b64_decode_simd_loop(src_ptr: i64, dst_ptr: i64, simd_end: i64, is_url: bool) -> i64 {
    let dtbl = g_b64_dec_simd_tbl
    let lo_lut     = __mem.load_u8x16(dtbl, 0)
    let hi_lut     = __mem.load_u8x16(dtbl, if is_url { 32 } else { 16 })
    let hi_off_lut = __mem.load_u8x16(dtbl, if is_url { 64 } else { 48 })
    let shuf_pack  = __mem.load_u8x16(dtbl, 80)

    let v0f        = u8x16.splat(15)
    let v0         = u8x16.zero()
    let v_spec     = u8x16.splat(if is_url { 95 } else { 47 })
    let v_spec_adj = u8x16.splat(if is_url { 33 } else { 253 })
    let m_3f       = i32x4.splat(0x0000003F)
    let m_03       = i32x4.splat(0x00000003)
    let m_0f00     = i32x4.splat(0x00000F00)

    var i: i64 = 0
    var o: i64 = 0
    // Zero-spill 11-constant Muła-Lemire SIMD decode (16 chars -> 12 bytes/iter!)
    while i <= simd_end {
        let inp = __mem.load_u8x16(src_ptr + i, 0)
        let hi  = inp.as_i32x4().shr(4).as_u8x16() & v0f
        let ok  = lo_lut.shuffle(inp & v0f) & hi_lut.shuffle(hi)
        if ok.eq(v0).any() {
            return i
        }
        let sv = (inp + hi_off_lut.shuffle(hi) + inp.eq(v_spec).select(v_spec_adj, v0)).as_i32x4()
        let pk = ((sv & m_3f).shl(2)) |
                 (sv.shr(12) & m_03) |
                 ((sv & m_0f00).shl(4)) |
                 (sv.shr(10) & m_0f00) |
                 ((sv.shr(16) & m_03).shl(22)) |
                 (sv.shr(24).shl(16))
        __mem.store_u8x16(dst_ptr + o, pk.as_u8x16().shuffle(shuf_pack))
        i += 16
        o += 12
    }
    i
}

@hot
fn b64_decode_raw(s: str, is_url: bool) -> Bytes {
    let n = str.len(s)
    if n == 0 { return Bytes.new() }
    ensure_b64_luts()
    let lut = if is_url { g_b64_dec_url } else { g_b64_dec_std }
    let d4 = if is_url { g_b64_d4_url } else { g_b64_d4_std }
    let d0 = d4
    let d1 = d4 + 1024
    let d2 = d4 + 2048
    let d3 = d4 + 3072
    let src_ptr = __mem.ptr_of(s)
    let out_cap = ((n * 6) >> 3) + 16
    var out = Bytes.with_capacity(out_cap)
    let out_hdr = __mem.ptr_of(out)
    let dst_ptr = __mem.load_i64(out_hdr, 0)

    var i: i64 = 0
    var o: i64 = 0
    // Hardware SIMD fast loop: AVX-512 VBMI / AVX2 on x64, NEON ld4+tbl4/tbx1+st3 on ARM64!
    if ARCH_X64 != 0 || ARCH_ARM64 != 0 {
        if n >= 36 {
            i = rt_b64_decode_fast(src_ptr, dst_ptr, n, g_b64_dec_avx2_tbl, is_url)
            o = (i >> 2) * 3
        }
    } else if n >= 20 {
        i = b64_decode_simd_loop(src_ptr, dst_ptr, n - 20, is_url)
        o = (i >> 2) * 3
    }
    // Fast 8-char -> 6-byte 4-LUT pre-shifted decode tail
    let fast_end = n - 8
    while i <= fast_end {
        let q = __mem.load_i64(src_ptr + i)
        let w0 = __mem.load_u32(d0 + ((q & 255) << 2)) |
                 __mem.load_u32(d1 + (((q >> 8) & 255) << 2)) |
                 __mem.load_u32(d2 + (((q >> 16) & 255) << 2)) |
                 __mem.load_u32(d3 + (((q >> 24) & 255) << 2))
        let w1 = __mem.load_u32(d0 + (((q >> 32) & 255) << 2)) |
                 __mem.load_u32(d1 + (((q >> 40) & 255) << 2)) |
                 __mem.load_u32(d2 + (((q >> 48) & 255) << 2)) |
                 __mem.load_u32(d3 + (((q >> 56) & 255) << 2))
        if ((w0 | w1) & 0x80000000) != 0 {
            if __mem.load_u8(src_ptr + i + 7) == 61 { break }
            return out
        }
        __mem.store_i64(dst_ptr + o, w0 | (w1 << 24))
        i += 8
        o += 6
    }

    var acc: i64 = 0
    var pending: i64 = 0
    var pad: i64 = 0
    while i < n {
        let ch = __mem.load_u8(src_ptr + i)
        if ch == 61 {
            pad += 1
        } else {
            let digit = __mem.load_u8(lut + ch)
            if pad != 0 || digit >= 64 {
                return out
            }
            acc = (acc << 6) | digit
            pending += 6
            if pending >= 8 {
                pending -= 8
                __mem.store_u8(dst_ptr + o, (acc >> pending) & 255)
                o += 1
            }
        }
        i += 1
    }

    if pending >= 6 || pad >= 4 || (pad > 0 && (n & 3) != 0) {
        return out
    }
    __mem.store_i64(out_hdr, 8, o)
    out
}

/// Encodes `b` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).
pub fn base64_encode_bytes(b: Bytes) -> str {
    let n = b.len()
    if n <= 0 { return str.slice("", 0, 0) }
    b64_encode_raw(__mem.load_i64(__mem.ptr_of(b), 0), n, false, true)
}

/// Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).
pub fn base64_encode_str(s: str) -> str {
    let n = str.len(s)
    if n <= 0 { return str.slice("", 0, 0) }
    b64_encode_raw(__mem.ptr_of(s), n, false, true)
}

/// Decodes padded or unpadded Base64 with the standard or URL-safe alphabet.
/// Returns empty `Bytes` on invalid input.
pub fn base64_decode(s: str) -> Bytes {
    b64_decode_raw(s, false)
}

/// Encodes `b` with RFC 4648 Base64URL (`-_` alphabet, unpadded).
pub fn base64url_encode_bytes(b: Bytes) -> str {
    let n = b.len()
    if n <= 0 { return str.slice("", 0, 0) }
    b64_encode_raw(__mem.load_i64(__mem.ptr_of(b), 0), n, true, false)
}

/// Encodes UTF-8 bytes of `s` with RFC 4648 Base64URL (`-_` alphabet, unpadded).
pub fn base64url_encode_str(s: str) -> str {
    let n = str.len(s)
    if n <= 0 { return str.slice("", 0, 0) }
    b64_encode_raw(__mem.ptr_of(s), n, true, false)
}

/// Decodes RFC 4648 Base64URL (`-_` alphabet, accepts both padded & unpadded).
/// Returns empty `Bytes` on invalid input.
pub fn base64url_decode(s: str) -> Bytes {
    b64_decode_raw(s, true)
}

// ===========================================================================
// 4. RFC 4648 §6 Base32 Codec
// ===========================================================================

/// Encodes `b` with RFC 4648 standard Base32 (`A-Z`, `2-7`, `=` padded).
pub fn base32_encode_bytes(b: Bytes) -> str {
    let n = b.len()
    if n <= 0 { return str.slice("", 0, 0) }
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
