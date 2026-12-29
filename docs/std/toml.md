# `std.toml`

```grace
use std.toml
```

Grace Zero-Copy SIMD TOML v1.0.0 Parser & Serializer (`std.toml`).

Parses strict TOML v1.0.0 into a 16-byte/node flat arena (4 nodes per cache line,
zero per-node `malloc`, zero string copying, AVX2/SSE2 + ARM64 NEON lexing, and
lazy O(1) indexing for large tables).
`TomlDoc` and `TomlBuilder` are RAII-freed automatically at scope exit.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/toml.grace)

## Types & Structs

### `TomlDoc` · [L9](https://github.com/egoist/grace/blob/master/std/toml.grace#L9)

```grace
pub struct TomlDoc
```

Parsed zero-copy 16-byte flat-node TOML v1.0.0 document (RAII-freed at scope exit).

### `TomlBuilder` · [L51](https://github.com/egoist/grace/blob/master/std/toml.grace#L51)

```grace
pub struct TomlBuilder
```

Streaming TOML v1.0.0 serializer with automatic key quoting and string escaping (RAII-freed at scope exit).

## Functions

### `parse` · [L83](https://github.com/egoist/grace/blob/master/std/toml.grace#L83)

```grace
pub fn parse(s: str) -> TomlDoc
```

Parses TOML string `s` into a zero-copy `TomlDoc` (RAII-freed on scope exit).

### `validate` · [L88](https://github.com/egoist/grace/blob/master/std/toml.grace#L88)

```grace
pub fn validate(s: str) -> bool
```

Validates strict TOML v1.0.0 syntax.

### `to_json` · [L93](https://github.com/egoist/grace/blob/master/std/toml.grace#L93)

```grace
pub fn to_json(s: str) -> str
```

Parses TOML `s` and converts it directly into compact RFC 8259 JSON.

### `builder` · [L98](https://github.com/egoist/grace/blob/master/std/toml.grace#L98)

```grace
pub fn builder() -> TomlBuilder
```

Creates a new streaming `TomlBuilder` (RAII-freed on scope exit).

## Methods

### `TomlDoc.parse` · [L13](https://github.com/egoist/grace/blob/master/std/toml.grace#L13)

```grace
pub fn parse(s: str) -> TomlDoc
```

Parses TOML string `s` into a zero-copy flat-node `TomlDoc`.

### `TomlDoc.is_valid` · [L15](https://github.com/egoist/grace/blob/master/std/toml.grace#L15)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if `s` parsed as valid TOML v1.0.0.

### `TomlDoc.len` · [L17](https://github.com/egoist/grace/blob/master/std/toml.grace#L17)

```grace
pub fn len(self) -> i64
```

Returns the number of top-level keys/tables in the document.

### `TomlDoc.count_nodes` · [L19](https://github.com/egoist/grace/blob/master/std/toml.grace#L19)

```grace
pub fn count_nodes(self) -> i64
```

Returns total number of parsed nodes in the document arena.

### `TomlDoc.has_key` · [L21](https://github.com/egoist/grace/blob/master/std/toml.grace#L21)

```grace
pub fn has_key(self, key: str) -> bool
```

Returns `true` if the root table contains `key`.

### `TomlDoc.get_str` · [L23](https://github.com/egoist/grace/blob/master/std/toml.grace#L23)

```grace
pub fn get_str(self, key: str) -> str
```

Returns unescaped string (or formatted scalar/datetime) for top-level `key`, or `""`.

### `TomlDoc.get_i64` · [L25](https://github.com/egoist/grace/blob/master/std/toml.grace#L25)

```grace
pub fn get_i64(self, key: str) -> i64
```

Returns integer value for top-level `key` (or `0`).

### `TomlDoc.get_f64` · [L27](https://github.com/egoist/grace/blob/master/std/toml.grace#L27)

```grace
pub fn get_f64(self, key: str) -> f64
```

Returns floating-point value for top-level `key` (or `0.0`).

### `TomlDoc.get_bool` · [L29](https://github.com/egoist/grace/blob/master/std/toml.grace#L29)

```grace
pub fn get_bool(self, key: str) -> bool
```

Returns boolean value for top-level `key`.

### `TomlDoc.has_path` · [L31](https://github.com/egoist/grace/blob/master/std/toml.grace#L31)

```grace
pub fn has_path(self, path: str) -> bool
```

Returns `true` if dotted/indexed path (e.g. `"database.ports.0"`) exists.

### `TomlDoc.get_path` · [L33](https://github.com/egoist/grace/blob/master/std/toml.grace#L33)

```grace
pub fn get_path(self, path: str) -> str
```

Resolves dotted/indexed path (e.g. `"products.1.name"`) as a string, or `""`.

### `TomlDoc.get_path_i64` · [L35](https://github.com/egoist/grace/blob/master/std/toml.grace#L35)

```grace
pub fn get_path_i64(self, path: str) -> i64
```

Resolves dotted/indexed path as an `i64`, or `0`.

### `TomlDoc.get_path_f64` · [L37](https://github.com/egoist/grace/blob/master/std/toml.grace#L37)

```grace
pub fn get_path_f64(self, path: str) -> f64
```

Resolves dotted/indexed path as an `f64`, or `0.0`.

### `TomlDoc.get_path_bool` · [L39](https://github.com/egoist/grace/blob/master/std/toml.grace#L39)

```grace
pub fn get_path_bool(self, path: str) -> bool
```

Resolves dotted/indexed path as a `bool`.

### `TomlDoc.path_len` · [L41](https://github.com/egoist/grace/blob/master/std/toml.grace#L41)

```grace
pub fn path_len(self, path: str) -> i64
```

Returns number of children of the table or array at `path` (or `0`).

### `TomlDoc.path_kind` · [L43](https://github.com/egoist/grace/blob/master/std/toml.grace#L43)

```grace
pub fn path_kind(self, path: str) -> i64
```

Returns value kind tag at `path` (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 6=datetime, 7=array, 8=table`, or `-1`).

### `TomlDoc.keys` · [L45](https://github.com/egoist/grace/blob/master/std/toml.grace#L45)

```grace
pub fn keys(self) -> StrVec
```

Returns top-level keys of the root table as a `StrVec`.

### `TomlDoc.to_json` · [L47](https://github.com/egoist/grace/blob/master/std/toml.grace#L47)

```grace
pub fn to_json(self) -> str
```

Transcodes the parsed TOML document into compact RFC 8259 JSON.

### `TomlBuilder.new` · [L55](https://github.com/egoist/grace/blob/master/std/toml.grace#L55)

```grace
pub fn new() -> TomlBuilder
```

Creates a new empty `TomlBuilder`.

### `TomlBuilder.with_capacity` · [L57](https://github.com/egoist/grace/blob/master/std/toml.grace#L57)

```grace
pub fn with_capacity(cap: i64) -> TomlBuilder
```

Creates a `TomlBuilder` pre-allocated with `cap` bytes.

### `TomlBuilder.table` · [L59](https://github.com/egoist/grace/blob/master/std/toml.grace#L59)

```grace
pub fn table(mut self, name: str)
```

Emits a `[name]` table header.

### `TomlBuilder.array_table` · [L61](https://github.com/egoist/grace/blob/master/std/toml.grace#L61)

```grace
pub fn array_table(mut self, name: str)
```

Emits a `[[name]]` array-of-tables header.

### `TomlBuilder.kv_str` · [L63](https://github.com/egoist/grace/blob/master/std/toml.grace#L63)

```grace
pub fn kv_str(mut self, k: str, v: str)
```

Emits `k = "v"` with TOML escaping.

### `TomlBuilder.kv_i64` · [L65](https://github.com/egoist/grace/blob/master/std/toml.grace#L65)

```grace
pub fn kv_i64(mut self, k: str, v: i64)
```

Emits `k = v` for integer `v`.

### `TomlBuilder.kv_f64` · [L67](https://github.com/egoist/grace/blob/master/std/toml.grace#L67)

```grace
pub fn kv_f64(mut self, k: str, v: f64)
```

Emits `k = v` for floating-point `v`.

### `TomlBuilder.kv_bool` · [L69](https://github.com/egoist/grace/blob/master/std/toml.grace#L69)

```grace
pub fn kv_bool(mut self, k: str, v: bool)
```

Emits `k = true|false`.

### `TomlBuilder.kv_i64_array` · [L71](https://github.com/egoist/grace/blob/master/std/toml.grace#L71)

```grace
pub fn kv_i64_array(mut self, k: str, v: Vec[i64])
```

Emits `k = [a, b, c]` from a `Vec[i64]`.

### `TomlBuilder.kv_str_array` · [L73](https://github.com/egoist/grace/blob/master/std/toml.grace#L73)

```grace
pub fn kv_str_array(mut self, k: str, v: StrVec)
```

Emits `k = ["a", "b"]` from a `StrVec`.

### `TomlBuilder.comment` · [L75](https://github.com/egoist/grace/blob/master/std/toml.grace#L75)

```grace
pub fn comment(mut self, text: str)
```

Emits a `# text` comment line.

### `TomlBuilder.blank` · [L77](https://github.com/egoist/grace/blob/master/std/toml.grace#L77)

```grace
pub fn blank(mut self)
```

Emits a blank separator line.

### `TomlBuilder.finish` · [L79](https://github.com/egoist/grace/blob/master/std/toml.grace#L79)

```grace
pub fn finish(self) -> str
```

Returns the serialized TOML string.

