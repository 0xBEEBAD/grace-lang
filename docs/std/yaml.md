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

### `YamlBuilder` · [L2788](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2788)

```grace
pub struct YamlBuilder {
    buf: Bytes,
    indent: i64,
}
```

Streaming YAML 1.2 block serializer with automatic indentation and safe quoting (RAII-freed at scope exit).

## Functions

### `parse` · [L2935](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2935)

```grace
pub fn parse(s: str) -> YamlDoc
```

Parses YAML 1.2 string `s` into a zero-copy `YamlDoc` (RAII-freed on scope exit).

### `validate` · [L2940](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2940)

```grace
pub fn validate(s: str) -> bool
```

Validates YAML 1.2 syntax.

### `to_json` · [L2946](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2946)

```grace
pub fn to_json(s: str) -> str
```

Parses YAML `s` and converts it directly into compact RFC 8259 JSON.

### `builder` · [L2952](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2952)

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

### `YamlDoc.is_valid` · [L2538](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2538)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if `s` parsed as valid YAML 1.2.

### `YamlDoc.root_kind` · [L2541](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2541)

```grace
pub fn root_kind(self) -> i64
```

Returns the kind tag of the root value (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).

### `YamlDoc.len` · [L2547](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2547)

```grace
pub fn len(self) -> i64
```

Returns the number of entries in a root mapping or elements in a root sequence.

### `YamlDoc.count_nodes` · [L2553](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2553)

```grace
pub fn count_nodes(self) -> i64
```

Returns total number of parsed nodes in the document arena.

### `YamlDoc.has_key` · [L2559](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2559)

```grace
pub fn has_key(self, key: str) -> bool
```

Returns `true` if the root mapping contains `key`.

### `YamlDoc.get_str` · [L2565](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2565)

```grace
pub fn get_str(self, key: str) -> str
```

Returns unescaped string (or formatted scalar) for top-level `key`, or `""`.

### `YamlDoc.get_i64` · [L2575](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2575)

```grace
pub fn get_i64(self, key: str) -> i64
```

Returns integer value for top-level `key` (or `0`).

### `YamlDoc.get_f64` · [L2588](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2588)

```grace
pub fn get_f64(self, key: str) -> f64
```

Returns floating-point value for top-level `key` (or `0.0`).

### `YamlDoc.get_bool` · [L2600](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2600)

```grace
pub fn get_bool(self, key: str) -> bool
```

Returns boolean value for top-level `key`.

### `YamlDoc.has_path` · [L2609](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2609)

```grace
pub fn has_path(self, path: str) -> bool
```

Returns `true` if dotted/indexed path (e.g. `"spec.containers.0.image"`) exists.

### `YamlDoc.get_path` · [L2614](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2614)

```grace
pub fn get_path(self, path: str) -> str
```

Resolves dotted/indexed path as a string, or `""`.

### `YamlDoc.get_path_i64` · [L2621](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2621)

```grace
pub fn get_path_i64(self, path: str) -> i64
```

Resolves dotted/indexed path as an `i64`, or `0`.

### `YamlDoc.get_path_f64` · [L2633](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2633)

```grace
pub fn get_path_f64(self, path: str) -> f64
```

Resolves dotted/indexed path as an `f64`, or `0.0`.

### `YamlDoc.get_path_bool` · [L2644](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2644)

```grace
pub fn get_path_bool(self, path: str) -> bool
```

Resolves dotted/indexed path as a `bool`.

### `YamlDoc.path_len` · [L2652](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2652)

```grace
pub fn path_len(self, path: str) -> i64
```

Returns number of children of the mapping or sequence at `path` (or `0`).

### `YamlDoc.path_kind` · [L2659](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2659)

```grace
pub fn path_kind(self, path: str) -> i64
```

Returns value kind tag at `path` (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).

### `YamlDoc.at_i64` · [L2666](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2666)

```grace
pub fn at_i64(self, idx: i64) -> i64
```

Returns integer element `idx` of a root YAML sequence (or `0`).

### `YamlDoc.at_str` · [L2679](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2679)

```grace
pub fn at_str(self, idx: i64) -> str
```

Returns string element `idx` of a root YAML sequence (or `""`).

### `YamlDoc.keys` · [L2687](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2687)

```grace
pub fn keys(self) -> StrVec
```

Returns top-level keys of the root mapping as a `StrVec`.

### `YamlDoc.to_json` · [L2713](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2713)

```grace
pub fn to_json(self) -> str
```

Transcodes the parsed YAML document into compact RFC 8259 JSON.

### `YamlBuilder.new` · [L2795](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2795)

```grace
pub fn new() -> YamlBuilder
```

Creates a new empty `YamlBuilder`.

### `YamlBuilder.with_capacity` · [L2800](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2800)

```grace
pub fn with_capacity(cap: i64) -> YamlBuilder
```

Creates a `YamlBuilder` pre-allocated with `cap` bytes.

### `YamlBuilder.begin_map` · [L2810](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2810)

```grace
pub fn begin_map(mut self, k: str)
```

Begins a nested block mapping under key `k` and increases indentation by 2 spaces.

### `YamlBuilder.end_map` · [L2819](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2819)

```grace
pub fn end_map(mut self)
```

Ends the current nested block mapping and decreases indentation by 2 spaces.

### `YamlBuilder.begin_seq` · [L2824](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2824)

```grace
pub fn begin_seq(mut self, k: str)
```

Begins a nested block sequence under key `k` and increases indentation by 2 spaces.

### `YamlBuilder.end_seq` · [L2833](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2833)

```grace
pub fn end_seq(mut self)
```

Ends the current nested block sequence and decreases indentation by 2 spaces.

### `YamlBuilder.kv_str` · [L2838](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2838)

```grace
pub fn kv_str(mut self, k: str, v: str)
```

Emits `k: v` with automatic YAML quoting when required.

### `YamlBuilder.kv_i64` · [L2848](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2848)

```grace
pub fn kv_i64(mut self, k: str, v: i64)
```

Emits `k: v` for integer `v`.

### `YamlBuilder.kv_f64` · [L2858](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2858)

```grace
pub fn kv_f64(mut self, k: str, v: f64)
```

Emits `k: v` for floating-point `v`.

### `YamlBuilder.kv_bool` · [L2868](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2868)

```grace
pub fn kv_bool(mut self, k: str, v: bool)
```

Emits `k: true|false`.

### `YamlBuilder.kv_null` · [L2881](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2881)

```grace
pub fn kv_null(mut self, k: str)
```

Emits `k: null`.

### `YamlBuilder.item_str` · [L2889](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2889)

```grace
pub fn item_str(mut self, v: str)
```

Emits a `- v` sequence string item.

### `YamlBuilder.item_i64` · [L2898](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2898)

```grace
pub fn item_i64(mut self, v: i64)
```

Emits a `- v` sequence integer item.

### `YamlBuilder.item_bool` · [L2907](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2907)

```grace
pub fn item_bool(mut self, v: bool)
```

Emits a `- true|false` sequence boolean item.

### `YamlBuilder.comment` · [L2919](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2919)

```grace
pub fn comment(mut self, text: str)
```

Emits a `# text` comment line at the current indentation level.

### `YamlBuilder.finish` · [L2929](https://github.com/egoist/grace/blob/master/std/yaml.grace#L2929)

```grace
pub fn finish(self) -> str
```

Returns the serialized YAML string.

