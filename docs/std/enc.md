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

### `hex_encode_bytes` · [L365](https://github.com/egoist/grace/blob/master/std/enc.grace#L365)

```grace
pub fn hex_encode_bytes(b: Bytes) -> str
```

Encodes raw `Bytes` as a lowercase hexadecimal string.

### `hex_encode_str` · [L372](https://github.com/egoist/grace/blob/master/std/enc.grace#L372)

```grace
pub fn hex_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` directly as a lowercase hexadecimal string.

### `hex_decode_valid` · [L380](https://github.com/egoist/grace/blob/master/std/enc.grace#L380)

```grace
pub fn hex_decode_valid(s: str) -> bool
```

Checks for an even number of hexadecimal digits, accepting either case.

### `hex_decode` · [L412](https://github.com/egoist/grace/blob/master/std/enc.grace#L412)

```grace
pub fn hex_decode(s: str) -> Bytes
```

Decodes hexadecimal digits into owned bytes.

### `base64_encode_bytes` · [L748](https://github.com/egoist/grace/blob/master/std/enc.grace#L748)

```grace
pub fn base64_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_encode_str` · [L755](https://github.com/egoist/grace/blob/master/std/enc.grace#L755)

```grace
pub fn base64_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_decode` · [L763](https://github.com/egoist/grace/blob/master/std/enc.grace#L763)

```grace
pub fn base64_decode(s: str) -> Bytes
```

Decodes padded or unpadded Base64 with the standard or URL-safe alphabet.
Returns empty `Bytes` on invalid input.

### `base64url_encode_bytes` · [L768](https://github.com/egoist/grace/blob/master/std/enc.grace#L768)

```grace
pub fn base64url_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_encode_str` · [L775](https://github.com/egoist/grace/blob/master/std/enc.grace#L775)

```grace
pub fn base64url_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_decode` · [L783](https://github.com/egoist/grace/blob/master/std/enc.grace#L783)

```grace
pub fn base64url_decode(s: str) -> Bytes
```

Decodes RFC 4648 Base64URL (`-_` alphabet, accepts both padded & unpadded).
Returns empty `Bytes` on invalid input.

### `base32_encode_bytes` · [L792](https://github.com/egoist/grace/blob/master/std/enc.grace#L792)

```grace
pub fn base32_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base32 (`A-Z`, `2-7`, `=` padded).

### `base32_encode_str` · [L872](https://github.com/egoist/grace/blob/master/std/enc.grace#L872)

```grace
pub fn base32_encode_str(s: str) -> str
```

Encodes UTF-8 bytes as padded Base32.

### `base32_decode` · [L878](https://github.com/egoist/grace/blob/master/std/enc.grace#L878)

```grace
pub fn base32_decode(s: str) -> Bytes
```

Decodes case-insensitive Base32, with or without padding.

