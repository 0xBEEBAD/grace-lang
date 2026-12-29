//! Grace 100% Pure-Grace TLS 1.3 (RFC 8446) & X.509 v3 PKI (`std.tls`).
//!
//! Zero OpenSSL, zero BoringSSL, zero external C TLS libraries — works out of
//! the box across statically linked musl and all 8 cross-compiled targets!
//! - Full TLS 1.3 client & server state machines (RFC 8446)
//! - Cipher suites: `TLS_AES_128_GCM_SHA256` (0x1301), `TLS_AES_256_GCM_SHA384` (0x1302),
//!   and `TLS_CHACHA20_POLY1305_SHA256` (0x1303)
//! - Key exchange: `x25519` (1-RTT default) & `secp256r1` (with `HelloRetryRequest`)
//! - Full ASN.1 DER/PEM + X.509 v3 certificate chain, validity, BasicConstraints,
//!   SAN/CN wildcard hostname matching, and Ed25519 / ECDSA P-256 / ECDSA P-384 /
//!   RSA-PKCS1v15 / RSA-PSS signature verification
//! - Native SNI, ALPN (`h2`, `http/1.1`), `KeyUpdate`, `NewSessionTicket`, `close_notify`

use std.str
use std.bits
use std.enc
use std.fs
use std.time
use std.crypto
use std.net
use std.net.{TcpStream}
use std.collections.{StrMap}

// ===========================================================================
// TLS 1.3 Protocol Constants (RFC 8446)
// ===========================================================================

pub const CIPHER_AES_128_GCM_SHA256: i64       = 0x1301
pub const CIPHER_AES_256_GCM_SHA384: i64       = 0x1302
pub const CIPHER_CHACHA20_POLY1305_SHA256: i64 = 0x1303

const GROUP_SECP256R1: i64 = 0x0017
const GROUP_X25519: i64    = 0x001d

const SIG_RSA_PKCS1_SHA256: i64    = 0x0401
const SIG_ECDSA_SECP256R1_SHA256: i64 = 0x0403
const SIG_RSA_PKCS1_SHA384: i64    = 0x0501
const SIG_ECDSA_SECP384R1_SHA384: i64 = 0x0503
const SIG_RSA_PKCS1_SHA512: i64    = 0x0601
const SIG_RSA_PSS_RSAE_SHA256: i64 = 0x0804
const SIG_RSA_PSS_RSAE_SHA384: i64 = 0x0805
const SIG_RSA_PSS_RSAE_SHA512: i64 = 0x0806
const SIG_ED25519: i64             = 0x0807

const CT_CHANGE_CIPHER_SPEC: i64 = 20
const CT_ALERT: i64              = 21
const CT_HANDSHAKE: i64          = 22
const CT_APPLICATION_DATA: i64   = 23

const HS_CLIENT_HELLO: i64         = 1
const HS_SERVER_HELLO: i64         = 2
const HS_NEW_SESSION_TICKET: i64   = 4
const HS_ENCRYPTED_EXTENSIONS: i64 = 8
const HS_CERTIFICATE: i64          = 11
const HS_CERTIFICATE_VERIFY: i64   = 15
const HS_FINISHED: i64             = 20
const HS_KEY_UPDATE: i64           = 24
const HS_MESSAGE_HASH: i64         = 254

const EXT_SERVER_NAME: i64          = 0
const EXT_SUPPORTED_GROUPS: i64     = 10
const EXT_SIGNATURE_ALGS: i64       = 13
const EXT_ALPN: i64                 = 16
const EXT_SUPPORTED_VERSIONS: i64   = 43
const EXT_COOKIE: i64               = 44
const EXT_PSK_KEY_EXCHANGE_MODES: i64 = 45
const EXT_KEY_SHARE: i64            = 51

const PUBKEY_UNKNOWN: i64 = 0
const PUBKEY_RSA: i64     = 1
const PUBKEY_P256: i64    = 2
const PUBKEY_P384: i64    = 3
const PUBKEY_ED25519: i64 = 4

const SIGALG_UNKNOWN: i64    = 0
const SIGALG_RSA_SHA256: i64 = 1
const SIGALG_RSA_SHA384: i64 = 2
const SIGALG_RSA_SHA512: i64 = 3
const SIGALG_ECDSA_256: i64  = 4
const SIGALG_ECDSA_384: i64  = 5
const SIGALG_ED25519: i64    = 6
const SIGALG_PSS_256: i64    = 7
const SIGALG_PSS_384: i64    = 8
const SIGALG_PSS_512: i64    = 9

// ===========================================================================
// 1. Pure-Grace ASN.1 DER & PEM Parser
// ===========================================================================

// Parses a DER TLV at `pos < limit`. Writes `[tag, val_off, val_len, next_pos]` into `out` (len >= 4).
fn der_read(buf: Bytes, pos: i64, limit: i64, mut out: Vec) -> bool {
    if pos < 0 || pos + 2 > limit || limit > buf.len() { return false }
    let tag = buf[pos]
    let l0 = buf[pos + 1]
    var voff = pos + 2
    var vlen: i64 = 0
    if (l0 & 0x80) == 0 {
        vlen = l0
    } else {
        let nlen = l0 & 0x7f
        if nlen == 0 || nlen > 4 || voff + nlen > limit { return false }
        var i: i64 = 0
        while i < nlen {
            vlen = (vlen << 8) | buf[voff + i]
            i += 1
        }
        voff += nlen
    }
    if vlen < 0 || voff + vlen > limit { return false }
    out[0] = tag
    out[1] = voff
    out[2] = vlen
    out[3] = voff + vlen
    true
}

fn oid_eq(buf: Bytes, off: i64, len: i64, hex_oid: str) -> bool {
    let want = enc.hex_decode(hex_oid)
    if want.len() != len { return false }
    buf.slice_eq(off, len, want, 0)
}

/// Decodes all PEM blocks matching `label` (e.g. `"CERTIFICATE"`, `"PRIVATE KEY"`, `"EC PRIVATE KEY"`)
/// into a `Vec`? Returns concatenated length-prefixed DER blobs or count via helper.
fn pem_extract_blocks(pem: str, label: str, mut der_out: Bytes, mut offs: Vec, mut lens: Vec) -> i64 {
    let begin_hdr = str.concat("-----BEGIN ", str.concat(label, "-----"))
    let end_hdr = str.concat("-----END ", str.concat(label, "-----"))
    let plen = str.len(pem)
    var pos: i64 = 0
    var count: i64 = 0
    while pos < plen {
        let bidx = str.find_from(pem, begin_hdr, pos)
        if bidx < 0 { break }
        let body_start = bidx + str.len(begin_hdr)
        let eidx = str.find_from(pem, end_hdr, body_start)
        if eidx < 0 { break }
        // Strip ASCII whitespace (\r, \n, ' ', '\t') from base64 payload
        var b64_sb = StringBuilder.with_capacity(eidx - body_start)
        var i = body_start
        while i < eidx {
            let ch = str.byte_at(pem, i)
            if ch != 10 && ch != 13 && ch != 32 && ch != 9 {
                b64_sb.push_byte(ch)
            }
            i += 1
        }
        let dec = enc.base64_decode(b64_sb.finish())
        if dec.len() > 0 {
            offs.push(der_out.len())
            lens.push(dec.len())
            der_out.push_bytes(dec)
            count += 1
        }
        pos = eidx + str.len(end_hdr)
    }
    count
}

// ===========================================================================
// 2. Pure-Grace X.509 v3 Certificate Parser & Chain / Hostname Verifier
// ===========================================================================

pub struct X509Cert {
    pub valid: bool,
    pub tbs_raw: Bytes,
    pub issuer_raw: Bytes,
    pub subject_raw: Bytes,
    pub subject_hash: str,
    pub issuer_hash: str,
    pub common_name: str,
    pub san_dns: StrVec,
    pub san_ips: StrVec,
    pub not_before: i64,
    pub not_after: i64,
    pub is_ca: bool,
    pub pubkey_kind: i64,
    pub pubkey_a: Bytes, // RSA modulus `n`, or EC uncompressed point, or Ed25519 32B pub
    pub pubkey_b: Bytes, // RSA exponent `e`
    pub sig_alg: i64,
    pub sig_bytes: Bytes,
}

fn x509_empty_cert() -> X509Cert {
    X509Cert {
        valid: false,
        tbs_raw: Bytes.new(),
        issuer_raw: Bytes.new(),
        subject_raw: Bytes.new(),
        subject_hash: "",
        issuer_hash: "",
        common_name: "",
        san_dns: StrVec.new(),
        san_ips: StrVec.new(),
        not_before: 0,
        not_after: 0,
        is_ca: false,
        pubkey_kind: PUBKEY_UNKNOWN,
        pubkey_a: Bytes.new(),
        pubkey_b: Bytes.new(),
        sig_alg: SIGALG_UNKNOWN,
        sig_bytes: Bytes.new(),
    }
}

fn parse_2d(buf: Bytes, off: i64) -> i64 {
    let a = buf[off] - 48
    let b = buf[off + 1] - 48
    if a < 0 || a > 9 || b < 0 || b > 9 { return -1 }
    a * 10 + b
}

// Converts UTC calendar (year, month 1..12, day 1..31, hh, mm, ss) to Unix epoch seconds
fn utc_to_epoch(year: i64, month: i64, day: i64, hh: i64, mm: i64, ss: i64) -> i64 {
    if month < 1 || month > 12 || day < 1 || day > 31 { return -1 }
    // Howard Hinnant's civil-from-days inverse algorithm (exact for all years!)
    var y = year
    if month <= 2 { y -= 1 }
    var era: i64 = 0
    if y >= 0 { era = y / 400 } else { era = (y - 399) / 400 }
    let yoe = y - era * 400
    var mp = month - 3
    if month <= 2 { mp = month + 9 }
    let doy = (153 * mp + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    let days = era * 146097 + doe - 719468
    days * 86400 + hh * 3600 + mm * 60 + ss
}

fn parse_asn1_time(buf: Bytes, tag: i64, off: i64, len: i64) -> i64 {
    if tag == 0x17 && len >= 13 {
        // UTCTime: YYMMDDHHMMSSZ
        let yy = parse_2d(buf, off)
        let mo = parse_2d(buf, off + 2)
        let dd = parse_2d(buf, off + 4)
        let hh = parse_2d(buf, off + 6)
        let mi = parse_2d(buf, off + 8)
        let ss = parse_2d(buf, off + 10)
        if yy < 0 || mo < 0 || dd < 0 || hh < 0 || mi < 0 || ss < 0 { return -1 }
        var year = 2000 + yy
        if yy >= 50 { year = 1900 + yy }
        return utc_to_epoch(year, mo, dd, hh, mi, ss)
    }
    if tag == 0x18 && len >= 15 {
        // GeneralizedTime: YYYYMMDDHHMMSSZ
        let yhi = parse_2d(buf, off)
        let ylo = parse_2d(buf, off + 2)
        let mo = parse_2d(buf, off + 4)
        let dd = parse_2d(buf, off + 6)
        let hh = parse_2d(buf, off + 8)
        let mi = parse_2d(buf, off + 10)
        let ss = parse_2d(buf, off + 12)
        if yhi < 0 || ylo < 0 || mo < 0 || dd < 0 || hh < 0 || mi < 0 || ss < 0 { return -1 }
        return utc_to_epoch(yhi * 100 + ylo, mo, dd, hh, mi, ss)
    }
    -1
}

fn parse_sig_alg_id(buf: Bytes, off: i64, len: i64) -> i64 {
    var t = Vec.zeroed(4)
    let end = off + len
    if !der_read(buf, off, end, mut t) || t[0] != 0x06 { return SIGALG_UNKNOWN }
    let oo = t[1]; let ol = t[2]; let nxt = t[3]
    if oid_eq(buf, oo, ol, "2a864886f70d01010b") { return SIGALG_RSA_SHA256 }
    if oid_eq(buf, oo, ol, "2a864886f70d01010c") { return SIGALG_RSA_SHA384 }
    if oid_eq(buf, oo, ol, "2a864886f70d01010d") { return SIGALG_RSA_SHA512 }
    if oid_eq(buf, oo, ol, "2a8648ce3d040302")   { return SIGALG_ECDSA_256 }
    if oid_eq(buf, oo, ol, "2a8648ce3d040303")   { return SIGALG_ECDSA_384 }
    if oid_eq(buf, oo, ol, "2b6570")             { return SIGALG_ED25519 }
    if oid_eq(buf, oo, ol, "2a864886f70d01010a") {
        // rsassaPss: inspect params SEQUENCE for [0] hashAlgorithm OID
        if nxt < end && der_read(buf, nxt, end, mut t) && t[0] == 0x30 {
            let pend = t[1] + t[2]
            if der_read(buf, t[1], pend, mut t) && t[0] == 0xa0 {
                if der_read(buf, t[1], t[1] + t[2], mut t) && t[0] == 0x30 {
                    if der_read(buf, t[1], t[1] + t[2], mut t) && t[0] == 0x06 {
                        if oid_eq(buf, t[1], t[2], "608648016503040201") { return SIGALG_PSS_256 }
                        if oid_eq(buf, t[1], t[2], "608648016503040202") { return SIGALG_PSS_384 }
                        if oid_eq(buf, t[1], t[2], "608648016503040203") { return SIGALG_PSS_512 }
                    }
                }
            }
        }
        return SIGALG_PSS_256
    }
    SIGALG_UNKNOWN
}

fn parse_cn_from_name(buf: Bytes, off: i64, len: i64) -> str {
    var t = Vec.zeroed(4)
    var pos = off
    let end = off + len
    while pos < end {
        if !der_read(buf, pos, end, mut t) { break }
        let set_tag = t[0]; let set_off = t[1]; let set_end = t[1] + t[2]; let set_nxt = t[3]
        if set_tag == 0x31 {
            var sp = set_off
            while sp < set_end {
                if !der_read(buf, sp, set_end, mut t) { break }
                let seq_tag = t[0]; let seq_off = t[1]; let seq_end = t[1] + t[2]; let seq_nxt = t[3]
                if seq_tag == 0x30 {
                    if der_read(buf, seq_off, seq_end, mut t) && t[0] == 0x06 {
                        if oid_eq(buf, t[1], t[2], "550403") { // commonName 2.5.4.3
                            if der_read(buf, t[3], seq_end, mut t) {
                                return buf.slice_str(t[1], t[2])
                            }
                        }
                    }
                }
                sp = seq_nxt
            }
        }
        pos = set_nxt
    }
    ""
}

fn format_ipv4_bytes(buf: Bytes, off: i64) -> str {
    var sb = StringBuilder.with_capacity(16)
    sb.push_i64(buf[off]); sb.push_byte(46)
    sb.push_i64(buf[off + 1]); sb.push_byte(46)
    sb.push_i64(buf[off + 2]); sb.push_byte(46)
    sb.push_i64(buf[off + 3])
    sb.finish()
}

/// Parses an X.509 v3 DER certificate into `X509Cert`.
pub fn parse_x509(der: Bytes) -> X509Cert {
    var cert = x509_empty_cert()
    var t = Vec.zeroed(4)
    if !der_read(der, 0, der.len(), mut t) || t[0] != 0x30 { return cert }
    let cert_end = t[1] + t[2]
    var pos = t[1]

    // 1. tbsCertificate
    let tbs_start = pos
    if !der_read(der, pos, cert_end, mut t) || t[0] != 0x30 { return cert }
    let tbs_off = t[1]; let tbs_end = t[1] + t[2]; let after_tbs = t[3]
    cert.tbs_raw = der.slice_copy(tbs_start, after_tbs - tbs_start)

    // 2. signatureAlgorithm
    if !der_read(der, after_tbs, cert_end, mut t) || t[0] != 0x30 { return cert }
    cert.sig_alg = parse_sig_alg_id(der, t[1], t[2])
    let after_salg = t[3]

    // 3. signatureValue (BIT STRING: leading byte = unused bits = 0)
    if !der_read(der, after_salg, cert_end, mut t) || t[0] != 0x03 || t[2] < 2 { return cert }
    cert.sig_bytes = der.slice_copy(t[1] + 1, t[2] - 1)

    // Parse TBS fields
    var tp = tbs_off
    if !der_read(der, tp, tbs_end, mut t) { return cert }
    if t[0] == 0xa0 { tp = t[3] } // optional [0] version
    // serialNumber
    if !der_read(der, tp, tbs_end, mut t) || t[0] != 0x02 { return cert }
    tp = t[3]
    // signature AlgId
    if !der_read(der, tp, tbs_end, mut t) || t[0] != 0x30 { return cert }
    tp = t[3]
    // issuer Name
    let iss_start = tp
    if !der_read(der, tp, tbs_end, mut t) || t[0] != 0x30 { return cert }
    cert.issuer_raw = der.slice_copy(iss_start, t[3] - iss_start)
    cert.issuer_hash = crypto.sha256_bytes(cert.issuer_raw)
    tp = t[3]
    // validity
    if !der_read(der, tp, tbs_end, mut t) || t[0] != 0x30 { return cert }
    let val_off = t[1]; let val_end = t[1] + t[2]; tp = t[3]
    if !der_read(der, val_off, val_end, mut t) { return cert }
    cert.not_before = parse_asn1_time(der, t[0], t[1], t[2])
    if !der_read(der, t[3], val_end, mut t) { return cert }
    cert.not_after = parse_asn1_time(der, t[0], t[1], t[2])
    // subject Name
    let sub_start = tp
    if !der_read(der, tp, tbs_end, mut t) || t[0] != 0x30 { return cert }
    let sub_off = t[1]; let sub_len = t[2]
    cert.subject_raw = der.slice_copy(sub_start, t[3] - sub_start)
    cert.subject_hash = crypto.sha256_bytes(cert.subject_raw)
    cert.common_name = parse_cn_from_name(der, sub_off, sub_len)
    tp = t[3]

    // subjectPublicKeyInfo
    if !der_read(der, tp, tbs_end, mut t) || t[0] != 0x30 { return cert }
    let spki_off = t[1]; let spki_end = t[1] + t[2]; tp = t[3]
    if !der_read(der, spki_off, spki_end, mut t) || t[0] != 0x30 { return cert }
    let pk_alg_off = t[1]; let pk_alg_end = t[1] + t[2]; let pk_bs_pos = t[3]
    if !der_read(der, pk_alg_off, pk_alg_end, mut t) || t[0] != 0x06 { return cert }
    let pk_oid_off = t[1]; let pk_oid_len = t[2]; let pk_param_pos = t[3]
    if !der_read(der, pk_bs_pos, spki_end, mut t) || t[0] != 0x03 || t[2] < 2 { return cert }
    let pk_raw_off = t[1] + 1
    let pk_raw_len = t[2] - 1

    if oid_eq(der, pk_oid_off, pk_oid_len, "2a864886f70d010101") {
        // rsaEncryption: BIT STRING wraps SEQUENCE { INTEGER n, INTEGER e }
        if der_read(der, pk_raw_off, pk_raw_off + pk_raw_len, mut t) && t[0] == 0x30 {
            let r_end = t[1] + t[2]
            if der_read(der, t[1], r_end, mut t) && t[0] == 0x02 {
                let n_bytes = der.slice_copy(t[1], t[2])
                if der_read(der, t[3], r_end, mut t) && t[0] == 0x02 {
                    cert.pubkey_kind = PUBKEY_RSA
                    cert.pubkey_a = n_bytes
                    cert.pubkey_b = der.slice_copy(t[1], t[2])
                }
            }
        }
    } else if oid_eq(der, pk_oid_off, pk_oid_len, "2a8648ce3d0201") {
        // id-ecPublicKey
        if pk_param_pos < pk_alg_end && der_read(der, pk_param_pos, pk_alg_end, mut t) && t[0] == 0x06 {
            if oid_eq(der, t[1], t[2], "2a8648ce3d030107") {
                cert.pubkey_kind = PUBKEY_P256
                cert.pubkey_a = der.slice_copy(pk_raw_off, pk_raw_len)
            } else if oid_eq(der, t[1], t[2], "2b81040022") {
                cert.pubkey_kind = PUBKEY_P384
                cert.pubkey_a = der.slice_copy(pk_raw_off, pk_raw_len)
            }
        }
    } else if oid_eq(der, pk_oid_off, pk_oid_len, "2b6570") {
        cert.pubkey_kind = PUBKEY_ED25519
        cert.pubkey_a = der.slice_copy(pk_raw_off, pk_raw_len)
    }

    // Optional fields: issuerUniqueID [1], subjectUniqueID [2], extensions [3]
    while tp < tbs_end {
        if !der_read(der, tp, tbs_end, mut t) { break }
        let etag = t[0]; let eoff = t[1]; let eend = t[1] + t[2]; tp = t[3]
        if etag == 0xa3 {
            if der_read(der, eoff, eend, mut t) && t[0] == 0x30 {
                var ep = t[1]; let exts_end = t[1] + t[2]
                while ep < exts_end {
                    if !der_read(der, ep, exts_end, mut t) { break }
                    let ex_off = t[1]; let ex_end = t[1] + t[2]; ep = t[3]
                    if t[0] != 0x30 { continue }
                    if !der_read(der, ex_off, ex_end, mut t) || t[0] != 0x06 { continue }
                    let eoid_off = t[1]; let eoid_len = t[2]; var vp = t[3]
                    if !der_read(der, vp, ex_end, mut t) { continue }
                    if t[0] == 0x01 { // optional critical BOOLEAN
                        vp = t[3]
                        if !der_read(der, vp, ex_end, mut t) { continue }
                    }
                    if t[0] != 0x04 { continue } // extnValue OCTET STRING
                    let ov_off = t[1]; let ov_end = t[1] + t[2]

                    if oid_eq(der, eoid_off, eoid_len, "551d13") {
                        // BasicConstraints (2.5.29.19): SEQUENCE { cA BOOLEAN OPTIONAL }
                        if der_read(der, ov_off, ov_end, mut t) && t[0] == 0x30 && t[2] > 0 {
                            if der_read(der, t[1], t[1] + t[2], mut t) && t[0] == 0x01 && t[2] == 1 {
                                if der[t[1]] != 0 { cert.is_ca = true }
                            }
                        }
                    } else if oid_eq(der, eoid_off, eoid_len, "551d11") {
                        // SubjectAltName (2.5.29.17): SEQUENCE OF GeneralName
                        if der_read(der, ov_off, ov_end, mut t) && t[0] == 0x30 {
                            var gp = t[1]; let gend = t[1] + t[2]
                            while gp < gend {
                                if !der_read(der, gp, gend, mut t) { break }
                                if t[0] == 0x82 { // dNSName
                                    cert.san_dns.push(der.slice_str(t[1], t[2]))
                                } else if t[0] == 0x87 && t[2] == 4 { // IPv4 iPAddress
                                    cert.san_ips.push(format_ipv4_bytes(der, t[1]))
                                }
                                gp = t[3]
                            }
                        }
                    }
                }
            }
        }
    }

    cert.valid = true
    cert
}

// Parses DER ECDSA signature `SEQUENCE { INTEGER r, INTEGER s }` into r_out, s_out
fn der_parse_ecdsa_sig(sig: Bytes, mut r_out: Bytes, mut s_out: Bytes) -> bool {
    var t = Vec.zeroed(4)
    if !der_read(sig, 0, sig.len(), mut t) || t[0] != 0x30 { return false }
    let end = t[1] + t[2]
    if !der_read(sig, t[1], end, mut t) || t[0] != 0x02 || t[2] <= 0 { return false }
    var ro = t[1]; var rl = t[2]; let nxt = t[3]
    while rl > 1 && sig[ro] == 0 { ro += 1; rl -= 1 }
    if !der_read(sig, nxt, end, mut t) || t[0] != 0x02 || t[2] <= 0 { return false }
    var so = t[1]; var sl = t[2]
    while sl > 1 && sig[so] == 0 { so += 1; sl -= 1 }
    r_out.clear(); r_out.push_bytes_slice(sig, ro, rl)
    s_out.clear(); s_out.push_bytes_slice(sig, so, sl)
    true
}

// Verifies that `issuer` cryptographically signed `child`
fn x509_verify_sig(child: X509Cert, issuer: X509Cert) -> bool {
    if !child.valid || !issuer.valid { return false }
    let alg = child.sig_alg
    if alg == SIGALG_RSA_SHA256 && issuer.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pkcs1(issuer.pubkey_a, issuer.pubkey_b, 32, crypto.sha256_raw(child.tbs_raw), child.sig_bytes)
    }
    if alg == SIGALG_RSA_SHA384 && issuer.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pkcs1(issuer.pubkey_a, issuer.pubkey_b, 48, crypto.sha384_raw(child.tbs_raw), child.sig_bytes)
    }
    if alg == SIGALG_RSA_SHA512 && issuer.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pkcs1(issuer.pubkey_a, issuer.pubkey_b, 64, crypto.sha512_raw(child.tbs_raw), child.sig_bytes)
    }
    if alg == SIGALG_PSS_256 && issuer.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pss(issuer.pubkey_a, issuer.pubkey_b, 32, crypto.sha256_raw(child.tbs_raw), child.sig_bytes)
    }
    if alg == SIGALG_PSS_384 && issuer.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pss(issuer.pubkey_a, issuer.pubkey_b, 48, crypto.sha384_raw(child.tbs_raw), child.sig_bytes)
    }
    if alg == SIGALG_PSS_512 && issuer.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pss(issuer.pubkey_a, issuer.pubkey_b, 64, crypto.sha512_raw(child.tbs_raw), child.sig_bytes)
    }
    if alg == SIGALG_ECDSA_256 && issuer.pubkey_kind == PUBKEY_P256 {
        var rb = Bytes.new(); var sb = Bytes.new()
        if !der_parse_ecdsa_sig(child.sig_bytes, mut rb, mut sb) { return false }
        return crypto.p256_ecdsa_verify(issuer.pubkey_a, crypto.sha256_raw(child.tbs_raw), rb, sb)
    }
    if alg == SIGALG_ECDSA_384 && issuer.pubkey_kind == PUBKEY_P384 {
        var rb = Bytes.new(); var sb = Bytes.new()
        if !der_parse_ecdsa_sig(child.sig_bytes, mut rb, mut sb) { return false }
        return crypto.p384_ecdsa_verify(issuer.pubkey_a, crypto.sha384_raw(child.tbs_raw), rb, sb)
    }
    if alg == SIGALG_ED25519 && issuer.pubkey_kind == PUBKEY_ED25519 {
        return crypto.ed25519_verify(issuer.pubkey_a, child.tbs_raw, child.sig_bytes)
    }
    false
}

/// RFC 6125 / RFC 9525 hostname matching (exact case-insensitive or single-label left-most wildcard `*.example.com`).
pub fn verify_hostname(pattern: str, host: str) -> bool {
    let p = str.to_lower(str.trim(pattern))
    let h = str.to_lower(str.trim(host))
    if str.len(p) == 0 || str.len(h) == 0 { return false }
    if str.eq(p, h) { return true }
    if str.starts_with(p, "*.") {
        let suffix = str.slice(p, 1, str.len(p)) // ".example.com"
        // Must have at least 2 labels after wildcard (disallow `*.com`)
        if str.find_from(suffix, ".", 1) < 0 { return false }
        if str.ends_with(h, suffix) {
            let prefix_len = str.len(h) - str.len(suffix)
            if prefix_len > 0 {
                let first_label = str.slice(h, 0, prefix_len)
                if str.find(first_label, ".") < 0 { return true }
            }
        }
    }
    false
}

fn is_ip_literal(host: str) -> bool {
    let n = str.len(host)
    if n == 0 { return false }
    if str.find(host, ":") >= 0 { return true } // IPv6
    var i: i64 = 0
    while i < n {
        let c = str.byte_at(host, i)
        if !((c >= 48 && c <= 57) || c == 46) { return false }
        i += 1
    }
    true
}

fn x509_matches_host(cert: X509Cert, host: str) -> bool {
    if str.len(host) == 0 { return true }
    if is_ip_literal(host) {
        var i: i64 = 0
        while i < cert.san_ips.len() {
            if str.eq(cert.san_ips.get(i), host) { return true }
            i += 1
        }
        // Fallback to DNS SAN or CN for localhost/IP certs
        i = 0
        while i < cert.san_dns.len() {
            if str.eq(cert.san_dns.get(i), host) { return true }
            i += 1
        }
        return str.eq(cert.common_name, host)
    }
    if cert.san_dns.len() > 0 {
        var i: i64 = 0
        while i < cert.san_dns.len() {
            if verify_hostname(cert.san_dns.get(i), host) { return true }
            i += 1
        }
        return false
    }
    verify_hostname(cert.common_name, host)
}

// Process-wide cached system Root CA pool (zero re-parsing cost after first HTTPS request!)
static mut g_sys_ca_inited: i64 = 0
static mut g_sys_ca_der: Bytes = 0
static mut g_sys_ca_offs: Vec = 0
static mut g_sys_ca_lens: Vec = 0
static mut g_sys_ca_head: StrMap = 0 // subject_hash -> first idx in pool
static mut g_sys_ca_next: Vec = 0    // intrusive next index (-1 = end)

fn ensure_system_ca_loaded() {
    if g_sys_ca_inited == 1 { return }
    g_sys_ca_der = Bytes.with_capacity(262144)
    g_sys_ca_offs = Vec.with_capacity(256)
    g_sys_ca_lens = Vec.with_capacity(256)
    g_sys_ca_head = StrMap.with_capacity(256)
    g_sys_ca_next = Vec.with_capacity(256)

    let pem = net.system_ca_pem()
    let n = pem_extract_blocks(pem, "CERTIFICATE", mut g_sys_ca_der, mut g_sys_ca_offs, mut g_sys_ca_lens)
    var i: i64 = 0
    while i < n {
        let cder = g_sys_ca_der.slice_copy(g_sys_ca_offs[i], g_sys_ca_lens[i])
        let cert = parse_x509(cder)
        if cert.valid && str.len(cert.subject_hash) > 0 {
            let prev = g_sys_ca_head.get_or(cert.subject_hash, -1)
            g_sys_ca_next.push(prev)
            g_sys_ca_head.insert(cert.subject_hash, i)
        } else {
            g_sys_ca_next.push(-1)
        }
        i += 1
    }
    g_sys_ca_inited = 1
}

fn verify_cert_against_pool(
    chain_der: Bytes, chain_offs: Vec, chain_lens: Vec, host: str, custom_ca_pem: str
) -> bool {
    let n = chain_offs.len()
    if n == 0 { return false }
    let now = time.unix_sec()

    // Check leaf certificate
    let leaf = parse_x509(chain_der.slice_copy(chain_offs[0], chain_lens[0]))
    if !leaf.valid { return false }
    if !x509_matches_host(leaf, host) { return false }
    if leaf.not_before > 0 && now < leaf.not_before { return false }
    if leaf.not_after > 0 && now > leaf.not_after { return false }

    // Prepare custom CA pool if provided, otherwise use cached OS system CA pool
    let use_custom = str.len(custom_ca_pem) > 0
    var cust_der = Bytes.new()
    var cust_offs = Vec.new()
    var cust_lens = Vec.new()
    if use_custom {
        let _ = pem_extract_blocks(custom_ca_pem, "CERTIFICATE", mut cust_der, mut cust_offs, mut cust_lens)
    } else {
        ensure_system_ca_loaded()
    }

    var cur = leaf
    var depth: i64 = 0
    while depth < 8 {
        // 1. Check if `cur` is directly signed by (or identical to) a trusted Root CA
        if use_custom {
            var ri: i64 = 0
            while ri < cust_offs.len() {
                let root = parse_x509(cust_der.slice_copy(cust_offs[ri], cust_lens[ri]))
                if root.valid && str.eq(root.subject_hash, cur.issuer_hash) {
                    if (root.not_before <= 0 || now >= root.not_before) && (root.not_after <= 0 || now <= root.not_after) {
                        if x509_verify_sig(cur, root) { return true }
                    }
                }
                ri += 1
            }
        } else {
            var ridx = g_sys_ca_head.get_or(cur.issuer_hash, -1)
            while ridx >= 0 {
                let root = parse_x509(g_sys_ca_der.slice_copy(g_sys_ca_offs[ridx], g_sys_ca_lens[ridx]))
                if root.valid {
                    if (root.not_before <= 0 || now >= root.not_before) && (root.not_after <= 0 || now <= root.not_after) {
                        if x509_verify_sig(cur, root) { return true }
                    }
                }
                ridx = g_sys_ca_next[ridx]
            }
        }

        // 2. Otherwise walk to an intermediate cert in the server's presented chain
        var found_parent = false
        var ci: i64 = 1
        while ci < n {
            let cand = parse_x509(chain_der.slice_copy(chain_offs[ci], chain_lens[ci]))
            if cand.valid && cand.is_ca && str.eq(cand.subject_hash, cur.issuer_hash) && !str.eq(cand.subject_hash, cur.subject_hash) {
                if (cand.not_before <= 0 || now >= cand.not_before) && (cand.not_after <= 0 || now <= cand.not_after) {
                    if x509_verify_sig(cur, cand) {
                        cur = cand
                        found_parent = true
                        break
                    }
                }
            }
            ci += 1
        }
        if !found_parent { return false }
        depth += 1
    }
    false
}

/// Parses the first `CERTIFICATE` block in a PEM string into an `X509Cert`.
pub fn parse_x509_pem(pem: str) -> X509Cert {
    var der = Bytes.new()
    var offs = Vec.new()
    var lens = Vec.new()
    if pem_extract_blocks(pem, "CERTIFICATE", mut der, mut offs, mut lens) <= 0 {
        return parse_x509(Bytes.new())
    }
    parse_x509(der.slice_copy(offs[0], lens[0]))
}

/// Verifies a PEM certificate chain against `host` and `ca_pem` (or OS system Root CAs if `ca_pem` is empty).
pub fn verify_pem_chain(chain_pem: str, host: str, ca_pem: str) -> bool {
    var der = Bytes.new()
    var offs = Vec.new()
    var lens = Vec.new()
    if pem_extract_blocks(chain_pem, "CERTIFICATE", mut der, mut offs, mut lens) <= 0 {
        return false
    }
    verify_cert_against_pool(der, offs, lens, host, ca_pem)
}

// ===========================================================================
// 3. TLS 1.3 Key Schedule & AEAD Record Layer
// ===========================================================================

fn tls_hash(hash_len: i64, data: Bytes) -> Bytes {
    if hash_len == 48 { return crypto.sha384_raw(data) }
    crypto.sha256_raw(data)
}

fn tls_hmac(hash_len: i64, key: Bytes, data: Bytes) -> Bytes {
    if hash_len == 48 { return crypto.hmac_sha384_raw(key, data) }
    crypto.hmac_sha256_raw(key, data)
}

fn tls_cipher_hash_len(cipher: i64) -> i64 {
    if cipher == CIPHER_AES_256_GCM_SHA384 { return 48 }
    32
}

fn tls_cipher_key_len(cipher: i64) -> i64 {
    if cipher == CIPHER_AES_128_GCM_SHA256 { return 16 }
    32
}

pub fn cipher_suite_name(cipher: i64) -> str {
    if cipher == CIPHER_AES_128_GCM_SHA256 { return "TLS_AES_128_GCM_SHA256" }
    if cipher == CIPHER_AES_256_GCM_SHA384 { return "TLS_AES_256_GCM_SHA384" }
    if cipher == CIPHER_CHACHA20_POLY1305_SHA256 { return "TLS_CHACHA20_POLY1305_SHA256" }
    "UNKNOWN"
}

fn tls_make_nonce_into(iv: Bytes, seq: i64, mut nonce: Bytes) {
    nonce.clear()
    nonce.push_bytes_slice(iv, 0, 12)
    var s = seq
    var i: i64 = 11
    while i >= 4 && s != 0 {
        nonce[i] = nonce[i] ^ (s & 255)
        s = bits.lshr(s, 8)
        i -= 1
    }
}

fn tls_aead_seal_into(
    cipher: i64, key: Bytes, iv: Bytes, seq: i64, aad: Bytes, pt: Bytes, mut nonce: Bytes, mut out: Bytes
) {
    tls_make_nonce_into(iv, seq, mut nonce)
    if cipher == CIPHER_CHACHA20_POLY1305_SHA256 {
        crypto.chacha20_poly1305_seal_into(key, nonce, aad, pt, mut out)
    } else {
        crypto.aes_gcm_seal_into(key, nonce, aad, pt, mut out)
    }
}

fn tls_aead_open_into_buf(
    cipher: i64, key: Bytes, iv: Bytes, seq: i64, aad: Bytes, ct_tag: Bytes, mut nonce: Bytes, mut out: Bytes
) -> bool {
    tls_make_nonce_into(iv, seq, mut nonce)
    if cipher == CIPHER_CHACHA20_POLY1305_SHA256 {
        return crypto.chacha20_poly1305_open_into(key, nonce, aad, ct_tag, mut out)
    }
    crypto.aes_gcm_open_into(key, nonce, aad, ct_tag, mut out)
}

fn tls_derive_traffic_keys(cipher: i64, secret: Bytes, mut key_out: Bytes, mut iv_out: Bytes) {
    let hlen = tls_cipher_hash_len(cipher)
    let klen = tls_cipher_key_len(cipher)
    let empty = Bytes.new()
    let k = crypto.hkdf_expand_label(hlen, secret, "key", empty, klen)
    let iv = crypto.hkdf_expand_label(hlen, secret, "iv", empty, 12)
    key_out.clear(); key_out.push_bytes(k)
    iv_out.clear(); iv_out.push_bytes(iv)
}

fn tls_finished_verify_data(hash_len: i64, traffic_secret: Bytes, transcript_hash: Bytes) -> Bytes {
    let empty = Bytes.new()
    let fkey = crypto.hkdf_expand_label(hash_len, traffic_secret, "finished", empty, hash_len)
    tls_hmac(hash_len, fkey, transcript_hash)
}

fn tls_cert_verify_content(is_server: bool, transcript_hash: Bytes) -> Bytes {
    var ctx_str: str = "TLS 1.3, server CertificateVerify"
    if !is_server { ctx_str = "TLS 1.3, client CertificateVerify" }
    var out = Bytes.with_capacity(64 + str.len(ctx_str) + 1 + transcript_hash.len())
    var i: i64 = 0
    while i < 64 { out.push(0x20); i += 1 }
    out.push_str(ctx_str)
    out.push(0x00)
    out.push_bytes(transcript_hash)
    out
}

fn tls_verify_cert_verify(leaf: X509Cert, scheme: i64, sig: Bytes, transcript_hash: Bytes) -> bool {
    let content = tls_cert_verify_content(true, transcript_hash)
    if scheme == SIG_ED25519 && leaf.pubkey_kind == PUBKEY_ED25519 {
        return crypto.ed25519_verify(leaf.pubkey_a, content, sig)
    }
    if scheme == SIG_ECDSA_SECP256R1_SHA256 && leaf.pubkey_kind == PUBKEY_P256 {
        var rb = Bytes.new(); var sb = Bytes.new()
        if !der_parse_ecdsa_sig(sig, mut rb, mut sb) { return false }
        return crypto.p256_ecdsa_verify(leaf.pubkey_a, crypto.sha256_raw(content), rb, sb)
    }
    if scheme == SIG_ECDSA_SECP384R1_SHA384 && leaf.pubkey_kind == PUBKEY_P384 {
        var rb = Bytes.new(); var sb = Bytes.new()
        if !der_parse_ecdsa_sig(sig, mut rb, mut sb) { return false }
        return crypto.p384_ecdsa_verify(leaf.pubkey_a, crypto.sha384_raw(content), rb, sb)
    }
    if scheme == SIG_RSA_PSS_RSAE_SHA256 && leaf.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pss(leaf.pubkey_a, leaf.pubkey_b, 32, crypto.sha256_raw(content), sig)
    }
    if scheme == SIG_RSA_PSS_RSAE_SHA384 && leaf.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pss(leaf.pubkey_a, leaf.pubkey_b, 48, crypto.sha384_raw(content), sig)
    }
    if scheme == SIG_RSA_PSS_RSAE_SHA512 && leaf.pubkey_kind == PUBKEY_RSA {
        return crypto.rsa_verify_pss(leaf.pubkey_a, leaf.pubkey_b, 64, crypto.sha512_raw(content), sig)
    }
    false
}

// ===========================================================================
// 4. TLS 1.3 Configurations (`TlsConfig`, `TlsServerConfig`)
// ===========================================================================

/// Client TLS 1.3 configuration (CA verification, ALPN protocols, timeouts).
pub struct TlsConfig {
    pub verify_peer: bool,
    pub ca_pem: str,
    pub alpn_csv: str,
    pub timeout_ms: i64,
}

impl TlsConfig {
    /// Standard secure TLS 1.3 client config (verifies system Root CAs & hostname).
    pub fn default() -> TlsConfig {
        TlsConfig {
            verify_peer: true,
            ca_pem: "",
            alpn_csv: "http/1.1",
            timeout_ms: 15000,
        }
    }

    /// Creates a secure TLS 1.3 client config offering ALPN protocols (e.g. `"h2,http/1.1"`).
    pub fn with_alpn(alpn_csv: str) -> TlsConfig {
        TlsConfig {
            verify_peer: true,
            ca_pem: "",
            alpn_csv: str.concat(alpn_csv, ""),
            timeout_ms: 15000,
        }
    }

    /// Creates a secure TLS 1.3 client config pinned to a custom PEM CA bundle.
    pub fn with_ca(ca_pem: str, alpn_csv: str) -> TlsConfig {
        TlsConfig {
            verify_peer: true,
            ca_pem: str.concat(ca_pem, ""),
            alpn_csv: str.concat(alpn_csv, ""),
            timeout_ms: 15000,
        }
    }

    /// Creates an insecure config skipping peer certificate verification (for local dev/tests only).
    pub fn insecure() -> TlsConfig {
        TlsConfig {
            verify_peer: false,
            ca_pem: "",
            alpn_csv: "http/1.1",
            timeout_ms: 15000,
        }
    }
}

/// Server TLS 1.3 configuration holding parsed PEM certificate chain and private key (Ed25519 or ECDSA P-256).
pub struct TlsServerConfig {
    pub valid: bool,
    pub cert_der: Bytes,
    pub cert_offs: Vec,
    pub cert_lens: Vec,
    pub cert_hs_msg: Bytes,
    pub empty_hash_256: Bytes,
    pub derived_early_256: Bytes,
    pub empty_hash_384: Bytes,
    pub derived_early_384: Bytes,
    pub alpn_protos: StrVec,
    pub alpn_has_h1: bool,
    pub key_kind: i64,    // PUBKEY_ED25519 or PUBKEY_P256
    pub priv_key: Bytes,  // 32-byte Ed25519 seed or 32-byte P-256 scalar
    pub alpn_csv: str,
}

fn parse_server_private_key(key_pem: str, mut priv_out: Bytes) -> i64 {
    var kder = Bytes.new()
    var koffs = Vec.new()
    var klens = Vec.new()
    var t = Vec.zeroed(4)

    // 1. PKCS#8 `BEGIN PRIVATE KEY`
    if pem_extract_blocks(key_pem, "PRIVATE KEY", mut kder, mut koffs, mut klens) > 0 {
        let der = kder.slice_copy(koffs[0], klens[0])
        if der_read(der, 0, der.len(), mut t) && t[0] == 0x30 {
            let end = t[1] + t[2]
            if der_read(der, t[1], end, mut t) && t[0] == 0x02 { // version
                if der_read(der, t[3], end, mut t) && t[0] == 0x30 { // algId
                    let alg_off = t[1]; let alg_end = t[1] + t[2]; let pk_pos = t[3]
                    if der_read(der, alg_off, alg_end, mut t) && t[0] == 0x06 {
                        let oid_off = t[1]; let oid_len = t[2]; let param_pos = t[3]
                        if der_read(der, pk_pos, end, mut t) && t[0] == 0x04 {
                            let inner_off = t[1]; let inner_end = t[1] + t[2]
                            if oid_eq(der, oid_off, oid_len, "2b6570") {
                                // Ed25519: inner OCTET STRING wrapping 32B seed
                                if der_read(der, inner_off, inner_end, mut t) && t[0] == 0x04 && t[2] == 32 {
                                    priv_out.clear(); priv_out.push_bytes_slice(der, t[1], 32)
                                    return PUBKEY_ED25519
                                }
                            } else if oid_eq(der, oid_off, oid_len, "2a8648ce3d0201") {
                                // EC P-256: verify curve param prime256v1
                                if param_pos < alg_end && der_read(der, param_pos, alg_end, mut t) && t[0] == 0x06 && oid_eq(der, t[1], t[2], "2a8648ce3d030107") {
                                    // Inner SEC1 ECPrivateKey: SEQUENCE { version(1), OCTET STRING priv(32) }
                                    if der_read(der, inner_off, inner_end, mut t) && t[0] == 0x30 {
                                        let sec_end = t[1] + t[2]
                                        if der_read(der, t[1], sec_end, mut t) && t[0] == 0x02 {
                                            if der_read(der, t[3], sec_end, mut t) && t[0] == 0x04 && t[2] == 32 {
                                                priv_out.clear(); priv_out.push_bytes_slice(der, t[1], 32)
                                                return PUBKEY_P256
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // 2. SEC1 `BEGIN EC PRIVATE KEY`
    kder.clear(); koffs.clear(); klens.clear()
    if pem_extract_blocks(key_pem, "EC PRIVATE KEY", mut kder, mut koffs, mut klens) > 0 {
        let der = kder.slice_copy(koffs[0], klens[0])
        if der_read(der, 0, der.len(), mut t) && t[0] == 0x30 {
            let sec_end = t[1] + t[2]
            if der_read(der, t[1], sec_end, mut t) && t[0] == 0x02 {
                if der_read(der, t[3], sec_end, mut t) && t[0] == 0x04 && t[2] == 32 {
                    priv_out.clear(); priv_out.push_bytes_slice(der, t[1], 32)
                    return PUBKEY_P256
                }
            }
        }
    }
    PUBKEY_UNKNOWN
}

impl TlsServerConfig {
    /// Creates a TLS 1.3 server config from PEM certificate chain and PEM private key (Ed25519 or ECDSA P-256).
    pub fn from_pem(cert_pem: str, key_pem: str, alpn_csv: str) -> TlsServerConfig {
        var cder = Bytes.with_capacity(4096)
        var coffs = Vec.with_capacity(4)
        var clens = Vec.with_capacity(4)
        let ncerts = pem_extract_blocks(cert_pem, "CERTIFICATE", mut cder, mut coffs, mut clens)
        var pk = Bytes.with_capacity(32)
        let kkind = parse_server_private_key(key_pem, mut pk)

        // Pre-build TLS 1.3 Certificate handshake message once (reused across all handshakes)
        var cert_list = Bytes.with_capacity(cder.len() + coffs.len() * 5)
        var ci: i64 = 0
        while ci < coffs.len() {
            let cl = clens[ci]
            cert_list.push_u24_be(cl)
            cert_list.push_bytes_slice(cder, coffs[ci], cl)
            cert_list.push_u16_be(0)
            ci += 1
        }
        var cert_msg = Bytes.with_capacity(8 + cert_list.len())
        cert_msg.push(HS_CERTIFICATE)
        cert_msg.push_u24_be(4 + cert_list.len())
        cert_msg.push(0)
        cert_msg.push_u24_be(cert_list.len())
        cert_msg.push_bytes(cert_list)

        // Pre-compute constant TLS 1.3 early-secret derivation inputs (RFC 8446 §7.1)
        let empty = Bytes.new()
        let z32 = Bytes.zeroed(32)
        let eh256 = crypto.sha256_raw(empty)
        let es256 = crypto.hkdf_extract(32, z32, z32)
        let de256 = crypto.hkdf_expand_label(32, es256, "derived", eh256, 32)
        let z48 = Bytes.zeroed(48)
        let eh384 = crypto.sha384_raw(empty)
        let es384 = crypto.hkdf_extract(48, z48, z48)
        let de384 = crypto.hkdf_expand_label(48, es384, "derived", eh384, 48)

        var alpn_list = StrVec.with_capacity(4)
        var has_h1 = false
        if str.len(alpn_csv) > 0 {
            let parts = str.split(alpn_csv, ",")
            var pi: i64 = 0
            while pi < parts.len() {
                let raw_p = parts.get(pi)
                let trimmed = str.trim(raw_p)
                if str.len(trimmed) > 0 {
                    if str.eq(trimmed, "http/1.1") { has_h1 = true }
                    alpn_list.push(trimmed)
                }
                pi += 1
            }
        }

        TlsServerConfig {
            valid: ncerts > 0 && kkind != PUBKEY_UNKNOWN && pk.len() == 32,
            cert_der: cder,
            cert_offs: coffs,
            cert_lens: clens,
            cert_hs_msg: cert_msg,
            empty_hash_256: eh256,
            derived_early_256: de256,
            empty_hash_384: eh384,
            derived_early_384: de384,
            alpn_protos: alpn_list,
            alpn_has_h1: has_h1,
            key_kind: kkind,
            priv_key: pk,
            alpn_csv: str.concat(alpn_csv, ""),
        }
    }

    /// Loads a TLS 1.3 server config directly from PEM files on disk.
    pub fn from_pem_files(cert_path: str, key_path: str, alpn_csv: str) -> TlsServerConfig with fs.Read {
        let cpem = fs.read_text(cert_path)
        let kpem = fs.read_text(key_path)
        TlsServerConfig.from_pem(cpem, kpem, alpn_csv)
    }

    pub fn is_valid(self) -> bool { self.valid }
}

// ===========================================================================
// 5. Pure-Grace TLS 1.3 Stream (`TlsStream` — Client & Server!)
// ===========================================================================

/// Active TLS 1.3 encrypted connection (client or server) with reusable record buffers.
pub struct TlsStream {
    pub sock: TcpStream,
    pub ok: bool,
    pub err: str,
    pub cipher: i64,
    pub alpn_proto: str,
    pub peer_cn: str,
    pub eof: bool,
    // Traffic keys & sequence counters
    pub r_secret: Bytes,
    pub r_key: Bytes,
    pub r_iv: Bytes,
    pub r_seq: i64,
    pub w_secret: Bytes,
    pub w_key: Bytes,
    pub w_iv: Bytes,
    pub w_seq: i64,
    pub encrypted_r: bool,
    pub encrypted_w: bool,
    // Reusable wire / plaintext & AEAD scratch buffers (zero per-record heap churn!)
    pub rx_wire: Bytes,
    pub rx_app: Bytes,
    pub hs_buf: Bytes,
    pub tx_inner: Bytes,
    pub tx_hdr: Bytes,
    pub tx_ct: Bytes,
    pub tx_wire: Bytes,
    pub rx_aad: Bytes,
    pub rx_ct: Bytes,
    pub rx_inner: Bytes,
    pub nonce_buf: Bytes,
}

fn tls_stream_empty(sock: TcpStream, err: str) -> TlsStream {
    TlsStream {
        sock: sock,
        ok: false,
        err: err,
        cipher: 0,
        alpn_proto: "",
        peer_cn: "",
        eof: false,
        r_secret: Bytes.new(),
        r_key: Bytes.with_capacity(32),
        r_iv: Bytes.with_capacity(12),
        r_seq: 0,
        w_secret: Bytes.new(),
        w_key: Bytes.with_capacity(32),
        w_iv: Bytes.with_capacity(12),
        w_seq: 0,
        encrypted_r: false,
        encrypted_w: false,
        rx_wire: Bytes.with_capacity(4096),
        rx_app: Bytes.new(),
        hs_buf: Bytes.with_capacity(512),
        tx_inner: Bytes.with_capacity(1024),
        tx_hdr: Bytes.with_capacity(8),
        tx_ct: Bytes.with_capacity(1040),
        tx_wire: Bytes.with_capacity(2048),
        rx_aad: Bytes.with_capacity(8),
        rx_ct: Bytes.with_capacity(1040),
        rx_inner: Bytes.with_capacity(1024),
        nonce_buf: Bytes.with_capacity(16),
    }
}

fn tls_read_exact_wire(mut st: TlsStream, need: i64) -> bool {
    while st.rx_wire.len() < need {
        let want = need - st.rx_wire.len()
        var ask = want
        if ask < 4096 { ask = 4096 }
        let n = st.sock.read_into(mut st.rx_wire, ask)
        if n <= 0 {
            st.eof = true
            return false
        }
    }
    true
}

// Appends one (or more, if >16 KiB) TLS records onto `st.tx_wire` with ZERO heap allocations!
fn tls_append_wire_record(mut st: TlsStream, content_type: i64, payload: Bytes, off: i64, len: i64) {
    if !st.encrypted_w {
        st.tx_wire.push(content_type)
        st.tx_wire.push(0x03)
        st.tx_wire.push(0x03)
        st.tx_wire.push_u16_be(len)
        if len > 0 { st.tx_wire.push_bytes_slice(payload, off, len) }
        return
    }
    // Chunk large writes into <= 16384-byte TLSPlaintext fragments (RFC 8446 §5.1)
    var sent: i64 = 0
    while sent < len || (len == 0 && sent == 0) {
        var chunk = len - sent
        if chunk > 16384 { chunk = 16384 }
        st.tx_inner.clear()
        if chunk > 0 { st.tx_inner.push_bytes_slice(payload, off + sent, chunk) }
        st.tx_inner.push(content_type)
        let enc_len = st.tx_inner.len() + 16
        st.tx_hdr.clear()
        st.tx_hdr.push(CT_APPLICATION_DATA)
        st.tx_hdr.push(0x03)
        st.tx_hdr.push(0x03)
        st.tx_hdr.push_u16_be(enc_len)
        tls_aead_seal_into(st.cipher, st.w_key, st.w_iv, st.w_seq, st.tx_hdr, st.tx_inner, mut st.nonce_buf, mut st.tx_ct)
        st.w_seq += 1
        st.tx_wire.push_bytes(st.tx_hdr)
        st.tx_wire.push_bytes(st.tx_ct)
        sent += chunk
        if len == 0 { break }
    }
}

// Writes one TLS record (plaintext if `!st.encrypted_w`, else encrypted TLSCiphertext)
fn tls_write_record(mut st: TlsStream, content_type: i64, payload: Bytes, off: i64, len: i64) -> bool {
    st.tx_wire.clear()
    tls_append_wire_record(mut st, content_type, payload, off, len)
    st.sock.write_all(st.tx_wire)
}

// Reads one TLS record, decrypting if `st.encrypted_r` is true (zero per-record allocations!).
// Returns inner content type (>0), 0 on clean EOF/close_notify, or -1 on error.
fn tls_read_record(mut st: TlsStream, mut out_payload: Bytes) -> i64 {
    while true {
        if !tls_read_exact_wire(mut st, 5) { return 0 }
        let rec_type = st.rx_wire[0]
        let rec_len = st.rx_wire.read_u16_be(3)
        if rec_len > 16384 + 256 {
            st.err = "tls_record_overflow"
            return -1
        }
        if !tls_read_exact_wire(mut st, 5 + rec_len) { return -1 }

        // Ignore middlebox-compatibility ChangeCipherSpec records (RFC 8446 §5)
        if rec_type == CT_CHANGE_CIPHER_SPEC {
            st.rx_wire.shift_front(5 + rec_len)
            continue
        }

        if !st.encrypted_r {
            out_payload.clear()
            out_payload.push_bytes_slice(st.rx_wire, 5, rec_len)
            st.rx_wire.shift_front(5 + rec_len)
            if rec_type == CT_ALERT {
                if out_payload.len() >= 2 && out_payload[1] == 0 { st.eof = true; return 0 }
                if out_payload.len() >= 2 {
                    st.err = "tls_alert_" + str.from_i64(out_payload[1])
                } else {
                    st.err = "tls_alert"
                }
                return -1
            }
            return rec_type
        }

        if rec_type == CT_ALERT {
            let desc = if rec_len >= 2 { st.rx_wire[6] } else { 255 }
            st.rx_wire.shift_front(5 + rec_len)
            if desc == 0 { st.eof = true; return 0 }
            st.err = "tls_plaintext_alert_" + str.from_i64(desc)
            return -1
        }
        if rec_type != CT_APPLICATION_DATA {
            st.err = "tls_unexpected_record_type"
            return -1
        }

        st.rx_aad.clear()
        st.rx_aad.push_bytes_slice(st.rx_wire, 0, 5)
        st.rx_ct.clear()
        st.rx_ct.push_bytes_slice(st.rx_wire, 5, rec_len)
        st.rx_wire.shift_front(5 + rec_len)

        if !tls_aead_open_into_buf(st.cipher, st.r_key, st.r_iv, st.r_seq, st.rx_aad, st.rx_ct, mut st.nonce_buf, mut st.rx_inner) {
            st.err = "tls_bad_record_mac"
            return -1
        }
        st.r_seq += 1

        // Strip trailing zero padding to recover real inner content_type (RFC 8446 §5.4)
        var idx = st.rx_inner.len() - 1
        while idx >= 0 && st.rx_inner[idx] == 0 { idx -= 1 }
        if idx < 0 {
            st.err = "tls_empty_inner_plaintext"
            return -1
        }
        let inner_type = st.rx_inner[idx]
        out_payload.clear()
        if idx > 0 { out_payload.push_bytes_slice(st.rx_inner, 0, idx) }

        if inner_type == CT_ALERT {
            if out_payload.len() >= 2 && out_payload[1] == 0 { st.eof = true; return 0 }
            if out_payload.len() >= 2 {
                st.err = "tls_encrypted_alert_" + str.from_i64(out_payload[1])
            } else {
                st.err = "tls_encrypted_alert"
            }
            return -1
        }
        return inner_type
    }
    -1
}

// Reads one TLS record directly into `st.rx_app` (if AppData) or `st.hs_buf` (if Handshake).
// Returns inner content type (>0), 0 on clean EOF/close_notify, or -1 on error.
fn tls_read_record_to_app(mut st: TlsStream) -> i64 {
    while true {
        if !tls_read_exact_wire(mut st, 5) { return 0 }
        let rec_type = st.rx_wire[0]
        let rec_len = st.rx_wire.read_u16_be(3)
        if rec_len > 16384 + 256 {
            st.err = "tls_record_overflow"
            return -1
        }
        if !tls_read_exact_wire(mut st, 5 + rec_len) { return -1 }

        if rec_type == CT_CHANGE_CIPHER_SPEC {
            st.rx_wire.shift_front(5 + rec_len)
            continue
        }
        if rec_type == CT_ALERT {
            let desc = if rec_len >= 2 { st.rx_wire[6] } else { 255 }
            st.rx_wire.shift_front(5 + rec_len)
            if desc == 0 { st.eof = true; return 0 }
            st.err = "tls_plaintext_alert_" + str.from_i64(desc)
            return -1
        }
        if !st.encrypted_r {
            if rec_type == CT_APPLICATION_DATA {
                st.rx_app.push_bytes_slice(st.rx_wire, 5, rec_len)
            } else if rec_type == CT_HANDSHAKE {
                st.hs_buf.push_bytes_slice(st.rx_wire, 5, rec_len)
            }
            st.rx_wire.shift_front(5 + rec_len)
            return rec_type
        }
        if rec_type != CT_APPLICATION_DATA {
            st.err = "tls_unexpected_record_type"
            return -1
        }

        st.rx_aad.clear()
        st.rx_aad.push_bytes_slice(st.rx_wire, 0, 5)
        st.rx_ct.clear()
        st.rx_ct.push_bytes_slice(st.rx_wire, 5, rec_len)
        st.rx_wire.shift_front(5 + rec_len)

        if !tls_aead_open_into_buf(st.cipher, st.r_key, st.r_iv, st.r_seq, st.rx_aad, st.rx_ct, mut st.nonce_buf, mut st.rx_inner) {
            st.err = "tls_bad_record_mac"
            return -1
        }
        st.r_seq += 1

        var idx = st.rx_inner.len() - 1
        while idx >= 0 && st.rx_inner[idx] == 0 { idx -= 1 }
        if idx < 0 {
            st.err = "tls_empty_inner_plaintext"
            return -1
        }
        let inner_type = st.rx_inner[idx]
        if inner_type == CT_ALERT {
            if idx >= 2 && st.rx_inner[1] == 0 { st.eof = true; return 0 }
            if idx >= 2 {
                st.err = "tls_encrypted_alert_" + str.from_i64(st.rx_inner[1])
            } else {
                st.err = "tls_encrypted_alert"
            }
            return -1
        }
        if inner_type == CT_APPLICATION_DATA && idx > 0 {
            st.rx_app.push_bytes_slice(st.rx_inner, 0, idx)
        } else if inner_type == CT_HANDSHAKE && idx > 0 {
            st.hs_buf.push_bytes_slice(st.rx_inner, 0, idx)
        }
        return inner_type
    }
    -1
}

// Reads one complete TLS handshake message (handling fragmentation & coalescing, zero per-call allocs!).
// Appends the raw 4+body handshake bytes into `msg_out` and returns handshake type, or -1 on error.
fn tls_read_hs_msg(mut st: TlsStream, mut msg_out: Bytes) -> i64 {
    while true {
        if st.hs_buf.len() >= 4 {
            let htype = st.hs_buf[0]
            let hlen = (st.hs_buf[1] << 16) | (st.hs_buf[2] << 8) | st.hs_buf[3]
            if st.hs_buf.len() >= 4 + hlen {
                msg_out.clear()
                msg_out.push_bytes_slice(st.hs_buf, 0, 4 + hlen)
                st.hs_buf.shift_front(4 + hlen)
                return htype
            }
        }
        let rtype = tls_read_record_to_app(mut st)
        if rtype != CT_HANDSHAKE {
            if str.len(st.err) == 0 { st.err = "tls_expected_handshake" }
            return -1
        }
    }
    -1
}

// --- Client Handshake Helpers ---

fn build_client_hello(
    host: str, random32: Bytes, session_id: Bytes, alpn_csv: str,
    ks_group: i64, ks_pub: Bytes, cookie: Bytes
) -> Bytes {
    var exts = Bytes.with_capacity(256)

    // 1. server_name (SNI) — omitted for IP literals per RFC 6066 §3
    if str.len(host) > 0 && !is_ip_literal(host) {
        let hlen = str.len(host)
        exts.push_u16_be(EXT_SERVER_NAME)
        exts.push_u16_be(hlen + 5)
        exts.push_u16_be(hlen + 3)
        exts.push(0) // host_name
        exts.push_u16_be(hlen)
        exts.push_str(host)
    }

    // 2. supported_versions (TLS 1.3 = 0x0304)
    exts.push_u16_be(EXT_SUPPORTED_VERSIONS)
    exts.push_u16_be(3)
    exts.push(2)
    exts.push_u16_be(0x0304)

    // 3. supported_groups (x25519, secp256r1)
    exts.push_u16_be(EXT_SUPPORTED_GROUPS)
    exts.push_u16_be(6)
    exts.push_u16_be(4)
    exts.push_u16_be(GROUP_X25519)
    exts.push_u16_be(GROUP_SECP256R1)

    // 4. signature_algorithms
    exts.push_u16_be(EXT_SIGNATURE_ALGS)
    exts.push_u16_be(20)
    exts.push_u16_be(18)
    exts.push_u16_be(SIG_ECDSA_SECP256R1_SHA256)
    exts.push_u16_be(SIG_ECDSA_SECP384R1_SHA384)
    exts.push_u16_be(SIG_RSA_PSS_RSAE_SHA256)
    exts.push_u16_be(SIG_RSA_PSS_RSAE_SHA384)
    exts.push_u16_be(SIG_RSA_PSS_RSAE_SHA512)
    exts.push_u16_be(SIG_ED25519)
    exts.push_u16_be(SIG_RSA_PKCS1_SHA256)
    exts.push_u16_be(SIG_RSA_PKCS1_SHA384)
    exts.push_u16_be(SIG_RSA_PKCS1_SHA512)

    // 5. key_share
    exts.push_u16_be(EXT_KEY_SHARE)
    exts.push_u16_be(ks_pub.len() + 6)
    exts.push_u16_be(ks_pub.len() + 4)
    exts.push_u16_be(ks_group)
    exts.push_u16_be(ks_pub.len())
    exts.push_bytes(ks_pub)

    // 6. psk_key_exchange_modes (psk_dhe_ke = 1)
    exts.push_u16_be(EXT_PSK_KEY_EXCHANGE_MODES)
    exts.push_u16_be(2)
    exts.push(1)
    exts.push(1)

    // 7. ALPN (if requested)
    if str.len(alpn_csv) > 0 {
        let protos = str.split(alpn_csv, ",")
        var alpn_body = Bytes.with_capacity(32)
        var pi: i64 = 0
        while pi < protos.len() {
            let pr = str.trim(protos.get(pi))
            if str.len(pr) > 0 {
                alpn_body.push(str.len(pr))
                alpn_body.push_str(pr)
            }
            pi += 1
        }
        if alpn_body.len() > 0 {
            exts.push_u16_be(EXT_ALPN)
            exts.push_u16_be(alpn_body.len() + 2)
            exts.push_u16_be(alpn_body.len())
            exts.push_bytes(alpn_body)
        }
    }

    // 8. Optional cookie (from HelloRetryRequest)
    if cookie.len() > 0 {
        exts.push_u16_be(EXT_COOKIE)
        exts.push_u16_be(cookie.len() + 2)
        exts.push_u16_be(cookie.len())
        exts.push_bytes(cookie)
    }

    var body = Bytes.with_capacity(128 + exts.len())
    body.push_u16_be(0x0303) // legacy_version TLS 1.2
    body.push_bytes(random32)
    body.push(session_id.len())
    body.push_bytes(session_id)
    // Cipher suites (all 3 standard TLS 1.3 suites)
    body.push_u16_be(6)
    body.push_u16_be(CIPHER_AES_128_GCM_SHA256)
    body.push_u16_be(CIPHER_AES_256_GCM_SHA384)
    body.push_u16_be(CIPHER_CHACHA20_POLY1305_SHA256)
    // Legacy compression methods (null)
    body.push(1)
    body.push(0)
    // Extensions
    body.push_u16_be(exts.len())
    body.push_bytes(exts)

    var msg = Bytes.with_capacity(4 + body.len())
    msg.push(HS_CLIENT_HELLO)
    msg.push_u24_be(body.len())
    msg.push_bytes(body)
    msg
}

fn is_hrr_random(msg: Bytes, rand_off: i64) -> bool {
    let hrr = enc.hex_decode("cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")
    msg.slice_eq(rand_off, 32, hrr, 0)
}

fn tls_client_handshake(mut st: TlsStream, host: str, cfg: TlsConfig) -> bool {
    let client_rand = crypto.random_bytes(32)
    let session_id = crypto.random_bytes(32)

    // Generate ephemeral X25519 keypair (1-RTT fast path!)
    var x25519_priv = crypto.random_bytes(32)
    let x25519_pub = crypto.x25519_public_key(x25519_priv)
    var p256_priv = Bytes.new()
    var cur_group = GROUP_X25519

    var ch = build_client_hello(host, client_rand, session_id, cfg.alpn_csv, GROUP_X25519, x25519_pub, Bytes.new())
    if !tls_write_record(mut st, CT_HANDSHAKE, ch, 0, ch.len()) {
        st.err = "tls_send_client_hello_failed"
        return false
    }

    var transcript = Bytes.with_capacity(8192)
    transcript.push_bytes(ch)

    // Read ServerHello (or HelloRetryRequest)
    var sh = Bytes.new()
    var hrr_done = false
    var cipher: i64 = 0
    var srv_group: i64 = 0
    var srv_ks = Bytes.new()

    while true {
        let htype = tls_read_hs_msg(mut st, mut sh)
        if htype != HS_SERVER_HELLO {
            if str.len(st.err) == 0 { st.err = "tls_expected_server_hello" }
            return false
        }
        if sh.len() < 42 { st.err = "tls_short_server_hello"; return false }
        let sid_len = sh[38]
        let c_off = 39 + sid_len
        if c_off + 5 > sh.len() { st.err = "tls_malformed_server_hello"; return false }
        cipher = sh.read_u16_be(c_off)
        if cipher != CIPHER_AES_128_GCM_SHA256 && cipher != CIPHER_AES_256_GCM_SHA384 && cipher != CIPHER_CHACHA20_POLY1305_SHA256 {
            st.err = "tls_unsupported_cipher"
            return false
        }
        let ext_total = sh.read_u16_be(c_off + 3)
        var ep = c_off + 5
        let eend = ep + ext_total
        if eend > sh.len() { st.err = "tls_bad_sh_exts"; return false }

        var srv_ver: i64 = 0
        var hrr_group: i64 = 0
        var hrr_cookie = Bytes.new()
        srv_group = 0
        srv_ks.clear()

        while ep + 4 <= eend {
            let et = sh.read_u16_be(ep)
            let el = sh.read_u16_be(ep + 2)
            ep += 4
            if ep + el > eend { break }
            if et == EXT_SUPPORTED_VERSIONS && el == 2 {
                srv_ver = sh.read_u16_be(ep)
            } else if et == EXT_KEY_SHARE {
                if el == 2 {
                    hrr_group = sh.read_u16_be(ep)
                } else if el >= 4 {
                    srv_group = sh.read_u16_be(ep)
                    let klen = sh.read_u16_be(ep + 2)
                    if 4 + klen <= el { srv_ks.push_bytes_slice(sh, ep + 4, klen) }
                }
            } else if et == EXT_COOKIE && el >= 2 {
                let clen = sh.read_u16_be(ep)
                if 2 + clen <= el { hrr_cookie.push_bytes_slice(sh, ep + 2, clen) }
            }
            ep += el
        }

        if srv_ver != 0x0304 {
            st.err = "tls_server_not_tls13"
            return false
        }

        if is_hrr_random(sh, 6) {
            if hrr_done { st.err = "tls_duplicate_hrr"; return false }
            hrr_done = true
            let hlen = tls_cipher_hash_len(cipher)
            let ch1_hash = tls_hash(hlen, transcript)
            transcript.clear()
            transcript.push(HS_MESSAGE_HASH)
            transcript.push_u24_be(hlen)
            transcript.push_bytes(ch1_hash)
            transcript.push_bytes(sh)

            var retry_pub = x25519_pub
            if hrr_group == GROUP_SECP256R1 {
                cur_group = GROUP_SECP256R1
                p256_priv = crypto.random_bytes(32)
                retry_pub = crypto.p256_public_key(p256_priv)
            } else if hrr_group == GROUP_X25519 || hrr_group == 0 {
                cur_group = GROUP_X25519
                retry_pub = x25519_pub
            } else {
                st.err = "tls_unsupported_hrr_group"
                return false
            }

            let ch2 = build_client_hello(host, client_rand, session_id, cfg.alpn_csv, cur_group, retry_pub, hrr_cookie)
            if !tls_write_record(mut st, CT_HANDSHAKE, ch2, 0, ch2.len()) {
                st.err = "tls_send_ch2_failed"
                return false
            }
            transcript.push_bytes(ch2)
            continue
        }

        transcript.push_bytes(sh)
        break
    }

    // Compute ECDHE shared secret
    var shared = Bytes.new()
    if srv_group == GROUP_X25519 && cur_group == GROUP_X25519 && srv_ks.len() == 32 {
        shared = crypto.x25519(x25519_priv, srv_ks)
        // RFC 7748 §6.1: reject all-zero shared secret
        var all_zero = true
        var zi: i64 = 0
        while zi < 32 { if shared[zi] != 0 { all_zero = false; break }; zi += 1 }
        if all_zero { st.err = "tls_zero_x25519_secret"; return false }
    } else if srv_group == GROUP_SECP256R1 && cur_group == GROUP_SECP256R1 && srv_ks.len() == 65 {
        shared = crypto.p256_ecdhe(p256_priv, srv_ks)
        if shared.len() != 32 { st.err = "tls_invalid_p256_share"; return false }
    } else {
        st.err = "tls_key_share_mismatch"
        return false
    }

    // Derive Handshake Secrets (RFC 8446 §7.1)
    st.cipher = cipher
    let hlen = tls_cipher_hash_len(cipher)
    let zeros = Bytes.zeroed(hlen)
    let empty = Bytes.new()
    let empty_hash = tls_hash(hlen, empty)
    let early_sec = crypto.hkdf_extract(hlen, zeros, zeros)
    let derived_early = crypto.hkdf_expand_label(hlen, early_sec, "derived", empty_hash, hlen)
    let hs_sec = crypto.hkdf_extract(hlen, derived_early, shared)
    let th_ch_sh = tls_hash(hlen, transcript)
    let c_hs_sec = crypto.hkdf_expand_label(hlen, hs_sec, "c hs traffic", th_ch_sh, hlen)
    let s_hs_sec = crypto.hkdf_expand_label(hlen, hs_sec, "s hs traffic", th_ch_sh, hlen)

    // Switch record reader to server handshake keys (server messages are now encrypted!)
    st.r_secret = s_hs_sec
    tls_derive_traffic_keys(cipher, s_hs_sec, mut st.r_key, mut st.r_iv)
    st.r_seq = 0
    st.encrypted_r = true

    // Read EncryptedExtensions
    var hs = Bytes.new()
    if tls_read_hs_msg(mut st, mut hs) != HS_ENCRYPTED_EXTENSIONS {
        if str.len(st.err) == 0 { st.err = "tls_expected_encrypted_extensions" }
        return false
    }
    if hs.len() >= 6 {
        let ee_len = hs.read_u16_be(4)
        var ep: i64 = 6
        let eend = ep + ee_len
        while ep + 4 <= eend && ep + 4 <= hs.len() {
            let et = hs.read_u16_be(ep)
            let el = hs.read_u16_be(ep + 2)
            ep += 4
            if et == EXT_ALPN && el >= 4 && ep + el <= hs.len() {
                let plen = hs[ep + 2]
                if 3 + plen <= el {
                    st.alpn_proto = hs.slice_str(ep + 3, plen)
                }
            }
            ep += el
        }
    }
    transcript.push_bytes(hs)

    // Read Certificate (skipping optional CertificateRequest if server sends one)
    var next_t = tls_read_hs_msg(mut st, mut hs)
    var saw_cert_req = false
    if next_t == 13 { // CertificateRequest
        saw_cert_req = true
        transcript.push_bytes(hs)
        next_t = tls_read_hs_msg(mut st, mut hs)
    }
    if next_t != HS_CERTIFICATE {
        if str.len(st.err) == 0 { st.err = "tls_expected_certificate" }
        return false
    }
    transcript.push_bytes(hs)

    // Parse Certificate list
    var chain_der = Bytes.with_capacity(4096)
    var chain_offs = Vec.with_capacity(8)
    var chain_lens = Vec.with_capacity(8)
    if hs.len() < 8 { st.err = "tls_malformed_cert_msg"; return false }
    let ctx_len = hs[4]
    let list_off = 5 + ctx_len
    if list_off + 3 > hs.len() { st.err = "tls_malformed_cert_list"; return false }
    let list_len = (hs[list_off] << 16) | (hs[list_off + 1] << 8) | hs[list_off + 2]
    var cp = list_off + 3
    let cend = cp + list_len
    while cp + 3 <= cend && cp + 3 <= hs.len() {
        let clen = (hs[cp] << 16) | (hs[cp + 1] << 8) | hs[cp + 2]
        cp += 3
        if cp + clen + 2 > cend || cp + clen + 2 > hs.len() { break }
        chain_offs.push(chain_der.len())
        chain_lens.push(clen)
        chain_der.push_bytes_slice(hs, cp, clen)
        cp += clen
        let cext_len = hs.read_u16_be(cp)
        cp += 2 + cext_len
    }
    if chain_offs.len() == 0 { st.err = "tls_empty_cert_chain"; return false }

    let leaf = parse_x509(chain_der.slice_copy(chain_offs[0], chain_lens[0]))
    if !leaf.valid { st.err = "tls_invalid_leaf_x509"; return false }
    st.peer_cn = leaf.common_name

    if cfg.verify_peer {
        if !verify_cert_against_pool(chain_der, chain_offs, chain_lens, host, cfg.ca_pem) {
            st.err = "tls_certificate_verify_failed"
            return false
        }
    }

    // Read & verify CertificateVerify
    let th_before_cv = tls_hash(hlen, transcript)
    if tls_read_hs_msg(mut st, mut hs) != HS_CERTIFICATE_VERIFY {
        if str.len(st.err) == 0 { st.err = "tls_expected_cert_verify" }
        return false
    }
    if hs.len() < 8 { st.err = "tls_short_cert_verify"; return false }
    let cv_scheme = hs.read_u16_be(4)
    let cv_slen = hs.read_u16_be(6)
    if 8 + cv_slen > hs.len() { st.err = "tls_bad_cert_verify_len"; return false }
    let cv_sig = hs.slice_copy(8, cv_slen)
    if !tls_verify_cert_verify(leaf, cv_scheme, cv_sig, th_before_cv) {
        st.err = "tls_bad_certificate_verify_signature"
        return false
    }
    transcript.push_bytes(hs)

    // Read & verify Server Finished
    let th_before_sf = tls_hash(hlen, transcript)
    if tls_read_hs_msg(mut st, mut hs) != HS_FINISHED {
        if str.len(st.err) == 0 { st.err = "tls_expected_server_finished" }
        return false
    }
    if hs.len() != 4 + hlen { st.err = "tls_bad_server_finished_len"; return false }
    let srv_vdata = hs.slice_copy(4, hlen)
    let exp_srv_vdata = tls_finished_verify_data(hlen, s_hs_sec, th_before_sf)
    if !crypto.ct_eq_bytes(srv_vdata, exp_srv_vdata) {
        st.err = "tls_server_finished_mismatch"
        return false
    }
    transcript.push_bytes(hs)

    // Derive Master & Application Traffic Secrets (RFC 8446 §7.1)
    let th_ch_sf = tls_hash(hlen, transcript)
    let derived_hs = crypto.hkdf_expand_label(hlen, hs_sec, "derived", empty_hash, hlen)
    let master_sec = crypto.hkdf_extract(hlen, derived_hs, zeros)
    let c_app_sec = crypto.hkdf_expand_label(hlen, master_sec, "c ap traffic", th_ch_sf, hlen)
    let s_app_sec = crypto.hkdf_expand_label(hlen, master_sec, "s ap traffic", th_ch_sf, hlen)

    // Send middlebox ChangeCipherSpec + encrypted client Finished
    var ccs = Bytes.with_capacity(1); ccs.push(1)
    let _ = tls_write_record(mut st, CT_CHANGE_CIPHER_SPEC, ccs, 0, 1)

    st.w_secret = c_hs_sec
    tls_derive_traffic_keys(cipher, c_hs_sec, mut st.w_key, mut st.w_iv)
    st.w_seq = 0
    st.encrypted_w = true

    // If server requested a client cert, send empty Certificate message per RFC 8446 §4.4.2
    if saw_cert_req {
        var empty_cert = Bytes.with_capacity(8)
        empty_cert.push(HS_CERTIFICATE)
        empty_cert.push_u24_be(4)
        empty_cert.push(0)
        empty_cert.push_u24_be(0)
        if !tls_write_record(mut st, CT_HANDSHAKE, empty_cert, 0, empty_cert.len()) { return false }
        transcript.push_bytes(empty_cert)
    }

    let th_before_cf = tls_hash(hlen, transcript)
    let cli_vdata = tls_finished_verify_data(hlen, c_hs_sec, th_before_cf)
    var cf = Bytes.with_capacity(4 + hlen)
    cf.push(HS_FINISHED)
    cf.push_u24_be(hlen)
    cf.push_bytes(cli_vdata)
    if !tls_write_record(mut st, CT_HANDSHAKE, cf, 0, cf.len()) {
        st.err = "tls_send_client_finished_failed"
        return false
    }

    // Switch both directions to Application Traffic Keys!
    st.r_secret = s_app_sec
    tls_derive_traffic_keys(cipher, s_app_sec, mut st.r_key, mut st.r_iv)
    st.r_seq = 0
    st.w_secret = c_app_sec
    tls_derive_traffic_keys(cipher, c_app_sec, mut st.w_key, mut st.w_iv)
    st.w_seq = 0
    st.ok = true
    true
}

// --- Server Handshake Helpers ---

// Zero-alloc ALPN wire matcher against pre-parsed `cfg.alpn_protos` (returns static literal for h2/http/1.1!)
fn tls_match_alpn_wire(ch: Bytes, alpn_off: i64, alpn_len: i64, srv_protos: StrVec, has_h1: bool) -> str {
    if alpn_len <= 0 || srv_protos.len() == 0 { return "" }
    let aend = alpn_off + alpn_len
    // Ultra-fast zero-alloc path for standard single-protocol client "http/1.1" (8 bytes)
    if has_h1 && alpn_len == 9 && ch[alpn_off] == 8 && ch[alpn_off + 1] == 104 && ch[alpn_off + 2] == 116 &&
       ch[alpn_off + 3] == 116 && ch[alpn_off + 4] == 112 && ch[alpn_off + 5] == 47 &&
       ch[alpn_off + 6] == 49 && ch[alpn_off + 7] == 46 && ch[alpn_off + 8] == 49 {
        return "http/1.1"
    }
    var si: i64 = 0
    while si < srv_protos.len() {
        let sp = srv_protos.get(si)
        let slen = str.len(sp)
        var ap = alpn_off
        while ap < aend {
            let pl = ch[ap]; ap += 1
            if ap + pl > aend { break }
            if pl == slen {
                var eq = true
                var k: i64 = 0
                while k < slen {
                    if ch[ap + k] != str.byte_at(sp, k) { eq = false; break }
                    k += 1
                }
                if eq {
                    if str.eq(sp, "h2") { return "h2" }
                    if str.eq(sp, "http/1.1") { return "http/1.1" }
                    return srv_protos.get(si)
                }
            }
            ap += pl
        }
        si += 1
    }
    ""
}

fn tls_server_handshake(mut st: TlsStream, cfg: TlsServerConfig) -> bool {
    if !cfg.valid { st.err = "tls_invalid_server_config"; return false }

    // 1. Read ClientHello
    var ch = Bytes.new()
    if tls_read_hs_msg(mut st, mut ch) != HS_CLIENT_HELLO {
        if str.len(st.err) == 0 { st.err = "tls_expected_client_hello" }
        return false
    }
    if ch.len() < 44 { st.err = "tls_short_client_hello"; return false }

    let sid_len = ch[38]
    let cs_off = 39 + sid_len
    if cs_off + 2 > ch.len() { st.err = "tls_malformed_ch_cs"; return false }
    let cs_len = ch.read_u16_be(cs_off)
    if cs_off + 2 + cs_len + 1 > ch.len() { st.err = "tls_malformed_ch_cs2"; return false }

    // Select preferred cipher suite supported by client
    var has_aes128 = false
    var has_aes256 = false
    var has_chacha = false
    var ci: i64 = 0
    while ci + 2 <= cs_len {
        let c = ch.read_u16_be(cs_off + 2 + ci)
        if c == CIPHER_AES_128_GCM_SHA256 { has_aes128 = true }
        else if c == CIPHER_AES_256_GCM_SHA384 { has_aes256 = true }
        else if c == CIPHER_CHACHA20_POLY1305_SHA256 { has_chacha = true }
        ci += 2
    }
    var cipher: i64 = 0
    if has_aes128 { cipher = CIPHER_AES_128_GCM_SHA256 }
    else if has_chacha { cipher = CIPHER_CHACHA20_POLY1305_SHA256 }
    else if has_aes256 { cipher = CIPHER_AES_256_GCM_SHA384 }
    else { st.err = "tls_no_common_cipher"; return false }

    let comp_off = cs_off + 2 + cs_len
    let comp_len = ch[comp_off]
    let ext_off = comp_off + 1 + comp_len
    if ext_off + 2 > ch.len() { st.err = "tls_missing_ch_exts"; return false }
    let ext_len = ch.read_u16_be(ext_off)
    var ep = ext_off + 2
    let eend = ep + ext_len
    if eend > ch.len() { st.err = "tls_bad_ch_ext_len"; return false }

    var cli_tls13 = false
    var cli_x25519 = Bytes.new()
    var cli_p256 = Bytes.new()
    var alpn_wire_off: i64 = 0
    var alpn_wire_len: i64 = 0

    while ep + 4 <= eend {
        let et = ch.read_u16_be(ep)
        let el = ch.read_u16_be(ep + 2)
        ep += 4
        if ep + el > eend { break }
        if et == EXT_SUPPORTED_VERSIONS && el >= 3 {
            let vlen = ch[ep]
            var vi: i64 = 1
            while vi + 2 <= 1 + vlen && vi + 2 <= el {
                if ch.read_u16_be(ep + vi) == 0x0304 { cli_tls13 = true }
                vi += 2
            }
        } else if et == EXT_KEY_SHARE && el >= 2 {
            let kslen = ch.read_u16_be(ep)
            var kp = ep + 2
            let kend = kp + kslen
            while kp + 4 <= kend && kp + 4 <= ep + el {
                let grp = ch.read_u16_be(kp)
                let kl = ch.read_u16_be(kp + 2)
                kp += 4
                if kp + kl > kend { break }
                if grp == GROUP_X25519 && kl == 32 {
                    cli_x25519.clear(); cli_x25519.push_bytes_slice(ch, kp, 32)
                } else if grp == GROUP_SECP256R1 && kl == 65 {
                    cli_p256.clear(); cli_p256.push_bytes_slice(ch, kp, 65)
                }
                kp += kl
            }
        } else if et == EXT_ALPN && el >= 3 {
            let alen = ch.read_u16_be(ep)
            if 2 + alen <= el {
                alpn_wire_off = ep + 2
                alpn_wire_len = alen
            }
        } else if et == EXT_SERVER_NAME && el >= 5 {
            let snl = ch.read_u16_be(ep + 3)
            if 5 + snl <= el { st.peer_cn = ch.slice_str(ep + 5, snl) }
        }
        ep += el
    }

    if !cli_tls13 { st.err = "tls_client_not_tls13"; return false }

    // Single OS CSPRNG call for both ephemeral private key (32B) and ServerHello random (32B)
    let rnd64 = crypto.random_bytes(64)
    let sk = rnd64.slice_copy(0, 32)
    let srv_rand = rnd64.slice_copy(32, 32)

    // Key exchange (prefer X25519, fallback P-256)
    var sel_group: i64 = 0
    var srv_pub = Bytes.with_capacity(65)
    var shared = Bytes.with_capacity(32)
    if cli_x25519.len() == 32 {
        sel_group = GROUP_X25519
        let pub_b = crypto.x25519_public_key(sk)
        let sh_b = crypto.x25519(sk, cli_x25519)
        srv_pub.push_bytes(pub_b)
        shared.push_bytes(sh_b)
    } else if cli_p256.len() == 65 {
        sel_group = GROUP_SECP256R1
        let pub_b = crypto.p256_public_key(sk)
        let sh_b = crypto.p256_ecdhe(sk, cli_p256)
        srv_pub.push_bytes(pub_b)
        shared.push_bytes(sh_b)
    } else {
        st.err = "tls_no_compatible_key_share"
        return false
    }
    if shared.len() != 32 { st.err = "tls_key_exchange_failed"; return false }

    // 2. Build ServerHello (coalesced with CCS + encrypted flight into ONE TCP write!)
    var sh_exts = Bytes.with_capacity(64 + srv_pub.len())
    sh_exts.push_u16_be(EXT_SUPPORTED_VERSIONS)
    sh_exts.push_u16_be(2)
    sh_exts.push_u16_be(0x0304)
    sh_exts.push_u16_be(EXT_KEY_SHARE)
    sh_exts.push_u16_be(srv_pub.len() + 4)
    sh_exts.push_u16_be(sel_group)
    sh_exts.push_u16_be(srv_pub.len())
    sh_exts.push_bytes(srv_pub)

    var sh_body = Bytes.with_capacity(64 + sid_len + sh_exts.len())
    sh_body.push_u16_be(0x0303)
    sh_body.push_bytes(srv_rand)
    sh_body.push(sid_len)
    if sid_len > 0 { sh_body.push_bytes_slice(ch, 39, sid_len) }
    sh_body.push_u16_be(cipher)
    sh_body.push(0) // compression method null
    sh_body.push_u16_be(sh_exts.len())
    sh_body.push_bytes(sh_exts)

    var sh = Bytes.with_capacity(4 + sh_body.len())
    sh.push(HS_SERVER_HELLO)
    sh.push_u24_be(sh_body.len())
    sh.push_bytes(sh_body)

    // Stage plaintext ServerHello + middlebox ChangeCipherSpec in `st.tx_wire`
    st.tx_wire.clear()
    tls_append_wire_record(mut st, CT_HANDSHAKE, sh, 0, sh.len())
    st.tx_wire.push(CT_CHANGE_CIPHER_SPEC)
    st.tx_wire.push(0x03)
    st.tx_wire.push(0x03)
    st.tx_wire.push(0x00)
    st.tx_wire.push(0x01)
    st.tx_wire.push(0x01)

    var transcript = Bytes.with_capacity(ch.len() + sh.len() + cfg.cert_hs_msg.len() + 256)
    transcript.push_bytes(ch)
    transcript.push_bytes(sh)

    // Derive Handshake Secrets using pre-computed early-secret inputs from `cfg`
    st.cipher = cipher
    let hlen = tls_cipher_hash_len(cipher)
    let empty_hash = if hlen == 48 { cfg.empty_hash_384 } else { cfg.empty_hash_256 }
    let derived_early = if hlen == 48 { cfg.derived_early_384 } else { cfg.derived_early_256 }
    let hs_sec = crypto.hkdf_extract(hlen, derived_early, shared)
    let th_ch_sh = tls_hash(hlen, transcript)
    let c_hs_sec = crypto.hkdf_expand_label(hlen, hs_sec, "c hs traffic", th_ch_sh, hlen)
    let s_hs_sec = crypto.hkdf_expand_label(hlen, hs_sec, "s hs traffic", th_ch_sh, hlen)

    // Enable handshake encryption for server writes & client reads (copy into recycled buffers!)
    st.w_secret.clear(); st.w_secret.push_bytes(s_hs_sec)
    tls_derive_traffic_keys(cipher, s_hs_sec, mut st.w_key, mut st.w_iv)
    st.w_seq = 0
    st.encrypted_w = true

    st.r_secret.clear(); st.r_secret.push_bytes(c_hs_sec)
    tls_derive_traffic_keys(cipher, c_hs_sec, mut st.r_key, mut st.r_iv)
    st.r_seq = 0
    st.encrypted_r = true

    // 3. Build EncryptedExtensions + pre-built Certificate + CertificateVerify + Finished
    var flight = Bytes.with_capacity(cfg.cert_hs_msg.len() + 256)

    // 3a. EncryptedExtensions (with optional negotiated ALPN)
    let alpn_sel = tls_match_alpn_wire(ch, alpn_wire_off, alpn_wire_len, cfg.alpn_protos, cfg.alpn_has_h1)
    st.alpn_proto = alpn_sel
    var ee_exts = Bytes.with_capacity(24)
    if str.len(alpn_sel) > 0 {
        let aplen = str.len(alpn_sel)
        ee_exts.push_u16_be(EXT_ALPN)
        ee_exts.push_u16_be(aplen + 3)
        ee_exts.push_u16_be(aplen + 1)
        ee_exts.push(aplen)
        ee_exts.push_str(alpn_sel)
    }
    var ee = Bytes.with_capacity(6 + ee_exts.len())
    ee.push(HS_ENCRYPTED_EXTENSIONS)
    ee.push_u24_be(2 + ee_exts.len())
    ee.push_u16_be(ee_exts.len())
    if ee_exts.len() > 0 { ee.push_bytes(ee_exts) }
    transcript.push_bytes(ee)
    flight.push_bytes(ee)

    // 3b. Pre-built Certificate message (zero per-handshake serialization!)
    transcript.push_bytes(cfg.cert_hs_msg)
    flight.push_bytes(cfg.cert_hs_msg)

    // 3c. CertificateVerify (signed with Ed25519 or ECDSA P-256)
    let th_before_cv = tls_hash(hlen, transcript)
    let cv_content = tls_cert_verify_content(true, th_before_cv)
    var cv_scheme: i64 = SIG_ED25519
    var cv_sig = Bytes.with_capacity(72)
    if cfg.key_kind == PUBKEY_ED25519 {
        cv_scheme = SIG_ED25519
        let sig_b = crypto.ed25519_sign(cfg.priv_key, cv_content)
        cv_sig.push_bytes(sig_b)
    } else if cfg.key_kind == PUBKEY_P256 {
        cv_scheme = SIG_ECDSA_SECP256R1_SHA256
        let cv_hash = crypto.sha256_raw(cv_content)
        let sig_b = crypto.p256_ecdsa_sign_der(cfg.priv_key, cv_hash)
        cv_sig.push_bytes(sig_b)
    } else {
        st.err = "tls_unsupported_server_key"
        return false
    }
    var cv_msg = Bytes.with_capacity(8 + cv_sig.len())
    cv_msg.push(HS_CERTIFICATE_VERIFY)
    cv_msg.push_u24_be(4 + cv_sig.len())
    cv_msg.push_u16_be(cv_scheme)
    cv_msg.push_u16_be(cv_sig.len())
    cv_msg.push_bytes(cv_sig)
    transcript.push_bytes(cv_msg)
    flight.push_bytes(cv_msg)

    // 3d. Server Finished
    let th_before_sf = tls_hash(hlen, transcript)
    let sf_vdata = tls_finished_verify_data(hlen, s_hs_sec, th_before_sf)
    var sf_msg = Bytes.with_capacity(4 + hlen)
    sf_msg.push(HS_FINISHED)
    sf_msg.push_u24_be(hlen)
    sf_msg.push_bytes(sf_vdata)
    transcript.push_bytes(sf_msg)
    flight.push_bytes(sf_msg)

    // Append encrypted flight to `st.tx_wire` and send SH + CCS + Flight in ONE syscall!
    tls_append_wire_record(mut st, CT_HANDSHAKE, flight, 0, flight.len())
    if !st.sock.write_all(st.tx_wire) {
        st.err = "tls_send_server_flight_failed"
        return false
    }

    // Derive Application Traffic Secrets
    let zeros = Bytes.zeroed(hlen)
    let th_ch_sf = tls_hash(hlen, transcript)
    let derived_hs = crypto.hkdf_expand_label(hlen, hs_sec, "derived", empty_hash, hlen)
    let master_sec = crypto.hkdf_extract(hlen, derived_hs, zeros)
    let c_app_sec = crypto.hkdf_expand_label(hlen, master_sec, "c ap traffic", th_ch_sf, hlen)
    let s_app_sec = crypto.hkdf_expand_label(hlen, master_sec, "s ap traffic", th_ch_sf, hlen)

    // Switch server write keys to Application Traffic Keys immediately
    st.w_secret.clear(); st.w_secret.push_bytes(s_app_sec)
    tls_derive_traffic_keys(cipher, s_app_sec, mut st.w_key, mut st.w_iv)
    st.w_seq = 0

    // 4. Read & verify Client Finished
    var cf = Bytes.new()
    if tls_read_hs_msg(mut st, mut cf) != HS_FINISHED {
        if str.len(st.err) == 0 { st.err = "tls_expected_client_finished" }
        return false
    }
    if cf.len() != 4 + hlen { st.err = "tls_bad_client_finished_len"; return false }
    let exp_cf = tls_finished_verify_data(hlen, c_hs_sec, th_ch_sf)
    let cf_vdata = cf.slice_copy(4, hlen)
    if !crypto.ct_eq_bytes(cf_vdata, exp_cf) {
        st.err = "tls_client_finished_mismatch"
        return false
    }

    // Switch server read keys to Application Traffic Keys!
    st.r_secret.clear(); st.r_secret.push_bytes(c_app_sec)
    tls_derive_traffic_keys(cipher, c_app_sec, mut st.r_key, mut st.r_iv)
    st.r_seq = 0
    st.ok = true
    true
}

fn tls_stream_acquire_fd(fd: i64) -> TlsStream {
    if __rt.tls_cache_has() != 0 {
        var st: TlsStream = __rt.tls_cache_take()
        st.sock.fd = fd
        st.ok = false
        st.err = ""
        st.cipher = 0
        st.alpn_proto = ""
        st.peer_cn = ""
        st.eof = false
        st.r_seq = 0
        st.w_seq = 0
        st.encrypted_r = false
        st.encrypted_w = false
        st.r_secret.clear()
        st.r_key.clear()
        st.r_iv.clear()
        st.w_secret.clear()
        st.w_key.clear()
        st.w_iv.clear()
        st.rx_wire.clear()
        st.rx_app.clear()
        st.hs_buf.clear()
        st.tx_wire.clear()
        return st
    }
    tls_stream_empty(TcpStream.from_fd(fd), "")
}

impl TlsStream {
    /// Connects to `host:port` using TLS 1.3 with default OS Root CA verification.
    pub fn connect(host: str, port: i64) -> TlsStream {
        TlsStream.connect_config(host, port, TlsConfig.default())
    }

    /// Connects to `host:port` using TLS 1.3 with custom `TlsConfig` (ALPN, custom CA, timeout).
    pub fn connect_config(host: str, port: i64, cfg: TlsConfig) -> TlsStream {
        let sock = TcpStream.connect_timeout(host, port, cfg.timeout_ms)
        if !sock.is_valid() {
            return tls_stream_empty(sock, "tcp_connect_failed")
        }
        TlsStream.wrap_client(sock, host, cfg)
    }

    /// Performs a TLS 1.3 client handshake over an already-connected `TcpStream`.
    pub fn wrap_client(sock: TcpStream, host: str, cfg: TlsConfig) -> TlsStream {
        var st = tls_stream_empty(sock, "")
        if !tls_client_handshake(mut st, host, cfg) {
            st.sock.close()
        }
        st
    }

    /// Performs a TLS 1.3 server handshake over an accepted `TcpStream`.
    pub fn accept(sock: TcpStream, cfg: TlsServerConfig) -> TlsStream {
        var st = tls_stream_empty(sock, "")
        if !tls_server_handshake(mut st, cfg) {
            st.sock.close()
        }
        st
    }

    /// High-speed server accept over raw socket `fd`, reusing thread-local recycled `TlsStream` buffers.
    pub fn accept_fd(fd: i64, cfg: TlsServerConfig) -> TlsStream {
        var st = tls_stream_acquire_fd(fd)
        if !tls_server_handshake(mut st, cfg) {
            st.sock.close()
        }
        st
    }

    pub fn is_valid(self) -> bool { self.ok && self.sock.is_valid() }
    pub fn fd(self) -> i64 { self.sock.fd }
    pub fn has_buffered(self) -> bool { self.rx_app.len() > 0 || self.rx_wire.len() > 0 }
    pub fn last_error(self) -> str { self.err }
    pub fn alpn(self) -> str { self.alpn_proto }
    pub fn cipher_name(self) -> str { cipher_suite_name(self.cipher) }
    pub fn peer_cn(self) -> str { self.peer_cn }

    /// Reads decrypted application bytes onto the end of `buf` (up to `max_bytes`).
    /// Transparently handles post-handshake `NewSessionTicket` and `KeyUpdate` messages.
    /// Returns bytes appended (> 0), `0` on clean EOF / `close_notify`, or `-1` on error.
    pub fn read_into(mut self, mut buf: Bytes, max_bytes: i64) -> i64 {
        if !self.ok || max_bytes <= 0 { return -1 }
        if self.rx_app.len() == 0 {
            if self.eof { return 0 }
            let direct_ok = buf.len() == 0
            while self.rx_app.len() == 0 {
                if direct_ok {
                    let rt = tls_read_record(mut self, mut buf)
                    if rt == 0 { return 0 }
                    if rt < 0 { return -1 }
                    if rt == CT_APPLICATION_DATA {
                        let got = buf.len()
                        if got == 0 { continue }
                        if got <= max_bytes { return got }
                        // Spill excess bytes past max_bytes into self.rx_app
                        self.rx_app.push_bytes_slice(buf, max_bytes, got - max_bytes)
                        var tmp_head = Bytes.with_capacity(max_bytes)
                        tmp_head.push_bytes_slice(buf, 0, max_bytes)
                        buf.clear()
                        buf.push_bytes(tmp_head)
                        return max_bytes
                    }
                    if rt == CT_HANDSHAKE {
                        self.hs_buf.push_bytes(buf)
                        buf.clear()
                    }
                } else {
                    let rt = tls_read_record_to_app(mut self)
                    if rt == 0 { return 0 }
                    if rt < 0 { return -1 }
                    if rt == CT_APPLICATION_DATA {
                        if self.rx_app.len() > 0 { break }
                        continue
                    }
                }
                // Handle post-handshake NewSessionTicket (4) & KeyUpdate (24)
                while self.hs_buf.len() >= 4 {
                    let ht = self.hs_buf[0]
                    let hl = (self.hs_buf[1] << 16) | (self.hs_buf[2] << 8) | self.hs_buf[3]
                    if self.hs_buf.len() < 4 + hl { break }
                    if ht == HS_KEY_UPDATE && hl >= 1 {
                        let req_upd = self.hs_buf[4]
                        let hlen = tls_cipher_hash_len(self.cipher)
                        self.r_secret = crypto.hkdf_expand_label(hlen, self.r_secret, "traffic upd", Bytes.new(), hlen)
                        tls_derive_traffic_keys(self.cipher, self.r_secret, mut self.r_key, mut self.r_iv)
                        self.r_seq = 0
                        if req_upd == 1 {
                            var ku = Bytes.with_capacity(5)
                            ku.push(HS_KEY_UPDATE); ku.push_u24_be(1); ku.push(0)
                            let _ = tls_write_record(mut self, CT_HANDSHAKE, ku, 0, 5)
                            self.w_secret = crypto.hkdf_expand_label(hlen, self.w_secret, "traffic upd", Bytes.new(), hlen)
                            tls_derive_traffic_keys(self.cipher, self.w_secret, mut self.w_key, mut self.w_iv)
                            self.w_seq = 0
                        }
                    }
                    self.hs_buf.shift_front(4 + hl)
                }
            }
        }
        var take_n = self.rx_app.len()
        if take_n > max_bytes { take_n = max_bytes }
        buf.push_bytes_slice(self.rx_app, 0, take_n)
        self.rx_app.shift_front(take_n)
        take_n
    }

    /// Encrypts and writes all bytes of `buf` over the TLS 1.3 connection.
    pub fn write_all(mut self, buf: Bytes) -> bool {
        if !self.ok { return false }
        if buf.len() == 0 { return true }
        tls_write_record(mut self, CT_APPLICATION_DATA, buf, 0, buf.len())
    }

    /// Encrypts and writes `buf[off..off+len]` over the TLS 1.3 connection.
    pub fn write_all_slice(mut self, buf: Bytes, off: i64, len: i64) -> bool {
        if !self.ok { return false }
        if len <= 0 { return true }
        tls_write_record(mut self, CT_APPLICATION_DATA, buf, off, len)
    }

    /// Encrypts and writes string `s` over the TLS 1.3 connection.
    pub fn write_str(mut self, s: str) -> bool {
        self.write_all(Bytes.from_str(s))
    }

    /// Sends a TLS 1.3 `close_notify` alert (when peer hasn't closed), closes TCP, and releases record buffers.
    pub fn close(mut self) {
        if self.ok && !self.eof && self.sock.is_valid() {
            var alert = Bytes.with_capacity(2)
            alert.push(1) // warning
            alert.push(0) // close_notify
            let _ = tls_write_record(mut self, CT_ALERT, alert, 0, 2)
        }
        self.ok = false
        self.eof = true
        self.sock.close()
        __rt.bytes_drop_buf(self.r_secret)
        __rt.bytes_drop_buf(self.r_key)
        __rt.bytes_drop_buf(self.r_iv)
        __rt.bytes_drop_buf(self.w_secret)
        __rt.bytes_drop_buf(self.w_key)
        __rt.bytes_drop_buf(self.w_iv)
        __rt.bytes_drop_buf(self.rx_wire)
        __rt.bytes_drop_buf(self.rx_app)
        __rt.bytes_drop_buf(self.hs_buf)
        __rt.bytes_drop_buf(self.tx_inner)
        __rt.bytes_drop_buf(self.tx_hdr)
        __rt.bytes_drop_buf(self.tx_ct)
        __rt.bytes_drop_buf(self.tx_wire)
        __rt.bytes_drop_buf(self.rx_aad)
        __rt.bytes_drop_buf(self.rx_ct)
        __rt.bytes_drop_buf(self.rx_inner)
        __rt.bytes_drop_buf(self.nonce_buf)
    }

    /// Closes the TLS stream and returns it to the thread-local buffer recycler (for zero-alloc server loops).
    pub fn close_and_recycle(mut self) {
        if self.ok && !self.eof && self.sock.is_valid() {
            var alert = Bytes.with_capacity(2)
            alert.push(1)
            alert.push(0)
            let _ = tls_write_record(mut self, CT_ALERT, alert, 0, 2)
        }
        self.ok = false
        self.eof = true
        self.sock.close()
        if __rt.tls_cache_put(self) == 0 {
            __rt.bytes_drop_buf(self.r_secret)
            __rt.bytes_drop_buf(self.r_key)
            __rt.bytes_drop_buf(self.r_iv)
            __rt.bytes_drop_buf(self.w_secret)
            __rt.bytes_drop_buf(self.w_key)
            __rt.bytes_drop_buf(self.w_iv)
            __rt.bytes_drop_buf(self.rx_wire)
            __rt.bytes_drop_buf(self.rx_app)
            __rt.bytes_drop_buf(self.hs_buf)
            __rt.bytes_drop_buf(self.tx_inner)
            __rt.bytes_drop_buf(self.tx_hdr)
            __rt.bytes_drop_buf(self.tx_ct)
            __rt.bytes_drop_buf(self.tx_wire)
            __rt.bytes_drop_buf(self.rx_aad)
            __rt.bytes_drop_buf(self.rx_ct)
            __rt.bytes_drop_buf(self.rx_inner)
            __rt.bytes_drop_buf(self.nonce_buf)
        }
    }
}

/// Convenience helper: connects to `host:port` over TLS 1.3 with system CA verification.
pub fn connect(host: str, port: i64) -> TlsStream {
    TlsStream.connect(host, port)
}

/// Convenience helper: connects to `host:port` over TLS 1.3 with explicit `TlsConfig`.
pub fn connect_config(host: str, port: i64, cfg: TlsConfig) -> TlsStream {
    TlsStream.connect_config(host, port, cfg)
}
