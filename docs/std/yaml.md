# `std.yaml`

```grace
use std.yaml
```

Grace Pure-Grace Zero-Copy SIMD YAML 1.2 Parser & Serializer (`std.yaml`).

100% pure Grace — zero C YAML runtime, zero per-node `malloc`, zero input copying:
- Compact 16-byte flat-node arena (`CfgNode`, 4 nodes per 64-byte cache line)
- Portable 256-bit `u8x32` hardware SIMD lexing (AVX2 on x86-64, NEON on ARM64)
- YAML 1.2 Core Schema scalar typing (null/`~`, bool, dec/hex/oct int, float/`.inf`/`.nan`, strings)
- Full block mappings & sequences, compact nesting (`- key: val`, `- - x`), flow `{...}` / `[...]`,
  literal (`|`, `|-`, `|+`) & folded (`>`, `>-`, `>+`) block scalars, anchors (`&a`), aliases (`*a`),
  merge keys (`<<:`), and multi-document markers (`---` / `...`)
- Lazy last-wins open-addressed hash index (0 B overhead for tables <= 16 keys; O(1) lookup for huge maps)
- Compact RFC 8259 JSON transcoder & streaming `YamlBuilder`
- `YamlDoc` and `YamlBuilder` are RAII-freed automatically at scope exit.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/yaml.grace)

## Types & Structs

### `YamlDoc` · [L1860](https://github.com/egoist/grace/blob/master/std/yaml.grace#L1860)

```grace
pub struct YamlDoc {
    src: str,
    src_len: i64,
    nodes: Vec[CfgNode],
    nums: Vec,
    arena: Bytes,
    ht: Vec,
    valid: i64,
}
```

Parsed zero-copy 16-byte flat-node YAML 1.2 document (RAII-freed at scope exit).

### `YamlBuilder` · [L2754](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2754)

```grace
pub struct YamlBuilder {
    buf: Bytes,
    indent: i64,
}
```

Streaming YAML 1.2 block serializer with automatic indentation and safe quoting (RAII-freed at scope exit).

## Functions

### `parse` · [L2900](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2900)

```grace
pub fn parse(s: str) -> YamlDoc
```

Parses YAML 1.2 string `s` into a zero-copy `YamlDoc` (RAII-freed on scope exit).

### `validate` · [L2905](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2905)

```grace
pub fn validate(s: str) -> bool
```

Validates YAML 1.2 syntax.

### `to_json` · [L2911](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2911)

```grace
pub fn to_json(s: str) -> str
```

Parses YAML `s` and converts it directly into compact RFC 8259 JSON.

### `builder` · [L2917](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2917)

```grace
pub fn builder() -> YamlBuilder
```

Creates a new streaming `YamlBuilder` (RAII-freed on scope exit).

## Methods

### `YamlDoc.parse` · [L1873](https://github.com/egoist/grace/blob/master/std/yaml.grace#L1873)

```grace
pub fn parse(s: str) -> YamlDoc
```

Parses YAML 1.2 string `s` into a zero-copy flat-node `YamlDoc`.

### `YamlDoc.is_valid` · [L2506](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2506)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if `s` parsed as valid YAML 1.2.

### `YamlDoc.root_kind` · [L2509](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2509)

```grace
pub fn root_kind(self) -> i64
```

Returns the kind tag of the root value (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).

### `YamlDoc.len` · [L2515](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2515)

```grace
pub fn len(self) -> i64
```

Returns the number of entries in a root mapping or elements in a root sequence.

### `YamlDoc.count_nodes` · [L2521](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2521)

```grace
pub fn count_nodes(self) -> i64
```

Returns total number of parsed nodes in the document arena.

### `YamlDoc.has_key` · [L2527](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2527)

```grace
pub fn has_key(self, key: str) -> bool
```

Returns `true` if the root mapping contains `key`.

### `YamlDoc.get_str` · [L2533](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2533)

```grace
pub fn get_str(self, key: str) -> str
```

Returns unescaped string (or formatted scalar) for top-level `key`, or `""`.

### `YamlDoc.get_i64` · [L2543](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2543)

```grace
pub fn get_i64(self, key: str) -> i64
```

Returns integer value for top-level `key` (or `0`).

### `YamlDoc.get_f64` · [L2556](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2556)

```grace
pub fn get_f64(self, key: str) -> f64
```

Returns floating-point value for top-level `key` (or `0.0`).

### `YamlDoc.get_bool` · [L2568](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2568)

```grace
pub fn get_bool(self, key: str) -> bool
```

Returns boolean value for top-level `key`.

### `YamlDoc.has_path` · [L2577](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2577)

```grace
pub fn has_path(self, path: str) -> bool
```

Returns `true` if dotted/indexed path (e.g. `"spec.containers.0.image"`) exists.

### `YamlDoc.get_path` · [L2582](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2582)

```grace
pub fn get_path(self, path: str) -> str
```

Resolves dotted/indexed path as a string, or `""`.

### `YamlDoc.get_path_i64` · [L2589](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2589)

```grace
pub fn get_path_i64(self, path: str) -> i64
```

Resolves dotted/indexed path as an `i64`, or `0`.

### `YamlDoc.get_path_f64` · [L2601](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2601)

```grace
pub fn get_path_f64(self, path: str) -> f64
```

Resolves dotted/indexed path as an `f64`, or `0.0`.

### `YamlDoc.get_path_bool` · [L2612](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2612)

```grace
pub fn get_path_bool(self, path: str) -> bool
```

Resolves dotted/indexed path as a `bool`.

### `YamlDoc.path_len` · [L2620](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2620)

```grace
pub fn path_len(self, path: str) -> i64
```

Returns number of children of the mapping or sequence at `path` (or `0`).

### `YamlDoc.path_kind` · [L2627](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2627)

```grace
pub fn path_kind(self, path: str) -> i64
```

Returns value kind tag at `path` (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).

### `YamlDoc.at_i64` · [L2634](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2634)

```grace
pub fn at_i64(self, idx: i64) -> i64
```

Returns integer element `idx` of a root YAML sequence (or `0`).

### `YamlDoc.at_str` · [L2647](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2647)

```grace
pub fn at_str(self, idx: i64) -> str
```

Returns string element `idx` of a root YAML sequence (or `""`).

### `YamlDoc.keys` · [L2655](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2655)

```grace
pub fn keys(self) -> StrVec
```

Returns top-level keys of the root mapping as a `StrVec`.

### `YamlDoc.to_json` · [L2681](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2681)

```grace
pub fn to_json(self) -> str
```

Transcodes the parsed YAML document into compact RFC 8259 JSON.

### `YamlBuilder.new` · [L2761](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2761)

```grace
pub fn new() -> YamlBuilder
```

Creates a new empty `YamlBuilder`.

### `YamlBuilder.with_capacity` · [L2766](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2766)

```grace
pub fn with_capacity(cap: i64) -> YamlBuilder
```

Creates a `YamlBuilder` pre-allocated with `cap` bytes.

### `YamlBuilder.begin_map` · [L2776](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2776)

```grace
pub fn begin_map(mut self, k: str)
```

Begins a nested block mapping under key `k` and increases indentation by 2 spaces.

### `YamlBuilder.end_map` · [L2785](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2785)

```grace
pub fn end_map(mut self)
```

Ends the current nested block mapping and decreases indentation by 2 spaces.

### `YamlBuilder.begin_seq` · [L2790](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2790)

```grace
pub fn begin_seq(mut self, k: str)
```

Begins a nested block sequence under key `k` and increases indentation by 2 spaces.

### `YamlBuilder.end_seq` · [L2799](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2799)

```grace
pub fn end_seq(mut self)
```

Ends the current nested block sequence and decreases indentation by 2 spaces.

### `YamlBuilder.kv_str` · [L2804](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2804)

```grace
pub fn kv_str(mut self, k: str, v: str)
```

Emits `k: v` with automatic YAML quoting when required.

### `YamlBuilder.kv_i64` · [L2814](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2814)

```grace
pub fn kv_i64(mut self, k: str, v: i64)
```

Emits `k: v` for integer `v`.

### `YamlBuilder.kv_f64` · [L2824](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2824)

```grace
pub fn kv_f64(mut self, k: str, v: f64)
```

Emits `k: v` for floating-point `v`.

### `YamlBuilder.kv_bool` · [L2834](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2834)

```grace
pub fn kv_bool(mut self, k: str, v: bool)
```

Emits `k: true|false`.

### `YamlBuilder.kv_null` · [L2847](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2847)

```grace
pub fn kv_null(mut self, k: str)
```

Emits `k: null`.

### `YamlBuilder.item_str` · [L2855](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2855)

```grace
pub fn item_str(mut self, v: str)
```

Emits a `- v` sequence string item.

### `YamlBuilder.item_i64` · [L2864](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2864)

```grace
pub fn item_i64(mut self, v: i64)
```

Emits a `- v` sequence integer item.

### `YamlBuilder.item_bool` · [L2873](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2873)

```grace
pub fn item_bool(mut self, v: bool)
```

Emits a `- true|false` sequence boolean item.

### `YamlBuilder.comment` · [L2885](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2885)

```grace
pub fn comment(mut self, text: str)
```

Emits a `# text` comment line at the current indentation level.

### `YamlBuilder.finish` · [L2894](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2894)

```grace
pub fn finish(self) -> str
```

Returns the serialized YAML string.

