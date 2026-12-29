# `std.enc`

```grace
use std.enc
```

Grace Binary & Text Encoders (`std.enc`).

Fast, allocation-minimal codecs verified against RFC 4648 test vectors:
- Hex (`hex_encode_bytes`, `hex_encode_str`, `hex_decode`)
- Base64 standard & URL-safe (`base64_encode_bytes`, `base64_encode_str`, `base64_decode`)

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/enc.grace)

## Functions

### `hex_encode_bytes` · [L8](https://github.com/egoist/grace/blob/master/std/enc.grace#L8)

```grace
pub fn hex_encode_bytes(b: Bytes) -> str
```

Encodes `b` as lowercase hexadecimal string.

### `hex_encode_str` · [L13](https://github.com/egoist/grace/blob/master/std/enc.grace#L13)

```grace
pub fn hex_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` as lowercase hexadecimal string.

### `hex_decode` · [L18](https://github.com/egoist/grace/blob/master/std/enc.grace#L18)

```grace
pub fn hex_decode(s: str) -> Bytes
```

Decodes a hexadecimal string into owned `Bytes` (empty on invalid input).

### `base64_encode_bytes` · [L23](https://github.com/egoist/grace/blob/master/std/enc.grace#L23)

```grace
pub fn base64_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base64 (fast 3-to-4 block encoder).

### `base64_encode_str` · [L28](https://github.com/egoist/grace/blob/master/std/enc.grace#L28)

```grace
pub fn base64_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64.

### `base64_decode` · [L33](https://github.com/egoist/grace/blob/master/std/enc.grace#L33)

```grace
pub fn base64_decode(s: str) -> Bytes
```

Decodes RFC 4648 standard Base64 string into owned `Bytes`.

### `base64url_encode_bytes` · [L38](https://github.com/egoist/grace/blob/master/std/enc.grace#L38)

```grace
pub fn base64url_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 Base64URL (no padding).

