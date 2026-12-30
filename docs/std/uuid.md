# `std.uuid`

```grace
use std.uuid
```

Grace Pure-Grace RFC 9562 UUID (v4 & v7) and Crockford Base32 ULID (`std.uuid`).

100% pure Grace, zero external dependencies:
- `Uuid`: 128-bit RFC 9562 UUID supporting v4 (OS CSPRNG), v7 (48-bit Unix-ms
  timestamp + monotonic counter -> strictly lexicographically sortable), `nil()`,
  `max()`, raw 16-byte big-endian codecs, and flexible parsing (canonical 36-char,
  simple 32-char hex, `{braced}`, and `urn:uuid:` prefixes).
- `Ulid`: 128-bit Universally Unique Lexicographically Sortable Identifier
  (48-bit ms timestamp + 80-bit monotonic CSPRNG, 26-char Crockford Base32)
  with lossless 128-bit conversion to/from `Uuid`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/uuid.grace)

## Types & Structs

### `Uuid` · [L111](https://github.com/egoist/grace/blob/master/std/uuid.grace#L111)

```grace
pub struct Uuid {
    pub hi: i64,
    pub lo: i64,
    pub valid: bool,
}
```

128-bit RFC 9562 Universally Unique Identifier (`hi` = bytes 0..7 BE, `lo` = bytes 8..15 BE).

### `Ulid` · [L341](https://github.com/egoist/grace/blob/master/std/uuid.grace#L341)

```grace
pub struct Ulid {
    pub hi: i64,
    pub lo: i64,
    pub valid: bool,
}
```

128-bit Universally Unique Lexicographically Sortable Identifier (48-bit Unix-ms
timestamp + 80-bit monotonic CSPRNG, 26-char Crockford Base32 encoding).

## Constants

### `UUID_VARIANT_NCS` · [L18](https://github.com/egoist/grace/blob/master/std/uuid.grace#L18)

```grace
pub const UUID_VARIANT_NCS: i64       = 0
```

NCS backward-compatibility UUID variant (MSB0 = 0).

### `UUID_VARIANT_RFC` · [L20](https://github.com/egoist/grace/blob/master/std/uuid.grace#L20)

```grace
pub const UUID_VARIANT_RFC: i64       = 2
```

RFC 4122 / RFC 9562 standard UUID variant (MSB0..1 = 10).

### `UUID_VARIANT_MICROSOFT` · [L22](https://github.com/egoist/grace/blob/master/std/uuid.grace#L22)

```grace
pub const UUID_VARIANT_MICROSOFT: i64 = 6
```

Microsoft COM backward-compatibility UUID variant (MSB0..2 = 110).

### `UUID_VARIANT_FUTURE` · [L24](https://github.com/egoist/grace/blob/master/std/uuid.grace#L24)

```grace
pub const UUID_VARIANT_FUTURE: i64    = 7
```

Reserved for future definition UUID variant (MSB0..2 = 111).

## Functions

### `v4` · [L522](https://github.com/egoist/grace/blob/master/std/uuid.grace#L522)

```grace
pub fn v4() -> Uuid
```

Generates a random RFC 9562 UUIDv4.

### `v7` · [L525](https://github.com/egoist/grace/blob/master/std/uuid.grace#L525)

```grace
pub fn v7() -> Uuid
```

Generates a time-ordered monotonic RFC 9562 UUIDv7.

### `nil` · [L528](https://github.com/egoist/grace/blob/master/std/uuid.grace#L528)

```grace
pub fn nil() -> Uuid
```

Returns the Nil UUID (`00000000-0000-0000-0000-000000000000`).

### `max` · [L531](https://github.com/egoist/grace/blob/master/std/uuid.grace#L531)

```grace
pub fn max() -> Uuid
```

Returns the Max UUID (`ffffffff-ffff-ffff-ffff-ffffffffffff`).

### `parse` · [L534](https://github.com/egoist/grace/blob/master/std/uuid.grace#L534)

```grace
pub fn parse(s: str) -> Uuid
```

Parses a UUID string (canonical, simple, `{braced}`, or `urn:uuid:`).

### `ulid` · [L537](https://github.com/egoist/grace/blob/master/std/uuid.grace#L537)

```grace
pub fn ulid() -> Ulid
```

Generates a new monotonic Crockford Base32 ULID.

### `parse_ulid` · [L540](https://github.com/egoist/grace/blob/master/std/uuid.grace#L540)

```grace
pub fn parse_ulid(s: str) -> Ulid
```

Parses a 26-character Crockford Base32 ULID string.

## Methods

### `Uuid.v4` · [L119](https://github.com/egoist/grace/blob/master/std/uuid.grace#L119)

```grace
pub fn v4() -> Uuid
```

Generates a cryptographically random RFC 9562 UUIDv4 using the OS CSPRNG.

### `Uuid.v7` · [L132](https://github.com/egoist/grace/blob/master/std/uuid.grace#L132)

```grace
pub fn v7() -> Uuid
```

Generates a time-ordered, strictly monotonic RFC 9562 UUIDv7
(48-bit Unix millisecond timestamp + 12-bit monotonic sequence + 62-bit CSPRNG).

### `Uuid.v7_from_ms` · [L158](https://github.com/egoist/grace/blob/master/std/uuid.grace#L158)

```grace
pub fn v7_from_ms(ms: i64) -> Uuid
```

Generates an RFC 9562 UUIDv7 at an explicit 48-bit Unix millisecond timestamp `ms`.

### `Uuid.nil` · [L168](https://github.com/egoist/grace/blob/master/std/uuid.grace#L168)

```grace
pub fn nil() -> Uuid
```

Returns the Nil UUID (`00000000-0000-0000-0000-000000000000`).

### `Uuid.max` · [L173](https://github.com/egoist/grace/blob/master/std/uuid.grace#L173)

```grace
pub fn max() -> Uuid
```

Returns the Max UUID (`ffffffff-ffff-ffff-ffff-ffffffffffff`).

### `Uuid.from_bytes` · [L178](https://github.com/egoist/grace/blob/master/std/uuid.grace#L178)

```grace
pub fn from_bytes(b: Bytes) -> Uuid
```

Constructs a `Uuid` from exactly 16 big-endian bytes (invalid if `b.len() != 16`).

### `Uuid.parse` · [L191](https://github.com/egoist/grace/blob/master/std/uuid.grace#L191)

```grace
pub fn parse(s: str) -> Uuid
```

Parses a UUID from canonical hyphenated (`36` chars), simple hex (`32` chars),
braced (`{...}` `38` chars), or URN (`urn:uuid:...` `45` chars) form.

### `Uuid.is_valid` · [L227](https://github.com/egoist/grace/blob/master/std/uuid.grace#L227)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if this `Uuid` was constructed or parsed successfully.

### `Uuid.is_nil` · [L232](https://github.com/egoist/grace/blob/master/std/uuid.grace#L232)

```grace
pub fn is_nil(self) -> bool
```

Returns `true` if this is the Nil UUID (all 128 bits zero).

### `Uuid.is_max` · [L237](https://github.com/egoist/grace/blob/master/std/uuid.grace#L237)

```grace
pub fn is_max(self) -> bool
```

Returns `true` if this is the Max UUID (all 128 bits set).

### `Uuid.version` · [L242](https://github.com/egoist/grace/blob/master/std/uuid.grace#L242)

```grace
pub fn version(self) -> i64
```

Returns the 4-bit UUID version field (`0..15`), or `-1` if invalid.

### `Uuid.variant` · [L249](https://github.com/egoist/grace/blob/master/std/uuid.grace#L249)

```grace
pub fn variant(self) -> i64
```

Returns the UUID variant (`UUID_VARIANT_NCS=0`, `UUID_VARIANT_RFC=2`,
`UUID_VARIANT_MICROSOFT=6`, `UUID_VARIANT_FUTURE=7`), or `-1` if invalid.

### `Uuid.to_str` · [L259](https://github.com/egoist/grace/blob/master/std/uuid.grace#L259)

```grace
pub fn to_str(self) -> str
```

Formats this UUID as a canonical 36-character lowercase hyphenated string.

### `Uuid.to_simple` · [L275](https://github.com/egoist/grace/blob/master/std/uuid.grace#L275)

```grace
pub fn to_simple(self) -> str
```

Formats this UUID as a 32-character lowercase hexadecimal string without hyphens.

### `Uuid.to_urn` · [L284](https://github.com/egoist/grace/blob/master/std/uuid.grace#L284)

```grace
pub fn to_urn(self) -> str
```

Formats this UUID as an RFC 9562 URN (`urn:uuid:xxxxxxxx-...`).

### `Uuid.to_bytes` · [L290](https://github.com/egoist/grace/blob/master/std/uuid.grace#L290)

```grace
pub fn to_bytes(self) -> Bytes
```

Encodes this UUID as 16 big-endian bytes (empty if invalid).

### `Uuid.eq` · [L299](https://github.com/egoist/grace/blob/master/std/uuid.grace#L299)

```grace
pub fn eq(self, other: Uuid) -> bool
```

Returns `true` if both UUIDs are valid and have identical 128-bit values.

### `Uuid.cmp` · [L304](https://github.com/egoist/grace/blob/master/std/uuid.grace#L304)

```grace
pub fn cmp(self, other: Uuid) -> i64
```

Unsigned 128-bit ordering comparison (`-1`, `0`, or `1`).

### `Uuid.timestamp_ms` · [L309](https://github.com/egoist/grace/blob/master/std/uuid.grace#L309)

```grace
pub fn timestamp_ms(self) -> i64
```

Extracts the 48-bit Unix millisecond timestamp for UUIDv7, or `-1` otherwise.

### `Uuid.to_ulid` · [L315](https://github.com/egoist/grace/blob/master/std/uuid.grace#L315)

```grace
pub fn to_ulid(self) -> Ulid
```

Losslessly reinterprets the 128 bits of this UUID as a `Ulid`.

### `Ulid.new` · [L349](https://github.com/egoist/grace/blob/master/std/uuid.grace#L349)

```grace
pub fn new() -> Ulid
```

Generates a new monotonic ULID using current Unix-ms time and OS CSPRNG.

### `Ulid.from_ms` · [L381](https://github.com/egoist/grace/blob/master/std/uuid.grace#L381)

```grace
pub fn from_ms(ms: i64) -> Ulid
```

Generates a ULID at an explicit 48-bit Unix millisecond timestamp `ms` with fresh randomness.

### `Ulid.from_parts` · [L390](https://github.com/egoist/grace/blob/master/std/uuid.grace#L390)

```grace
pub fn from_parts(ts_ms: i64, rhi16: i64, rlo64: i64) -> Ulid
```

Constructs a ULID from explicit 48-bit timestamp and 80-bit random payload `(rhi16, rlo64)`.

### `Ulid.from_bytes` · [L396](https://github.com/egoist/grace/blob/master/std/uuid.grace#L396)

```grace
pub fn from_bytes(b: Bytes) -> Ulid
```

Constructs a ULID from 16 big-endian bytes (invalid if `b.len() != 16`).

### `Ulid.parse` · [L408](https://github.com/egoist/grace/blob/master/std/uuid.grace#L408)

```grace
pub fn parse(s: str) -> Ulid
```

Parses a 26-character Crockford Base32 ULID string (case-insensitive, supports I/L/O aliases).

### `Ulid.is_valid` · [L445](https://github.com/egoist/grace/blob/master/std/uuid.grace#L445)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if this ULID is valid.

### `Ulid.to_str` · [L450](https://github.com/egoist/grace/blob/master/std/uuid.grace#L450)

```grace
pub fn to_str(self) -> str
```

Encodes this ULID as a canonical 26-character uppercase Crockford Base32 string.

### `Ulid.timestamp_ms` · [L487](https://github.com/egoist/grace/blob/master/std/uuid.grace#L487)

```grace
pub fn timestamp_ms(self) -> i64
```

Extracts the 48-bit Unix millisecond timestamp, or `-1` if invalid.

### `Ulid.to_bytes` · [L493](https://github.com/egoist/grace/blob/master/std/uuid.grace#L493)

```grace
pub fn to_bytes(self) -> Bytes
```

Encodes this ULID as 16 big-endian bytes (empty if invalid).

### `Ulid.to_uuid` · [L502](https://github.com/egoist/grace/blob/master/std/uuid.grace#L502)

```grace
pub fn to_uuid(self) -> Uuid
```

Losslessly converts this 128-bit ULID into a `Uuid`.

### `Ulid.eq` · [L507](https://github.com/egoist/grace/blob/master/std/uuid.grace#L507)

```grace
pub fn eq(self, other: Ulid) -> bool
```

Returns `true` if both ULIDs are valid and equal.

### `Ulid.cmp` · [L512](https://github.com/egoist/grace/blob/master/std/uuid.grace#L512)

```grace
pub fn cmp(self, other: Ulid) -> i64
```

Unsigned 128-bit ordering comparison (`-1`, `0`, or `1`).

