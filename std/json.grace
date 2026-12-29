//! Grace High-Performance Flat-Tape JSON Parser & Serializer (`std.json`).
//!
//! Parses RFC 8259 JSON into a single contiguous flat tape (zero per-node `malloc`),
//! using SWAR 8-byte whitespace skipping and direct slice references.
//! `JsonDoc` and `JsonBuilder` are RAII-freed automatically at scope exit.

/// Parsed flat-tape RFC 8259 JSON document (RAII-freed at scope exit).
pub struct JsonDoc

impl JsonDoc {
    /// Parses JSON string `s` into a flat-tape `JsonDoc`.
    pub fn parse(s: str) -> JsonDoc
    /// Returns `true` if `s` parsed as valid RFC 8259 JSON.
    pub fn is_valid(self) -> bool
    /// Returns root JSON value kind tag.
    pub fn root_kind(self) -> i64
    /// Returns number of top-level elements (object keys or array items).
    pub fn len(self) -> i64
    /// Returns total number of parsed tape nodes.
    pub fn count_nodes(self) -> i64
    /// Returns integer value for top-level object key `key` (or `0`).
    pub fn get_i64(self, key: str) -> i64
    /// Returns floating-point value for top-level object key `key` (or `0.0`).
    pub fn get_f64(self, key: str) -> f64
    /// Returns boolean value for top-level object key `key`.
    pub fn get_bool(self, key: str) -> bool
    /// Returns unescaped string value for top-level object key `key` (or `""`).
    pub fn get_str(self, key: str) -> str
    /// Returns `true` if top-level object contains `key`.
    pub fn has_key(self, key: str) -> bool
    /// Resolves dot/index path (e.g. `"user.tags.0"`) as a string, or `""`.
    pub fn get_path(self, path: str) -> str
    /// Resolves dot/index path as an `i64`, or `0`.
    pub fn get_path_i64(self, path: str) -> i64
    /// Returns integer element at index `idx` of a root JSON array.
    pub fn at_i64(self, idx: i64) -> i64
    /// Returns floating-point element at index `idx` of a root JSON array.
    pub fn at_f64(self, idx: i64) -> f64
    /// Returns boolean element at index `idx` of a root JSON array.
    pub fn at_bool(self, idx: i64) -> bool
    /// Returns string element at index `idx` of a root JSON array.
    pub fn at_str(self, idx: i64) -> str
}

/// Streaming RFC 8259 JSON serializer with automatic string escaping (RAII-freed at scope exit).
pub struct JsonBuilder

impl JsonBuilder {
    /// Creates a new empty `JsonBuilder`.
    pub fn new() -> JsonBuilder
    /// Creates a `JsonBuilder` pre-allocated with `cap` bytes.
    pub fn with_capacity(cap: i64) -> JsonBuilder
    /// Opens a JSON object `{`.
    pub fn begin_obj(mut self)
    /// Closes the current JSON object `}`.
    pub fn end_obj(mut self)
    /// Opens a JSON array `[`.
    pub fn begin_arr(mut self)
    /// Closes the current JSON array `]`.
    pub fn end_arr(mut self)
    /// Writes an object key `"k":` before a nested value (`begin_obj` / `begin_arr`).
    pub fn key(mut self, k: str)
    /// Writes `"k":"v"` (escaping `v` per RFC 8259).
    pub fn kv_str(mut self, k: str, v: str)
    /// Writes `"k":v` for integer `v`.
    pub fn kv_i64(mut self, k: str, v: i64)
    /// Writes `"k":v` for floating-point `v`.
    pub fn kv_f64(mut self, k: str, v: f64)
    /// Writes `"k":true|false`.
    pub fn kv_bool(mut self, k: str, v: bool)
    /// Writes `"k":null`.
    pub fn kv_null(mut self, k: str)
    /// Writes `"k":<raw_json>` verbatim without escaping.
    pub fn kv_raw(mut self, k: str, raw_json: str)
    /// Appends an escaped string value to the current JSON array.
    pub fn push_str(mut self, v: str)
    /// Appends an integer value to the current JSON array.
    pub fn push_i64(mut self, v: i64)
    /// Appends a floating-point value to the current JSON array.
    pub fn push_f64(mut self, v: f64)
    /// Appends a boolean value to the current JSON array.
    pub fn push_bool(mut self, v: bool)
    /// Appends `null` to the current JSON array.
    pub fn push_null(mut self)
    /// Appends `<raw_json>` verbatim to the current JSON array.
    pub fn push_raw(mut self, raw_json: str)
    /// Returns the serialized JSON string.
    pub fn finish(self) -> str
}

/// Validates strict RFC 8259 JSON syntax without allocating a DOM.
pub fn validate(s: str) -> bool {
    __rt.json_validate(s)
}

/// Parses `s` into a flat-tape `JsonDoc` handle (RAII-freed on scope exit).
pub fn parse(s: str) -> JsonDoc {
    __rt.json_parse(s)
}

/// Minifies valid JSON `s` by stripping insignificant whitespace.
pub fn minify(s: str) -> str {
    __rt.json_minify(s)
}

/// Serializes a `Vec[i64]` directly into compact JSON `[a,b,c]`.
pub fn stringify_i64_vec(v: Vec[i64]) -> str {
    __rt.json_stringify_i64_vec(v)
}

/// Creates a new RFC 8259 streaming `JsonBuilder` (RAII-freed on scope exit).
pub fn builder() -> JsonBuilder {
    JsonBuilder.new()
}
