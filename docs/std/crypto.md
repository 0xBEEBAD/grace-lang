# `std.crypto`

```grace
use std.crypto
```

Grace Zero-Dependency Cryptographic Suite (`std.crypto`).

Combines hardware-accelerated symmetric/hash kernels (SHA-NI / ARMv8 SHA2,
AVX2 8-block ChaCha20, AES-NI + PCLMULQDQ AES-GCM, OS CSPRNG) with
100% pure-Grace constant-time asymmetric & AEAD cryptography:
- SHA-256, SHA-384, SHA-512 (FIPS 180-4) & SHA-1 (RFC 6455 WebSocket handshake)
- HMAC-SHA256 / SHA384 / SHA512 (RFC 2104 / RFC 4231)
- HKDF-SHA256 / SHA384 (RFC 5869) & TLS 1.3 `HKDF-Expand-Label` (RFC 8446)
- ChaCha20, Poly1305 & ChaCha20-Poly1305 AEAD (RFC 8439)
- AES-128-GCM & AES-256-GCM AEAD (NIST SP 800-38D)
- X25519 Curve25519 ECDH (RFC 7748, 5x51-bit constant-time Montgomery ladder)
- Ed25519 Sign & Verify (RFC 8032)
- NIST P-256 (`secp256r1`) ECDHE + ECDSA-SHA256 Sign & Verify
- NIST P-384 (`secp384r1`) ECDSA-SHA384 Verify
- RSA (1024..4096-bit) RSASSA-PKCS1-v1_5 & RSASSA-PSS Verify (RFC 8017)

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/crypto.grace)

## Functions

### `random_bytes` · [L26](https://github.com/egoist/grace/blob/master/std/crypto.grace#L26)

```grace
pub fn random_bytes(n: i64) -> Bytes
```

Returns `n` cryptographically secure random bytes from the OS CSPRNG
(`getrandom` on Linux, `arc4random_buf` on macOS/BSD, `RtlGenRandom` on Windows).

### `fill_random` · [L31](https://github.com/egoist/grace/blob/master/std/crypto.grace#L31)

```grace
pub fn fill_random(mut b: Bytes)
```

Fills `b` in place with cryptographically secure random bytes.

### `sha256_str` · [L36](https://github.com/egoist/grace/blob/master/std/crypto.grace#L36)

```grace
pub fn sha256_str(s: str) -> str
```

Computes the 64-character lowercase hex SHA-256 digest of `s`.

### `sha256_bytes` · [L41](https://github.com/egoist/grace/blob/master/std/crypto.grace#L41)

```grace
pub fn sha256_bytes(b: Bytes) -> str
```

Computes the 64-character lowercase hex SHA-256 digest of `b`.

### `sha256_raw` · [L46](https://github.com/egoist/grace/blob/master/std/crypto.grace#L46)

```grace
pub fn sha256_raw(b: Bytes) -> Bytes
```

Computes the 32-byte raw SHA-256 digest of `b` into an owned `Bytes` buffer.

### `sha384_raw` · [L51](https://github.com/egoist/grace/blob/master/std/crypto.grace#L51)

```grace
pub fn sha384_raw(b: Bytes) -> Bytes
```

Computes the 48-byte raw SHA-384 digest of `b`.

### `sha384_bytes` · [L56](https://github.com/egoist/grace/blob/master/std/crypto.grace#L56)

```grace
pub fn sha384_bytes(b: Bytes) -> str
```

Computes the 96-character lowercase hex SHA-384 digest of `b`.

### `sha512_raw` · [L61](https://github.com/egoist/grace/blob/master/std/crypto.grace#L61)

```grace
pub fn sha512_raw(b: Bytes) -> Bytes
```

Computes the 64-byte raw SHA-512 digest of `b`.

### `sha512_bytes` · [L66](https://github.com/egoist/grace/blob/master/std/crypto.grace#L66)

```grace
pub fn sha512_bytes(b: Bytes) -> str
```

Computes the 128-character lowercase hex SHA-512 digest of `b`.

### `sha1_raw` · [L71](https://github.com/egoist/grace/blob/master/std/crypto.grace#L71)

```grace
pub fn sha1_raw(b: Bytes) -> Bytes
```

Computes the 20-byte raw SHA-1 digest of `b` (for RFC 6455 WebSocket `Sec-WebSocket-Accept`).

### `hmac_sha256_str` · [L76](https://github.com/egoist/grace/blob/master/std/crypto.grace#L76)

```grace
pub fn hmac_sha256_str(key: str, msg: str) -> str
```

Computes the 64-character lowercase hex HMAC-SHA256 of `msg` with `key`.

### `hmac_sha256_raw` · [L81](https://github.com/egoist/grace/blob/master/std/crypto.grace#L81)

```grace
pub fn hmac_sha256_raw(key: Bytes, msg: Bytes) -> Bytes
```

Computes the 32-byte raw HMAC-SHA256 of `msg` with `key`.

### `hmac_sha384_raw` · [L86](https://github.com/egoist/grace/blob/master/std/crypto.grace#L86)

```grace
pub fn hmac_sha384_raw(key: Bytes, msg: Bytes) -> Bytes
```

Computes the 48-byte raw HMAC-SHA384 of `msg` with `key`.

### `hmac_sha512_raw` · [L91](https://github.com/egoist/grace/blob/master/std/crypto.grace#L91)

```grace
pub fn hmac_sha512_raw(key: Bytes, msg: Bytes) -> Bytes
```

Computes the 64-byte raw HMAC-SHA512 of `msg` with `key`.

### `chacha20_block` · [L96](https://github.com/egoist/grace/blob/master/std/crypto.grace#L96)

```grace
pub fn chacha20_block(key: Bytes, nonce: Bytes, counter: i64) -> Bytes
```

Computes a single 64-byte RFC 8439 ChaCha20 keystream block.

### `chacha20_xor` · [L102](https://github.com/egoist/grace/blob/master/std/crypto.grace#L102)

```grace
pub fn chacha20_xor(mut data: Bytes, key: Bytes, nonce: Bytes, counter: i64)
```

Applies RFC 8439 ChaCha20 XOR stream cipher to `data` in place given
32-byte `key`, 12-byte `nonce`, and initial 32-bit block `counter`.

### `aes_gcm_seal` · [L108](https://github.com/egoist/grace/blob/master/std/crypto.grace#L108)

```grace
pub fn aes_gcm_seal(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes) -> Bytes
```

Encrypts `pt` with AES-128-GCM (16B key) or AES-256-GCM (32B key) and 12B `nonce`,
returning `ciphertext || tag(16)`. Uses VAES + VPCLMULQDQ / AES-NI + PCLMULQDQ when available.

### `aes_gcm_seal_into` · [L113](https://github.com/egoist/grace/blob/master/std/crypto.grace#L113)

```grace
pub fn aes_gcm_seal_into(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes, mut out: Bytes)
```

Zero-allocation AES-128/256-GCM seal into pre-allocated `out` (`ciphertext || tag(16)`).

### `aes_gcm_open_into` · [L118](https://github.com/egoist/grace/blob/master/std/crypto.grace#L118)

```grace
pub fn aes_gcm_open_into(key: Bytes, nonce: Bytes, aad: Bytes, ct_and_tag: Bytes, mut out: Bytes) -> bool
```

Decrypts & verifies `ct_and_tag` with AES-128/256-GCM into `out`. Returns `true` iff valid.

### `ct_eq_bytes` · [L123](https://github.com/egoist/grace/blob/master/std/crypto.grace#L123)

```grace
pub fn ct_eq_bytes(a: Bytes, b: Bytes) -> bool
```

Constant-time equality comparison over two `Bytes` buffers (no timing side channel).

### `ct_eq_str` · [L128](https://github.com/egoist/grace/blob/master/std/crypto.grace#L128)

```grace
pub fn ct_eq_str(a: str, b: str) -> bool
```

Constant-time equality comparison over two strings.

### `hkdf_extract` · [L137](https://github.com/egoist/grace/blob/master/std/crypto.grace#L137)

```grace
pub fn hkdf_extract(hash_len: i64, salt: Bytes, ikm: Bytes) -> Bytes
```

Computes `HKDF-Extract` using SHA-256 (`hash_len = 32`) or SHA-384 (`hash_len = 48`).

### `hkdf_expand` · [L148](https://github.com/egoist/grace/blob/master/std/crypto.grace#L148)

```grace
pub fn hkdf_expand(hash_len: i64, prk: Bytes, info: Bytes, out_len: i64) -> Bytes
```

Computes `HKDF-Expand` using SHA-256 (`hash_len = 32`) or SHA-384 (`hash_len = 48`).

### `hkdf_expand_label` · [L172](https://github.com/egoist/grace/blob/master/std/crypto.grace#L172)

```grace
pub fn hkdf_expand_label(hash_len: i64, secret: Bytes, label: str, context: Bytes, out_len: i64) -> Bytes
```

Computes TLS 1.3 `HKDF-Expand-Label(Secret, "tls13 " + label, Context, Length)`.

### `poly1305_mac` · [L213](https://github.com/egoist/grace/blob/master/std/crypto.grace#L213)

```grace
pub fn poly1305_mac(key: Bytes, msg: Bytes) -> Bytes
```

Computes the 16-byte RFC 8439 Poly1305 MAC over `msg` using 32-byte one-time `key`.

### `chacha20_poly1305_seal` · [L358](https://github.com/egoist/grace/blob/master/std/crypto.grace#L358)

```grace
pub fn chacha20_poly1305_seal(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes) -> Bytes
```

Encrypts `pt` using RFC 8439 ChaCha20-Poly1305 AEAD, returning `ciphertext || tag(16)`.

### `chacha20_poly1305_seal_into` · [L363](https://github.com/egoist/grace/blob/master/std/crypto.grace#L363)

```grace
pub fn chacha20_poly1305_seal_into(key: Bytes, nonce: Bytes, aad: Bytes, pt: Bytes, mut out: Bytes)
```

Zero-allocation RFC 8439 ChaCha20-Poly1305 seal into `out` (`ciphertext || tag(16)`).

### `chacha20_poly1305_open_into` · [L369](https://github.com/egoist/grace/blob/master/std/crypto.grace#L369)

```grace
pub fn chacha20_poly1305_open_into(key: Bytes, nonce: Bytes, aad: Bytes, ct_and_tag: Bytes, mut out: Bytes) -> bool
```

Decrypts & verifies `ct_and_tag` using RFC 8439 ChaCha20-Poly1305 AEAD into `out`.
Returns `true` iff authentication tag verifies in constant time.

### `x25519` · [L696](https://github.com/egoist/grace/blob/master/std/crypto.grace#L696)

```grace
pub fn x25519(scalar: Bytes, u_coord: Bytes) -> Bytes
```

Computes RFC 7748 X25519 scalar multiplication `scalar * u_coord` (both 32 bytes)
in constant time using a 5x51-bit Montgomery ladder.

### `x25519_public_key` · [L701](https://github.com/egoist/grace/blob/master/std/crypto.grace#L701)

```grace
pub fn x25519_public_key(scalar: Bytes) -> Bytes
```

Derives the 32-byte X25519 public key for 32-byte private key `scalar`.

### `ed25519_public_key` · [L706](https://github.com/egoist/grace/blob/master/std/crypto.grace#L706)

```grace
pub fn ed25519_public_key(seed: Bytes) -> Bytes
```

Derives the 32-byte Ed25519 public key from a 32-byte private `seed`.

### `ed25519_sign` · [L711](https://github.com/egoist/grace/blob/master/std/crypto.grace#L711)

```grace
pub fn ed25519_sign(seed: Bytes, msg: Bytes) -> Bytes
```

Signs `msg` with 32-byte Ed25519 private `seed` (RFC 8032), returning 64-byte signature.

### `ed25519_verify` · [L716](https://github.com/egoist/grace/blob/master/std/crypto.grace#L716)

```grace
pub fn ed25519_verify(pubkey: Bytes, msg: Bytes, sig: Bytes) -> bool
```

Verifies a 64-byte Ed25519 `sig` over `msg` against 32-byte `pubkey` (RFC 8032).

### `p256_public_key` · [L1315](https://github.com/egoist/grace/blob/master/std/crypto.grace#L1315)

```grace
pub fn p256_public_key(priv_be: Bytes) -> Bytes
```

Derives the 65-byte uncompressed SEC1 public key (`0x04 || x || y`) for a 32-byte P-256 private key.

### `p256_ecdhe` · [L1339](https://github.com/egoist/grace/blob/master/std/crypto.grace#L1339)

```grace
pub fn p256_ecdhe(priv_be: Bytes, peer_pub: Bytes) -> Bytes
```

Computes the 32-byte P-256 ECDHE shared secret (`x` coordinate) from 32B `priv_be` and 65B `peer_pub`.

### `p256_ecdsa_verify` · [L1359](https://github.com/egoist/grace/blob/master/std/crypto.grace#L1359)

```grace
pub fn p256_ecdsa_verify(pub_sec1: Bytes, hash_be: Bytes, r_be: Bytes, s_be: Bytes) -> bool
```

Verifies an ECDSA P-256 signature (`r_be`, `s_be`) over `hash_be` (SHA-256) against 65B `pub_sec1`.

### `p256_ecdsa_sign_der` · [L1367](https://github.com/egoist/grace/blob/master/std/crypto.grace#L1367)

```grace
pub fn p256_ecdsa_sign_der(priv_be: Bytes, hash_be: Bytes) -> Bytes
```

Signs 32-byte `hash_be` using 32-byte P-256 private key `priv_be`, returning ASN.1 DER `SEQUENCE { r, s }`.

### `p384_ecdsa_verify` · [L1456](https://github.com/egoist/grace/blob/master/std/crypto.grace#L1456)

```grace
pub fn p384_ecdsa_verify(pub_sec1: Bytes, hash_be: Bytes, r_be: Bytes, s_be: Bytes) -> bool
```

Verifies an ECDSA P-384 signature (`r_be`, `s_be`) over `hash_be` (SHA-384) against 97B `pub_sec1`.

### `rsa_verify_pkcs1` · [L1512](https://github.com/egoist/grace/blob/master/std/crypto.grace#L1512)

```grace
pub fn rsa_verify_pkcs1(n_be: Bytes, e_be: Bytes, hash_len: i64, digest: Bytes, sig_be: Bytes) -> bool
```

Verifies an RSASSA-PKCS1-v1_5 signature (`hash_len`: 32=SHA-256, 48=SHA-384, 64=SHA-512).

### `rsa_verify_pss` · [L1580](https://github.com/egoist/grace/blob/master/std/crypto.grace#L1580)

```grace
pub fn rsa_verify_pss(n_be_raw: Bytes, e_be: Bytes, hash_len: i64, digest: Bytes, sig_be: Bytes) -> bool
```

Verifies an RSASSA-PSS signature (`hash_len`: 32=SHA-256, 48=SHA-384, 64=SHA-512)
as required by TLS 1.3 `CertificateVerify` (`rsa_pss_rsae_*`).

