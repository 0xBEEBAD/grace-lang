//! Grace Non-Cryptographic & Keyed Hashing (`std.hash`).
//!
//! - `wyhash`: ultra-fast 64-bit hash (>20 GB/s on x86_64) for trusted data & hash tables
//! - `crc32c`: hardware SSE4.2 `_mm_crc32_u64` Castagnoli CRC-32C checksum
//! - `siphash13`: keyed SipHash-1-3 for HashDoS-resistant untrusted keys
//! - `fnv1a`: simple deterministic 64-bit FNV-1a hash

/// Computes a fast 64-bit WyHash over `b` with `seed`.
pub fn wyhash_bytes(b: Bytes, seed: i64) -> i64 {
    __rt.hash_wyhash_bytes(b, seed)
}

/// Computes a fast 64-bit WyHash over UTF-8 string `s` with `seed`.
pub fn wyhash_str(s: str, seed: i64) -> i64 {
    __rt.hash_wyhash_str(s, seed)
}

/// Mixes a single 64-bit integer with a 128-bit WyHash multiply-xor avalanche.
pub fn wyhash_u64(x: i64, seed: i64) -> i64 {
    __rt.hash_wyhash_u64(x, seed)
}

/// Hardware-accelerated SSE4.2 Castagnoli CRC-32C checksum over `b`.
pub fn crc32c_bytes(b: Bytes) -> i64 {
    __rt.hash_crc32c_bytes(b)
}

/// Hardware-accelerated SSE4.2 Castagnoli CRC-32C checksum over UTF-8 string `s`.
pub fn crc32c_str(s: str) -> i64 {
    __rt.hash_crc32c_str(s)
}

/// Keyed SipHash-1-3 over `b` (resistant to hash-flooding DoS attacks).
pub fn siphash13_bytes(b: Bytes, k0: i64, k1: i64) -> i64 {
    __rt.hash_siphash13_bytes(b, k0, k1)
}

/// Deterministic 64-bit FNV-1a hash over `b`.
pub fn fnv1a_bytes(b: Bytes) -> i64 {
    __rt.hash_fnv1a_bytes(b)
}
