pub const ARCH_ARM64: i64 = 0
pub const ARCH_X64: i64 = 0

pub fn rt_sha256_has_hw(regs_ptr: i64) -> bool {
    let _ = regs_ptr
    false
}

pub fn rt_sha256_compress_blocks_hw(
    st_ptr: i64,
    data_ptr: i64,
    nblocks: i64,
    k32_ptr: i64,
    shuf_ptr: i64,
    tmp_ptr: i64,
) {
    let _ = st_ptr; let _ = data_ptr; let _ = nblocks
    let _ = k32_ptr; let _ = shuf_ptr; let _ = tmp_ptr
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

pub fn rt_b64_encode_fast(src_ptr: i64, dst_ptr: i64, n: i64, stbl: i64, is_url: bool) -> i64 {
    let _ = src_ptr; let _ = dst_ptr; let _ = n; let _ = stbl; let _ = is_url
    0
}

pub fn rt_b64_decode_fast(src_ptr: i64, dst_ptr: i64, n: i64, dtbl: i64, is_url: bool) -> i64 {
    let _ = src_ptr; let _ = dst_ptr; let _ = n; let _ = dtbl; let _ = is_url
    0
}
