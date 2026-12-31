# `std.compress`

```grace
use std.compress
```

Grace Pure-Grace Compression & Checksum Suite (`std.compress`).

100% pure Grace, zero external C dependencies (`zlib`/`lz4` not required):
- **IEEE CRC-32** (hardware 8-lane PCLMULQDQ folding + raw-pointer slicing-by-8
  fallback) & **Adler-32** & **xxHash32**
- **RFC 1951 DEFLATE**:
  - Fast raw-pointer LZ77 4-byte hash matcher (32 KiB sliding window, 64-bit
    XOR+CTZ match length, packed tokens, branchless 64-bit bit-writer) with
    optimal Stored / Fixed / Dynamic Huffman block selection and Kraft-exact
    length-limited canonical Huffman trees.
  - Complete RFC 1951 decoder supporting Stored (`BTYPE=00`), Fixed Huffman
    (`BTYPE=01`), and Dynamic Huffman (`BTYPE=10`) with a 64-bit Variant-4
    bit reader, 10-bit pre-packed lookup tables, and 16-byte SIMD wild copy.
- **RFC 1950 Zlib** (`zlib_compress`, `zlib_decompress`) with Adler-32 verification.
- **RFC 1952 Gzip** (`gzip_compress`, `gzip_decompress`) with CRC-32 & ISIZE
  verification, full optional header support (`FEXTRA`, `FNAME`, `FCOMMENT`,
  `FHCRC`), and multi-member concatenation.
- **LZ4 Block & Standard Frame** (`lz4_compress_block`, `lz4_decompress_block`,
  `lz4_compress`, `lz4_decompress`) fully interoperable with official `lz4` v1.x
  (both independent and dependent blocks, xxHash32 header/block/content checksums).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/compress.grace)

## Types & Structs

### `DecompressResult` · [L32](https://github.com/egoist/grace/blob/master/std/compress.grace#L32)

```grace
pub struct DecompressResult {
    pub data: Bytes,
    pub ok: bool,
    pub error: str,
}
```

Result of a checked decompression call (distinguishes valid empty output from errors).

## Functions

### `crc32_update` · [L229](https://github.com/egoist/grace/blob/master/std/compress.grace#L229)

```grace
pub fn crc32_update(init_crc: i64, b: Bytes, off: i64, len: i64) -> i64
```

Incrementally updates an IEEE CRC-32 checksum over `b[off..off+len]`.

### `crc32_bytes` · [L240](https://github.com/egoist/grace/blob/master/std/compress.grace#L240)

```grace
pub fn crc32_bytes(b: Bytes) -> i64
```

Computes the IEEE 802.3 CRC-32 checksum of `b` (returns unsigned 32-bit value in `i64`).

### `crc32_str` · [L249](https://github.com/egoist/grace/blob/master/std/compress.grace#L249)

```grace
pub fn crc32_str(s: str) -> i64
```

Computes the IEEE 802.3 CRC-32 checksum of UTF-8 string `s`.

### `adler32_update` · [L290](https://github.com/egoist/grace/blob/master/std/compress.grace#L290)

```grace
pub fn adler32_update(adler: i64, b: Bytes, off: i64, len: i64) -> i64
```

Incrementally updates an RFC 1950 Adler-32 checksum over `b[off..off+len]`.

### `adler32_bytes` · [L301](https://github.com/egoist/grace/blob/master/std/compress.grace#L301)

```grace
pub fn adler32_bytes(b: Bytes) -> i64
```

Computes the RFC 1950 Adler-32 checksum of `b`.

### `adler32_str` · [L310](https://github.com/egoist/grace/blob/master/std/compress.grace#L310)

```grace
pub fn adler32_str(s: str) -> i64
```

Computes the RFC 1950 Adler-32 checksum of UTF-8 string `s`.

### `xxh32_slice` · [L331](https://github.com/egoist/grace/blob/master/std/compress.grace#L331)

```grace
pub fn xxh32_slice(b: Bytes, off: i64, len: i64, seed: i64) -> i64
```

Computes the 32-bit xxHash32 checksum of `b[off..off+len]` with `seed`.

### `xxh32_bytes` · [L373](https://github.com/egoist/grace/blob/master/std/compress.grace#L373)

```grace
pub fn xxh32_bytes(b: Bytes, seed: i64) -> i64
```

Computes the 32-bit xxHash32 checksum of `b` with `seed = 0`.

### `deflate_compress` · [L2086](https://github.com/egoist/grace/blob/master/std/compress.grace#L2086)

```grace
pub fn deflate_compress(src: Bytes) -> Bytes
```

Compresses `src` into a raw RFC 1951 DEFLATE byte stream.

### `deflate_decompress_checked` · [L2094](https://github.com/egoist/grace/blob/master/std/compress.grace#L2094)

```grace
pub fn deflate_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses a raw RFC 1951 DEFLATE stream, returning detailed `DecompressResult`.

### `deflate_decompress` · [L2104](https://github.com/egoist/grace/blob/master/std/compress.grace#L2104)

```grace
pub fn deflate_decompress(src: Bytes) -> Bytes
```

Decompresses a raw RFC 1951 DEFLATE stream (returns empty `Bytes` on corrupt input).

### `zlib_compress` · [L2115](https://github.com/egoist/grace/blob/master/std/compress.grace#L2115)

```grace
pub fn zlib_compress(src: Bytes) -> Bytes
```

Compresses `src` into an RFC 1950 Zlib stream (with Adler-32 checksum).

### `zlib_decompress_checked` · [L2127](https://github.com/egoist/grace/blob/master/std/compress.grace#L2127)

```grace
pub fn zlib_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses and verifies an RFC 1950 Zlib stream, returning `DecompressResult`.

### `zlib_decompress` · [L2161](https://github.com/egoist/grace/blob/master/std/compress.grace#L2161)

```grace
pub fn zlib_decompress(src: Bytes) -> Bytes
```

Decompresses an RFC 1950 Zlib stream with Adler-32 verification (empty `Bytes` on error).

### `gzip_compress` · [L2172](https://github.com/egoist/grace/blob/master/std/compress.grace#L2172)

```grace
pub fn gzip_compress(src: Bytes) -> Bytes
```

Compresses `src` into an RFC 1952 Gzip stream (with CRC-32 & ISIZE verification).

### `gzip_decompress_checked` · [L2191](https://github.com/egoist/grace/blob/master/std/compress.grace#L2191)

```grace
pub fn gzip_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses an RFC 1952 Gzip stream (supporting FEXTRA/FNAME/FCOMMENT/FHCRC
and concatenated multi-member streams), returning `DecompressResult`.

### `gzip_decompress` · [L2274](https://github.com/egoist/grace/blob/master/std/compress.grace#L2274)

```grace
pub fn gzip_decompress(src: Bytes) -> Bytes
```

Decompresses an RFC 1952 Gzip stream with CRC-32 & ISIZE verification (empty `Bytes` on error).

### `lz4_compress_block` · [L2397](https://github.com/egoist/grace/blob/master/std/compress.grace#L2397)

```grace
pub fn lz4_compress_block(src: Bytes) -> Bytes
```

Compresses `src` into a raw LZ4 block.

### `lz4_decompress_block_checked` · [L2484](https://github.com/egoist/grace/blob/master/std/compress.grace#L2484)

```grace
pub fn lz4_decompress_block_checked(src: Bytes) -> DecompressResult
```

Decompresses a raw LZ4 block, returning `DecompressResult`.

### `lz4_decompress_block` · [L2496](https://github.com/egoist/grace/blob/master/std/compress.grace#L2496)

```grace
pub fn lz4_decompress_block(src: Bytes) -> Bytes
```

Decompresses a raw LZ4 block (returns empty `Bytes` on corrupt input).

### `lz4_compress` · [L2504](https://github.com/egoist/grace/blob/master/std/compress.grace#L2504)

```grace
pub fn lz4_compress(src: Bytes) -> Bytes
```

Compresses `src` into an official LZ4 Standard Frame (v1.6.1, 64 KiB independent
blocks + xxHash32 header & content checksums — interoperable with `lz4` CLI).

### `lz4_decompress_checked` · [L2541](https://github.com/egoist/grace/blob/master/std/compress.grace#L2541)

```grace
pub fn lz4_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses an official LZ4 Standard Frame (supporting independent & dependent blocks,
skippable frames, concatenated frames, content size, block & content checksums).

### `lz4_decompress` · [L2663](https://github.com/egoist/grace/blob/master/std/compress.grace#L2663)

```grace
pub fn lz4_decompress(src: Bytes) -> Bytes
```

Decompresses an official LZ4 Standard Frame (returns empty `Bytes` on error).

### `deflate_compress_str` · [L2674](https://github.com/egoist/grace/blob/master/std/compress.grace#L2674)

```grace
pub fn deflate_compress_str(s: str) -> Bytes
```

Compresses UTF-8 string `s` using RFC 1951 DEFLATE.

### `zlib_compress_str` · [L2677](https://github.com/egoist/grace/blob/master/std/compress.grace#L2677)

```grace
pub fn zlib_compress_str(s: str) -> Bytes
```

Compresses UTF-8 string `s` using RFC 1950 Zlib.

### `gzip_compress_str` · [L2680](https://github.com/egoist/grace/blob/master/std/compress.grace#L2680)

```grace
pub fn gzip_compress_str(s: str) -> Bytes
```

Compresses UTF-8 string `s` using RFC 1952 Gzip.

### `lz4_compress_str` · [L2683](https://github.com/egoist/grace/blob/master/std/compress.grace#L2683)

```grace
pub fn lz4_compress_str(s: str) -> Bytes
```

Compresses UTF-8 string `s` using LZ4 Standard Frame.

## Methods

### `DecompressResult.is_valid` · [L40](https://github.com/egoist/grace/blob/master/std/compress.grace#L40)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if decompression and all checksums succeeded.

