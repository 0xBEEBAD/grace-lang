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

### `hex_encode_bytes` · [L364](https://github.com/egoist/grace/blob/master/std/enc.grace#L364)

```grace
pub fn hex_encode_bytes(b: Bytes) -> str
```

Encodes raw `Bytes` as a lowercase hexadecimal string.

### `hex_encode_str` · [L371](https://github.com/egoist/grace/blob/master/std/enc.grace#L371)

```grace
pub fn hex_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` directly as a lowercase hexadecimal string.

### `hex_decode_valid` · [L379](https://github.com/egoist/grace/blob/master/std/enc.grace#L379)

```grace
pub fn hex_decode_valid(s: str) -> bool
```

Checks for an even number of hexadecimal digits, accepting either case.

### `hex_decode` · [L411](https://github.com/egoist/grace/blob/master/std/enc.grace#L411)

```grace
pub fn hex_decode(s: str) -> Bytes
```

Decodes hexadecimal digits into owned bytes.

### `base64_encode_bytes` · [L746](https://github.com/egoist/grace/blob/master/std/enc.grace#L746)

```grace
pub fn base64_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_encode_str` · [L753](https://github.com/egoist/grace/blob/master/std/enc.grace#L753)

```grace
pub fn base64_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_decode` · [L761](https://github.com/egoist/grace/blob/master/std/enc.grace#L761)

```grace
pub fn base64_decode(s: str) -> Bytes
```

Decodes padded or unpadded Base64 with the standard or URL-safe alphabet.
Returns empty `Bytes` on invalid input.

### `base64url_encode_bytes` · [L766](https://github.com/egoist/grace/blob/master/std/enc.grace#L766)

```grace
pub fn base64url_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_encode_str` · [L773](https://github.com/egoist/grace/blob/master/std/enc.grace#L773)

```grace
pub fn base64url_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_decode` · [L781](https://github.com/egoist/grace/blob/master/std/enc.grace#L781)

```grace
pub fn base64url_decode(s: str) -> Bytes
```

Decodes RFC 4648 Base64URL (`-_` alphabet, accepts both padded & unpadded).
Returns empty `Bytes` on invalid input.

### `base32_encode_bytes` · [L790](https://github.com/egoist/grace/blob/master/std/enc.grace#L790)

```grace
pub fn base32_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base32 (`A-Z`, `2-7`, `=` padded).

### `base32_encode_str` · [L870](https://github.com/egoist/grace/blob/master/std/enc.grace#L870)

```grace
pub fn base32_encode_str(s: str) -> str
```

Encodes UTF-8 bytes as padded Base32.

### `base32_decode` · [L876](https://github.com/egoist/grace/blob/master/std/enc.grace#L876)

```grace
pub fn base32_decode(s: str) -> Bytes
```

Decodes case-insensitive Base32, with or without padding.

