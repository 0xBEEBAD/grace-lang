# `std.enc`

```grace
use std.enc
```

Hexadecimal, Base64, Base64URL and Base32 codecs.

String inputs are UTF-8 bytes. Decoders return empty Bytes on invalid input.
The standard Base64 decoder accepts both alphabets. Base64URL rejects
standard-only characters. Both variants accept padded and unpadded inputs.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/enc.grace)

## Functions

### `hex_encode_bytes` · [L38](https://github.com/egoist/grace/blob/master/std/enc.grace#L38)

```grace
pub fn hex_encode_bytes(b: Bytes) -> str
```

Encodes raw `Bytes` as a lowercase hexadecimal string.

### `hex_encode_str` · [L63](https://github.com/egoist/grace/blob/master/std/enc.grace#L63)

```grace
pub fn hex_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` directly as a lowercase hexadecimal string.

### `hex_decode_valid` · [L88](https://github.com/egoist/grace/blob/master/std/enc.grace#L88)

```grace
pub fn hex_decode_valid(s: str) -> bool
```

Checks for an even number of hexadecimal digits, accepting either case.

### `hex_decode` · [L97](https://github.com/egoist/grace/blob/master/std/enc.grace#L97)

```grace
pub fn hex_decode(s: str) -> Bytes
```

Decodes hexadecimal digits into owned bytes.

### `base64_encode_bytes` · [L182](https://github.com/egoist/grace/blob/master/std/enc.grace#L182)

```grace
pub fn base64_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_encode_str` · [L187](https://github.com/egoist/grace/blob/master/std/enc.grace#L187)

```grace
pub fn base64_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_decode` · [L194](https://github.com/egoist/grace/blob/master/std/enc.grace#L194)

```grace
pub fn base64_decode(s: str) -> Bytes
```

Decodes padded or unpadded Base64 with the standard or URL-safe alphabet.
Returns empty `Bytes` on invalid input.

### `base64url_encode_bytes` · [L199](https://github.com/egoist/grace/blob/master/std/enc.grace#L199)

```grace
pub fn base64url_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_encode_str` · [L204](https://github.com/egoist/grace/blob/master/std/enc.grace#L204)

```grace
pub fn base64url_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_decode` · [L211](https://github.com/egoist/grace/blob/master/std/enc.grace#L211)

```grace
pub fn base64url_decode(s: str) -> Bytes
```

Decodes RFC 4648 Base64URL (`-_` alphabet, accepts both padded & unpadded).
Returns empty `Bytes` on invalid input.

### `base32_encode_bytes` · [L220](https://github.com/egoist/grace/blob/master/std/enc.grace#L220)

```grace
pub fn base32_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base32 (`A-Z`, `2-7`, `=` padded).

### `base32_encode_str` · [L300](https://github.com/egoist/grace/blob/master/std/enc.grace#L300)

```grace
pub fn base32_encode_str(s: str) -> str
```

Encodes UTF-8 bytes as padded Base32.

### `base32_decode` · [L306](https://github.com/egoist/grace/blob/master/std/enc.grace#L306)

```grace
pub fn base32_decode(s: str) -> Bytes
```

Decodes case-insensitive Base32, with or without padding.

