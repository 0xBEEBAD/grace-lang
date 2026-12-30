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

### `hex_encode_bytes` · [L249](https://github.com/egoist/grace/blob/master/std/enc.grace#L249)

```grace
pub fn hex_encode_bytes(b: Bytes) -> str
```

Encodes raw `Bytes` as a lowercase hexadecimal string.

### `hex_encode_str` · [L274](https://github.com/egoist/grace/blob/master/std/enc.grace#L274)

```grace
pub fn hex_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` directly as a lowercase hexadecimal string.

### `hex_decode_valid` · [L299](https://github.com/egoist/grace/blob/master/std/enc.grace#L299)

```grace
pub fn hex_decode_valid(s: str) -> bool
```

Checks for an even number of hexadecimal digits, accepting either case.

### `hex_decode` · [L308](https://github.com/egoist/grace/blob/master/std/enc.grace#L308)

```grace
pub fn hex_decode(s: str) -> Bytes
```

Decodes hexadecimal digits into owned bytes.

### `base64_encode_bytes` · [L551](https://github.com/egoist/grace/blob/master/std/enc.grace#L551)

```grace
pub fn base64_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_encode_str` · [L558](https://github.com/egoist/grace/blob/master/std/enc.grace#L558)

```grace
pub fn base64_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 standard Base64 (`+/` alphabet, `=` padded).

### `base64_decode` · [L566](https://github.com/egoist/grace/blob/master/std/enc.grace#L566)

```grace
pub fn base64_decode(s: str) -> Bytes
```

Decodes padded or unpadded Base64 with the standard or URL-safe alphabet.
Returns empty `Bytes` on invalid input.

### `base64url_encode_bytes` · [L571](https://github.com/egoist/grace/blob/master/std/enc.grace#L571)

```grace
pub fn base64url_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_encode_str` · [L578](https://github.com/egoist/grace/blob/master/std/enc.grace#L578)

```grace
pub fn base64url_encode_str(s: str) -> str
```

Encodes UTF-8 bytes of `s` with RFC 4648 Base64URL (`-_` alphabet, unpadded).

### `base64url_decode` · [L586](https://github.com/egoist/grace/blob/master/std/enc.grace#L586)

```grace
pub fn base64url_decode(s: str) -> Bytes
```

Decodes RFC 4648 Base64URL (`-_` alphabet, accepts both padded & unpadded).
Returns empty `Bytes` on invalid input.

### `base32_encode_bytes` · [L595](https://github.com/egoist/grace/blob/master/std/enc.grace#L595)

```grace
pub fn base32_encode_bytes(b: Bytes) -> str
```

Encodes `b` with RFC 4648 standard Base32 (`A-Z`, `2-7`, `=` padded).

### `base32_encode_str` · [L675](https://github.com/egoist/grace/blob/master/std/enc.grace#L675)

```grace
pub fn base32_encode_str(s: str) -> str
```

Encodes UTF-8 bytes as padded Base32.

### `base32_decode` · [L681](https://github.com/egoist/grace/blob/master/std/enc.grace#L681)

```grace
pub fn base32_decode(s: str) -> Bytes
```

Decodes case-insensitive Base32, with or without padding.

