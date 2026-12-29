# `yaml`

```grace
use yaml
```

Grace Zero-Copy SIMD YAML 1.2 Parser & Serializer (`std.yaml`).

Parses YAML 1.2 Core Schema (block & flow mappings/sequences, literal `|` and
folded `>` block scalars, anchors `&a`, aliases `*a`, merge keys `<<:`) into
a 16-byte/node flat arena with zero per-node `malloc`, zero string copying,
and AVX2/SSE2 + ARM64 NEON scanning.
`YamlDoc` and `YamlBuilder` are RAII-freed automatically at scope exit.

## Types & Structs

### `YamlDoc`

```grace
pub struct YamlDoc
```

Parsed zero-copy 16-byte flat-node YAML 1.2 document (RAII-freed at scope exit).

### `YamlBuilder`

```grace
pub struct YamlBuilder
```

Streaming YAML 1.2 serializer with automatic quoting and indentation (RAII-freed at scope exit).

## Functions

### `parse`

```grace
pub fn parse(s: str) -> YamlDoc
```

Parses YAML 1.2 string `s` into a zero-copy `YamlDoc` (RAII-freed on scope exit).

### `validate`

```grace
pub fn validate(s: str) -> bool
```

Validates YAML 1.2 syntax.

### `to_json`

```grace
pub fn to_json(s: str) -> str
```

Parses YAML `s` and converts it directly into compact RFC 8259 JSON.

### `builder`

```grace
pub fn builder() -> YamlBuilder
```

Creates a new streaming `YamlBuilder` (RAII-freed on scope exit).

## Methods

### `YamlDoc.parse`

```grace
pub fn parse(s: str) -> YamlDoc
```

Parses YAML 1.2 string `s` into a zero-copy flat-node `YamlDoc`.

### `YamlDoc.is_valid`

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if `s` parsed as valid YAML 1.2.

### `YamlDoc.root_kind`

```grace
pub fn root_kind(self) -> i64
```

Returns root YAML value kind tag (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).

### `YamlDoc.len`

```grace
pub fn len(self) -> i64
```

Returns number of top-level entries (mapping keys or sequence items).

### `YamlDoc.count_nodes`

```grace
pub fn count_nodes(self) -> i64
```

Returns total number of parsed nodes in the document arena.

### `YamlDoc.has_key`

```grace
pub fn has_key(self, key: str) -> bool
```

Returns `true` if the root mapping contains `key`.

### `YamlDoc.get_str`

```grace
pub fn get_str(self, key: str) -> str
```

Returns unescaped string (or formatted scalar) for top-level `key`, or `""`.

### `YamlDoc.get_i64`

```grace
pub fn get_i64(self, key: str) -> i64
```

Returns integer value for top-level `key` (or `0`).

### `YamlDoc.get_f64`

```grace
pub fn get_f64(self, key: str) -> f64
```

Returns floating-point value for top-level `key` (or `0.0`).

### `YamlDoc.get_bool`

```grace
pub fn get_bool(self, key: str) -> bool
```

Returns boolean value for top-level `key`.

### `YamlDoc.has_path`

```grace
pub fn has_path(self, path: str) -> bool
```

Returns `true` if dotted/indexed path (e.g. `"spec.containers.0.image"`) exists.

### `YamlDoc.get_path`

```grace
pub fn get_path(self, path: str) -> str
```

Resolves dotted/indexed path as a string, or `""`.

### `YamlDoc.get_path_i64`

```grace
pub fn get_path_i64(self, path: str) -> i64
```

Resolves dotted/indexed path as an `i64`, or `0`.

### `YamlDoc.get_path_f64`

```grace
pub fn get_path_f64(self, path: str) -> f64
```

Resolves dotted/indexed path as an `f64`, or `0.0`.

### `YamlDoc.get_path_bool`

```grace
pub fn get_path_bool(self, path: str) -> bool
```

Resolves dotted/indexed path as a `bool`.

### `YamlDoc.path_len`

```grace
pub fn path_len(self, path: str) -> i64
```

Returns number of children of the mapping or sequence at `path` (or `0`).

### `YamlDoc.path_kind`

```grace
pub fn path_kind(self, path: str) -> i64
```

Returns value kind tag at `path`, or `-1`.

### `YamlDoc.at_i64`

```grace
pub fn at_i64(self, idx: i64) -> i64
```

Returns integer element at index `idx` of a root YAML sequence.

### `YamlDoc.at_str`

```grace
pub fn at_str(self, idx: i64) -> str
```

Returns string element at index `idx` of a root YAML sequence.

### `YamlDoc.keys`

```grace
pub fn keys(self) -> StrVec
```

Returns top-level keys of a root YAML mapping as a `StrVec`.

### `YamlDoc.to_json`

```grace
pub fn to_json(self) -> str
```

Transcodes the parsed YAML document into compact RFC 8259 JSON.

### `YamlBuilder.new`

```grace
pub fn new() -> YamlBuilder
```

Creates a new empty `YamlBuilder`.

### `YamlBuilder.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> YamlBuilder
```

Creates a `YamlBuilder` pre-allocated with `cap` bytes.

### `YamlBuilder.begin_map`

```grace
pub fn begin_map(mut self, key: str)
```

Opens a nested indented mapping block under `key:`.

### `YamlBuilder.end_map`

```grace
pub fn end_map(mut self)
```

Closes the current indented mapping block.

### `YamlBuilder.begin_seq`

```grace
pub fn begin_seq(mut self, key: str)
```

Opens a nested indented sequence block under `key:`.

### `YamlBuilder.end_seq`

```grace
pub fn end_seq(mut self)
```

Closes the current indented sequence block.

### `YamlBuilder.kv_str`

```grace
pub fn kv_str(mut self, k: str, v: str)
```

Emits `k: v` (quoting `v` automatically when YAML syntax requires it).

### `YamlBuilder.kv_i64`

```grace
pub fn kv_i64(mut self, k: str, v: i64)
```

Emits `k: v` for integer `v`.

### `YamlBuilder.kv_f64`

```grace
pub fn kv_f64(mut self, k: str, v: f64)
```

Emits `k: v` for floating-point `v`.

### `YamlBuilder.kv_bool`

```grace
pub fn kv_bool(mut self, k: str, v: bool)
```

Emits `k: true|false`.

### `YamlBuilder.kv_null`

```grace
pub fn kv_null(mut self, k: str)
```

Emits `k: null`.

### `YamlBuilder.item_str`

```grace
pub fn item_str(mut self, v: str)
```

Emits `- v` sequence item.

### `YamlBuilder.item_i64`

```grace
pub fn item_i64(mut self, v: i64)
```

Emits `- v` integer sequence item.

### `YamlBuilder.item_bool`

```grace
pub fn item_bool(mut self, v: bool)
```

Emits `- true|false` boolean sequence item.

### `YamlBuilder.comment`

```grace
pub fn comment(mut self, text: str)
```

Emits an indented `# text` comment line.

### `YamlBuilder.finish`

```grace
pub fn finish(self) -> str
```

Returns the serialized YAML string.

