//! Grace Zero-Dependency Cryptographic Suite (`std.crypto`).
//!
//! Combines hardware-accelerated symmetric/hash kernels (SHA-NI / ARMv8 SHA2,
//! AVX2 8-block ChaCha20, AES-NI + PCLMULQDQ AES-GCM, OS CSPRNG) with
//! 100% pure-Grace constant-time asymmetric & AEAD cryptography:
//! - SHA-256, SHA-384, SHA-512 (FIPS 180-4) & SHA-1 (RFC 6455 WebSocket handshake)
//! - HMAC-SHA256 / SHA384 / SHA512 (RFC 2104 / RFC 4231)
//! - HKDF-SHA256 / SHA384 (RFC 5869) & TLS 1.3 `HKDF-Expand-Label` (RFC 8446)
//! - ChaCha20, Poly1305 & ChaCha20-Poly1305 AEAD (RFC 8439)
//! - AES-128-GCM & AES-256-GCM AEAD (NIST SP 800-38D)
//! - X25519 Curve25519 ECDH (RFC 7748, 5x51-bit constant-time Montgomery ladder)
//! - Ed25519 Sign & Verify (RFC 8032)
//! - NIST P-256 (`secp256r1`) ECDHE + ECDSA-SHA256 Sign & Verify
//! - NIST P-384 (`secp384r1`) ECDSA-SHA384 Verify
//! - RSA (1024..4096-bit) RSASSA-PKCS1-v1_5 & RSASSA-PSS Verify (RFC 8017)

use std.bits
use std.str
use std.enc
use std.crypto_pure.{blake3_raw as pure_blake3_raw, blake3_bytes as pure_blake3_bytes, blake3_str as pure_blake3_str}

// ===========================================================================
// 1. OS CSPRNG, Hashing, HMAC, Constant-Time Comparison, AES-GCM & ChaCha20
// ===========================================================================

/// Returns `n` cryptographically secure random bytes from the OS CSPRNG
/// (`getrandom` on Linux, `arc4random_buf` on macOS/BSD, `RtlGenRandom` on Windows).
pub fn random_bytes(n: i64) -> Bytes {
    __rt.crypto_random_bytes(n)
}

/// Fills `b` in place with cryptographically secure random bytes.
pub fn fill_random(mut b: Bytes) {
    __rt.crypto_fill_random(b)
}

/// Computes the 64-character lowercase hex SHA-256 digest of `s`.
pub fn sha256_str(s: str) -> str {
    __rt.crypto_sha256_str(s)
}

/// Computes the 32-byte raw BLAKE3-256 digest of `b`.
pub fn blake3_raw(b: Bytes) -> Bytes {
    pure_blake3_raw(b)
}

/// Computes the 64-character lowercase hex BLAKE3-256 digest of `b`.
pub fn blake3_bytes(b: Bytes) -> str {
    pure_blake3_bytes(b)
}

/// Computes the 64-character lowercase hex BLAKE3-256 digest of `s`.
pub fn blake3_str(s: str) -> str {
    pure_blake3_str(s)
}

/// Computes the 64-character lowercase hex SHA-256 digest of `b`.
pub fn sha256_bytes(b: Bytes) -> str {
    __rt.crypto_sha256_bytes(b)
}

/// Computes the 32-byte raw SHA-256 digest of `b` into an owned `Bytes` buffer.
pub fn sha256_raw(b: Bytes) -> Bytes {
    __rt.crypto_sha256_raw(b)
}

/// Computes the 48-byte raw SHA-384 digest of `b`.
pub fn sha384_raw(b: Bytes) -> Bytes {
    __rt.crypto_sha384_raw(b)
}

/// Computes the 96-character lowercase hex SHA-384 digest of `b`.
pub fn sha384_bytes(b: Bytes) -> str {
    __rt.crypto_sha384_bytes(b)
}

/// Computes the 64-byte raw SHA-512 digest of `b`.
pub fn sha512_raw(b: Bytes) -> Bytes {
    __rt.crypto_sha512_raw(b)
}

/// Computes the 128-character lowercase hex SHA-512 digest of `b`.
pub fn sha512_bytes(b: Bytes) -> str {
    __rt.crypto_sha512_bytes(b)
}

/// Computes the 20-byte raw SHA-1 digest of `b` (for RFC 6455 WebSocket `Sec-WebSocket-Accept`).
pub fn sha1_raw(b: Bytes) -> Bytes {
    __rt.crypto_sha1_raw(b)
}

/// Computes the 64-character lowercase hex HMAC-SHA256 of `msg` with `key`.
pub fn hmac_sha256_str(key: str, msg: str) -> str {
    __rt.crypto_hmac_sha256_str(key, msg)
}

/// Computes the 32-byte raw HMAC-SHA256 of `msg` with `key`.
pub fn hmac_sha256_raw(key: Bytes, msg: Bytes) -> Bytes {
    __rt.crypto_hmac_sha256_raw(key, msg)
}

/// Computes the 48-byte raw HMAC-SHA384 of `msg` with `key`.
pub fn hmac_sha384_raw(key: Bytes, msg: Bytes) -> Bytes {
    __rt.crypto_hmac_sha384_raw(key, msg)
}

/// Computes the 64-byte raw HMAC-SHA512 of `msg` with `key`.
pub fn hmac_sha512_raw(key: Bytes, msg: Bytes) -> Bytes {
    __rt.crypto_hmac_sha512_raw(key, msg)
}

/// Computes a single 64-byte RFC 8439 ChaCha20 keystream block.
pub fn chacha20_block(key: Bytes, nonce: Bytes, counter: i64) -> Bytes {
    __rt.crypto_chacha20_block(key, nonce, counter)
}

/// Applies RFC 8439 ChaCha20 XOR stream cipher to `data` in place given
/// 32-byte `key`, 12-byte `nonce`, and initial 32-bit block `counter`.
pub fn chacha20_xor(mut data: Bytes, key: Bytes, nonce: Bytes, counter: i64) {
    __rt.crypto_chacha20_xor(data, key, nonce, counter)
}

/// Encrypts `pt` with AES-128-GCM (16B key) or AES-256-GCM (32B key) and 12B `nonce`,
/// returning `ciphertext || tag(16)`. Uses VAES + VPCLMULQDQ / AES-NI + PCLMULQDQ when available.
pub fn aes_gcm_seal(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes) -> Bytes {
    __rt.crypto_aes_gcm_seal(key, nonce, aad, pt)
}

/// Zero-allocation AES-128/256-GCM seal into pre-allocated `out` (`ciphertext || tag(16)`).
pub fn aes_gcm_seal_into(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes, mut out: Bytes) {
    __rt.crypto_aes_gcm_seal_into(key, nonce, aad, pt, out)
}

/// Decrypts & verifies `ct_and_tag` with AES-128/256-GCM into `out`. Returns `true` iff valid.
pub fn aes_gcm_open_into(key: Bytes, nonce: Bytes, aad: Bytes, ct_and_tag: Bytes, mut out: Bytes) -> bool {
    __rt.crypto_aes_gcm_open_into(key, nonce, aad, ct_and_tag, out)
}

/// Constant-time equality comparison over two `Bytes` buffers (no timing side channel).
pub fn ct_eq_bytes(a: Bytes, b: Bytes) -> bool {
    __rt.crypto_ct_eq_bytes(a, b)
}

/// Constant-time equality comparison over two strings.
pub fn ct_eq_str(a: str, b: str) -> bool {
    __rt.crypto_ct_eq_str(a, b)
}

// ===========================================================================
// 2. Pure-Grace HKDF (RFC 5869) & TLS 1.3 HKDF-Expand-Label (RFC 8446 §7.1)
// ===========================================================================

/// Computes `HKDF-Extract` using SHA-256 (`hash_len = 32`) or SHA-384 (`hash_len = 48`).
pub fn hkdf_extract(hash_len: i64, salt: Bytes, ikm: Bytes) -> Bytes {
    if salt.len() == 0 {
        let z = Bytes.zeroed(hash_len)
        if hash_len == 48 { return hmac_sha384_raw(z, ikm) }
        return hmac_sha256_raw(z, ikm)
    }
    if hash_len == 48 { return hmac_sha384_raw(salt, ikm) }
    hmac_sha256_raw(salt, ikm)
}

/// Computes `HKDF-Expand` using SHA-256 (`hash_len = 32`) or SHA-384 (`hash_len = 48`).
pub fn hkdf_expand(hash_len: i64, prk: Bytes, info: Bytes, out_len: i64) -> Bytes {
    var out = Bytes.with_capacity(out_len)
    var prev = Bytes.new()
    var counter: i64 = 1
    var msg = Bytes.with_capacity(hash_len + info.len() + 1)
    while out.len() < out_len {
        msg.clear()
        msg.push_bytes(prev)
        msg.push_bytes(info)
        msg.push(counter)
        var t = Bytes.new()
        if hash_len == 48 { t = hmac_sha384_raw(prk, msg) }
        else { t = hmac_sha256_raw(prk, msg) }
        let need = out_len - out.len()
        var take_n = t.len()
        if take_n > need { take_n = need }
        out.push_bytes_slice(t, 0, take_n)
        prev = t
        counter += 1
    }
    out
}

/// Computes TLS 1.3 `HKDF-Expand-Label(Secret, "tls13 " + label, Context, Length)`.
pub fn hkdf_expand_label(hash_len: i64, secret: Bytes, label: str, context: Bytes, out_len: i64) -> Bytes {
    let llen = str.len(label)
    let clen = context.len()
    if out_len <= hash_len {
        var msg = Bytes.with_capacity(11 + llen + clen)
        msg.push_u16_be(out_len)
        msg.push(6 + llen)
        msg.push_str("tls13 ")
        msg.push_str(label)
        msg.push(clen)
        if clen > 0 { msg.push_bytes(context) }
        msg.push(1)
        if out_len == hash_len {
            if hash_len == 48 { return hmac_sha384_raw(secret, msg) }
            return hmac_sha256_raw(secret, msg)
        }
        var out = Bytes.with_capacity(out_len)
        if hash_len == 48 {
            let t = hmac_sha384_raw(secret, msg)
            out.push_bytes_slice(t, 0, out_len)
        } else {
            let t = hmac_sha256_raw(secret, msg)
            out.push_bytes_slice(t, 0, out_len)
        }
        return out
    }
    var hkdf_label = Bytes.with_capacity(10 + llen + clen)
    hkdf_label.push_u16_be(out_len)
    hkdf_label.push(6 + llen)
    hkdf_label.push_str("tls13 ")
    hkdf_label.push_str(label)
    hkdf_label.push(clen)
    if clen > 0 { hkdf_label.push_bytes(context) }
    hkdf_expand(hash_len, secret, hkdf_label, out_len)
}

// ===========================================================================
// 3. Pure-Grace Poly1305 & ChaCha20-Poly1305 AEAD (RFC 8439)
// ===========================================================================

/// Computes the 16-byte RFC 8439 Poly1305 MAC over `msg` using 32-byte one-time `key`.
pub fn poly1305_mac(key: Bytes, msg: Bytes) -> Bytes {
    let t0 = key.read_u32_le(0) & 0x0fffffff
    let t1 = key.read_u32_le(4) & 0x0ffffffc
    let t2 = key.read_u32_le(8) & 0x0ffffffc
    let t3 = key.read_u32_le(12) & 0x0ffffffc

    let r0 = t0 & 0x3ffffff
    let r1 = ((t0 >> 26) | (t1 << 6)) & 0x3ffffff
    let r2 = ((t1 >> 20) | (t2 << 12)) & 0x3ffffff
    let r3 = ((t2 >> 14) | (t3 << 18)) & 0x3ffffff
    let r4 = (t3 >> 8) & 0x3ffffff

    let s1 = r1 * 5
    let s2 = r2 * 5
    let s3 = r3 * 5
    let s4 = r4 * 5

    var h0: i64 = 0
    var h1: i64 = 0
    var h2: i64 = 0
    var h3: i64 = 0
    var h4: i64 = 0

    let n = msg.len()
    var off: i64 = 0
    var blk = Bytes.zeroed(16)
    while off < n {
        let rem = n - off
        var m0: i64 = 0
        var m1: i64 = 0
        var m2: i64 = 0
        var m3: i64 = 0
        var hib: i64 = 16777216 // 1 << 24
        if rem >= 16 {
            m0 = msg.read_u32_le(off)
            m1 = msg.read_u32_le(off + 4)
            m2 = msg.read_u32_le(off + 8)
            m3 = msg.read_u32_le(off + 12)
            off += 16
        } else {
            blk.fill(0)
            var j: i64 = 0
            while j < rem {
                blk[j] = msg[off + j]
                j += 1
            }
            blk[rem] = 1
            m0 = blk.read_u32_le(0)
            m1 = blk.read_u32_le(4)
            m2 = blk.read_u32_le(8)
            m3 = blk.read_u32_le(12)
            hib = 0
            off = n
        }

        h0 += m0 & 0x3ffffff
        h1 += ((m0 >> 26) | (m1 << 6)) & 0x3ffffff
        h2 += ((m1 >> 20) | (m2 << 12)) & 0x3ffffff
        h3 += ((m2 >> 14) | (m3 << 18)) & 0x3ffffff
        h4 += (m3 >> 8) | hib

        var d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
        var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
        var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
        var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
        var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0

        var c = bits.lshr(d0, 26)
        h0 = d0 & 0x3ffffff
        d1 += c
        c = bits.lshr(d1, 26)
        h1 = d1 & 0x3ffffff
        d2 += c
        c = bits.lshr(d2, 26)
        h2 = d2 & 0x3ffffff
        d3 += c
        c = bits.lshr(d3, 26)
        h3 = d3 & 0x3ffffff
        d4 += c
        c = bits.lshr(d4, 26)
        h4 = d4 & 0x3ffffff
        h0 += c * 5
        c = bits.lshr(h0, 26)
        h0 &= 0x3ffffff
        h1 += c
    }

    // Final full carry propagation + constant-time conditional subtraction of (2^130 - 5)
    var c = bits.lshr(h1, 26); h1 &= 0x3ffffff; h2 += c
    c = bits.lshr(h2, 26); h2 &= 0x3ffffff; h3 += c
    c = bits.lshr(h3, 26); h3 &= 0x3ffffff; h4 += c
    c = bits.lshr(h4, 26); h4 &= 0x3ffffff; h0 += c * 5
    c = bits.lshr(h0, 26); h0 &= 0x3ffffff; h1 += c

    var g0 = h0 + 5; c = bits.lshr(g0, 26); g0 &= 0x3ffffff
    var g1 = h1 + c; c = bits.lshr(g1, 26); g1 &= 0x3ffffff
    var g2 = h2 + c; c = bits.lshr(g2, 26); g2 &= 0x3ffffff
    var g3 = h3 + c; c = bits.lshr(g3, 26); g3 &= 0x3ffffff
    var g4 = h4 + c - 67108864 // -(1 << 26)

    // If g4 < 0 (bit 63 set), keep h; else select g
    let mask = g4 >> 63 // -1 if h < p, 0 if h >= p
    let nmask = mask ^ -1
    h0 = (h0 & mask) | (g0 & nmask)
    h1 = (h1 & mask) | (g1 & nmask)
    h2 = (h2 & mask) | (g2 & nmask)
    h3 = (h3 & mask) | (g3 & nmask)
    h4 = (h4 & mask) | (g4 & nmask)

    let p0 = (h0 | (h1 << 26)) & 0xffffffff
    let p1 = ((h1 >> 6) | (h2 << 20)) & 0xffffffff
    let p2 = ((h2 >> 12) | (h3 << 14)) & 0xffffffff
    let p3 = ((h3 >> 18) | (h4 << 8)) & 0xffffffff

    var f0 = p0 + key.read_u32_le(16)
    var f1 = p1 + key.read_u32_le(20) + (f0 >> 32)
    var f2 = p2 + key.read_u32_le(24) + (f1 >> 32)
    var f3 = p3 + key.read_u32_le(28) + (f2 >> 32)

    var tag = Bytes.with_capacity(16)
    tag.push_u32_le(f0 & 0xffffffff)
    tag.push_u32_le(f1 & 0xffffffff)
    tag.push_u32_le(f2 & 0xffffffff)
    tag.push_u32_le(f3 & 0xffffffff)
    tag
}

fn poly1305_build_mac_input(aad: Bytes, ct: Bytes) -> Bytes {
    let alen = aad.len()
    let clen = ct.len()
    let apad = (16 - (alen & 15)) & 15
    let cpad = (16 - (clen & 15)) & 15
    var mac_in = Bytes.with_capacity(alen + apad + clen + cpad + 16)
    mac_in.push_bytes(aad)
    var i: i64 = 0
    while i < apad { mac_in.push(0); i += 1 }
    mac_in.push_bytes(ct)
    i = 0
    while i < cpad { mac_in.push(0); i += 1 }
    mac_in.push_u64_le(alen)
    mac_in.push_u64_le(clen)
    mac_in
}

/// Encrypts `pt` using RFC 8439 ChaCha20-Poly1305 AEAD, returning `ciphertext || tag(16)`.
pub fn chacha20_poly1305_seal(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes) -> Bytes {
    __rt.crypto_chacha20_poly1305_seal(key, nonce, aad, pt)
}

/// Zero-allocation RFC 8439 ChaCha20-Poly1305 seal into `out` (`ciphertext || tag(16)`).
pub fn chacha20_poly1305_seal_into(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes, mut out: Bytes) {
    __rt.crypto_chacha20_poly1305_seal_into(key, nonce, aad, pt, out)
}

/// Decrypts & verifies `ct_and_tag` using RFC 8439 ChaCha20-Poly1305 AEAD into `out`.
/// Returns `true` iff authentication tag verifies in constant time.
pub fn chacha20_poly1305_open_into(key: Bytes, nonce: Bytes, aad: Bytes, ct_and_tag: Bytes, mut out: Bytes) -> bool {
    __rt.crypto_chacha20_poly1305_open_into(key, nonce, aad, ct_and_tag, out)
}

// ===========================================================================
// 4. Pure-Grace Field Fp(2^255 - 19), X25519 (RFC 7748) & Ed25519 (RFC 8032)
// ===========================================================================
// 5x51-bit limb representation stored at slice offsets inside a flat `Vec`.
// Zero per-op heap allocation during Montgomery ladder and Edwards scalar mul!

const M51: i64 = 0x7FFFFFFFFFFFF // (1 << 51) - 1

@inline
fn fe_copy(mut w: Vec, dst: i64, src: i64) {
    w[dst]     = w[src]
    w[dst + 1] = w[src + 1]
    w[dst + 2] = w[src + 2]
    w[dst + 3] = w[src + 3]
    w[dst + 4] = w[src + 4]
}

@inline
fn fe_set_u64(mut w: Vec, dst: i64, v: i64) {
    w[dst] = v & M51
    w[dst + 1] = bits.lshr(v, 51)
    w[dst + 2] = 0
    w[dst + 3] = 0
    w[dst + 4] = 0
}

@inline
fn fe_add(mut w: Vec, dst: i64, a: i64, b: i64) {
    w[dst]     = w[a]     + w[b]
    w[dst + 1] = w[a + 1] + w[b + 1]
    w[dst + 2] = w[a + 2] + w[b + 2]
    w[dst + 3] = w[a + 3] + w[b + 3]
    w[dst + 4] = w[a + 4] + w[b + 4]
}

// Subtracts b from a by adding 4*p after reducing b to keep all limbs strictly positive!
@inline
fn fe_sub(mut w: Vec, dst: i64, a: i64, b: i64) {
    fe_reduce_limbs(mut w, b)
    // 4 * p = (2^53 - 76, 2^53 - 4, 2^53 - 4, 2^53 - 4, 2^53 - 4)
    let p0: i64 = 0x1FFFFFFFFFFFB4
    let p1: i64 = 0x1FFFFFFFFFFFFC
    let s0 = (w[a]     + p0) - w[b]
    let s1 = (w[a + 1] + p1) - w[b + 1]
    let s2 = (w[a + 2] + p1) - w[b + 2]
    let s3 = (w[a + 3] + p1) - w[b + 3]
    let s4 = (w[a + 4] + p1) - w[b + 4]
    let c0 = bits.lshr(s0, 51); var r0 = s0 & M51
    let x1 = s1 + c0; let c1 = bits.lshr(x1, 51); var r1 = x1 & M51
    let x2 = s2 + c1; let c2 = bits.lshr(x2, 51); var r2 = x2 & M51
    let x3 = s3 + c2; let c3 = bits.lshr(x3, 51); var r3 = x3 & M51
    let x4 = s4 + c3; let c4 = bits.lshr(x4, 51); let r4 = x4 & M51
    r0 += c4 * 19
    let c5 = bits.lshr(r0, 51); r0 &= M51; r1 += c5
    w[dst] = r0; w[dst + 1] = r1; w[dst + 2] = r2; w[dst + 3] = r3; w[dst + 4] = r4
}

@inline
fn fe_reduce_limbs(mut w: Vec, dst: i64) {
    var r0 = w[dst]; var r1 = w[dst + 1]; var r2 = w[dst + 2]; var r3 = w[dst + 3]; var r4 = w[dst + 4]
    var c = bits.lshr(r0, 51); r0 &= M51; r1 += c
    c = bits.lshr(r1, 51); r1 &= M51; r2 += c
    c = bits.lshr(r2, 51); r2 &= M51; r3 += c
    c = bits.lshr(r3, 51); r3 &= M51; r4 += c
    c = bits.lshr(r4, 51); r4 &= M51; r0 += c * 19
    c = bits.lshr(r0, 51); r0 &= M51; r1 += c
    w[dst] = r0; w[dst + 1] = r1; w[dst + 2] = r2; w[dst + 3] = r3; w[dst + 4] = r4
}

@inline
fn fe_cswap(mut w: Vec, a: i64, b: i64, swap: i64) {
    let mask = 0 - swap // 0 if swap==0, -1 if swap==1
    var i: i64 = 0
    while i < 5 {
        let d = (w[a + i] ^ w[b + i]) & mask
        w[a + i] = w[a + i] ^ d
        w[b + i] = w[b + i] ^ d
        i += 1
    }
}

// 5x51-bit multiplication mod (2^255 - 19) using hardware 128-bit mulx/umulh!
@hot
fn fe_mul(mut w: Vec, dst: i64, a: i64, b: i64) {
    // Reduce inputs if limbs might exceed 53 bits
    fe_reduce_limbs(mut w, a)
    fe_reduce_limbs(mut w, b)
    let a0 = w[a]; let a1 = w[a + 1]; let a2 = w[a + 2]; let a3 = w[a + 3]; let a4 = w[a + 4]
    let b0 = w[b]; let b1 = w[b + 1]; let b2 = w[b + 2]; let b3 = w[b + 3]; let b4 = w[b + 4]
    let b1_19 = b1 * 19
    let b2_19 = b2 * 19
    let b3_19 = b3 * 19
    let b4_19 = b4 * 19

    // Helper pattern: accumulate 5 u64*u64 products into (lo, hi)
    // t0 = a0*b0 + a1*b4_19 + a2*b3_19 + a3*b2_19 + a4*b1_19
    var lo = bits.mul_wrap(a0, b0); var hi = bits.mul_u128_hi(a0, b0)
    var pl = bits.mul_wrap(a1, b4_19); var ph = bits.mul_u128_hi(a1, b4_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a2, b3_19); ph = bits.mul_u128_hi(a2, b3_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a3, b2_19); ph = bits.mul_u128_hi(a3, b2_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a4, b1_19); ph = bits.mul_u128_hi(a4, b1_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    var r0 = lo & M51
    var c = bits.lshr(lo, 51) | (hi << 13)

    // t1 = c + a0*b1 + a1*b0 + a2*b4_19 + a3*b3_19 + a4*b2_19
    lo = c; hi = 0
    pl = bits.mul_wrap(a0, b1); ph = bits.mul_u128_hi(a0, b1)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a1, b0); ph = bits.mul_u128_hi(a1, b0)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a2, b4_19); ph = bits.mul_u128_hi(a2, b4_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a3, b3_19); ph = bits.mul_u128_hi(a3, b3_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a4, b2_19); ph = bits.mul_u128_hi(a4, b2_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    var r1 = lo & M51
    c = bits.lshr(lo, 51) | (hi << 13)

    // t2 = c + a0*b2 + a1*b1 + a2*b0 + a3*b4_19 + a4*b3_19
    lo = c; hi = 0
    pl = bits.mul_wrap(a0, b2); ph = bits.mul_u128_hi(a0, b2)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a1, b1); ph = bits.mul_u128_hi(a1, b1)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a2, b0); ph = bits.mul_u128_hi(a2, b0)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a3, b4_19); ph = bits.mul_u128_hi(a3, b4_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a4, b3_19); ph = bits.mul_u128_hi(a4, b3_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    var r2 = lo & M51
    c = bits.lshr(lo, 51) | (hi << 13)

    // t3 = c + a0*b3 + a1*b2 + a2*b1 + a3*b0 + a4*b4_19
    lo = c; hi = 0
    pl = bits.mul_wrap(a0, b3); ph = bits.mul_u128_hi(a0, b3)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a1, b2); ph = bits.mul_u128_hi(a1, b2)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a2, b1); ph = bits.mul_u128_hi(a2, b1)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a3, b0); ph = bits.mul_u128_hi(a3, b0)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a4, b4_19); ph = bits.mul_u128_hi(a4, b4_19)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    var r3 = lo & M51
    c = bits.lshr(lo, 51) | (hi << 13)

    // t4 = c + a0*b4 + a1*b3 + a2*b2 + a3*b1 + a4*b0
    lo = c; hi = 0
    pl = bits.mul_wrap(a0, b4); ph = bits.mul_u128_hi(a0, b4)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a1, b3); ph = bits.mul_u128_hi(a1, b3)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a2, b2); ph = bits.mul_u128_hi(a2, b2)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a3, b1); ph = bits.mul_u128_hi(a3, b1)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    pl = bits.mul_wrap(a4, b0); ph = bits.mul_u128_hi(a4, b0)
    lo = bits.add_wrap(lo, pl); hi = bits.add_wrap(hi, ph); if bits.ult(lo, pl) { hi = bits.add_wrap(hi, 1) }
    let r4 = lo & M51
    c = bits.lshr(lo, 51) | (hi << 13)

    r0 += c * 19
    let c0 = bits.lshr(r0, 51)
    r0 &= M51
    r1 += c0
    w[dst] = r0; w[dst + 1] = r1; w[dst + 2] = r2; w[dst + 3] = r3; w[dst + 4] = r4
}

@inline
fn fe_sq(mut w: Vec, dst: i64, a: i64) {
    fe_mul(mut w, dst, a, a)
}

fn fe_mul_small(mut w: Vec, dst: i64, a: i64, k: i64) {
    fe_reduce_limbs(mut w, a)
    var lo = bits.mul_wrap(w[a], k); var hi = bits.mul_u128_hi(w[a], k)
    var r0 = lo & M51; var c = bits.lshr(lo, 51) | (hi << 13)

    var pl = bits.mul_wrap(w[a + 1], k); var ph = bits.mul_u128_hi(w[a + 1], k)
    lo = bits.add_wrap(pl, c); hi = bits.add_wrap(ph, if bits.ult(lo, pl) { 1 } else { 0 })
    var r1 = lo & M51; c = bits.lshr(lo, 51) | (hi << 13)

    pl = bits.mul_wrap(w[a + 2], k); ph = bits.mul_u128_hi(w[a + 2], k)
    lo = bits.add_wrap(pl, c); hi = bits.add_wrap(ph, if bits.ult(lo, pl) { 1 } else { 0 })
    var r2 = lo & M51; c = bits.lshr(lo, 51) | (hi << 13)

    pl = bits.mul_wrap(w[a + 3], k); ph = bits.mul_u128_hi(w[a + 3], k)
    lo = bits.add_wrap(pl, c); hi = bits.add_wrap(ph, if bits.ult(lo, pl) { 1 } else { 0 })
    var r3 = lo & M51; c = bits.lshr(lo, 51) | (hi << 13)

    pl = bits.mul_wrap(w[a + 4], k); ph = bits.mul_u128_hi(w[a + 4], k)
    lo = bits.add_wrap(pl, c); hi = bits.add_wrap(ph, if bits.ult(lo, pl) { 1 } else { 0 })
    let r4 = lo & M51; c = bits.lshr(lo, 51) | (hi << 13)

    r0 += c * 19
    let c0 = bits.lshr(r0, 51); r0 &= M51; r1 += c0
    w[dst] = r0; w[dst + 1] = r1; w[dst + 2] = r2; w[dst + 3] = r3; w[dst + 4] = r4
}

fn fe_from_bytes(mut w: Vec, dst: i64, src: Bytes) {
    let w0 = src.read_u64_le(0)
    let w1 = src.read_u64_le(8)
    let w2 = src.read_u64_le(16)
    let w3 = src.read_u64_le(24)
    w[dst]     = w0 & M51
    w[dst + 1] = (bits.lshr(w0, 51) | (w1 << 13)) & M51
    w[dst + 2] = (bits.lshr(w1, 38) | (w2 << 26)) & M51
    w[dst + 3] = (bits.lshr(w2, 25) | (w3 << 39)) & M51
    w[dst + 4] = bits.lshr(w3, 12) & M51 // masks top bit 255 per RFC 7748
}

fn fe_to_bytes(mut w: Vec, src: i64) -> Bytes {
    fe_reduce_limbs(mut w, src)
    fe_reduce_limbs(mut w, src)
    var h0 = w[src]; var h1 = w[src + 1]; var h2 = w[src + 2]; var h3 = w[src + 3]; var h4 = w[src + 4]
    // Constant-time conditional subtraction of p = 2^255 - 19
    var q = bits.lshr(h0 + 19, 51)
    q = bits.lshr(h1 + q, 51)
    q = bits.lshr(h2 + q, 51)
    q = bits.lshr(h3 + q, 51)
    q = bits.lshr(h4 + q, 51)
    h0 += 19 * q
    var c = bits.lshr(h0, 51); h0 &= M51
    h1 += c; c = bits.lshr(h1, 51); h1 &= M51
    h2 += c; c = bits.lshr(h2, 51); h2 &= M51
    h3 += c; c = bits.lshr(h3, 51); h3 &= M51
    h4 += c; h4 &= M51

    var out = Bytes.with_capacity(32)
    out.push_u64_le(h0 | (h1 << 51))
    out.push_u64_le(bits.lshr(h1, 13) | (h2 << 38))
    out.push_u64_le(bits.lshr(h2, 26) | (h3 << 25))
    out.push_u64_le(bits.lshr(h3, 39) | (h4 << 12))
    out
}

// Computes z^(2^255 - 21) mod (2^255 - 19) using addition chain (scratch at base, needs 30 i64s)
fn fe_inv(mut w: Vec, dst: i64, z: i64, tmp: i64) {
    let t0 = tmp
    let t1 = tmp + 5
    let t2 = tmp + 10
    let t3 = tmp + 15
    fe_sq(mut w, t0, z)           // z^2
    fe_sq(mut w, t1, t0)          // z^4
    fe_sq(mut w, t1, t1)          // z^8
    fe_mul(mut w, t1, z, t1)      // z^9
    fe_mul(mut w, t0, t0, t1)     // z^11
    fe_sq(mut w, t2, t0)          // z^22
    fe_mul(mut w, t1, t1, t2)     // z^(2^5 - 1)
    fe_sq(mut w, t2, t1)
    var i: i64 = 1
    while i < 5 { fe_sq(mut w, t2, t2); i += 1 }
    fe_mul(mut w, t1, t2, t1)     // z^(2^10 - 1)
    fe_sq(mut w, t2, t1)
    i = 1; while i < 10 { fe_sq(mut w, t2, t2); i += 1 }
    fe_mul(mut w, t2, t2, t1)     // z^(2^20 - 1)
    fe_sq(mut w, t3, t2)
    i = 1; while i < 20 { fe_sq(mut w, t3, t3); i += 1 }
    fe_mul(mut w, t2, t3, t2)     // z^(2^40 - 1)
    fe_sq(mut w, t2, t2)
    i = 1; while i < 10 { fe_sq(mut w, t2, t2); i += 1 }
    fe_mul(mut w, t1, t2, t1)     // z^(2^50 - 1)
    fe_sq(mut w, t2, t1)
    i = 1; while i < 50 { fe_sq(mut w, t2, t2); i += 1 }
    fe_mul(mut w, t2, t2, t1)     // z^(2^100 - 1)
    fe_sq(mut w, t3, t2)
    i = 1; while i < 100 { fe_sq(mut w, t3, t3); i += 1 }
    fe_mul(mut w, t2, t3, t2)     // z^(2^200 - 1)
    fe_sq(mut w, t2, t2)
    i = 1; while i < 50 { fe_sq(mut w, t2, t2); i += 1 }
    fe_mul(mut w, t1, t2, t1)     // z^(2^250 - 1)
    fe_sq(mut w, t1, t1)
    i = 1; while i < 5 { fe_sq(mut w, t1, t1); i += 1 }
    fe_mul(mut w, dst, t1, t0)    // z^(2^255 - 21)
}

// Computes z^((p - 5) / 8) = z^(2^252 - 3) mod (2^255 - 19) for Ed25519 point decompression
fn fe_pow22523(mut w: Vec, dst: i64, z: i64, tmp: i64) {
    let t0 = tmp
    let t1 = tmp + 5
    let t2 = tmp + 10
    fe_sq(mut w, t0, z)           // z^2
    fe_sq(mut w, t1, t0)          // z^4
    fe_sq(mut w, t1, t1)          // z^8
    fe_mul(mut w, t1, z, t1)      // z^9
    fe_mul(mut w, t0, t0, t1)     // z^11
    fe_sq(mut w, t0, t0)          // z^22
    fe_mul(mut w, t0, t1, t0)     // z^(2^5 - 1)
    fe_sq(mut w, t1, t0)
    var i: i64 = 1; while i < 5 { fe_sq(mut w, t1, t1); i += 1 }
    fe_mul(mut w, t0, t1, t0)     // z^(2^10 - 1)
    fe_sq(mut w, t1, t0)
    i = 1; while i < 10 { fe_sq(mut w, t1, t1); i += 1 }
    fe_mul(mut w, t1, t1, t0)     // z^(2^20 - 1)
    fe_sq(mut w, t2, t1)
    i = 1; while i < 20 { fe_sq(mut w, t2, t2); i += 1 }
    fe_mul(mut w, t1, t2, t1)     // z^(2^40 - 1)
    fe_sq(mut w, t1, t1)
    i = 1; while i < 10 { fe_sq(mut w, t1, t1); i += 1 }
    fe_mul(mut w, t0, t1, t0)     // z^(2^50 - 1)
    fe_sq(mut w, t1, t0)
    i = 1; while i < 50 { fe_sq(mut w, t1, t1); i += 1 }
    fe_mul(mut w, t1, t1, t0)     // z^(2^100 - 1)
    fe_sq(mut w, t2, t1)
    i = 1; while i < 100 { fe_sq(mut w, t2, t2); i += 1 }
    fe_mul(mut w, t1, t2, t1)     // z^(2^200 - 1)
    fe_sq(mut w, t1, t1)
    i = 1; while i < 50 { fe_sq(mut w, t1, t1); i += 1 }
    fe_mul(mut w, t0, t1, t0)     // z^(2^250 - 1)
    fe_sq(mut w, t0, t0)
    fe_sq(mut w, t0, t0)          // z^(2^252 - 4)
    fe_mul(mut w, dst, t0, z)     // z^(2^252 - 3)
}

/// Computes RFC 7748 X25519 scalar multiplication `scalar * u_coord` (both 32 bytes)
/// in constant time using a 5x51-bit Montgomery ladder.
pub fn x25519(scalar: Bytes, u_coord: Bytes) -> Bytes {
    __rt.crypto_x25519(scalar, u_coord)
}

/// Derives the 32-byte X25519 public key for 32-byte private key `scalar`.
pub fn x25519_public_key(scalar: Bytes) -> Bytes {
    __rt.crypto_x25519_public_key(scalar)
}

/// Derives the 32-byte Ed25519 public key from a 32-byte private `seed`.
pub fn ed25519_public_key(seed: Bytes) -> Bytes {
    __rt.crypto_ed25519_public_key(seed)
}

/// Signs `msg` with 32-byte Ed25519 private `seed` (RFC 8032), returning 64-byte signature.
pub fn ed25519_sign(seed: Bytes, msg: Bytes) -> Bytes {
    __rt.crypto_ed25519_sign(seed, msg)
}

/// Verifies a 64-byte Ed25519 `sig` over `msg` against 32-byte `pubkey` (RFC 8032).
pub fn ed25519_verify(pubkey: Bytes, msg: Bytes, sig: Bytes) -> bool {
    __rt.crypto_ed25519_verify(pubkey, msg, sig)
}

// ===========================================================================
// 5. Pure-Grace Multi-Precision CIOS Montgomery Arithmetic (P-256, P-384, RSA)
// ===========================================================================
// Unsigned 64-bit little-endian limbs stored in `Vec` (supports 256..4096 bits).

fn bn_zero(mut a: Vec, off: i64, k: i64) {
    var i: i64 = 0
    while i < k { a[off + i] = 0; i += 1 }
}

fn bn_copy(mut dst: Vec, doff: i64, src: Vec, soff: i64, k: i64) {
    var i: i64 = 0
    while i < k { dst[doff + i] = src[soff + i]; i += 1 }
}

fn bn_is_zero(a: Vec, off: i64, k: i64) -> bool {
    var i: i64 = 0
    while i < k { if a[off + i] != 0 { return false }; i += 1 }
    true
}

fn bn_cmp(a: Vec, aoff: i64, b: Vec, boff: i64, k: i64) -> i64 {
    var i = k - 1
    while i >= 0 {
        let av = a[aoff + i]
        let bv = b[boff + i]
        if av != bv {
            if bits.ult(av, bv) { return -1 }
            return 1
        }
        i -= 1
    }
    0
}

fn bn_from_be(mut dst: Vec, doff: i64, src: Bytes, k: i64) {
    bn_zero(mut dst, doff, k)
    let n = src.len()
    var i: i64 = 0
    while i < n {
        let bi = n - 1 - i
        let li = i >> 3
        if li < k {
            dst[doff + li] = dst[doff + li] | (src[bi] << ((i & 7) * 8))
        }
        i += 1
    }
}

fn bn_to_be(src: Vec, soff: i64, out_len: i64) -> Bytes {
    var out = Bytes.zeroed(out_len)
    var i: i64 = 0
    while i < out_len {
        let li = i >> 3
        let sh = (i & 7) * 8
        out[out_len - 1 - i] = bits.lshr(src[soff + li], sh) & 255
        i += 1
    }
    out
}

fn bn_add_mod(mut dst: Vec, doff: i64, a: Vec, aoff: i64, b: Vec, boff: i64, m: Vec, moff: i64, k: i64) {
    var carry: i64 = 0
    var i: i64 = 0
    while i < k {
        let av = a[aoff + i]
        let bv = b[boff + i]
        let s1 = bits.add_wrap(av, bv)
        let c1 = if bits.ult(s1, av) { 1 } else { 0 }
        let s2 = bits.add_wrap(s1, carry)
        let c2 = if bits.ult(s2, carry) { 1 } else { 0 }
        dst[doff + i] = s2
        carry = c1 + c2
        i += 1
    }
    if carry != 0 || bn_cmp(dst, doff, m, moff, k) >= 0 {
        var borrow: i64 = 0
        i = 0
        while i < k {
            let dv = dst[doff + i]
            let mv = m[moff + i]
            let d1 = bits.sub_wrap(dv, mv)
            let b1 = if bits.ult(dv, mv) { 1 } else { 0 }
            let d2 = bits.sub_wrap(d1, borrow)
            let b2 = if bits.ult(d1, borrow) { 1 } else { 0 }
            dst[doff + i] = d2
            borrow = b1 + b2
            i += 1
        }
    }
}

fn bn_sub_mod(mut dst: Vec, doff: i64, a: Vec, aoff: i64, b: Vec, boff: i64, m: Vec, moff: i64, k: i64) {
    var borrow: i64 = 0
    var i: i64 = 0
    while i < k {
        let av = a[aoff + i]
        let bv = b[boff + i]
        let d1 = bits.sub_wrap(av, bv)
        let b1 = if bits.ult(av, bv) { 1 } else { 0 }
        let d2 = bits.sub_wrap(d1, borrow)
        let b2 = if bits.ult(d1, borrow) { 1 } else { 0 }
        dst[doff + i] = d2
        borrow = b1 + b2
        i += 1
    }
    if borrow != 0 {
        var carry: i64 = 0
        i = 0
        while i < k {
            let dv = dst[doff + i]
            let mv = m[moff + i]
            let s1 = bits.add_wrap(dv, mv)
            let c1 = if bits.ult(s1, dv) { 1 } else { 0 }
            let s2 = bits.add_wrap(s1, carry)
            let c2 = if bits.ult(s2, carry) { 1 } else { 0 }
            dst[doff + i] = s2
            carry = c1 + c2
            i += 1
        }
    }
}

// Computes -m0^(-1) mod 2^64 via Newton-Raphson (requires m0 odd)
fn bn_mont_n0inv(m0: i64) -> i64 {
    var inv: i64 = 1
    var i: i64 = 0
    while i < 6 {
        inv = bits.mul_wrap(inv, bits.sub_wrap(2, bits.mul_wrap(m0, inv)))
        i += 1
    }
    bits.sub_wrap(0, inv)
}

// Computes R mod m and R^2 mod m where R = 2^(64*k)
fn bn_mont_r1_r2(mut r1: Vec, r1off: i64, mut r2: Vec, r2off: i64, m: Vec, moff: i64, k: i64) {
    // R mod m = (2^(64*k) - m) if m has top bit set, or compute generally by starting from 1 and doubling 64*k times
    bn_zero(mut r1, r1off, k)
    r1[r1off] = 1
    var i: i64 = 0
    let bits_r1 = 64 * k
    while i < bits_r1 {
        bn_add_mod(mut r1, r1off, r1, r1off, r1, r1off, m, moff, k)
        i += 1
    }
    bn_copy(mut r2, r2off, r1, r1off, k)
    i = 0
    while i < bits_r1 {
        bn_add_mod(mut r2, r2off, r2, r2off, r2, r2off, m, moff, k)
        i += 1
    }
}

// CIOS Montgomery multiplication: dst = a * b * R^(-1) mod m. `t` needs k + 2 limbs.
@hot
fn bn_mont_mul(mut dst: Vec, doff: i64, a: Vec, aoff: i64, b: Vec, boff: i64, m: Vec, moff: i64, n0_inv: i64, k: i64, mut t: Vec) {
    var i: i64 = 0
    while i < k + 2 { t[i] = 0; i += 1 }

    i = 0
    while i < k {
        let ai = a[aoff + i]
        var carry: i64 = 0
        var j: i64 = 0
        while j < k {
            let bj = b[boff + j]
            let plo = bits.mul_wrap(ai, bj)
            let phi = bits.mul_u128_hi(ai, bj)
            let s1 = bits.add_wrap(t[j], plo)
            let c1 = if bits.ult(s1, plo) { 1 } else { 0 }
            let s2 = bits.add_wrap(s1, carry)
            let c2 = if bits.ult(s2, carry) { 1 } else { 0 }
            t[j] = s2
            carry = bits.add_wrap(phi, c1 + c2)
            j += 1
        }
        let s_hi = bits.add_wrap(t[k], carry)
        let c_hi = if bits.ult(s_hi, carry) { 1 } else { 0 }
        t[k] = s_hi
        t[k + 1] = c_hi

        let u = bits.mul_wrap(t[0], n0_inv)
        let u0_lo = bits.mul_wrap(u, m[moff])
        let u0_hi = bits.mul_u128_hi(u, m[moff])
        let z0 = bits.add_wrap(t[0], u0_lo)
        carry = bits.add_wrap(u0_hi, if bits.ult(z0, u0_lo) { 1 } else { 0 })

        j = 1
        while j < k {
            let mj = m[moff + j]
            let plo = bits.mul_wrap(u, mj)
            let phi = bits.mul_u128_hi(u, mj)
            let s1 = bits.add_wrap(t[j], plo)
            let c1 = if bits.ult(s1, plo) { 1 } else { 0 }
            let s2 = bits.add_wrap(s1, carry)
            let c2 = if bits.ult(s2, carry) { 1 } else { 0 }
            t[j - 1] = s2
            carry = bits.add_wrap(phi, c1 + c2)
            j += 1
        }
        let sk = bits.add_wrap(t[k], carry)
        let ck = if bits.ult(sk, carry) { 1 } else { 0 }
        t[k - 1] = sk
        t[k] = bits.add_wrap(t[k + 1], ck)
        t[k + 1] = 0
        i += 1
    }

    if t[k] != 0 || bn_cmp(t, 0, m, moff, k) >= 0 {
        var borrow: i64 = 0
        i = 0
        while i < k {
            let tv = t[i]
            let mv = m[moff + i]
            let d1 = bits.sub_wrap(tv, mv)
            let b1 = if bits.ult(tv, mv) { 1 } else { 0 }
            let d2 = bits.sub_wrap(d1, borrow)
            let b2 = if bits.ult(d1, borrow) { 1 } else { 0 }
            dst[doff + i] = d2
            borrow = b1 + b2
            i += 1
        }
    } else {
        i = 0
        while i < k { dst[doff + i] = t[i]; i += 1 }
    }
}

// Montgomery modular exponentiation: base_mont^exp mod m (exp in big-endian Bytes)
fn bn_mont_pow_be(mut dst: Vec, doff: i64, base_m: Vec, boff: i64, exp_be: Bytes, m: Vec, moff: i64, n0_inv: i64, r1: Vec, r1off: i64, k: i64) {
    var acc = Vec.zeroed(k)
    bn_copy(mut acc, 0, r1, r1off, k)
    var scratch = Vec.zeroed(k + 2)
    var started = false
    let elen = exp_be.len()
    var bi: i64 = 0
    while bi < elen {
        let byte = exp_be[bi]
        var bit: i64 = 7
        while bit >= 0 {
            if started {
                bn_mont_mul(mut acc, 0, acc, 0, acc, 0, m, moff, n0_inv, k, mut scratch)
            }
            if ((byte >> bit) & 1) != 0 {
                if !started {
                    bn_copy(mut acc, 0, base_m, boff, k)
                    started = true
                } else {
                    bn_mont_mul(mut acc, 0, acc, 0, base_m, boff, m, moff, n0_inv, k, mut scratch)
                }
            }
            bit -= 1
        }
        bi += 1
    }
    bn_copy(mut dst, doff, acc, 0, k)
}

// Modular inverse a^(-1) mod p (prime p) in Montgomery domain via Fermat a^(p-2)
fn bn_mont_inv_prime(mut dst: Vec, doff: i64, a_m: Vec, aoff: i64, p: Vec, poff: i64, n0_inv: i64, r1: Vec, r1off: i64, k: i64) {
    // Compute exp = p - 2 as big-endian bytes
    var pm2 = Vec.zeroed(k)
    var borrow: i64 = 2
    var i: i64 = 0
    while i < k {
        let pv = p[poff + i]
        let dv = bits.sub_wrap(pv, borrow)
        borrow = if bits.ult(pv, borrow) { 1 } else { 0 }
        pm2[i] = dv
        i += 1
    }
    let exp_be = bn_to_be(pm2, 0, k * 8)
    bn_mont_pow_be(mut dst, doff, a_m, aoff, exp_be, p, poff, n0_inv, r1, r1off, k)
}

// ===========================================================================
// 6. Pure-Grace Generic Short-Weierstrass EC (a = -3) for NIST P-256 & P-384
// ===========================================================================
// Jacobian coordinates (X, Y, Z) in Montgomery domain: each point occupies 3*k limbs.
// Point at infinity has Z == 0.

fn ec_is_inf(w: Vec, p: i64, k: i64) -> bool {
    bn_is_zero(w, p + 2 * k, k)
}

fn ec_set_inf(mut w: Vec, p: i64, k: i64) {
    bn_zero(mut w, p, 3 * k)
}

fn ec_copy_pt(mut w: Vec, dst: i64, src: i64, k: i64) {
    bn_copy(mut w, dst, w, src, 3 * k)
}

// Jacobian point doubling for curves with a = -3 (P-256 & P-384)
fn ec_double(mut w: Vec, dst: i64, p1: i64, p: Vec, n0: i64, k: i64, tmp: i64, mut sc: Vec) {
    if ec_is_inf(w, p1, k) || bn_is_zero(w, p1 + k, k) {
        ec_set_inf(mut w, dst, k)
        return
    }
    let x1 = p1; let y1 = p1 + k; let z1 = p1 + 2 * k
    let delta = tmp
    let gamma = tmp + k
    let beta  = tmp + 2 * k
    let alpha = tmp + 3 * k
    let t0    = tmp + 4 * k
    let t1    = tmp + 5 * k
    let x3    = tmp + 6 * k
    let y3    = tmp + 7 * k
    let z3    = tmp + 8 * k

    // delta = Z1^2, gamma = Y1^2, beta = X1 * gamma
    bn_mont_mul(mut w, delta, w, z1, w, z1, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, gamma, w, y1, w, y1, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, beta,  w, x1, w, gamma, p, 0, n0, k, mut sc)

    // alpha = 3 * (X1 - delta) * (X1 + delta)
    bn_sub_mod(mut w, t0, w, x1, w, delta, p, 0, k)
    bn_add_mod(mut w, t1, w, x1, w, delta, p, 0, k)
    bn_mont_mul(mut w, alpha, w, t0, w, t1, p, 0, n0, k, mut sc)
    bn_add_mod(mut w, t0, w, alpha, w, alpha, p, 0, k)
    bn_add_mod(mut w, alpha, w, t0, w, alpha, p, 0, k)

    // X3 = alpha^2 - 8*beta
    bn_mont_mul(mut w, x3, w, alpha, w, alpha, p, 0, n0, k, mut sc)
    bn_add_mod(mut w, t0, w, beta, w, beta, p, 0, k)     // 2*beta
    bn_add_mod(mut w, t0, w, t0, w, t0, p, 0, k)         // 4*beta
    bn_add_mod(mut w, t1, w, t0, w, t0, p, 0, k)         // 8*beta
    bn_sub_mod(mut w, x3, w, x3, w, t1, p, 0, k)

    // Z3 = (Y1 + Z1)^2 - gamma - delta = 2*Y1*Z1
    bn_add_mod(mut w, t1, w, y1, w, z1, p, 0, k)
    bn_mont_mul(mut w, z3, w, t1, w, t1, p, 0, n0, k, mut sc)
    bn_sub_mod(mut w, z3, w, z3, w, gamma, p, 0, k)
    bn_sub_mod(mut w, z3, w, z3, w, delta, p, 0, k)

    // Y3 = alpha*(4*beta - X3) - 8*gamma^2
    bn_sub_mod(mut w, t0, w, t0, w, x3, p, 0, k)         // 4*beta - X3
    bn_mont_mul(mut w, y3, w, alpha, w, t0, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, t1, w, gamma, w, gamma, p, 0, n0, k, mut sc)
    bn_add_mod(mut w, t1, w, t1, w, t1, p, 0, k)
    bn_add_mod(mut w, t1, w, t1, w, t1, p, 0, k)
    bn_add_mod(mut w, t1, w, t1, w, t1, p, 0, k)         // 8*gamma^2
    bn_sub_mod(mut w, y3, w, y3, w, t1, p, 0, k)

    bn_copy(mut w, dst, w, x3, k)
    bn_copy(mut w, dst + k, w, y3, k)
    bn_copy(mut w, dst + 2 * k, w, z3, k)
}

// Jacobian point addition: dst = p1 + p2
fn ec_add(mut w: Vec, dst: i64, p1: i64, p2: i64, p: Vec, n0: i64, k: i64, tmp: i64, mut sc: Vec) {
    if ec_is_inf(w, p1, k) { ec_copy_pt(mut w, dst, p2, k); return }
    if ec_is_inf(w, p2, k) { ec_copy_pt(mut w, dst, p1, k); return }

    let x1 = p1; let y1 = p1 + k; let z1 = p1 + 2 * k
    let x2 = p2; let y2 = p2 + k; let z2 = p2 + 2 * k

    let z1z1 = tmp
    let z2z2 = tmp + k
    let u1   = tmp + 2 * k
    let u2   = tmp + 3 * k
    let s1   = tmp + 4 * k
    let s2   = tmp + 5 * k
    let h    = tmp + 6 * k
    let r    = tmp + 7 * k
    let hh   = tmp + 8 * k
    let hhh  = tmp + 9 * k
    let v    = tmp + 10 * k
    let t0   = tmp + 11 * k

    bn_mont_mul(mut w, z1z1, w, z1, w, z1, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, z2z2, w, z2, w, z2, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, u1,   w, x1, w, z2z2, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, u2,   w, x2, w, z1z1, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, t0,   w, z2, w, z2z2, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, s1,   w, y1, w, t0, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, t0,   w, z1, w, z1z1, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, s2,   w, y2, w, t0, p, 0, n0, k, mut sc)

    bn_sub_mod(mut w, h, w, u2, w, u1, p, 0, k)
    bn_sub_mod(mut w, r, w, s2, w, s1, p, 0, k)

    if bn_is_zero(w, h, k) {
        if bn_is_zero(w, r, k) {
            ec_double(mut w, dst, p1, p, n0, k, tmp, mut sc)
            return
        }
        ec_set_inf(mut w, dst, k)
        return
    }

    bn_mont_mul(mut w, hh,  w, h,  w, h,  p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, hhh, w, h,  w, hh, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, v,   w, u1, w, hh, p, 0, n0, k, mut sc)

    // X3 = R^2 - HHH - 2*V
    bn_mont_mul(mut w, z1z1, w, r, w, r, p, 0, n0, k, mut sc)
    bn_sub_mod(mut w, z1z1, w, z1z1, w, hhh, p, 0, k)
    bn_add_mod(mut w, t0, w, v, w, v, p, 0, k)
    bn_sub_mod(mut w, z1z1, w, z1z1, w, t0, p, 0, k) // z1z1 holds X3

    // Y3 = R*(V - X3) - S1*HHH
    bn_sub_mod(mut w, t0, w, v, w, z1z1, p, 0, k)
    bn_mont_mul(mut w, z2z2, w, r, w, t0, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, t0, w, s1, w, hhh, p, 0, n0, k, mut sc)
    bn_sub_mod(mut w, z2z2, w, z2z2, w, t0, p, 0, k) // z2z2 holds Y3

    // Z3 = Z1 * Z2 * H
    bn_mont_mul(mut w, t0, w, z1, w, z2, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, dst + 2 * k, w, t0, w, h, p, 0, n0, k, mut sc)
    bn_copy(mut w, dst, w, z1z1, k)
    bn_copy(mut w, dst + k, w, z2z2, k)
}

// Scalar multiplication: dst = scalar_be * pt (using 4-bit windowed double-and-add? Clean binary ladder!)
fn ec_scalar_mul_be(mut w: Vec, dst: i64, pt: i64, scalar_be: Bytes, p: Vec, n0: i64, k: i64, tmp: i64, mut sc: Vec) {
    let acc = tmp
    let op_tmp = tmp + 3 * k
    ec_set_inf(mut w, acc, k)
    let slen = scalar_be.len()
    var bi: i64 = 0
    while bi < slen {
        let byte = scalar_be[bi]
        var bit: i64 = 7
        while bit >= 0 {
            if !ec_is_inf(w, acc, k) {
                ec_double(mut w, acc, acc, p, n0, k, op_tmp, mut sc)
            }
            if ((byte >> bit) & 1) != 0 {
                ec_add(mut w, acc, acc, pt, p, n0, k, op_tmp, mut sc)
            }
            bit -= 1
        }
        bi += 1
    }
    ec_copy_pt(mut w, dst, acc, k)
}

// Converts Jacobian (X,Y,Z) in Montgomery form to standard affine (x_out, y_out) (non-Montgomery)
fn ec_to_affine(mut w: Vec, pt: i64, mut x_out: Vec, mut y_out: Vec, p: Vec, n0: i64, r1: Vec, k: i64, mut sc: Vec) -> bool {
    if ec_is_inf(w, pt, k) { return false }
    var zi = Vec.zeroed(k)
    var zi2 = Vec.zeroed(k)
    var zi3 = Vec.zeroed(k)
    var one = Vec.zeroed(k)
    one[0] = 1
    bn_mont_inv_prime(mut zi, 0, w, pt + 2 * k, p, 0, n0, r1, 0, k)
    bn_mont_mul(mut zi2, 0, zi, 0, zi, 0, p, 0, n0, k, mut sc)
    bn_mont_mul(mut zi3, 0, zi2, 0, zi, 0, p, 0, n0, k, mut sc)
    var xm = Vec.zeroed(k)
    var ym = Vec.zeroed(k)
    bn_mont_mul(mut xm, 0, w, pt, zi2, 0, p, 0, n0, k, mut sc)
    bn_mont_mul(mut ym, 0, w, pt + k, zi3, 0, p, 0, n0, k, mut sc)
    // Convert out of Montgomery form by multiplying by 1
    bn_mont_mul(mut x_out, 0, xm, 0, one, 0, p, 0, n0, k, mut sc)
    bn_mont_mul(mut y_out, 0, ym, 0, one, 0, p, 0, n0, k, mut sc)
    true
}

// Validates uncompressed SEC1 point `0x04 || x || y` is on curve y^2 = x^3 - 3x + b (mod p)
// and stores Jacobian Montgomery point (X, Y, R1) into w[dst..dst+3*k].
fn ec_decode_point(mut w: Vec, dst: i64, sec1: Bytes, p: Vec, b_m: Vec, n0: i64, r1: Vec, r2: Vec, k: i64, mut sc: Vec) -> bool {
    let coord_len = k * 8
    if sec1.len() != 1 + 2 * coord_len || sec1[0] != 4 { return false }
    var x = Vec.zeroed(k)
    var y = Vec.zeroed(k)
    bn_from_be(mut x, 0, sec1.slice_copy(1, coord_len), k)
    bn_from_be(mut y, 0, sec1.slice_copy(1 + coord_len, coord_len), k)
    if bn_cmp(x, 0, p, 0, k) >= 0 || bn_cmp(y, 0, p, 0, k) >= 0 { return false }

    // Convert to Montgomery form
    bn_mont_mul(mut w, dst, x, 0, r2, 0, p, 0, n0, k, mut sc)
    bn_mont_mul(mut w, dst + k, y, 0, r2, 0, p, 0, n0, k, mut sc)
    bn_copy(mut w, dst + 2 * k, r1, 0, k)

    // Verify y^2 == x^3 - 3x + b (mod p)
    var lhs = Vec.zeroed(k)
    var rhs = Vec.zeroed(k)
    var x2  = Vec.zeroed(k)
    var x3  = Vec.zeroed(k)
    var tx  = Vec.zeroed(k)
    bn_mont_mul(mut lhs, 0, w, dst + k, w, dst + k, p, 0, n0, k, mut sc)
    bn_mont_mul(mut x2,  0, w, dst, w, dst, p, 0, n0, k, mut sc)
    bn_mont_mul(mut x3,  0, x2, 0, w, dst, p, 0, n0, k, mut sc)
    bn_add_mod(mut tx, 0, w, dst, w, dst, p, 0, k)
    bn_add_mod(mut tx, 0, tx, 0, w, dst, p, 0, k) // 3*x
    bn_sub_mod(mut rhs, 0, x3, 0, tx, 0, p, 0, k)
    bn_add_mod(mut rhs, 0, rhs, 0, b_m, 0, p, 0, k)
    bn_cmp(lhs, 0, rhs, 0, k) == 0
}

// Generic ECDSA verification for P-256 (k=4) and P-384 (k=6)
fn ec_verify_generic(
    k: i64, p: Vec, n: Vec, b_raw: Vec, gx_raw: Vec, gy_raw: Vec,
    pub_sec1: Bytes, hash_be: Bytes, r_be: Bytes, s_be: Bytes
) -> bool {
    let coord_len = k * 8
    var r = Vec.zeroed(k)
    var s = Vec.zeroed(k)
    if r_be.len() > coord_len || s_be.len() > coord_len { return false }
    bn_from_be(mut r, 0, r_be, k)
    bn_from_be(mut s, 0, s_be, k)
    if bn_is_zero(r, 0, k) || bn_cmp(r, 0, n, 0, k) >= 0 { return false }
    if bn_is_zero(s, 0, k) || bn_cmp(s, 0, n, 0, k) >= 0 { return false }

    // Truncate/pad hash to coord_len bytes (FIPS 186-4: leftmost bitlen(n) bits)
    var z_bytes = hash_be
    if z_bytes.len() > coord_len { z_bytes = hash_be.slice_copy(0, coord_len) }
    var z = Vec.zeroed(k)
    bn_from_be(mut z, 0, z_bytes, k)
    if bn_cmp(z, 0, n, 0, k) >= 0 {
        // Reduce z mod n (z < 2*n for both P-256 and P-384)
        var zero_v = Vec.zeroed(k)
        bn_sub_mod(mut z, 0, z, 0, zero_v, 0, n, 0, k)
    }

    // Order n Montgomery constants
    let n0_n = bn_mont_n0inv(n[0])
    var r1_n = Vec.zeroed(k)
    var r2_n = Vec.zeroed(k)
    bn_mont_r1_r2(mut r1_n, 0, mut r2_n, 0, n, 0, k)
    var sc = Vec.zeroed(k + 2)
    var one = Vec.zeroed(k); one[0] = 1

    // w = s^(-1) mod n; u1 = z * w mod n; u2 = r * w mod n
    var sm = Vec.zeroed(k); var zm = Vec.zeroed(k); var rm = Vec.zeroed(k)
    var wm = Vec.zeroed(k); var u1m = Vec.zeroed(k); var u2m = Vec.zeroed(k)
    var u1 = Vec.zeroed(k); var u2 = Vec.zeroed(k)
    bn_mont_mul(mut sm, 0, s, 0, r2_n, 0, n, 0, n0_n, k, mut sc)
    bn_mont_mul(mut zm, 0, z, 0, r2_n, 0, n, 0, n0_n, k, mut sc)
    bn_mont_mul(mut rm, 0, r, 0, r2_n, 0, n, 0, n0_n, k, mut sc)
    bn_mont_inv_prime(mut wm, 0, sm, 0, n, 0, n0_n, r1_n, 0, k)
    bn_mont_mul(mut u1m, 0, zm, 0, wm, 0, n, 0, n0_n, k, mut sc)
    bn_mont_mul(mut u2m, 0, rm, 0, wm, 0, n, 0, n0_n, k, mut sc)
    bn_mont_mul(mut u1, 0, u1m, 0, one, 0, n, 0, n0_n, k, mut sc)
    bn_mont_mul(mut u2, 0, u2m, 0, one, 0, n, 0, n0_n, k, mut sc)

    // Field p Montgomery constants
    let n0_p = bn_mont_n0inv(p[0])
    var r1_p = Vec.zeroed(k)
    var r2_p = Vec.zeroed(k)
    bn_mont_r1_r2(mut r1_p, 0, mut r2_p, 0, p, 0, k)
    var b_m = Vec.zeroed(k)
    bn_mont_mul(mut b_m, 0, b_raw, 0, r2_p, 0, p, 0, n0_p, k, mut sc)

    // Workspace: G(0), Q(3k), P1(6k), P2(9k), Sum(12k), tmp(15k..33k)
    var w = Vec.zeroed(36 * k)
    bn_mont_mul(mut w, 0, gx_raw, 0, r2_p, 0, p, 0, n0_p, k, mut sc)
    bn_mont_mul(mut w, k, gy_raw, 0, r2_p, 0, p, 0, n0_p, k, mut sc)
    bn_copy(mut w, 2 * k, r1_p, 0, k)

    if !ec_decode_point(mut w, 3 * k, pub_sec1, p, b_m, n0_p, r1_p, r2_p, k, mut sc) {
        return false
    }

    let u1_be = bn_to_be(u1, 0, coord_len)
    let u2_be = bn_to_be(u2, 0, coord_len)
    ec_scalar_mul_be(mut w, 6 * k, 0, u1_be, p, n0_p, k, 15 * k, mut sc)
    ec_scalar_mul_be(mut w, 9 * k, 3 * k, u2_be, p, n0_p, k, 15 * k, mut sc)
    ec_add(mut w, 12 * k, 6 * k, 9 * k, p, n0_p, k, 15 * k, mut sc)

    var rx = Vec.zeroed(k)
    var ry = Vec.zeroed(k)
    if !ec_to_affine(mut w, 12 * k, mut rx, mut ry, p, n0_p, r1_p, k, mut sc) { return false }

    // Compare (rx mod n) == r
    if bn_cmp(rx, 0, n, 0, k) >= 0 {
        var zero_v = Vec.zeroed(k)
        bn_sub_mod(mut rx, 0, rx, 0, n, 0, n, 0, k)
    }
    bn_cmp(rx, 0, r, 0, k) == 0
}

fn p256_params(mut p: Vec, mut n: Vec, mut b: Vec, mut gx: Vec, mut gy: Vec) {
    p[0]  = 0xffffffffffffffff; p[1]  = 0x00000000ffffffff; p[2]  = 0x0000000000000000; p[3]  = 0xffffffff00000001
    n[0]  = 0xf3b9cac2fc632551; n[1]  = 0xbce6faada7179e84; n[2]  = 0xffffffffffffffff; n[3]  = 0xffffffff00000000
    b[0]  = 0x3bce3c3e27d2604b; b[1]  = 0x651d06b0cc53b0f6; b[2]  = 0xb3ebbd55769886bc; b[3]  = 0x5ac635d8aa3a93e7
    gx[0] = 0xf4a13945d898c296; gx[1] = 0x77037d812deb33a0; gx[2] = 0xf8bce6e563a440f2; gx[3] = 0x6b17d1f2e12c4247
    gy[0] = 0xcbb6406837bf51f5; gy[1] = 0x2bce33576b315ece; gy[2] = 0x8ee7eb4a7c0f9e16; gy[3] = 0x4fe342e2fe1a7f9b
}

fn p384_params(mut p: Vec, mut n: Vec, mut b: Vec, mut gx: Vec, mut gy: Vec) {
    p[0]  = 0x00000000ffffffff; p[1]  = 0xffffffff00000000; p[2]  = 0xfffffffffffffffe
    p[3]  = 0xffffffffffffffff; p[4]  = 0xffffffffffffffff; p[5]  = 0xffffffffffffffff
    n[0]  = 0xecec196accc52973; n[1]  = 0x581a0db248b0a77a; n[2]  = 0xc7634d81f4372ddf
    n[3]  = 0xffffffffffffffff; n[4]  = 0xffffffffffffffff; n[5]  = 0xffffffffffffffff
    b[0]  = 0x2a85c8edd3ec2aef; b[1]  = 0xc656398d8a2ed19d; b[2]  = 0x0314088f5013875a
    b[3]  = 0x181d9c6efe814112; b[4]  = 0x988e056be3f82d19; b[5]  = 0xb3312fa7e23ee7e4
    gx[0] = 0x3a545e3872760ab7; gx[1] = 0x5502f25dbf55296c; gx[2] = 0x59f741e082542a38
    gx[3] = 0x6e1d3b628ba79b98; gx[4] = 0x8eb1c71ef320ad74; gx[5] = 0xaa87ca22be8b0537
    gy[0] = 0x7a431d7c90ea0e5f; gy[1] = 0x0a60b1ce1d7e819d; gy[2] = 0xe9da3113b5f0b8c0
    gy[3] = 0xf8f41dbd289a147c; gy[4] = 0x5d9e98bf9292dc29; gy[5] = 0x3617de4a96262c6f
}

/// Derives the 65-byte uncompressed SEC1 public key (`0x04 || x || y`) for a 32-byte P-256 private key.
pub fn p256_public_key(priv_be: Bytes) -> Bytes {
    if priv_be.len() != 32 { return Bytes.new() }
    var p = Vec.zeroed(4); var n = Vec.zeroed(4); var b = Vec.zeroed(4)
    var gx = Vec.zeroed(4); var gy = Vec.zeroed(4)
    p256_params(mut p, mut n, mut b, mut gx, mut gy)
    let n0 = bn_mont_n0inv(p[0])
    var r1 = Vec.zeroed(4); var r2 = Vec.zeroed(4)
    bn_mont_r1_r2(mut r1, 0, mut r2, 0, p, 0, 4)
    var sc = Vec.zeroed(6)
    var w = Vec.zeroed(120)
    bn_mont_mul(mut w, 0, gx, 0, r2, 0, p, 0, n0, 4, mut sc)
    bn_mont_mul(mut w, 4, gy, 0, r2, 0, p, 0, n0, 4, mut sc)
    bn_copy(mut w, 8, r1, 0, 4)
    ec_scalar_mul_be(mut w, 12, 0, priv_be, p, n0, 4, 24, mut sc)
    var x = Vec.zeroed(4); var y = Vec.zeroed(4)
    if !ec_to_affine(mut w, 12, mut x, mut y, p, n0, r1, 4, mut sc) { return Bytes.new() }
    var out = Bytes.with_capacity(65)
    out.push(4)
    out.push_bytes(bn_to_be(x, 0, 32))
    out.push_bytes(bn_to_be(y, 0, 32))
    out
}

/// Computes the 32-byte P-256 ECDHE shared secret (`x` coordinate) from 32B `priv_be` and 65B `peer_pub`.
pub fn p256_ecdhe(priv_be: Bytes, peer_pub: Bytes) -> Bytes {
    if priv_be.len() != 32 || peer_pub.len() != 65 { return Bytes.new() }
    var p = Vec.zeroed(4); var n = Vec.zeroed(4); var b = Vec.zeroed(4)
    var gx = Vec.zeroed(4); var gy = Vec.zeroed(4)
    p256_params(mut p, mut n, mut b, mut gx, mut gy)
    let n0 = bn_mont_n0inv(p[0])
    var r1 = Vec.zeroed(4); var r2 = Vec.zeroed(4)
    bn_mont_r1_r2(mut r1, 0, mut r2, 0, p, 0, 4)
    var sc = Vec.zeroed(6)
    var bm = Vec.zeroed(4)
    bn_mont_mul(mut bm, 0, b, 0, r2, 0, p, 0, n0, 4, mut sc)
    var w = Vec.zeroed(120)
    if !ec_decode_point(mut w, 0, peer_pub, p, bm, n0, r1, r2, 4, mut sc) { return Bytes.new() }
    ec_scalar_mul_be(mut w, 12, 0, priv_be, p, n0, 4, 24, mut sc)
    var x = Vec.zeroed(4); var y = Vec.zeroed(4)
    if !ec_to_affine(mut w, 12, mut x, mut y, p, n0, r1, 4, mut sc) { return Bytes.new() }
    bn_to_be(x, 0, 32)
}

/// Verifies an ECDSA P-256 signature (`r_be`, `s_be`) over `hash_be` (SHA-256) against 65B `pub_sec1`.
pub fn p256_ecdsa_verify(pub_sec1: Bytes, hash_be: Bytes, r_be: Bytes, s_be: Bytes) -> bool {
    var p = Vec.zeroed(4); var n = Vec.zeroed(4); var b = Vec.zeroed(4)
    var gx = Vec.zeroed(4); var gy = Vec.zeroed(4)
    p256_params(mut p, mut n, mut b, mut gx, mut gy)
    ec_verify_generic(4, p, n, b, gx, gy, pub_sec1, hash_be, r_be, s_be)
}

/// Signs 32-byte `hash_be` using 32-byte P-256 private key `priv_be`, returning ASN.1 DER `SEQUENCE { r, s }`.
pub fn p256_ecdsa_sign_der(priv_be: Bytes, hash_be: Bytes) -> Bytes {
    if priv_be.len() != 32 || hash_be.len() != 32 { return Bytes.new() }
    var p = Vec.zeroed(4); var n = Vec.zeroed(4); var b = Vec.zeroed(4)
    var gx = Vec.zeroed(4); var gy = Vec.zeroed(4)
    p256_params(mut p, mut n, mut b, mut gx, mut gy)

    let n0_p = bn_mont_n0inv(p[0])
    var r1_p = Vec.zeroed(4); var r2_p = Vec.zeroed(4)
    bn_mont_r1_r2(mut r1_p, 0, mut r2_p, 0, p, 0, 4)

    let n0_n = bn_mont_n0inv(n[0])
    var r1_n = Vec.zeroed(4); var r2_n = Vec.zeroed(4)
    bn_mont_r1_r2(mut r1_n, 0, mut r2_n, 0, n, 0, 4)

    var sc = Vec.zeroed(6)
    var one = Vec.zeroed(4); one[0] = 1
    var d = Vec.zeroed(4); bn_from_be(mut d, 0, priv_be, 4)
    var z = Vec.zeroed(4); bn_from_be(mut z, 0, hash_be, 4)
    if bn_cmp(z, 0, n, 0, 4) >= 0 { bn_sub_mod(mut z, 0, z, 0, n, 0, n, 0, 4) }

    var dm = Vec.zeroed(4); var zm = Vec.zeroed(4)
    bn_mont_mul(mut dm, 0, d, 0, r2_n, 0, n, 0, n0_n, 4, mut sc)
    bn_mont_mul(mut zm, 0, z, 0, r2_n, 0, n, 0, n0_n, 4, mut sc)

    var w = Vec.zeroed(120)
    bn_mont_mul(mut w, 0, gx, 0, r2_p, 0, p, 0, n0_p, 4, mut sc)
    bn_mont_mul(mut w, 4, gy, 0, r2_p, 0, p, 0, n0_p, 4, mut sc)
    bn_copy(mut w, 8, r1_p, 0, 4)

    var attempt: i64 = 0
    while attempt < 32 {
        attempt += 1
        // Cryptographic hedged nonce: HMAC-SHA256(priv || rand, hash || attempt)
        var k_seed = Bytes.with_capacity(65)
        k_seed.push_bytes(priv_be)
        k_seed.push_bytes(random_bytes(32))
        k_seed.push(attempt)
        let k_be = hmac_sha256_raw(k_seed, hash_be)
        var k_val = Vec.zeroed(4)
        bn_from_be(mut k_val, 0, k_be, 4)
        if bn_is_zero(k_val, 0, 4) || bn_cmp(k_val, 0, n, 0, 4) >= 0 { continue }

        ec_scalar_mul_be(mut w, 12, 0, k_be, p, n0_p, 4, 24, mut sc)
        var rx = Vec.zeroed(4); var ry = Vec.zeroed(4)
        if !ec_to_affine(mut w, 12, mut rx, mut ry, p, n0_p, r1_p, 4, mut sc) { continue }
        if bn_cmp(rx, 0, n, 0, 4) >= 0 { bn_sub_mod(mut rx, 0, rx, 0, n, 0, n, 0, 4) }
        if bn_is_zero(rx, 0, 4) { continue }

        var km = Vec.zeroed(4); var kinv = Vec.zeroed(4); var rm = Vec.zeroed(4)
        var rd = Vec.zeroed(4); var sm = Vec.zeroed(4); var s = Vec.zeroed(4)
        bn_mont_mul(mut km, 0, k_val, 0, r2_n, 0, n, 0, n0_n, 4, mut sc)
        bn_mont_inv_prime(mut kinv, 0, km, 0, n, 0, n0_n, r1_n, 0, 4)
        bn_mont_mul(mut rm, 0, rx, 0, r2_n, 0, n, 0, n0_n, 4, mut sc)
        bn_mont_mul(mut rd, 0, rm, 0, dm, 0, n, 0, n0_n, 4, mut sc)
        bn_add_mod(mut rd, 0, zm, 0, rd, 0, n, 0, 4)
        bn_mont_mul(mut sm, 0, kinv, 0, rd, 0, n, 0, n0_n, 4, mut sc)
        bn_mont_mul(mut s, 0, sm, 0, one, 0, n, 0, n0_n, 4, mut sc)
        if bn_is_zero(s, 0, 4) { continue }

        let r_be = bn_to_be(rx, 0, 32)
        let s_be = bn_to_be(s, 0, 32)
        return der_encode_ecdsa_sig(r_be, s_be)
    }
    Bytes.new()
}

fn der_push_uint(mut out: Bytes, b: Bytes) {
    var i: i64 = 0
    while i < b.len() - 1 && b[i] == 0 { i += 1 }
    let need_pad = (b[i] & 128) != 0
    let vlen = (b.len() - i) + (if need_pad { 1 } else { 0 })
    out.push(2) // INTEGER
    out.push(vlen)
    if need_pad { out.push(0) }
    out.push_bytes_slice(b, i, b.len() - i)
}

fn der_encode_ecdsa_sig(r_be: Bytes, s_be: Bytes) -> Bytes {
    var inner = Bytes.with_capacity(72)
    der_push_uint(mut inner, r_be)
    der_push_uint(mut inner, s_be)
    var out = Bytes.with_capacity(inner.len() + 2)
    out.push(0x30) // SEQUENCE
    out.push(inner.len())
    out.push_bytes(inner)
    out
}

/// Verifies an ECDSA P-384 signature (`r_be`, `s_be`) over `hash_be` (SHA-384) against 97B `pub_sec1`.
pub fn p384_ecdsa_verify(pub_sec1: Bytes, hash_be: Bytes, r_be: Bytes, s_be: Bytes) -> bool {
    var p = Vec.zeroed(6); var n = Vec.zeroed(6); var b = Vec.zeroed(6)
    var gx = Vec.zeroed(6); var gy = Vec.zeroed(6)
    p384_params(mut p, mut n, mut b, mut gx, mut gy)
    ec_verify_generic(6, p, n, b, gx, gy, pub_sec1, hash_be, r_be, s_be)
}

// ===========================================================================
// 7. Pure-Grace RSA (1024..4096-bit) PKCS#1 v1.5 & RSA-PSS Verify (RFC 8017)
// ===========================================================================

fn rsa_strip_leading_zeros(b: Bytes) -> Bytes {
    var i: i64 = 0
    while i < b.len() && b[i] == 0 { i += 1 }
    b.slice_copy(i, b.len() - i)
}

// Computes sig^e mod n -> big-endian Bytes of length `mod_len`, or empty on invalid inputs
fn rsa_public_op(n_be_raw: Bytes, e_be_raw: Bytes, sig_be: Bytes) -> Bytes {
    let n_be = rsa_strip_leading_zeros(n_be_raw)
    let e_be = rsa_strip_leading_zeros(e_be_raw)
    let mod_len = n_be.len()
    if mod_len < 128 || mod_len > 512 || e_be.len() == 0 { return Bytes.new() }
    if (n_be[mod_len - 1] & 1) == 0 { return Bytes.new() } // n must be odd
    if sig_be.len() > mod_len { return Bytes.new() }

    let k = (mod_len + 7) >> 3
    var n = Vec.zeroed(k)
    var s = Vec.zeroed(k)
    bn_from_be(mut n, 0, n_be, k)
    bn_from_be(mut s, 0, sig_be, k)
    if bn_cmp(s, 0, n, 0, k) >= 0 { return Bytes.new() }

    let n0 = bn_mont_n0inv(n[0])
    var r1 = Vec.zeroed(k)
    var r2 = Vec.zeroed(k)
    bn_mont_r1_r2(mut r1, 0, mut r2, 0, n, 0, k)
    var sc = Vec.zeroed(k + 2)
    var sm = Vec.zeroed(k)
    var res_m = Vec.zeroed(k)
    var res = Vec.zeroed(k)
    var one = Vec.zeroed(k); one[0] = 1

    bn_mont_mul(mut sm, 0, s, 0, r2, 0, n, 0, n0, k, mut sc)
    bn_mont_pow_be(mut res_m, 0, sm, 0, e_be, n, 0, n0, r1, 0, k)
    bn_mont_mul(mut res, 0, res_m, 0, one, 0, n, 0, n0, k, mut sc)
    bn_to_be(res, 0, mod_len)
}

fn rsa_hash_by_len(hash_len: i64, data: Bytes) -> Bytes {
    if hash_len == 48 { return sha384_raw(data) }
    if hash_len == 64 { return sha512_raw(data) }
    sha256_raw(data)
}

/// Verifies an RSASSA-PKCS1-v1_5 signature (`hash_len`: 32=SHA-256, 48=SHA-384, 64=SHA-512).
pub fn rsa_verify_pkcs1(n_be: Bytes, e_be: Bytes, hash_len: i64, digest: Bytes, sig_be: Bytes) -> bool {
    if digest.len() != hash_len { return false }
    let em = rsa_public_op(n_be, e_be, sig_be)
    let em_len = em.len()
    if em_len < 128 { return false }

    // RFC 8017 §9.2 DER DigestInfo prefixes
    var prefix = Bytes.with_capacity(20)
    if hash_len == 32 {
        // 30 31 30 0d 06 09 60 86 48 01 65 03 04 02 01 05 00 04 20
        prefix.push(0x30); prefix.push(0x31); prefix.push(0x30); prefix.push(0x0d)
        prefix.push(0x06); prefix.push(0x09); prefix.push(0x60); prefix.push(0x86)
        prefix.push(0x48); prefix.push(0x01); prefix.push(0x65); prefix.push(0x03)
        prefix.push(0x04); prefix.push(0x02); prefix.push(0x01); prefix.push(0x05)
        prefix.push(0x00); prefix.push(0x04); prefix.push(0x20)
    } else if hash_len == 48 {
        // 30 41 30 0d 06 09 60 86 48 01 65 03 04 02 02 05 00 04 30
        prefix.push(0x30); prefix.push(0x41); prefix.push(0x30); prefix.push(0x0d)
        prefix.push(0x06); prefix.push(0x09); prefix.push(0x60); prefix.push(0x86)
        prefix.push(0x48); prefix.push(0x01); prefix.push(0x65); prefix.push(0x03)
        prefix.push(0x04); prefix.push(0x02); prefix.push(0x02); prefix.push(0x05)
        prefix.push(0x00); prefix.push(0x04); prefix.push(0x30)
    } else if hash_len == 64 {
        // 30 51 30 0d 06 09 60 86 48 01 65 03 04 02 03 05 00 04 40
        prefix.push(0x30); prefix.push(0x51); prefix.push(0x30); prefix.push(0x0d)
        prefix.push(0x06); prefix.push(0x09); prefix.push(0x60); prefix.push(0x86)
        prefix.push(0x48); prefix.push(0x01); prefix.push(0x65); prefix.push(0x03)
        prefix.push(0x04); prefix.push(0x02); prefix.push(0x03); prefix.push(0x05)
        prefix.push(0x00); prefix.push(0x04); prefix.push(0x40)
    } else {
        return false
    }

    let t_len = prefix.len() + hash_len
    if em_len < t_len + 11 { return false }

    var expected = Bytes.with_capacity(em_len)
    expected.push(0x00)
    expected.push(0x01)
    let ps_len = em_len - t_len - 3
    var i: i64 = 0
    while i < ps_len { expected.push(0xff); i += 1 }
    expected.push(0x00)
    expected.push_bytes(prefix)
    expected.push_bytes(digest)
    ct_eq_bytes(em, expected)
}

fn rsa_mgf1(hash_len: i64, seed: Bytes, mask_len: i64) -> Bytes {
    var out = Bytes.with_capacity(mask_len)
    var ctr: i64 = 0
    var buf = Bytes.with_capacity(seed.len() + 4)
    while out.len() < mask_len {
        buf.clear()
        buf.push_bytes(seed)
        buf.push_u32_be(ctr)
        let h = rsa_hash_by_len(hash_len, buf)
        let need = mask_len - out.len()
        var take_n = h.len()
        if take_n > need { take_n = need }
        out.push_bytes_slice(h, 0, take_n)
        ctr += 1
    }
    out
}

/// Verifies an RSASSA-PSS signature (`hash_len`: 32=SHA-256, 48=SHA-384, 64=SHA-512)
/// as required by TLS 1.3 `CertificateVerify` (`rsa_pss_rsae_*`).
pub fn rsa_verify_pss(n_be_raw: Bytes, e_be: Bytes, hash_len: i64, digest: Bytes, sig_be: Bytes) -> bool {
    if digest.len() != hash_len { return false }
    let n_be = rsa_strip_leading_zeros(n_be_raw)
    if n_be.len() < 128 { return false }
    // Compute exact modulus bit length
    var top_bits: i64 = 0
    var tb = n_be[0]
    while tb > 0 { top_bits += 1; tb = tb >> 1 }
    let mod_bits = (n_be.len() - 1) * 8 + top_bits
    let em_bits = mod_bits - 1
    let em_len = (em_bits + 7) >> 3

    let em_full = rsa_public_op(n_be, e_be, sig_be)
    if em_full.len() == 0 { return false }
    var em = em_full
    if em_full.len() > em_len {
        if em_full[0] != 0 { return false }
        em = em_full.slice_copy(em_full.len() - em_len, em_len)
    }
    if em.len() < hash_len + 2 { return false }
    if em[em.len() - 1] != 0xbc { return false }

    let db_len = em.len() - hash_len - 1
    let unused_bits = 8 * em.len() - em_bits
    let top_mask = bits.lshr(0xff, unused_bits) & 0xff
    if (em[0] & (top_mask ^ 0xff)) != 0 { return false }

    let h = em.slice_copy(db_len, hash_len)
    let db_mask = rsa_mgf1(hash_len, h, db_len)
    var db = Bytes.with_capacity(db_len)
    var i: i64 = 0
    while i < db_len {
        db.push(em[i] ^ db_mask[i])
        i += 1
    }
    db[0] = db[0] & top_mask

    // Locate 0x00...0x00 || 0x01 || salt
    var sep: i64 = 0
    while sep < db_len && db[sep] == 0 { sep += 1 }
    if sep >= db_len || db[sep] != 0x01 { return false }
    let salt_off = sep + 1
    let salt_len = db_len - salt_off

    var m_prime = Bytes.with_capacity(8 + hash_len + salt_len)
    i = 0; while i < 8 { m_prime.push(0); i += 1 }
    m_prime.push_bytes(digest)
    m_prime.push_bytes_slice(db, salt_off, salt_len)
    let h_prime = rsa_hash_by_len(hash_len, m_prime)
    ct_eq_bytes(h, h_prime)
}

// ===========================================================================
// 9. Pure-Grace RFC 1321 MD5 & RFC 2898 / RFC 8018 PBKDF2-HMAC-SHA256
// ===========================================================================

/// Computes the 16-byte raw RFC 1321 MD5 digest of `msg` (for legacy protocol interop such as PostgreSQL MD5 auth).
pub fn md5_raw(msg: Bytes) -> Bytes {
    let mlen = msg.len()
    let bit_len = mlen * 8
    var pad_len = mlen + 1
    while (pad_len % 64) != 56 { pad_len += 1 }
    var buf = Bytes.zeroed(pad_len + 8)
    var i: i64 = 0
    while i < mlen { buf[i] = msg[i]; i += 1 }
    buf[mlen] = 0x80
    buf.write_u64_le(pad_len, bit_len)

    var s = Vec.with_capacity(64)
    s.push(7); s.push(12); s.push(17); s.push(22); s.push(7); s.push(12); s.push(17); s.push(22)
    s.push(7); s.push(12); s.push(17); s.push(22); s.push(7); s.push(12); s.push(17); s.push(22)
    s.push(5); s.push(9);  s.push(14); s.push(20); s.push(5); s.push(9);  s.push(14); s.push(20)
    s.push(5); s.push(9);  s.push(14); s.push(20); s.push(5); s.push(9);  s.push(14); s.push(20)
    s.push(4); s.push(11); s.push(16); s.push(23); s.push(4); s.push(11); s.push(16); s.push(23)
    s.push(4); s.push(11); s.push(16); s.push(23); s.push(4); s.push(11); s.push(16); s.push(23)
    s.push(6); s.push(10); s.push(15); s.push(21); s.push(6); s.push(10); s.push(15); s.push(21)
    s.push(6); s.push(10); s.push(15); s.push(21); s.push(6); s.push(10); s.push(15); s.push(21)

    var k = Vec.with_capacity(64)
    k.push(0xd76aa478); k.push(0xe8c7b756); k.push(0x242070db); k.push(0xc1bdceee)
    k.push(0xf57c0faf); k.push(0x4787c62a); k.push(0xa8304613); k.push(0xfd469501)
    k.push(0x698098d8); k.push(0x8b44f7af); k.push(0xffff5bb1); k.push(0x895cd7be)
    k.push(0x6b901122); k.push(0xfd987193); k.push(0xa679438e); k.push(0x49b40821)
    k.push(0xf61e2562); k.push(0xc040b340); k.push(0x265e5a51); k.push(0xe9b6c7aa)
    k.push(0xd62f105d); k.push(0x02441453); k.push(0xd8a1e681); k.push(0xe7d3fbc8)
    k.push(0x21e1cde6); k.push(0xc33707d6); k.push(0xf4d50d87); k.push(0x455a14ed)
    k.push(0xa9e3e905); k.push(0xfcefa3f8); k.push(0x676f02d9); k.push(0x8d2a4c8a)
    k.push(0xfffa3942); k.push(0x8771f681); k.push(0x6d9d6122); k.push(0xfde5380c)
    k.push(0xa4beea44); k.push(0x4bdecfa9); k.push(0xf6bb4b60); k.push(0xbebfbc70)
    k.push(0x289b7ec6); k.push(0xeaa127fa); k.push(0xd4ef3085); k.push(0x04881d05)
    k.push(0xd9d4d039); k.push(0xe6db99e5); k.push(0x1fa27cf8); k.push(0xc4ac5665)
    k.push(0xf4292244); k.push(0x432aff97); k.push(0xab9423a7); k.push(0xfc93a039)
    k.push(0x655b59c3); k.push(0x8f0ccc92); k.push(0xffeff47d); k.push(0x85845dd1)
    k.push(0x6fa87e4f); k.push(0xfe2ce6e0); k.push(0xa3014314); k.push(0x4e0811a1)
    k.push(0xf7537e82); k.push(0xbd3af235); k.push(0x2ad7d2bb); k.push(0xeb86d391)

    var a0: i64 = 0x67452301
    var b0: i64 = 0xefcdab89
    var c0: i64 = 0x98badcfe
    var d0: i64 = 0x10325476
    var m = Vec.zeroed(16)

    var off: i64 = 0
    while off < buf.len() {
        var j: i64 = 0
        while j < 16 { m[j] = buf.read_u32_le(off + j * 4); j += 1 }
        var a = a0; var b = b0; var c = c0; var d = d0
        j = 0
        while j < 64 {
            var f: i64 = 0
            var g: i64 = 0
            if j < 16 {
                f = (b & c) | ((~b & 0xFFFFFFFF) & d)
                g = j
            } else if j < 32 {
                f = (d & b) | ((~d & 0xFFFFFFFF) & c)
                g = (5 * j + 1) & 15
            } else if j < 48 {
                f = b ^ c ^ d
                g = (3 * j + 5) & 15
            } else {
                f = c ^ (b | (~d & 0xFFFFFFFF))
                g = (7 * j) & 15
            }
            let tmp = (a + f + k[j] + m[g]) & 0xFFFFFFFF
            a = d; d = c; c = b
            b = (b + bits.rotl32(tmp, s[j])) & 0xFFFFFFFF
            j += 1
        }
        a0 = (a0 + a) & 0xFFFFFFFF
        b0 = (b0 + b) & 0xFFFFFFFF
        c0 = (c0 + c) & 0xFFFFFFFF
        d0 = (d0 + d) & 0xFFFFFFFF
        off += 64
    }
    var out = Bytes.with_capacity(16)
    out.push_u32_le(a0); out.push_u32_le(b0); out.push_u32_le(c0); out.push_u32_le(d0)
    out
}

/// Computes the 32-character lowercase hex RFC 1321 MD5 digest of `b`.
pub fn md5_bytes(b: Bytes) -> str {
    enc.hex_encode_bytes(md5_raw(b))
}

/// Computes the 32-character lowercase hex RFC 1321 MD5 digest of `s`.
pub fn md5_str(s: str) -> str {
    md5_bytes(Bytes.from_str(s))
}

/// Derives `dk_len` bytes using RFC 8018 PBKDF2-HMAC-SHA256 (hardware SHA-NI accelerated).
pub fn pbkdf2_hmac_sha256(password: Bytes, salt: Bytes, iterations: i64, dk_len: i64) -> Bytes {
    var out = Bytes.with_capacity(if dk_len > 0 { dk_len } else { 0 })
    if iterations <= 0 || dk_len <= 0 { return out }
    var blk_idx: i64 = 1
    var sb = Bytes.with_capacity(salt.len() + 4)
    while out.len() < dk_len {
        sb.clear()
        sb.push_bytes(salt)
        sb.push_u32_be(blk_idx)
        var u = hmac_sha256_raw(password, sb)
        var t = u.slice_copy(0, 32)
        var it: i64 = 1
        while it < iterations {
            u = hmac_sha256_raw(password, u)
            var j: i64 = 0
            while j < 32 { t[j] = t[j] ^ u[j]; j += 1 }
            it += 1
        }
        let need = dk_len - out.len()
        let take_n = if need < 32 { need } else { 32 }
        out.push_bytes_slice(t, 0, take_n)
        blk_idx += 1
    }
    out
}
