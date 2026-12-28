//! Grace Zero-Copy SIMD YAML 1.2 Parser & Serializer (`std.yaml`).
//!
//! Parses YAML 1.2 Core Schema (block & flow mappings/sequences, literal `|` and
//! folded `>` block scalars, anchors `&a`, aliases `*a`, merge keys `<<:`) into
//! a 16-byte/node flat arena with zero per-node `malloc`, zero string copying,
//! and AVX2/SSE2 + ARM64 NEON scanning.
//! `YamlDoc` and `YamlBuilder` are RAII-freed automatically at scope exit.

/// Parsed zero-copy 16-byte flat-node YAML 1.2 document (RAII-freed at scope exit).
pub struct YamlDoc

impl YamlDoc {
    /// Parses YAML 1.2 string `s` into a zero-copy flat-node `YamlDoc`.
    pub fn parse(s: str) -> YamlDoc
    /// Returns `true` if `s` parsed as valid YAML 1.2.
    pub fn is_valid(self) -> bool
    /// Returns root YAML value kind tag (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).
    pub fn root_kind(self) -> i64
    /// Returns number of top-level entries (mapping keys or sequence items).
    pub fn len(self) -> i64
    /// Returns total number of parsed nodes in the document arena.
    pub fn count_nodes(self) -> i64
    /// Returns `true` if the root mapping contains `key`.
    pub fn has_key(self, key: str) -> bool
    /// Returns unescaped string (or formatted scalar) for top-level `key`, or `""`.
    pub fn get_str(self, key: str) -> str
    /// Returns integer value for top-level `key` (or `0`).
    pub fn get_i64(self, key: str) -> i64
    /// Returns floating-point value for top-level `key` (or `0.0`).
    pub fn get_f64(self, key: str) -> f64
    /// Returns boolean value for top-level `key`.
    pub fn get_bool(self, key: str) -> bool
    /// Returns `true` if dotted/indexed path (e.g. `"spec.containers.0.image"`) exists.
    pub fn has_path(self, path: str) -> bool
    /// Resolves dotted/indexed path as a string, or `""`.
    pub fn get_path(self, path: str) -> str
    /// Resolves dotted/indexed path as an `i64`, or `0`.
    pub fn get_path_i64(self, path: str) -> i64
    /// Resolves dotted/indexed path as an `f64`, or `0.0`.
    pub fn get_path_f64(self, path: str) -> f64
    /// Resolves dotted/indexed path as a `bool`.
    pub fn get_path_bool(self, path: str) -> bool
    /// Returns number of children of the mapping or sequence at `path` (or `0`).
    pub fn path_len(self, path: str) -> i64
    /// Returns value kind tag at `path`, or `-1`.
    pub fn path_kind(self, path: str) -> i64
    /// Returns integer element at index `idx` of a root YAML sequence.
    pub fn at_i64(self, idx: i64) -> i64
    /// Returns string element at index `idx` of a root YAML sequence.
    pub fn at_str(self, idx: i64) -> str
    /// Returns top-level keys of a root YAML mapping as a `StrVec`.
    pub fn keys(self) -> StrVec
    /// Transcodes the parsed YAML document into compact RFC 8259 JSON.
    pub fn to_json(self) -> str
}

/// Streaming YAML 1.2 serializer with automatic quoting and indentation (RAII-freed at scope exit).
pub struct YamlBuilder

impl YamlBuilder {
    /// Creates a new empty `YamlBuilder`.
    pub fn new() -> YamlBuilder
    /// Creates a `YamlBuilder` pre-allocated with `cap` bytes.
    pub fn with_capacity(cap: i64) -> YamlBuilder
    /// Opens a nested indented mapping block under `key:`.
    pub fn begin_map(mut self, key: str)
    /// Closes the current indented mapping block.
    pub fn end_map(mut self)
    /// Opens a nested indented sequence block under `key:`.
    pub fn begin_seq(mut self, key: str)
    /// Closes the current indented sequence block.
    pub fn end_seq(mut self)
    /// Emits `k: v` (quoting `v` automatically when YAML syntax requires it).
    pub fn kv_str(mut self, k: str, v: str)
    /// Emits `k: v` for integer `v`.
    pub fn kv_i64(mut self, k: str, v: i64)
    /// Emits `k: v` for floating-point `v`.
    pub fn kv_f64(mut self, k: str, v: f64)
    /// Emits `k: true|false`.
    pub fn kv_bool(mut self, k: str, v: bool)
    /// Emits `k: null`.
    pub fn kv_null(mut self, k: str)
    /// Emits `- v` sequence item.
    pub fn item_str(mut self, v: str)
    /// Emits `- v` integer sequence item.
    pub fn item_i64(mut self, v: i64)
    /// Emits `- true|false` boolean sequence item.
    pub fn item_bool(mut self, v: bool)
    /// Emits an indented `# text` comment line.
    pub fn comment(mut self, text: str)
    /// Returns the serialized YAML string.
    pub fn finish(self) -> str
}

/// Parses YAML 1.2 string `s` into a zero-copy `YamlDoc` (RAII-freed on scope exit).
pub fn parse(s: str) -> YamlDoc {
    __rt.yaml_parse(s)
}

/// Validates YAML 1.2 syntax.
pub fn validate(s: str) -> bool {
    __rt.yaml_validate(s)
}

/// Parses YAML `s` and converts it directly into compact RFC 8259 JSON.
pub fn to_json(s: str) -> str {
    __rt.yaml_str_to_json(s)
}

/// Creates a new streaming `YamlBuilder` (RAII-freed on scope exit).
pub fn builder() -> YamlBuilder {
    YamlBuilder.new()
}
