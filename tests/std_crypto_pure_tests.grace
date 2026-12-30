// tests/std_crypto_pure_tests.grace — Exhaustive FIPS / RFC / NIST / BLAKE3 Test Vectors
// and Cross-Verification Tests for `std.crypto_pure`.

use std.str
use std.crypto
use std.crypto_pure
use std.crypto_pure.{Sha256, Sha512, Blake3}

// Helper: decode hex string to Bytes
fn from_hex(s: str) -> Bytes {
    let n = str.len(s)
    let is_even = (n & 1) == 0
    assert is_even
    var out = Bytes.with_capacity(n >> 1)
    var i: i64 = 0
    while i < n {
        let hi = hex_nibble(s[i])
        let lo = hex_nibble(s[i + 1])
        assert hi >= 0 && lo >= 0
        out.push((hi << 4) | lo)
        i += 2
    }
    out
}

fn hex_nibble(ch: i64) -> i64 {
    if ch >= 48 && ch <= 57 { return ch - 48 }
    if ch >= 97 && ch <= 102 { return ch - 87 }
    if ch >= 65 && ch <= 70 { return ch - 55 }
    -1
}

fn to_hex(b: Bytes) -> str {
    let alpha = "0123456789abcdef"
    let n = b.len()
    var out = Bytes.with_capacity(n << 1)
    var i: i64 = 0
    while i < n {
        out.push(alpha[(b[i] >> 4) & 15])
        out.push(alpha[b[i] & 15])
        i += 1
    }
    out.to_str()
}

// Helper: official BLAKE3 test input generator `bytes([i % 251 for i in range(n)])`
fn b3_input(n: i64) -> Bytes {
    var b = Bytes.with_capacity(n)
    var i: i64 = 0
    while i < n {
        b.push(i % 251)
        i += 1
    }
    b
}

// Helper: fill Bytes of length `n` with constant byte `val`
fn filled_bytes(n: i64, val: i64) -> Bytes {
    var b = Bytes.zeroed(n)
    b.fill(val)
    b
}

// ---------------------------------------------------------------------------
// 1. SHA-1 (FIPS 180-4) & Cross-Check with std.crypto
// ---------------------------------------------------------------------------

test "SHA-1: FIPS 180-4 vectors and std.crypto cross-check" {
    assert str.eq(crypto_pure.sha1_str(""), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
    assert str.eq(crypto_pure.sha1_str("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
    assert str.eq(
        crypto_pure.sha1_str("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
        "84983e441c3bd26ebaae4aa1f95129e5e54670f1"
    )
    assert str.eq(
        crypto_pure.sha1_str("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"),
        "a49b2446a02c645bf419f995b67091253a04a259"
    )

    // Block boundary sweep 0..140 bytes cross-checked against std.crypto.sha1_raw
    var sz: i64 = 0
    while sz <= 140 {
        let data = b3_input(sz)
        let d_pure = crypto_pure.sha1_raw(data)
        let d_ref  = crypto.sha1_raw(data)
        assert d_pure.len() == 20
        assert crypto_pure.ct_eq_bytes(d_pure, d_ref)
        sz += 1
    }
}

// ---------------------------------------------------------------------------
// 2. SHA-256 & Streaming Sha256 (FIPS 180-4)
// ---------------------------------------------------------------------------

test "SHA-256: FIPS 180-4 vectors, streaming chunks, reset & cross-check" {
    assert str.eq(crypto_pure.sha256_str(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    assert str.eq(crypto_pure.sha256_str("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    assert str.eq(
        crypto_pure.sha256_str("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
    )
    assert str.eq(
        crypto_pure.sha256_str("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"),
        "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
    )

    // Streaming Sha256: non-destructive intermediate finalize + multiple chunk sizes + reset
    var h = Sha256.new()
    assert str.eq(h.finalize_hex(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    h.update_str("a")
    h.update_str("b")
    h.update_str("c")
    assert str.eq(h.finalize_hex(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    // Calling finalize again does not corrupt state
    assert str.eq(h.finalize_hex(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    // Reset and feed 500 bytes in uneven strides (1, 7, 13, 63, 64, 65)
    h.reset()
    let data500 = b3_input(500)
    var pos: i64 = 0
    var step: i64 = 1
    while pos < 500 {
        let rem = 500 - pos
        let n = if rem < step { rem } else { step }
        h.update_slice(data500, pos, n)
        pos += n
        step = (step * 7) % 73 + 1
    }
    let d_stream = h.finalize()
    let d_one    = crypto_pure.sha256_raw(data500)
    let d_ref    = crypto.sha256_raw(data500)
    assert crypto_pure.ct_eq_bytes(d_stream, d_one)
    assert crypto_pure.ct_eq_bytes(d_one, d_ref)
    assert str.eq(crypto_pure.sha256_bytes(data500), crypto.sha256_bytes(data500))

    // Padding boundaries: 55, 56, 63, 64, 65, 119, 120, 128
    var sz: i64 = 50
    while sz <= 135 {
        let d = b3_input(sz)
        assert crypto_pure.ct_eq_bytes(crypto_pure.sha256_raw(d), crypto.sha256_raw(d))
        sz += 1
    }
}

// ---------------------------------------------------------------------------
// 3. SHA-384 & SHA-512 & Streaming Sha512 (FIPS 180-4)
// ---------------------------------------------------------------------------

test "SHA-384 & SHA-512: FIPS 180-4 vectors, streaming & cross-check" {
    // SHA-384
    assert str.eq(
        crypto_pure.sha384_str(""),
        "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b"
    )
    assert str.eq(
        crypto_pure.sha384_str("abc"),
        "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7"
    )
    assert str.eq(
        crypto_pure.sha384_str("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"),
        "09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039"
    )

    // SHA-512
    assert str.eq(
        crypto_pure.sha512_str(""),
        "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e"
    )
    assert str.eq(
        crypto_pure.sha512_str("abc"),
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
    )
    assert str.eq(
        crypto_pure.sha512_str("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"),
        "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909"
    )

    // Streaming Sha512 & Sha384 with uneven splits + block boundaries 108..265
    let data600 = b3_input(600)
    var h512 = Sha512.new()
    var h384 = Sha512.new_384()
    var pos: i64 = 0
    var step: i64 = 3
    while pos < 600 {
        let rem = 600 - pos
        let n = if rem < step { rem } else { step }
        h512.update_slice(data600, pos, n)
        h384.update_slice(data600, pos, n)
        pos += n
        step = (step * 11) % 137 + 1
    }
    assert crypto_pure.ct_eq_bytes(h512.finalize(), crypto.sha512_raw(data600))
    assert crypto_pure.ct_eq_bytes(h384.finalize(), crypto.sha384_raw(data600))
    assert str.eq(crypto_pure.sha512_bytes(data600), crypto.sha512_bytes(data600))
    assert str.eq(crypto_pure.sha384_bytes(data600), crypto.sha384_bytes(data600))

    h512.reset()
    h512.update_str("abc")
    assert str.eq(h512.finalize_hex(), crypto_pure.sha512_str("abc"))
    h384.reset()
    h384.update_str("abc")
    assert str.eq(h384.finalize_hex(), crypto_pure.sha384_str("abc"))

    var sz: i64 = 108
    while sz <= 262 {
        let d = b3_input(sz)
        assert crypto_pure.ct_eq_bytes(crypto_pure.sha384_raw(d), crypto.sha384_raw(d))
        assert crypto_pure.ct_eq_bytes(crypto_pure.sha512_raw(d), crypto.sha512_raw(d))
        sz += 1
    }
}

// ---------------------------------------------------------------------------
// 4. BLAKE3 (Official Test Vectors: 0B, 3B, 63..65B, 1023..1025B, 2048B, 5000B, Keyed, Derive, XOF)
// ---------------------------------------------------------------------------

test "BLAKE3: official single-chunk, multi-chunk Merkle tree, streaming, keyed, derive_key & XOF" {
    assert str.eq(crypto_pure.blake3_str(""), "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(0))),    "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(3))),    "e1be4d7a8ab5560aa4199eea339849ba8e293d55ca0a81006726d184519e647f")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(63))),   "e9bc37a594daad83be9470df7f7b3798297c3d834ce80ba85d6e207627b7db7b")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(64))),   "4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(65))),   "de1e5fa0be70df6d2be8fffd0e99ceaa8eb6e8c93a63f2d8d1c30ecb6b263dee")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(1023))), "10108970eeda3eb932baac1428c7a2163b0e924c9a9e25b35bba72b28f70bd11")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(1024))), "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(1025))), "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(2048))), "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(5000))), "ee78d92070de3df1c57c37002abf0a6b1a6589acdeef4d8ffac7cf3d9e8f2836")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(8192))), "aae792484c8efe4f19e2ca7d371d8c467ffb10748d8a5a1ae579948f718a2a63")
    assert str.eq(to_hex(crypto_pure.blake3_raw(b3_input(10000))), "5f81f9e4ab67627b6b036d5d4e3bc40d9d3daa6fcc2b6dd07ab2bbf0a877da54")

    // Streaming Blake3 with jagged chunk sizes across chunk boundaries (5000 bytes) + 100B XOF!
    let data5000 = b3_input(5000)
    var bh = Blake3.new()
    var pos: i64 = 0
    var step: i64 = 1
    while pos < 5000 {
        let rem = 5000 - pos
        let n = if rem < step { rem } else { step }
        bh.update_slice(data5000, pos, n)
        pos += n
        step = (step * 17) % 311 + 1
    }
    assert str.eq(bh.finalize_hex(), "ee78d92070de3df1c57c37002abf0a6b1a6589acdeef4d8ffac7cf3d9e8f2836")
    assert str.eq(
        to_hex(bh.finalize_xof(100)),
        "ee78d92070de3df1c57c37002abf0a6b1a6589acdeef4d8ffac7cf3d9e8f2836a995bc68ef4294ff70100b1695e727c159488a2b4d1150044d2525c4b297a23518b7a361552c546c36caec6e7e7f280aebb558291ef28fc4e7569af68c39a4c473877051"
    )

    // Official BLAKE3 Keyed MAC & Derive-Key test vectors
    let tkey = Bytes.from_str("whats the Elvish word for friend")
    let tctx = "BLAKE3 2019-12-27 16:29:52 test vectors context"

    assert str.eq(to_hex(crypto_pure.blake3_keyed(tkey, b3_input(0))),    "92b2b75604ed3c761f9d6f62392c8a9227ad0ea3f09573e783f1498a4ed60d26")
    assert str.eq(to_hex(crypto_pure.blake3_keyed(tkey, b3_input(3))),    "39e67b76b5a007d4921969779fe666da67b5213b096084ab674742f0d5ec62b9")
    assert str.eq(to_hex(crypto_pure.blake3_keyed(tkey, b3_input(1025))), "357dc55de0c7e382c900fd6e320acc04146be01db6a8ce7210b7189bd664ea69")

    assert str.eq(to_hex(crypto_pure.blake3_derive_key(tctx, b3_input(0))),    "2cc39783c223154fea8dfb7c1b1660f2ac2dcbd1c1de8277b0b0dd39b7e50d7d")
    assert str.eq(to_hex(crypto_pure.blake3_derive_key(tctx, b3_input(3))),    "440aba35cb006b61fc17c0529255de438efc06a8c9ebf3f2ddac3b5a86705797")
    assert str.eq(to_hex(crypto_pure.blake3_derive_key(tctx, b3_input(1025))), "effaa245f065fbf82ac186839a249707c3bddf6d3fdda22d1b95a3c970379bcb")
}

// ---------------------------------------------------------------------------
// 5. HMAC-SHA256 / HMAC-SHA384 / HMAC-SHA512 (RFC 4231)
// ---------------------------------------------------------------------------

test "HMAC-SHA256 / SHA384 / SHA512: RFC 4231 TC1, TC2, TC6 & cross-check" {
    let k1 = filled_bytes(20, 0x0b)
    let m1 = Bytes.from_str("Hi There")
    let k2 = Bytes.from_str("Jefe")
    let m2 = Bytes.from_str("what do ya want for nothing?")
    let k6 = filled_bytes(131, 0xaa)
    let m6 = Bytes.from_str("Test Using Larger Than Block-Size Key - Hash Key First")

    // HMAC-SHA256
    assert str.eq(to_hex(crypto_pure.hmac_sha256_raw(k1, m1)), "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
    assert str.eq(crypto_pure.hmac_sha256_str("Jefe", "what do ya want for nothing?"), "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    assert str.eq(to_hex(crypto_pure.hmac_sha256_raw(k6, m6)), "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
    assert crypto_pure.ct_eq_bytes(crypto_pure.hmac_sha256_raw(k6, m6), crypto.hmac_sha256_raw(k6, m6))

    // HMAC-SHA384
    assert str.eq(to_hex(crypto_pure.hmac_sha384_raw(k1, m1)), "afd03944d84895626b0825f4ab46907f15f9dadbe4101ec682aa034c7cebc59cfaea9ea9076ede7f4af152e8b2fa9cb6")
    assert str.eq(to_hex(crypto_pure.hmac_sha384_raw(k2, m2)), "af45d2e376484031617f78d2b58a6b1b9c7ef464f5a01b47e42ec3736322445e8e2240ca5e69e2c78b3239ecfab21649")
    assert str.eq(to_hex(crypto_pure.hmac_sha384_raw(k6, m6)), "4ece084485813e9088d2c63a041bc5b44f9ef1012a2b588f3cd11f05033ac4c60c2ef6ab4030fe8296248df163f44952")
    assert crypto_pure.ct_eq_bytes(crypto_pure.hmac_sha384_raw(k6, m6), crypto.hmac_sha384_raw(k6, m6))

    // HMAC-SHA512
    assert str.eq(to_hex(crypto_pure.hmac_sha512_raw(k1, m1)), "87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854")
    assert str.eq(to_hex(crypto_pure.hmac_sha512_raw(k2, m2)), "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737")
    assert str.eq(to_hex(crypto_pure.hmac_sha512_raw(k6, m6)), "80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598")
    assert crypto_pure.ct_eq_bytes(crypto_pure.hmac_sha512_raw(k6, m6), crypto.hmac_sha512_raw(k6, m6))
}

// ---------------------------------------------------------------------------
// 6. BLAKE2b (RFC 7693) & Argon2id (RFC 9106 + PHC Password Hashing)
// ---------------------------------------------------------------------------

test "BLAKE2b: RFC 7693 test vectors" {
    assert str.eq(
        to_hex(crypto_pure.blake2b_raw(Bytes.new(), 64)),
        "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce"
    )
    assert str.eq(
        to_hex(crypto_pure.blake2b_raw(Bytes.from_str("abc"), 64)),
        "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923"
    )
    assert str.eq(
        to_hex(crypto_pure.blake2b_raw(Bytes.from_str("abc"), 32)),
        "bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319"
    )
}

test "Argon2id: RFC 9106 §5.3 official test vector, multi-lane, multi-addr-block & PHC verify" {
    // Official RFC 9106 Section 5.3 Argon2id test vector:
    // P=0x01*32, S=0x02*16, K=0x03*8, X=0x04*12, m=32, t=3, p=4, T=32
    let rfc_tag = crypto_pure.argon2id_raw_full(
        filled_bytes(32, 0x01),
        filled_bytes(16, 0x02),
        filled_bytes(8,  0x03),
        filled_bytes(12, 0x04),
        32, 3, 4, 32
    )
    assert str.eq(to_hex(rfc_tag), "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659")

    // Multi-lane, multi-pass, 48-byte tag cross-checked against OpenSSL / Python cryptography
    let tag2 = crypto_pure.argon2id_raw(
        Bytes.from_str("correct horse battery staple"),
        Bytes.from_str("0123456789abcdef"),
        256, 3, 2, 48
    )
    assert str.eq(
        to_hex(tag2),
        "56500d358a9c149ae441984ed87de60d6be90cbed1ac288b64184291911f3d6d03cad29c08723c3321d9a7cc317e53e7"
    )

    // Large segment (m=1024, p=1 => SL=256 > 128) exercising multiple data-independent address blocks!
    let tag3 = crypto_pure.argon2id_raw(
        Bytes.from_str("grace-crypto"),
        Bytes.from_str("saltsaltsaltsalt"),
        1024, 1, 1, 32
    )
    assert str.eq(to_hex(tag3), "403315b18953fd255eb68bfb6fcc7ce01925461bdea728520d5fcfdcde6918e8")

    // Long output tag (out_len=100 > 64) & non-aligned mem_kib (m=35, p=2 => m'=32)
    let tag100 = crypto_pure.argon2id_raw(
        Bytes.from_str("pw"),
        Bytes.from_str("0123456789abcdef"),
        32, 2, 1, 100
    )
    assert str.eq(
        to_hex(tag100),
        "bcf96b1e83d4d08f9a9b0da69814696d447841c0435cfe3146023c7b3a2b5e25a1e5b2cf4f19555d9537532bb01642fea6139cb0300ccc82975e0760d515a39ef306d3c69b3fc7ccda606dbf6c300a885b650f339d1c8f57cb5657c29ff8e3012dbce17d"
    )
    let tag_m35 = crypto_pure.argon2id_raw(
        Bytes.from_str("pw"),
        Bytes.from_str("0123456789abcdef"),
        35, 2, 2, 32
    )
    assert str.eq(to_hex(tag_m35), "3c881da0edc7df52d4fdb1dfbafde16e2b96407a9be3254f80d61ed26b34b353")

    // PHC password hash string exact match against cryptography.Argon2id.derive_phc_encoded
    let phc = crypto_pure.argon2id_hash_password("password", Bytes.from_str("somesalt12345678"), 32, 2)
    var exp_sb = StringBuilder.new()
    exp_sb.push_byte(36); exp_sb.push_str("argon2id")
    exp_sb.push_byte(36); exp_sb.push_str("v=19")
    exp_sb.push_byte(36); exp_sb.push_str("m=32,t=2,p=1")
    exp_sb.push_byte(36); exp_sb.push_str("c29tZXNhbHQxMjM0NTY3OA")
    exp_sb.push_byte(36); exp_sb.push_str("C/3zrZR3hjg/THk4ZBnAyL8BE1Mdq2XoaZBCASSp3gw")
    let exp_phc = exp_sb.finish()
    assert str.eq(phc, exp_phc)

    // Verify positive & negative cases (wrong pw, empty, malformed, canonical trailing-bit tamper, data char tamper)
    assert crypto_pure.argon2id_verify("password", phc)
    assert !crypto_pure.argon2id_verify("wrong-password", phc)
    assert !crypto_pure.argon2id_verify("password", "")
    assert !crypto_pure.argon2id_verify("password", "not-a-phc-string")
    // Tamper trailing padding bit in last base64 char (non-canonical RFC 4648 §3.5)
    let bad_pad_phc = str.concat(str.slice(phc, 0, str.len(phc) - 1), "x")
    assert !crypto_pure.argon2id_verify("password", bad_pad_phc)
    // Tamper actual tag data character
    let bad_data_phc = str.concat(str.slice(phc, 0, str.len(phc) - 3), "AAA")
    assert !crypto_pure.argon2id_verify("password", bad_data_phc)
}

// ---------------------------------------------------------------------------
// 7. AES-128-GCM & AES-256-GCM (NIST SP 800-38D Test Cases 1-4 & 13-16)
// ---------------------------------------------------------------------------

test "AES-128-GCM & AES-256-GCM: NIST SP 800-38D vectors, tamper checks & cross-check" {
    let z16 = Bytes.zeroed(16)
    let z32 = Bytes.zeroed(32)
    let z12 = Bytes.zeroed(12)
    let empty = Bytes.new()

    // AES-128-GCM TC1 & TC2
    assert str.eq(to_hex(crypto_pure.aes_gcm_seal(z16, z12, empty, empty)), "58e2fccefa7e3061367f1d57a4e7455a")
    assert str.eq(
        to_hex(crypto_pure.aes_gcm_seal(z16, z12, empty, z16)),
        "0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf"
    )

    // AES-128-GCM TC3 & TC4
    let k128 = from_hex("feffe9928665731c6d6a8f9467308308")
    let iv   = from_hex("cafebabefacedbaddecaf888")
    let pt3  = from_hex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255")
    let pt4  = from_hex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
    let aad4 = from_hex("feedfacedeadbeeffeedfacedeadbeefabaddad2")

    let c3 = crypto_pure.aes_gcm_seal(k128, iv, empty, pt3)
    assert str.eq(
        to_hex(c3),
        "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f59854d5c2af327cd64a62cf35abd2ba6fab4"
    )
    let c4 = crypto_pure.aes_gcm_seal(k128, iv, aad4, pt4)
    assert str.eq(
        to_hex(c4),
        "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e0915bc94fbc3221a5db94fae95ae7121a47"
    )

    // AES-256-GCM TC13, TC14, TC15, TC16
    assert str.eq(to_hex(crypto_pure.aes_gcm_seal(z32, z12, empty, empty)), "530f8afbc74536b9a963b4f1c4cb738b")
    assert str.eq(
        to_hex(crypto_pure.aes_gcm_seal(z32, z12, empty, z16)),
        "cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919"
    )
    let k256 = from_hex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")
    let c15 = crypto_pure.aes_gcm_seal(k256, iv, empty, pt3)
    assert str.eq(
        to_hex(c15),
        "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662898015adb094dac5d93471bdec1a502270e3cc6c"
    )
    let c16 = crypto_pure.aes_gcm_seal(k256, iv, aad4, pt4)
    assert str.eq(
        to_hex(c16),
        "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f66276fc6ece0f4e1768cddf8853bb2d551b"
    )

    // Decrypt & verify round-trip + tamper rejection
    var dec = Bytes.new()
    assert crypto_pure.aes_gcm_open_into(k128, iv, aad4, c4, mut dec)
    assert crypto_pure.ct_eq_bytes(dec, pt4)

    assert crypto_pure.aes_gcm_open_into(k256, iv, aad4, c16, mut dec)
    assert crypto_pure.ct_eq_bytes(dec, pt4)

    // Flip 1 bit in ciphertext
    var bad_ct = c16.slice_copy(0, c16.len())
    bad_ct[7] = bad_ct[7] ^ 1
    assert !crypto_pure.aes_gcm_open_into(k256, iv, aad4, bad_ct, mut dec)
    assert dec.len() == 0

    // Flip 1 bit in tag
    var bad_tag = c16.slice_copy(0, c16.len())
    bad_tag[bad_tag.len() - 1] = bad_tag[bad_tag.len() - 1] ^ 0x80
    assert !crypto_pure.aes_gcm_open_into(k256, iv, aad4, bad_tag, mut dec)
    assert dec.len() == 0

    // Flip 1 bit in AAD
    var bad_aad = aad4.slice_copy(0, aad4.len())
    bad_aad[0] = bad_aad[0] ^ 1
    assert !crypto_pure.aes_gcm_open_into(k256, iv, bad_aad, c16, mut dec)
    assert dec.len() == 0

    // Truncated input < 16 bytes
    assert !crypto_pure.aes_gcm_open_into(k256, iv, aad4, Bytes.zeroed(15), mut dec)

    // Reused buffer seal_into & cross-check against std.crypto.aes_gcm_seal for various sizes
    var ct_buf = Bytes.new()
    var sz: i64 = 0
    while sz <= 100 {
        let msg = b3_input(sz)
        let aad = b3_input(sz % 23)
        crypto_pure.aes_gcm_seal_into(k256, iv, aad, msg, mut ct_buf)
        let ct_ref = crypto.aes_gcm_seal(k256, iv, aad, msg)
        assert crypto_pure.ct_eq_bytes(ct_buf, ct_ref)
        assert crypto_pure.aes_gcm_open_into(k256, iv, aad, ct_buf, mut dec)
        assert crypto_pure.ct_eq_bytes(dec, msg)
        sz += 11
    }
}

// ---------------------------------------------------------------------------
// 8. ChaCha20 & Poly1305 AEAD (RFC 8439 §§2.3.2, 2.4.2, 2.5.2, 2.8.2)
// ---------------------------------------------------------------------------

test "ChaCha20 & Poly1305 AEAD: RFC 8439 official vectors, tamper checks & cross-check" {
    // §2.3.2 ChaCha20 block
    var k232 = Bytes.with_capacity(32)
    var i: i64 = 0
    while i < 32 { k232.push(i); i += 1 }
    let n232 = from_hex("000000090000004a00000000")
    let blk = crypto_pure.chacha20_block(k232, n232, 1)
    assert str.eq(
        to_hex(blk),
        "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4ed2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e"
    )
    assert crypto_pure.ct_eq_bytes(blk, crypto.chacha20_block(k232, n232, 1))

    // §2.4.2 ChaCha20 XOR stream cipher
    let n242 = from_hex("000000000000004a00000000")
    let pt242 = Bytes.from_str("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")
    var ct242 = pt242.slice_copy(0, pt242.len())
    crypto_pure.chacha20_xor(mut ct242, k232, n242, 1)
    assert str.eq(
        to_hex(ct242),
        "6e2e359a2568f98041ba0728dd0d6981e97e7aec1d4360c20a27afccfd9fae0bf91b65c5524733ab8f593dabcd62b3571639d624e65152ab8f530c359f0861d807ca0dbf500d6a6156a38e088a22b65e52bc514d16ccf806818ce91ab77937365af90bbf74a35be6b40b8eedf2785e42874d"
    )
    // XOR again recovers plaintext
    crypto_pure.chacha20_xor(mut ct242, k232, n242, 1)
    assert crypto_pure.ct_eq_bytes(ct242, pt242)

    // §2.5.2 Poly1305 MAC
    let pk252 = from_hex("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b")
    let pm252 = Bytes.from_str("Cryptographic Forum Research Group")
    let mac = crypto_pure.poly1305_mac(pk252, pm252)
    assert str.eq(to_hex(mac), "a8061dc1305136c6c22b8baf0c0127a9")

    // §2.8.2 ChaCha20-Poly1305 AEAD
    let aead_key = from_hex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
    let aead_nonce = from_hex("070000004041424344454647")
    let aead_aad = from_hex("50515253c0c1c2c3c4c5c6c7")
    let sealed = crypto_pure.chacha20_poly1305_seal(aead_key, aead_nonce, aead_aad, pt242)
    assert str.eq(
        to_hex(sealed),
        "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691"
    )
    assert crypto_pure.ct_eq_bytes(sealed, crypto.chacha20_poly1305_seal(aead_key, aead_nonce, aead_aad, pt242))

    var dec = Bytes.new()
    assert crypto_pure.chacha20_poly1305_open_into(aead_key, aead_nonce, aead_aad, sealed, mut dec)
    assert crypto_pure.ct_eq_bytes(dec, pt242)

    // Tamper checks
    var bad = sealed.slice_copy(0, sealed.len())
    bad[0] = bad[0] ^ 1
    assert !crypto_pure.chacha20_poly1305_open_into(aead_key, aead_nonce, aead_aad, bad, mut dec)
    assert dec.len() == 0

    var bad_tag = sealed.slice_copy(0, sealed.len())
    bad_tag[bad_tag.len() - 1] = bad_tag[bad_tag.len() - 1] ^ 1
    assert !crypto_pure.chacha20_poly1305_open_into(aead_key, aead_nonce, aead_aad, bad_tag, mut dec)
    assert dec.len() == 0

    // Empty plaintext + varied sizes cross-checked against std.crypto
    var buf = Bytes.new()
    var sz: i64 = 0
    while sz <= 160 {
        let m = b3_input(sz)
        let a = b3_input(sz % 19)
        crypto_pure.chacha20_poly1305_seal_into(aead_key, aead_nonce, a, m, mut buf)
        assert crypto_pure.ct_eq_bytes(buf, crypto.chacha20_poly1305_seal(aead_key, aead_nonce, a, m))
        assert crypto_pure.chacha20_poly1305_open_into(aead_key, aead_nonce, a, buf, mut dec)
        assert crypto_pure.ct_eq_bytes(dec, m)
        sz += 17
    }
}

// ---------------------------------------------------------------------------
// 9. X25519 (RFC 7748 §§5.2 & 6.1)
// ---------------------------------------------------------------------------

test "X25519: RFC 7748 §§5.2 & 6.1 test vectors & cross-check" {
    // §5.2 Vector 1
    let s1 = from_hex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4")
    let u1 = from_hex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")
    assert str.eq(to_hex(crypto_pure.x25519(s1, u1)), "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552")

    // §5.2 Vector 2
    let s2 = from_hex("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d")
    let u2 = from_hex("e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493")
    assert str.eq(to_hex(crypto_pure.x25519(s2, u2)), "95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957")

    // §6.1 Alice / Bob Diffie-Hellman key exchange
    let a_priv = from_hex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
    let b_priv = from_hex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")

    let a_pub = crypto_pure.x25519_public_key(a_priv)
    let b_pub = crypto_pure.x25519_public_key(b_priv)
    assert str.eq(to_hex(a_pub), "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")
    assert str.eq(to_hex(b_pub), "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")

    let shared_ab = crypto_pure.x25519(a_priv, b_pub)
    let shared_ba = crypto_pure.x25519(b_priv, a_pub)
    assert str.eq(to_hex(shared_ab), "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742")
    assert crypto_pure.ct_eq_bytes(shared_ab, shared_ba)
    assert crypto_pure.ct_eq_bytes(shared_ab, crypto.x25519(a_priv, b_pub))

    // High bit 255 of u-coordinate MUST be masked per RFC 7748 §5
    var b_pub_hi = b_pub.slice_copy(0, 32)
    b_pub_hi[31] = b_pub_hi[31] | 0x80
    assert crypto_pure.ct_eq_bytes(crypto_pure.x25519(a_priv, b_pub_hi), shared_ab)

    // Low-order point u=0 yields all-zero shared secret
    assert crypto_pure.ct_eq_bytes(crypto_pure.x25519(a_priv, Bytes.zeroed(32)), Bytes.zeroed(32))

    // RFC 7748 §5.2 1,000-iteration ladder test vector
    var k_iter = Bytes.zeroed(32); k_iter[0] = 9
    var u_iter = Bytes.zeroed(32); u_iter[0] = 9
    var iter: i64 = 0
    while iter < 1000 {
        let next_k = crypto_pure.x25519(k_iter, u_iter)
        u_iter.clear()
        u_iter.push_bytes(k_iter)
        k_iter.clear()
        k_iter.push_bytes(next_k)
        iter += 1
    }
    assert str.eq(to_hex(k_iter), "684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51")
}

// ---------------------------------------------------------------------------
// 10. Ed25519 (RFC 8032 §7.1 Test Vectors 1, 2, 3 & Security Edge Cases)
// ---------------------------------------------------------------------------

test "Ed25519: RFC 8032 §7.1 TV1, TV2, TV3, malleability & cross-check" {
    // TV1: empty message
    let sk1 = from_hex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
    let pk1 = crypto_pure.ed25519_public_key(sk1)
    assert str.eq(to_hex(pk1), "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    let m1 = Bytes.new()
    let sig1 = crypto_pure.ed25519_sign(sk1, m1)
    assert str.eq(
        to_hex(sig1),
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
    )
    assert crypto_pure.ed25519_verify(pk1, m1, sig1)
    assert crypto.ed25519_verify(pk1, m1, sig1)

    // TV2: 1-byte message 0x72
    let sk2 = from_hex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
    let pk2 = crypto_pure.ed25519_public_key(sk2)
    assert str.eq(to_hex(pk2), "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
    let m2 = from_hex("72")
    let sig2 = crypto_pure.ed25519_sign(sk2, m2)
    assert str.eq(
        to_hex(sig2),
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
    )
    assert crypto_pure.ed25519_verify(pk2, m2, sig2)

    // TV3: 2-byte message 0xaf82
    let sk3 = from_hex("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7")
    let pk3 = crypto_pure.ed25519_public_key(sk3)
    assert str.eq(to_hex(pk3), "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025")
    let m3 = from_hex("af82")
    let sig3 = crypto_pure.ed25519_sign(sk3, m3)
    assert str.eq(
        to_hex(sig3),
        "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"
    )
    assert crypto_pure.ed25519_verify(pk3, m3, sig3)
    assert crypto_pure.ct_eq_bytes(sig3, crypto.ed25519_sign(sk3, m3))

    // Security rejection checks:
    // 1. Modified message
    assert !crypto_pure.ed25519_verify(pk3, from_hex("af83"), sig3)
    // 2. Wrong public key
    assert !crypto_pure.ed25519_verify(pk1, m3, sig3)
    // 3. Flipped bit in R
    var bad_r = sig3.slice_copy(0, 64)
    bad_r[0] = bad_r[0] ^ 1
    assert !crypto_pure.ed25519_verify(pk3, m3, bad_r)
    // 4. Flipped bit in S
    var bad_s = sig3.slice_copy(0, 64)
    bad_s[40] = bad_s[40] ^ 1
    assert !crypto_pure.ed25519_verify(pk3, m3, bad_s)
    // 5. Non-canonical S >= L (exact boundary S == L and S > L) MUST be rejected!
    var mal_s = sig1.slice_copy(0, 64)
    mal_s[63] = 0x20
    assert !crypto_pure.ed25519_verify(pk1, m1, mal_s)
    var exact_l = sig1.slice_copy(0, 64)
    exact_l.write_u64_le(32, 0x5812631a5cf5d3ed)
    exact_l.write_u64_le(40, 0x14def9dea2f79cd6)
    exact_l.write_u64_le(48, 0)
    exact_l.write_u64_le(56, 0x1000000000000000)
    assert !crypto_pure.ed25519_verify(pk1, m1, exact_l)
    // 6. Non-canonical public key y >= 2^255 - 19 and negative-zero (x=0, sign=1) MUST be rejected!
    let bad_pk = from_hex("edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f")
    assert !crypto_pure.ed25519_verify(bad_pk, m1, sig1)
    let neg_zero_pk = from_hex("0100000000000000000000000000000000000000000000000000000000000080")
    assert !crypto_pure.ed25519_verify(neg_zero_pk, m1, sig1)
    // 7. Multi-block (250B) message sign & verify cross-checked against std.crypto
    let big_msg = b3_input(250)
    let big_sig = crypto_pure.ed25519_sign(sk2, big_msg)
    assert crypto_pure.ct_eq_bytes(big_sig, crypto.ed25519_sign(sk2, big_msg))
    assert crypto_pure.ed25519_verify(pk2, big_msg, big_sig)
    assert crypto.ed25519_verify(pk2, big_msg, big_sig)
}

// ---------------------------------------------------------------------------
// 11. Constant-Time Comparison & OS Entropy Hook
// ---------------------------------------------------------------------------

test "Constant-time ct_eq_bytes / ct_eq_str & OS random_bytes hook" {
    assert crypto_pure.ct_eq_bytes(Bytes.new(), Bytes.new())
    assert crypto_pure.ct_eq_bytes(Bytes.from_str("hello world"), Bytes.from_str("hello world"))
    assert !crypto_pure.ct_eq_bytes(Bytes.from_str("hello world"), Bytes.from_str("hello worlD"))
    assert !crypto_pure.ct_eq_bytes(Bytes.from_str("hello"), Bytes.from_str("hello!"))

    assert crypto_pure.ct_eq_str("", "")
    assert crypto_pure.ct_eq_str("grace-pure-crypto", "grace-pure-crypto")
    assert !crypto_pure.ct_eq_str("grace-pure-crypto", "Grace-pure-crypto")
    assert !crypto_pure.ct_eq_str("short", "shorter")

    let r1 = crypto_pure.random_bytes(32)
    let r2 = crypto_pure.random_bytes(32)
    assert r1.len() == 32 && r2.len() == 32
    assert !crypto_pure.ct_eq_bytes(r1, r2)

    var r3 = Bytes.zeroed(32)
    crypto_pure.fill_random(mut r3)
    assert !crypto_pure.ct_eq_bytes(r3, Bytes.zeroed(32))
}
