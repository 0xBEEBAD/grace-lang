//! Grace Cryptographic Primitives (`std.crypto`).
//!
//! Verified against official NIST FIPS 180-4, RFC 4231, and RFC 8439 test vectors:
//! - SHA-256 (unrolled 64-round compression + optional SHA-NI hardware acceleration)
//! - HMAC-SHA256 (RFC 2104 / RFC 4231)
//! - ChaCha20 (RFC 8439 stream cipher, auto-vectorized)
//! - Constant-time byte/string equality (`ct_eq_bytes`, `ct_eq_str`)

/// Computes the 64-character lowercase hex SHA-256 digest of `s`.
pub fn sha256_str(s: str) -> str {
    __rt.crypto_sha256_str(s)
}

/// Computes the 64-character lowercase hex SHA-256 digest of `b`.
pub fn sha256_bytes(b: Bytes) -> str {
    __rt.crypto_sha256_bytes(b)
}

/// Computes the 32-byte raw SHA-256 digest of `b` into an owned `Bytes` buffer.
pub fn sha256_raw(b: Bytes) -> Bytes {
    __rt.crypto_sha256_raw(b)
}

/// Computes the 64-character lowercase hex HMAC-SHA256 of `msg` with `key`.
pub fn hmac_sha256_str(key: str, msg: str) -> str {
    __rt.crypto_hmac_sha256_str(key, msg)
}

/// Applies RFC 8439 ChaCha20 XOR stream cipher to `data` in place given
/// 32-byte `key`, 12-byte `nonce`, and initial 32-bit block `counter`.
pub fn chacha20_xor(mut data: Bytes, key: Bytes, nonce: Bytes, counter: i64) {
    __rt.crypto_chacha20_xor(data, key, nonce, counter)
}

/// Constant-time equality comparison over two `Bytes` buffers (no timing side channel).
pub fn ct_eq_bytes(a: Bytes, b: Bytes) -> bool {
    __rt.crypto_ct_eq_bytes(a, b)
}

/// Constant-time equality comparison over two strings.
pub fn ct_eq_str(a: str, b: str) -> bool {
    __rt.crypto_ct_eq_str(a, b)
}
