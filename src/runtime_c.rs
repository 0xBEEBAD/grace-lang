//! Modular high-performance native C/SIMD runtime linked into LLVM-compiled Grace binaries.
//!
//! Compiled with `clang -O3 -march=x86-64-v3 -ffunction-sections -fdata-sections -Wl,--gc-sections`
//! so unused stdlib kernels are completely dead-stripped (keeping minimal binaries ~14 KiB)
//! while used stdlib APIs get SSE2/SSE4.2/AVX2/SHA-NI hardware acceleration!

pub const GRACE_RUNTIME_CORE_C: &str = include_str!("runtime/core.c");
pub const GRACE_RUNTIME_SWISSTABLE_C: &str = include_str!("runtime/swisstable.c");
pub const GRACE_RUNTIME_SORT_CRYPTO_ENC_C: &str = include_str!("runtime/sort_crypto_enc.c");
pub const GRACE_RUNTIME_TEXT_JSON_SYS_C: &str = include_str!("runtime/text_json_sys.c");
pub const GRACE_RUNTIME_WEB_HTTP_C: &str = include_str!("runtime/web_http.c");

pub fn full_runtime_c() -> String {
    let mut s = String::with_capacity(
        GRACE_RUNTIME_CORE_C.len()
            + GRACE_RUNTIME_SWISSTABLE_C.len()
            + GRACE_RUNTIME_SORT_CRYPTO_ENC_C.len()
            + GRACE_RUNTIME_TEXT_JSON_SYS_C.len()
            + GRACE_RUNTIME_WEB_HTTP_C.len()
            + 64,
    );
    s.push_str(GRACE_RUNTIME_CORE_C);
    s.push('\n');
    s.push_str(GRACE_RUNTIME_SWISSTABLE_C);
    s.push('\n');
    s.push_str(GRACE_RUNTIME_SORT_CRYPTO_ENC_C);
    s.push('\n');
    s.push_str(GRACE_RUNTIME_TEXT_JSON_SYS_C);
    s.push('\n');
    s.push_str(GRACE_RUNTIME_WEB_HTTP_C);
    s
}
