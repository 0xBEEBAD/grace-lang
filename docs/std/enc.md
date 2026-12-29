# `enc`

```grace
use enc
```

Grace Binary & Text Encoders (`std.enc`).

Fast, allocation-minimal codecs verified against RFC 4648 test vectors:
- Hex (`hex_encode_bytes`, `hex_encode_str`, `hex_decode`)
- Base64 standard & URL-safe (`base64_encode_bytes`, `base64_encode_str`, `base64_decode`)

## Functions

### `hex_encode_bytes`

```grace
pub fn hex_encode_bytes(b: Bytes) -> str
```

Encodes `b` as lowercase hexadecimal string.

### `hex_encode_str`

```grace
pub fn hex_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` as lowercase hexadecimal string.

### `hex_decode`

```grace
pub fn hex_decode(s: str) -> Bytes
```

Decodes a hexadecimal string into owned `Bytes` (empty on invalid input).

### `base64_encode_bytes`

```grace
pub fn base64_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base64 (fast 3-to-4 block encoder).

### `base64_encode_str`

```grace
pub fn base64_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64.

### `base64_decode`

```grace
pub fn base64_decode(s: str) -> Bytes
```

Decodes RFC 4648 standard Base64 string into owned `Bytes`.

### `base64url_encode_bytes`

```grace
pub fn base64url_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 Base64URL (no padding).

