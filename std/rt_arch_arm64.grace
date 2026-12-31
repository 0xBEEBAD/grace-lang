use std.simd.{u8x16, i32x4}

pub const ARCH_ARM64: i64 = 1
pub const ARCH_X64: i64 = 0

pub fn rt_sha256_has_hw(regs_ptr: i64) -> bool {
    let _ = regs_ptr
    false
}

/// Hardware ARMv8 Crypto Extensions SHA-256 multi-block compression
/// (`SHA256H`, `SHA256H2`, `SHA256SU0`, `SHA256SU1` — 4 rounds per step).
@hot
pub fn rt_sha256_compress_blocks_hw(
    st_ptr: i64,
    data_ptr: i64,
    nblocks: i64,
    k32_ptr: i64,
    shuf_ptr: i64,
    tmp_ptr: i64,
) {
    let _ = shuf_ptr
    // Per-dword big-endian byte swap: [3,2,1,0, 7,6,5,4, 11,10,9,8, 15,14,13,12]
    __mem.store_i64(tmp_ptr, 0, 0x0405060700010203)
    __mem.store_i64(tmp_ptr, 8, 0x0C0D0E0F08090A0B)
    let bswap = __mem.load_u8x16(tmp_ptr, 0)

    var abcd = __mem.load_i32x4(st_ptr, 0)
    var efgh = __mem.load_i32x4(st_ptr, 16)

    var p = data_ptr
    let end = data_ptr + (nblocks << 6)
    while p < end {
        __mem.prefetch(p + 512)
        let abcd_save = abcd
        let efgh_save = efgh

        var m0 = __mem.load_u8x16(p, 0).shuffle(bswap).as_i32x4()
        var m1 = __mem.load_u8x16(p, 16).shuffle(bswap).as_i32x4()
        var m2 = __mem.load_u8x16(p, 32).shuffle(bswap).as_i32x4()
        var m3 = __mem.load_u8x16(p, 48).shuffle(bswap).as_i32x4()

        // Rounds 0..3
        var wk = m0 + __mem.load_i32x4(k32_ptr, 0)
        var t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m0 = __cpu.arm64_sha256su0(m0, m1)

        // Rounds 4..7
        wk = m1 + __mem.load_i32x4(k32_ptr, 16)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m0 = __cpu.arm64_sha256su1(m0, m2, m3)
        m1 = __cpu.arm64_sha256su0(m1, m2)

        // Rounds 8..11
        wk = m2 + __mem.load_i32x4(k32_ptr, 32)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m1 = __cpu.arm64_sha256su1(m1, m3, m0)
        m2 = __cpu.arm64_sha256su0(m2, m3)

        // Rounds 12..15
        wk = m3 + __mem.load_i32x4(k32_ptr, 48)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m2 = __cpu.arm64_sha256su1(m2, m0, m1)
        m3 = __cpu.arm64_sha256su0(m3, m0)

        // Rounds 16..19
        wk = m0 + __mem.load_i32x4(k32_ptr, 64)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m3 = __cpu.arm64_sha256su1(m3, m1, m2)
        m0 = __cpu.arm64_sha256su0(m0, m1)

        // Rounds 20..23
        wk = m1 + __mem.load_i32x4(k32_ptr, 80)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m0 = __cpu.arm64_sha256su1(m0, m2, m3)
        m1 = __cpu.arm64_sha256su0(m1, m2)

        // Rounds 24..27
        wk = m2 + __mem.load_i32x4(k32_ptr, 96)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m1 = __cpu.arm64_sha256su1(m1, m3, m0)
        m2 = __cpu.arm64_sha256su0(m2, m3)

        // Rounds 28..31
        wk = m3 + __mem.load_i32x4(k32_ptr, 112)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m2 = __cpu.arm64_sha256su1(m2, m0, m1)
        m3 = __cpu.arm64_sha256su0(m3, m0)

        // Rounds 32..35
        wk = m0 + __mem.load_i32x4(k32_ptr, 128)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m3 = __cpu.arm64_sha256su1(m3, m1, m2)
        m0 = __cpu.arm64_sha256su0(m0, m1)

        // Rounds 36..39
        wk = m1 + __mem.load_i32x4(k32_ptr, 144)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m0 = __cpu.arm64_sha256su1(m0, m2, m3)
        m1 = __cpu.arm64_sha256su0(m1, m2)

        // Rounds 40..43
        wk = m2 + __mem.load_i32x4(k32_ptr, 160)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m1 = __cpu.arm64_sha256su1(m1, m3, m0)
        m2 = __cpu.arm64_sha256su0(m2, m3)

        // Rounds 44..47
        wk = m3 + __mem.load_i32x4(k32_ptr, 176)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m2 = __cpu.arm64_sha256su1(m2, m0, m1)
        m3 = __cpu.arm64_sha256su0(m3, m0)

        // Rounds 48..51
        wk = m0 + __mem.load_i32x4(k32_ptr, 192)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)
        m3 = __cpu.arm64_sha256su1(m3, m1, m2)

        // Rounds 52..55
        wk = m1 + __mem.load_i32x4(k32_ptr, 208)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)

        // Rounds 56..59
        wk = m2 + __mem.load_i32x4(k32_ptr, 224)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)

        // Rounds 60..63
        wk = m3 + __mem.load_i32x4(k32_ptr, 240)
        t = abcd
        abcd = __cpu.arm64_sha256h(abcd, efgh, wk)
        efgh = __cpu.arm64_sha256h2(efgh, t, wk)

        abcd = abcd + abcd_save
        efgh = efgh + efgh_save
        p += 64
    }

    __mem.store_i32x4(st_ptr, 0, abcd)
    __mem.store_i32x4(st_ptr, 16, efgh)
}

pub fn rt_crc32c_has_vpclmul() -> bool {
    false
}

pub fn rt_x64_has_pclmul() -> bool {
    false
}

pub fn rt_x64_has_aes_gcm() -> bool {
    false
}

pub fn rt_crc32c_vpclmul(crc: i64, ptr: i64, len: i64) -> i64 {
    let _ = ptr; let _ = len
    crc
}

pub fn rt_b64_encode_avx2(src_ptr: i64, dst_ptr: i64, simd_end: i64, stbl: i64, is_url: bool) -> i64 {
    let _ = src_ptr; let _ = dst_ptr; let _ = simd_end; let _ = stbl; let _ = is_url
    0
}

pub fn rt_b64_decode_avx2(src_ptr: i64, dst_ptr: i64, simd_end: i64, dtbl: i64, is_url: bool) -> i64 {
    let _ = src_ptr; let _ = dst_ptr; let _ = simd_end; let _ = dtbl; let _ = is_url
    0
}

@hot
pub fn rt_b64_encode_fast(src_ptr: i64, dst_ptr: i64, n: i64, stbl: i64, is_url: bool) -> i64 {
    let _ = stbl
    if n < 48 { return 0 }
    if is_url {
        __cpu.arm64_b64_encode_neon(src_ptr, dst_ptr, n, 1)
    } else {
        __cpu.arm64_b64_encode_neon(src_ptr, dst_ptr, n, 0)
    }
}

@hot
pub fn rt_b64_decode_fast(src_ptr: i64, dst_ptr: i64, n: i64, dtbl: i64, is_url: bool) -> i64 {
    let _ = dtbl
    if n < 64 { return 0 }
    if is_url {
        __cpu.arm64_b64_decode_neon(src_ptr, dst_ptr, n, 1)
    } else {
        __cpu.arm64_b64_decode_neon(src_ptr, dst_ptr, n, 0)
    }
}
