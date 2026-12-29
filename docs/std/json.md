# `json`

```grace
use json
```

Grace High-Performance Flat-Tape JSON Parser & Serializer (`std.json`).

Parses RFC 8259 JSON into a single contiguous flat tape (zero per-node `malloc`),
using SWAR 8-byte whitespace skipping and direct slice references.
`JsonDoc` and `JsonBuilder` are RAII-freed automatically at scope exit.

## Types & Structs

### `JsonDoc`

```grace
pub struct JsonDoc
```

Parsed flat-tape RFC 8259 JSON document (RAII-freed at scope exit).

### `JsonBuilder`

```grace
pub struct JsonBuilder
```

Streaming RFC 8259 JSON serializer with automatic string escaping (RAII-freed at scope exit).

## Functions

### `validate`

```grace
pub fn validate(s: str) -> bool
```

Validates strict RFC 8259 JSON syntax without allocating a DOM.

### `parse`

```grace
pub fn parse(s: str) -> JsonDoc
```

Parses `s` into a flat-tape `JsonDoc` handle (RAII-freed on scope exit).

### `minify`

```grace
pub fn minify(s: str) -> str
```

Minifies valid JSON `s` by stripping insignificant whitespace.

### `stringify_i64_vec`

```grace
pub fn stringify_i64_vec(v: Vec[i64]) -> str
```

Serializes a `Vec[i64]` directly into compact JSON `[a,b,c]`.

### `builder`

```grace
pub fn builder() -> JsonBuilder
```

Creates a new RFC 8259 streaming `JsonBuilder` (RAII-freed on scope exit).

## Methods

### `JsonDoc.parse`

```grace
pub fn parse(s: str) -> JsonDoc
```

Parses JSON string `s` into a flat-tape `JsonDoc`.

### `JsonDoc.is_valid`

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if `s` parsed as valid RFC 8259 JSON.

### `JsonDoc.root_kind`

```grace
pub fn root_kind(self) -> i64
```

Returns root JSON value kind tag.

### `JsonDoc.len`

```grace
pub fn len(self) -> i64
```

Returns number of top-level elements (object keys or array items).

### `JsonDoc.count_nodes`

```grace
pub fn count_nodes(self) -> i64
```

Returns total number of parsed tape nodes.

### `JsonDoc.get_i64`

```grace
pub fn get_i64(self, key: str) -> i64
```

Returns integer value for top-level object key `key` (or `0`).

### `JsonDoc.get_f64`

```grace
pub fn get_f64(self, key: str) -> f64
```

Returns floating-point value for top-level object key `key` (or `0.0`).

### `JsonDoc.get_bool`

```grace
pub fn get_bool(self, key: str) -> bool
```

Returns boolean value for top-level object key `key`.

### `JsonDoc.get_str`

```grace
pub fn get_str(self, key: str) -> str
```

Returns unescaped string value for top-level object key `key` (or `""`).

### `JsonDoc.has_key`

```grace
pub fn has_key(self, key: str) -> bool
```

Returns `true` if top-level object contains `key`.

### `JsonDoc.get_path`

```grace
pub fn get_path(self, path: str) -> str
```

Resolves dot/index path (e.g. `"user.tags.0"`) as a string, or `""`.

### `JsonDoc.get_path_i64`

```grace
pub fn get_path_i64(self, path: str) -> i64
```

Resolves dot/index path as an `i64`, or `0`.

### `JsonDoc.at_i64`

```grace
pub fn at_i64(self, idx: i64) -> i64
```

Returns integer element at index `idx` of a root JSON array.

### `JsonDoc.at_f64`

```grace
pub fn at_f64(self, idx: i64) -> f64
```

Returns floating-point element at index `idx` of a root JSON array.

### `JsonDoc.at_bool`

```grace
pub fn at_bool(self, idx: i64) -> bool
```

Returns boolean element at index `idx` of a root JSON array.

### `JsonDoc.at_str`

```grace
pub fn at_str(self, idx: i64) -> str
```

Returns string element at index `idx` of a root JSON array.

### `JsonBuilder.new`

```grace
pub fn new() -> JsonBuilder
```

Creates a new empty `JsonBuilder`.

### `JsonBuilder.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> JsonBuilder
```

Creates a `JsonBuilder` pre-allocated with `cap` bytes.

### `JsonBuilder.begin_obj`

```grace
pub fn begin_obj(mut self)
```

Opens a JSON object `{`.

### `JsonBuilder.end_obj`

```grace
pub fn end_obj(mut self)
```

Closes the current JSON object `}`.

### `JsonBuilder.begin_arr`

```grace
pub fn begin_arr(mut self)
```

Opens a JSON array `[`.

### `JsonBuilder.end_arr`

```grace
pub fn end_arr(mut self)
```

Closes the current JSON array `]`.

### `JsonBuilder.key`

```grace
pub fn key(mut self, k: str)
```

Writes an object key `"k":` before a nested value (`begin_obj` / `begin_arr`).

### `JsonBuilder.kv_str`

```grace
pub fn kv_str(mut self, k: str, v: str)
```

Writes `"k":"v"` (escaping `v` per RFC 8259).

### `JsonBuilder.kv_i64`

```grace
pub fn kv_i64(mut self, k: str, v: i64)
```

Writes `"k":v` for integer `v`.

### `JsonBuilder.kv_f64`

```grace
pub fn kv_f64(mut self, k: str, v: f64)
```

Writes `"k":v` for floating-point `v`.

### `JsonBuilder.kv_bool`

```grace
pub fn kv_bool(mut self, k: str, v: bool)
```

Writes `"k":true|false`.

### `JsonBuilder.kv_null`

```grace
pub fn kv_null(mut self, k: str)
```

Writes `"k":null`.

### `JsonBuilder.kv_raw`

```grace
pub fn kv_raw(mut self, k: str, raw_json: str)
```

Writes `"k":<raw_json>` verbatim without escaping.

### `JsonBuilder.push_str`

```grace
pub fn push_str(mut self, v: str)
```

Appends an escaped string value to the current JSON array.

### `JsonBuilder.push_i64`

```grace
pub fn push_i64(mut self, v: i64)
```

Appends an integer value to the current JSON array.

### `JsonBuilder.push_f64`

```grace
pub fn push_f64(mut self, v: f64)
```

Appends a floating-point value to the current JSON array.

### `JsonBuilder.push_bool`

```grace
pub fn push_bool(mut self, v: bool)
```

Appends a boolean value to the current JSON array.

### `JsonBuilder.push_null`

```grace
pub fn push_null(mut self)
```

Appends `null` to the current JSON array.

### `JsonBuilder.push_raw`

```grace
pub fn push_raw(mut self, raw_json: str)
```

Appends `<raw_json>` verbatim to the current JSON array.

### `JsonBuilder.finish`

```grace
pub fn finish(self) -> str
```

Returns the serialized JSON string.

