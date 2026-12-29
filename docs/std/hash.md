# `std.hash`

```grace
use std.hash
```

Grace Non-Cryptographic & Keyed Hashing (`std.hash`).

- `wyhash`: ultra-fast 64-bit hash (>20 GB/s on x86_64) for trusted data & hash tables
- `crc32c`: hardware SSE4.2 `_mm_crc32_u64` Castagnoli CRC-32C checksum
- `siphash13`: keyed SipHash-1-3 for HashDoS-resistant untrusted keys
- `fnv1a`: simple deterministic 64-bit FNV-1a hash

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/hash.grace)

## Functions

### `wyhash_bytes` · [L9](https://github.com/egoist/grace/blob/master/std/hash.grace#L9)

```grace
pub fn wyhash_bytes(b: Bytes, seed: i64) -> i64
```

Computes a fast 64-bit WyHash over `b` with `seed`.

### `wyhash_str` · [L14](https://github.com/egoist/grace/blob/master/std/hash.grace#L14)

```grace
pub fn wyhash_str(s: str, seed: i64) -> i64
```

Computes a fast 64-bit WyHash over UTF-8 string `s` with `seed`.

### `wyhash_u64` · [L19](https://github.com/egoist/grace/blob/master/std/hash.grace#L19)

```grace
pub fn wyhash_u64(x: i64, seed: i64) -> i64
```

Mixes a single 64-bit integer with a 128-bit WyHash multiply-xor avalanche.

### `crc32c_bytes` · [L24](https://github.com/egoist/grace/blob/master/std/hash.grace#L24)

```grace
pub fn crc32c_bytes(b: Bytes) -> i64
```

Hardware-accelerated SSE4.2 Castagnoli CRC-32C checksum over `b`.

### `crc32c_str` · [L29](https://github.com/egoist/grace/blob/master/std/hash.grace#L29)

```grace
pub fn crc32c_str(s: str) -> i64
```

Hardware-accelerated SSE4.2 Castagnoli CRC-32C checksum over UTF-8 string `s`.

### `siphash13_bytes` · [L34](https://github.com/egoist/grace/blob/master/std/hash.grace#L34)

```grace
pub fn siphash13_bytes(b: Bytes, k0: i64, k1: i64) -> i64
```

Keyed SipHash-1-3 over `b` (resistant to hash-flooding DoS attacks).

### `fnv1a_bytes` · [L39](https://github.com/egoist/grace/blob/master/std/hash.grace#L39)

```grace
pub fn fnv1a_bytes(b: Bytes) -> i64
```

Deterministic 64-bit FNV-1a hash over `b`.

