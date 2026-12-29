# `std.toml`

```grace
use std.toml
```

Grace Pure-Grace Zero-Copy SIMD TOML v1.0.0 Parser & Serializer (`std.toml`).

100% pure Grace — zero C TOML runtime, zero per-node `malloc`, zero input copying:
- Compact 16-byte flat-node arena (`CfgNode`, 4 nodes per 64-byte cache line)
- Portable 256-bit `u8x32` hardware SIMD lexing (AVX2 on x86-64, NEON on ARM64)
- Lazy doc-wide open-addressed hash table (0 B overhead for tables <= 16 keys;
  O(1) insert/lookup for large tables up to millions of keys)
- Fast zero-locale IEEE-754 decimal float parser & compact RFC 8259 JSON transcoder
- Streaming `TomlBuilder` with automatic key quoting and string escaping
- `TomlDoc` and `TomlBuilder` are RAII-freed automatically at scope exit.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/toml.grace)

## Types & Structs

### `TomlDoc` · [L1974](https://github.com/egoist/grace/blob/master/std/toml.grace#L1974)

```grace
pub struct TomlDoc {
    src: str,
    src_len: i64,
    nodes: Vec[CfgNode],
    nums: Vec,
    arena: Bytes,
    ht: Vec,
    valid: i64,
}
```

Parsed zero-copy 16-byte flat-node TOML v1.0.0 document (RAII-freed at scope exit).

### `TomlBuilder` · [L2547](https://github.com/egoist/grace/blob/master/std/toml.grace#L2547)

```grace
pub struct TomlBuilder {
    buf: Bytes,
}
```

Streaming TOML v1.0.0 serializer with automatic key quoting and string escaping (RAII-freed at scope exit).

## Functions

### `parse` · [L2677](https://github.com/egoist/grace/blob/master/std/toml.grace#L2677)

```grace
pub fn parse(s: str) -> TomlDoc
```

Parses TOML string `s` into a zero-copy `TomlDoc` (RAII-freed on scope exit).

### `validate` · [L2682](https://github.com/egoist/grace/blob/master/std/toml.grace#L2682)

```grace
pub fn validate(s: str) -> bool
```

Validates strict TOML v1.0.0 syntax.

### `to_json` · [L2688](https://github.com/egoist/grace/blob/master/std/toml.grace#L2688)

```grace
pub fn to_json(s: str) -> str
```

Parses TOML `s` and converts it directly into compact RFC 8259 JSON.

### `builder` · [L2694](https://github.com/egoist/grace/blob/master/std/toml.grace#L2694)

```grace
pub fn builder() -> TomlBuilder
```

Creates a new streaming `TomlBuilder` (RAII-freed on scope exit).

## Methods

### `TomlDoc.parse` · [L1987](https://github.com/egoist/grace/blob/master/std/toml.grace#L1987)

```grace
pub fn parse(s: str) -> TomlDoc
```

Parses TOML string `s` into a zero-copy flat-node `TomlDoc`.

### `TomlDoc.is_valid` · [L2369](https://github.com/egoist/grace/blob/master/std/toml.grace#L2369)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if `s` parsed as valid TOML v1.0.0.

### `TomlDoc.len` · [L2372](https://github.com/egoist/grace/blob/master/std/toml.grace#L2372)

```grace
pub fn len(self) -> i64
```

Returns the number of top-level keys/tables in the document.

### `TomlDoc.count_nodes` · [L2378](https://github.com/egoist/grace/blob/master/std/toml.grace#L2378)

```grace
pub fn count_nodes(self) -> i64
```

Returns total number of parsed nodes in the document arena.

### `TomlDoc.has_key` · [L2384](https://github.com/egoist/grace/blob/master/std/toml.grace#L2384)

```grace
pub fn has_key(self, key: str) -> bool
```

Returns `true` if the root table contains `key`.

### `TomlDoc.get_str` · [L2390](https://github.com/egoist/grace/blob/master/std/toml.grace#L2390)

```grace
pub fn get_str(self, key: str) -> str
```

Returns unescaped string (or formatted scalar/datetime) for top-level `key`, or `""`.

### `TomlDoc.get_i64` · [L2400](https://github.com/egoist/grace/blob/master/std/toml.grace#L2400)

```grace
pub fn get_i64(self, key: str) -> i64
```

Returns integer value for top-level `key` (or `0`).

### `TomlDoc.get_f64` · [L2413](https://github.com/egoist/grace/blob/master/std/toml.grace#L2413)

```grace
pub fn get_f64(self, key: str) -> f64
```

Returns floating-point value for top-level `key` (or `0.0`).

### `TomlDoc.get_bool` · [L2425](https://github.com/egoist/grace/blob/master/std/toml.grace#L2425)

```grace
pub fn get_bool(self, key: str) -> bool
```

Returns boolean value for top-level `key`.

### `TomlDoc.has_path` · [L2434](https://github.com/egoist/grace/blob/master/std/toml.grace#L2434)

```grace
pub fn has_path(self, path: str) -> bool
```

Returns `true` if dotted/indexed path (e.g. `"database.ports.0"`) exists.

### `TomlDoc.get_path` · [L2439](https://github.com/egoist/grace/blob/master/std/toml.grace#L2439)

```grace
pub fn get_path(self, path: str) -> str
```

Resolves dotted/indexed path (e.g. `"products.1.name"`) as a string, or `""`.

### `TomlDoc.get_path_i64` · [L2446](https://github.com/egoist/grace/blob/master/std/toml.grace#L2446)

```grace
pub fn get_path_i64(self, path: str) -> i64
```

Resolves dotted/indexed path as an `i64`, or `0`.

### `TomlDoc.get_path_f64` · [L2458](https://github.com/egoist/grace/blob/master/std/toml.grace#L2458)

```grace
pub fn get_path_f64(self, path: str) -> f64
```

Resolves dotted/indexed path as an `f64`, or `0.0`.

### `TomlDoc.get_path_bool` · [L2469](https://github.com/egoist/grace/blob/master/std/toml.grace#L2469)

```grace
pub fn get_path_bool(self, path: str) -> bool
```

Resolves dotted/indexed path as a `bool`.

### `TomlDoc.path_len` · [L2477](https://github.com/egoist/grace/blob/master/std/toml.grace#L2477)

```grace
pub fn path_len(self, path: str) -> i64
```

Returns number of children of the table or array at `path` (or `0`).

### `TomlDoc.path_kind` · [L2484](https://github.com/egoist/grace/blob/master/std/toml.grace#L2484)

```grace
pub fn path_kind(self, path: str) -> i64
```

Returns value kind tag at `path` (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 6=datetime, 7=array, 8=table`, or `-1`).

### `TomlDoc.keys` · [L2491](https://github.com/egoist/grace/blob/master/std/toml.grace#L2491)

```grace
pub fn keys(self) -> StrVec
```

Returns top-level keys of the root table as a `StrVec`.

### `TomlDoc.to_json` · [L2517](https://github.com/egoist/grace/blob/master/std/toml.grace#L2517)

```grace
pub fn to_json(self) -> str
```

Transcodes the parsed TOML document into compact RFC 8259 JSON.

### `TomlBuilder.new` · [L2553](https://github.com/egoist/grace/blob/master/std/toml.grace#L2553)

```grace
pub fn new() -> TomlBuilder
```

Creates a new empty `TomlBuilder`.

### `TomlBuilder.with_capacity` · [L2558](https://github.com/egoist/grace/blob/master/std/toml.grace#L2558)

```grace
pub fn with_capacity(cap: i64) -> TomlBuilder
```

Creates a `TomlBuilder` pre-allocated with `cap` bytes.

### `TomlBuilder.table` · [L2568](https://github.com/egoist/grace/blob/master/std/toml.grace#L2568)

```grace
pub fn table(mut self, name: str)
```

Emits a `[name]` table header.

### `TomlBuilder.array_table` · [L2578](https://github.com/egoist/grace/blob/master/std/toml.grace#L2578)

```grace
pub fn array_table(mut self, name: str)
```

Emits a `[[name]]` array-of-tables header.

### `TomlBuilder.kv_str` · [L2587](https://github.com/egoist/grace/blob/master/std/toml.grace#L2587)

```grace
pub fn kv_str(mut self, k: str, v: str)
```

Emits `k = "v"` with TOML escaping.

### `TomlBuilder.kv_i64` · [L2596](https://github.com/egoist/grace/blob/master/std/toml.grace#L2596)

```grace
pub fn kv_i64(mut self, k: str, v: i64)
```

Emits `k = v` for integer `v`.

### `TomlBuilder.kv_f64` · [L2605](https://github.com/egoist/grace/blob/master/std/toml.grace#L2605)

```grace
pub fn kv_f64(mut self, k: str, v: f64)
```

Emits `k = v` for floating-point `v`.

### `TomlBuilder.kv_bool` · [L2614](https://github.com/egoist/grace/blob/master/std/toml.grace#L2614)

```grace
pub fn kv_bool(mut self, k: str, v: bool)
```

Emits `k = true|false`.

### `TomlBuilder.kv_i64_array` · [L2626](https://github.com/egoist/grace/blob/master/std/toml.grace#L2626)

```grace
pub fn kv_i64_array(mut self, k: str, v: Vec[i64])
```

Emits `k = [a, b, c]` from a `Vec[i64]`.

### `TomlBuilder.kv_str_array` · [L2641](https://github.com/egoist/grace/blob/master/std/toml.grace#L2641)

```grace
pub fn kv_str_array(mut self, k: str, v: StrVec)
```

Emits `k = ["a", "b"]` from a `StrVec`.

### `TomlBuilder.comment` · [L2657](https://github.com/egoist/grace/blob/master/std/toml.grace#L2657)

```grace
pub fn comment(mut self, text: str)
```

Emits a `# text` comment line.

### `TomlBuilder.blank` · [L2665](https://github.com/egoist/grace/blob/master/std/toml.grace#L2665)

```grace
pub fn blank(mut self)
```

Emits a blank separator line.

### `TomlBuilder.finish` · [L2671](https://github.com/egoist/grace/blob/master/std/toml.grace#L2671)

```grace
pub fn finish(self) -> str
```

Returns the serialized TOML string.

