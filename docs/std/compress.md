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

### `crc32_update` · [L236](https://github.com/egoist/grace/blob/master/std/compress.grace#L236)

```grace
pub fn crc32_update(init_crc: i64, b: Bytes, off: i64, len: i64) -> i64
```

Incrementally updates an IEEE CRC-32 checksum over `b[off..off+len]`.

### `crc32_bytes` · [L247](https://github.com/egoist/grace/blob/master/std/compress.grace#L247)

```grace
pub fn crc32_bytes(b: Bytes) -> i64
```

Computes the IEEE 802.3 CRC-32 checksum of `b` (returns unsigned 32-bit value in `i64`).

### `crc32_str` · [L256](https://github.com/egoist/grace/blob/master/std/compress.grace#L256)

```grace
pub fn crc32_str(s: str) -> i64
```

Computes the IEEE 802.3 CRC-32 checksum of UTF-8 string `s`.

### `adler32_update` · [L297](https://github.com/egoist/grace/blob/master/std/compress.grace#L297)

```grace
pub fn adler32_update(adler: i64, b: Bytes, off: i64, len: i64) -> i64
```

Incrementally updates an RFC 1950 Adler-32 checksum over `b[off..off+len]`.

### `adler32_bytes` · [L308](https://github.com/egoist/grace/blob/master/std/compress.grace#L308)

```grace
pub fn adler32_bytes(b: Bytes) -> i64
```

Computes the RFC 1950 Adler-32 checksum of `b`.

### `adler32_str` · [L317](https://github.com/egoist/grace/blob/master/std/compress.grace#L317)

```grace
pub fn adler32_str(s: str) -> i64
```

Computes the RFC 1950 Adler-32 checksum of UTF-8 string `s`.

### `xxh32_slice` · [L338](https://github.com/egoist/grace/blob/master/std/compress.grace#L338)

```grace
pub fn xxh32_slice(b: Bytes, off: i64, len: i64, seed: i64) -> i64
```

Computes the 32-bit xxHash32 checksum of `b[off..off+len]` with `seed`.

### `xxh32_bytes` · [L380](https://github.com/egoist/grace/blob/master/std/compress.grace#L380)

```grace
pub fn xxh32_bytes(b: Bytes, seed: i64) -> i64
```

Computes the 32-bit xxHash32 checksum of `b` with `seed = 0`.

### `deflate_compress` · [L2093](https://github.com/egoist/grace/blob/master/std/compress.grace#L2093)

```grace
pub fn deflate_compress(src: Bytes) -> Bytes
```

Compresses `src` into a raw RFC 1951 DEFLATE byte stream.

### `deflate_decompress_checked` · [L2101](https://github.com/egoist/grace/blob/master/std/compress.grace#L2101)

```grace
pub fn deflate_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses a raw RFC 1951 DEFLATE stream, returning detailed `DecompressResult`.

### `deflate_decompress` · [L2111](https://github.com/egoist/grace/blob/master/std/compress.grace#L2111)

```grace
pub fn deflate_decompress(src: Bytes) -> Bytes
```

Decompresses a raw RFC 1951 DEFLATE stream (returns empty `Bytes` on corrupt input).

### `zlib_compress` · [L2122](https://github.com/egoist/grace/blob/master/std/compress.grace#L2122)

```grace
pub fn zlib_compress(src: Bytes) -> Bytes
```

Compresses `src` into an RFC 1950 Zlib stream (with Adler-32 checksum).

### `zlib_decompress_checked` · [L2134](https://github.com/egoist/grace/blob/master/std/compress.grace#L2134)

```grace
pub fn zlib_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses and verifies an RFC 1950 Zlib stream, returning `DecompressResult`.

### `zlib_decompress` · [L2168](https://github.com/egoist/grace/blob/master/std/compress.grace#L2168)

```grace
pub fn zlib_decompress(src: Bytes) -> Bytes
```

Decompresses an RFC 1950 Zlib stream with Adler-32 verification (empty `Bytes` on error).

### `gzip_compress` · [L2179](https://github.com/egoist/grace/blob/master/std/compress.grace#L2179)

```grace
pub fn gzip_compress(src: Bytes) -> Bytes
```

Compresses `src` into an RFC 1952 Gzip stream (with CRC-32 & ISIZE verification).

### `gzip_decompress_checked` · [L2198](https://github.com/egoist/grace/blob/master/std/compress.grace#L2198)

```grace
pub fn gzip_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses an RFC 1952 Gzip stream (supporting FEXTRA/FNAME/FCOMMENT/FHCRC
and concatenated multi-member streams), returning `DecompressResult`.

### `gzip_decompress` · [L2281](https://github.com/egoist/grace/blob/master/std/compress.grace#L2281)

```grace
pub fn gzip_decompress(src: Bytes) -> Bytes
```

Decompresses an RFC 1952 Gzip stream with CRC-32 & ISIZE verification (empty `Bytes` on error).

### `lz4_compress_block` · [L2404](https://github.com/egoist/grace/blob/master/std/compress.grace#L2404)

```grace
pub fn lz4_compress_block(src: Bytes) -> Bytes
```

Compresses `src` into a raw LZ4 block.

### `lz4_decompress_block_checked` · [L2491](https://github.com/egoist/grace/blob/master/std/compress.grace#L2491)

```grace
pub fn lz4_decompress_block_checked(src: Bytes) -> DecompressResult
```

Decompresses a raw LZ4 block, returning `DecompressResult`.

### `lz4_decompress_block` · [L2503](https://github.com/egoist/grace/blob/master/std/compress.grace#L2503)

```grace
pub fn lz4_decompress_block(src: Bytes) -> Bytes
```

Decompresses a raw LZ4 block (returns empty `Bytes` on corrupt input).

### `lz4_compress` · [L2511](https://github.com/egoist/grace/blob/master/std/compress.grace#L2511)

```grace
pub fn lz4_compress(src: Bytes) -> Bytes
```

Compresses `src` into an official LZ4 Standard Frame (v1.6.1, 64 KiB independent
blocks + xxHash32 header & content checksums — interoperable with `lz4` CLI).

### `lz4_decompress_checked` · [L2548](https://github.com/egoist/grace/blob/master/std/compress.grace#L2548)

```grace
pub fn lz4_decompress_checked(src: Bytes) -> DecompressResult
```

Decompresses an official LZ4 Standard Frame (supporting independent & dependent blocks,
skippable frames, concatenated frames, content size, block & content checksums).

### `lz4_decompress` · [L2670](https://github.com/egoist/grace/blob/master/std/compress.grace#L2670)

```grace
pub fn lz4_decompress(src: Bytes) -> Bytes
```

Decompresses an official LZ4 Standard Frame (returns empty `Bytes` on error).

### `deflate_compress_str` · [L2681](https://github.com/egoist/grace/blob/master/std/compress.grace#L2681)

```grace
pub fn deflate_compress_str(s: str) -> Bytes
```

Compresses UTF-8 string `s` using RFC 1951 DEFLATE.

### `zlib_compress_str` · [L2684](https://github.com/egoist/grace/blob/master/std/compress.grace#L2684)

```grace
pub fn zlib_compress_str(s: str) -> Bytes
```

Compresses UTF-8 string `s` using RFC 1950 Zlib.

### `gzip_compress_str` · [L2687](https://github.com/egoist/grace/blob/master/std/compress.grace#L2687)

```grace
pub fn gzip_compress_str(s: str) -> Bytes
```

Compresses UTF-8 string `s` using RFC 1952 Gzip.

### `lz4_compress_str` · [L2690](https://github.com/egoist/grace/blob/master/std/compress.grace#L2690)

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

