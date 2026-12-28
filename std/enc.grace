//! Grace Binary & Text Encoders (`std.enc`).
//!
//! Fast, allocation-minimal codecs verified against RFC 4648 test vectors:
//! - Hex (`hex_encode_bytes`, `hex_encode_str`, `hex_decode`)
//! - Base64 standard & URL-safe (`base64_encode_bytes`, `base64_encode_str`, `base64_decode`)
//! - Canonical unsigned LEB128 varints

/// Encodes `b` as lowercase hexadecimal string.
pub fn hex_encode_bytes(b: Bytes) -> str {
    enc.hex_encode_bytes(b)
}

/// Encodes UTF-8 bytes of `s` as lowercase hexadecimal string.
pub fn hex_encode_str(s: str) -> str {
    enc.hex_encode_str(s)
}

/// Decodes a hexadecimal string into owned `Bytes` (empty on invalid input).
pub fn hex_decode(s: str) -> Bytes {
    enc.hex_decode(s)
}

/// Encodes `b` with RFC 4648 standard Base64 (fast 3-to-4 block encoder).
pub fn base64_encode_bytes(b: Bytes) -> str {
    enc.base64_encode_bytes(b)
}

/// Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64.
pub fn base64_encode_str(s: str) -> str {
    enc.base64_encode_str(s)
}

/// Decodes RFC 4648 standard Base64 string into owned `Bytes`.
pub fn base64_decode(s: str) -> Bytes {
    enc.base64_decode(s)
}

/// Encodes `b` with RFC 4648 Base64URL (no padding).
pub fn base64url_encode_bytes(b: Bytes) -> str {
    enc.base64url_encode_bytes(b)
}
