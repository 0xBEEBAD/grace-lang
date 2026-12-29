# `std.yaml`

```grace
use std.yaml
```

Grace Zero-Copy SIMD YAML 1.2 Parser & Serializer (`std.yaml`).

Parses YAML 1.2 Core Schema (block & flow mappings/sequences, literal `|` and
folded `>` block scalars, anchors `&a`, aliases `*a`, merge keys `<<:`) into
a 16-byte/node flat arena with zero per-node `malloc`, zero string copying,
and AVX2/SSE2 + ARM64 NEON scanning.
`YamlDoc` and `YamlBuilder` are RAII-freed automatically at scope exit.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/yaml.grace)

## Types & Structs

### `YamlDoc` · [L10](https://github.com/egoist/grace/blob/master/std/yaml.grace#L10)

```grace
pub struct YamlDoc
```

Parsed zero-copy 16-byte flat-node YAML 1.2 document (RAII-freed at scope exit).

### `YamlBuilder` · [L58](https://github.com/egoist/grace/blob/master/std/yaml.grace#L58)

```grace
pub struct YamlBuilder
```

Streaming YAML 1.2 serializer with automatic quoting and indentation (RAII-freed at scope exit).

## Functions

### `parse` · [L96](https://github.com/egoist/grace/blob/master/std/yaml.grace#L96)

```grace
pub fn parse(s: str) -> YamlDoc
```

Parses YAML 1.2 string `s` into a zero-copy `YamlDoc` (RAII-freed on scope exit).

### `validate` · [L101](https://github.com/egoist/grace/blob/master/std/yaml.grace#L101)

```grace
pub fn validate(s: str) -> bool
```

Validates YAML 1.2 syntax.

### `to_json` · [L106](https://github.com/egoist/grace/blob/master/std/yaml.grace#L106)

```grace
pub fn to_json(s: str) -> str
```

Parses YAML `s` and converts it directly into compact RFC 8259 JSON.

### `builder` · [L111](https://github.com/egoist/grace/blob/master/std/yaml.grace#L111)

```grace
pub fn builder() -> YamlBuilder
```

Creates a new streaming `YamlBuilder` (RAII-freed on scope exit).

## Methods

### `YamlDoc.parse` · [L14](https://github.com/egoist/grace/blob/master/std/yaml.grace#L14)

```grace
pub fn parse(s: str) -> YamlDoc
```

Parses YAML 1.2 string `s` into a zero-copy flat-node `YamlDoc`.

### `YamlDoc.is_valid` · [L16](https://github.com/egoist/grace/blob/master/std/yaml.grace#L16)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if `s` parsed as valid YAML 1.2.

### `YamlDoc.root_kind` · [L18](https://github.com/egoist/grace/blob/master/std/yaml.grace#L18)

```grace
pub fn root_kind(self) -> i64
```

Returns root YAML value kind tag (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).

### `YamlDoc.len` · [L20](https://github.com/egoist/grace/blob/master/std/yaml.grace#L20)

```grace
pub fn len(self) -> i64
```

Returns number of top-level entries (mapping keys or sequence items).

### `YamlDoc.count_nodes` · [L22](https://github.com/egoist/grace/blob/master/std/yaml.grace#L22)

```grace
pub fn count_nodes(self) -> i64
```

Returns total number of parsed nodes in the document arena.

### `YamlDoc.has_key` · [L24](https://github.com/egoist/grace/blob/master/std/yaml.grace#L24)

```grace
pub fn has_key(self, key: str) -> bool
```

Returns `true` if the root mapping contains `key`.

### `YamlDoc.get_str` · [L26](https://github.com/egoist/grace/blob/master/std/yaml.grace#L26)

```grace
pub fn get_str(self, key: str) -> str
```

Returns unescaped string (or formatted scalar) for top-level `key`, or `""`.

### `YamlDoc.get_i64` · [L28](https://github.com/egoist/grace/blob/master/std/yaml.grace#L28)

```grace
pub fn get_i64(self, key: str) -> i64
```

Returns integer value for top-level `key` (or `0`).

### `YamlDoc.get_f64` · [L30](https://github.com/egoist/grace/blob/master/std/yaml.grace#L30)

```grace
pub fn get_f64(self, key: str) -> f64
```

Returns floating-point value for top-level `key` (or `0.0`).

### `YamlDoc.get_bool` · [L32](https://github.com/egoist/grace/blob/master/std/yaml.grace#L32)

```grace
pub fn get_bool(self, key: str) -> bool
```

Returns boolean value for top-level `key`.

### `YamlDoc.has_path` · [L34](https://github.com/egoist/grace/blob/master/std/yaml.grace#L34)

```grace
pub fn has_path(self, path: str) -> bool
```

Returns `true` if dotted/indexed path (e.g. `"spec.containers.0.image"`) exists.

### `YamlDoc.get_path` · [L36](https://github.com/egoist/grace/blob/master/std/yaml.grace#L36)

```grace
pub fn get_path(self, path: str) -> str
```

Resolves dotted/indexed path as a string, or `""`.

### `YamlDoc.get_path_i64` · [L38](https://github.com/egoist/grace/blob/master/std/yaml.grace#L38)

```grace
pub fn get_path_i64(self, path: str) -> i64
```

Resolves dotted/indexed path as an `i64`, or `0`.

### `YamlDoc.get_path_f64` · [L40](https://github.com/egoist/grace/blob/master/std/yaml.grace#L40)

```grace
pub fn get_path_f64(self, path: str) -> f64
```

Resolves dotted/indexed path as an `f64`, or `0.0`.

### `YamlDoc.get_path_bool` · [L42](https://github.com/egoist/grace/blob/master/std/yaml.grace#L42)

```grace
pub fn get_path_bool(self, path: str) -> bool
```

Resolves dotted/indexed path as a `bool`.

### `YamlDoc.path_len` · [L44](https://github.com/egoist/grace/blob/master/std/yaml.grace#L44)

```grace
pub fn path_len(self, path: str) -> i64
```

Returns number of children of the mapping or sequence at `path` (or `0`).

### `YamlDoc.path_kind` · [L46](https://github.com/egoist/grace/blob/master/std/yaml.grace#L46)

```grace
pub fn path_kind(self, path: str) -> i64
```

Returns value kind tag at `path`, or `-1`.

### `YamlDoc.at_i64` · [L48](https://github.com/egoist/grace/blob/master/std/yaml.grace#L48)

```grace
pub fn at_i64(self, idx: i64) -> i64
```

Returns integer element at index `idx` of a root YAML sequence.

### `YamlDoc.at_str` · [L50](https://github.com/egoist/grace/blob/master/std/yaml.grace#L50)

```grace
pub fn at_str(self, idx: i64) -> str
```

Returns string element at index `idx` of a root YAML sequence.

### `YamlDoc.keys` · [L52](https://github.com/egoist/grace/blob/master/std/yaml.grace#L52)

```grace
pub fn keys(self) -> StrVec
```

Returns top-level keys of a root YAML mapping as a `StrVec`.

### `YamlDoc.to_json` · [L54](https://github.com/egoist/grace/blob/master/std/yaml.grace#L54)

```grace
pub fn to_json(self) -> str
```

Transcodes the parsed YAML document into compact RFC 8259 JSON.

### `YamlBuilder.new` · [L62](https://github.com/egoist/grace/blob/master/std/yaml.grace#L62)

```grace
pub fn new() -> YamlBuilder
```

Creates a new empty `YamlBuilder`.

### `YamlBuilder.with_capacity` · [L64](https://github.com/egoist/grace/blob/master/std/yaml.grace#L64)

```grace
pub fn with_capacity(cap: i64) -> YamlBuilder
```

Creates a `YamlBuilder` pre-allocated with `cap` bytes.

### `YamlBuilder.begin_map` · [L66](https://github.com/egoist/grace/blob/master/std/yaml.grace#L66)

```grace
pub fn begin_map(mut self, key: str)
```

Opens a nested indented mapping block under `key:`.

### `YamlBuilder.end_map` · [L68](https://github.com/egoist/grace/blob/master/std/yaml.grace#L68)

```grace
pub fn end_map(mut self)
```

Closes the current indented mapping block.

### `YamlBuilder.begin_seq` · [L70](https://github.com/egoist/grace/blob/master/std/yaml.grace#L70)

```grace
pub fn begin_seq(mut self, key: str)
```

Opens a nested indented sequence block under `key:`.

### `YamlBuilder.end_seq` · [L72](https://github.com/egoist/grace/blob/master/std/yaml.grace#L72)

```grace
pub fn end_seq(mut self)
```

Closes the current indented sequence block.

### `YamlBuilder.kv_str` · [L74](https://github.com/egoist/grace/blob/master/std/yaml.grace#L74)

```grace
pub fn kv_str(mut self, k: str, v: str)
```

Emits `k: v` (quoting `v` automatically when YAML syntax requires it).

### `YamlBuilder.kv_i64` · [L76](https://github.com/egoist/grace/blob/master/std/yaml.grace#L76)

```grace
pub fn kv_i64(mut self, k: str, v: i64)
```

Emits `k: v` for integer `v`.

### `YamlBuilder.kv_f64` · [L78](https://github.com/egoist/grace/blob/master/std/yaml.grace#L78)

```grace
pub fn kv_f64(mut self, k: str, v: f64)
```

Emits `k: v` for floating-point `v`.

### `YamlBuilder.kv_bool` · [L80](https://github.com/egoist/grace/blob/master/std/yaml.grace#L80)

```grace
pub fn kv_bool(mut self, k: str, v: bool)
```

Emits `k: true|false`.

### `YamlBuilder.kv_null` · [L82](https://github.com/egoist/grace/blob/master/std/yaml.grace#L82)

```grace
pub fn kv_null(mut self, k: str)
```

Emits `k: null`.

### `YamlBuilder.item_str` · [L84](https://github.com/egoist/grace/blob/master/std/yaml.grace#L84)

```grace
pub fn item_str(mut self, v: str)
```

Emits `- v` sequence item.

### `YamlBuilder.item_i64` · [L86](https://github.com/egoist/grace/blob/master/std/yaml.grace#L86)

```grace
pub fn item_i64(mut self, v: i64)
```

Emits `- v` integer sequence item.

### `YamlBuilder.item_bool` · [L88](https://github.com/egoist/grace/blob/master/std/yaml.grace#L88)

```grace
pub fn item_bool(mut self, v: bool)
```

Emits `- true|false` boolean sequence item.

### `YamlBuilder.comment` · [L90](https://github.com/egoist/grace/blob/master/std/yaml.grace#L90)

```grace
pub fn comment(mut self, text: str)
```

Emits an indented `# text` comment line.

### `YamlBuilder.finish` · [L92](https://github.com/egoist/grace/blob/master/std/yaml.grace#L92)

```grace
pub fn finish(self) -> str
```

Returns the serialized YAML string.

