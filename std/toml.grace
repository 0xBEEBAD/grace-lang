//! Grace Zero-Copy SIMD TOML v1.0.0 Parser & Serializer (`std.toml`).
//!
//! Parses strict TOML v1.0.0 into a 16-byte/node flat arena (4 nodes per cache line,
//! zero per-node `malloc`, zero string copying, AVX2/SSE2 + ARM64 NEON lexing, and
//! lazy O(1) indexing for large tables).
//! `TomlDoc` and `TomlBuilder` are RAII-freed automatically at scope exit.

/// Parsed zero-copy 16-byte flat-node TOML v1.0.0 document (RAII-freed at scope exit).
pub struct TomlDoc

impl TomlDoc {
    /// Parses TOML string `s` into a zero-copy flat-node `TomlDoc`.
    pub fn parse(s: str) -> TomlDoc
    /// Returns `true` if `s` parsed as valid TOML v1.0.0.
    pub fn is_valid(self) -> bool
    /// Returns the number of top-level keys/tables in the document.
    pub fn len(self) -> i64
    /// Returns total number of parsed nodes in the document arena.
    pub fn count_nodes(self) -> i64
    /// Returns `true` if the root table contains `key`.
    pub fn has_key(self, key: str) -> bool
    /// Returns unescaped string (or formatted scalar/datetime) for top-level `key`, or `""`.
    pub fn get_str(self, key: str) -> str
    /// Returns integer value for top-level `key` (or `0`).
    pub fn get_i64(self, key: str) -> i64
    /// Returns floating-point value for top-level `key` (or `0.0`).
    pub fn get_f64(self, key: str) -> f64
    /// Returns boolean value for top-level `key`.
    pub fn get_bool(self, key: str) -> bool
    /// Returns `true` if dotted/indexed path (e.g. `"database.ports.0"`) exists.
    pub fn has_path(self, path: str) -> bool
    /// Resolves dotted/indexed path (e.g. `"products.1.name"`) as a string, or `""`.
    pub fn get_path(self, path: str) -> str
    /// Resolves dotted/indexed path as an `i64`, or `0`.
    pub fn get_path_i64(self, path: str) -> i64
    /// Resolves dotted/indexed path as an `f64`, or `0.0`.
    pub fn get_path_f64(self, path: str) -> f64
    /// Resolves dotted/indexed path as a `bool`.
    pub fn get_path_bool(self, path: str) -> bool
    /// Returns number of children of the table or array at `path` (or `0`).
    pub fn path_len(self, path: str) -> i64
    /// Returns value kind tag at `path` (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 6=datetime, 7=array, 8=table`, or `-1`).
    pub fn path_kind(self, path: str) -> i64
    /// Returns top-level keys of the root table as a `StrVec`.
    pub fn keys(self) -> StrVec
    /// Transcodes the parsed TOML document into compact RFC 8259 JSON.
    pub fn to_json(self) -> str
}

/// Streaming TOML v1.0.0 serializer with automatic key quoting and string escaping (RAII-freed at scope exit).
pub struct TomlBuilder

impl TomlBuilder {
    /// Creates a new empty `TomlBuilder`.
    pub fn new() -> TomlBuilder
    /// Creates a `TomlBuilder` pre-allocated with `cap` bytes.
    pub fn with_capacity(cap: i64) -> TomlBuilder
    /// Emits a `[name]` table header.
    pub fn table(mut self, name: str)
    /// Emits a `[[name]]` array-of-tables header.
    pub fn array_table(mut self, name: str)
    /// Emits `k = "v"` with TOML escaping.
    pub fn kv_str(mut self, k: str, v: str)
    /// Emits `k = v` for integer `v`.
    pub fn kv_i64(mut self, k: str, v: i64)
    /// Emits `k = v` for floating-point `v`.
    pub fn kv_f64(mut self, k: str, v: f64)
    /// Emits `k = true|false`.
    pub fn kv_bool(mut self, k: str, v: bool)
    /// Emits `k = [a, b, c]` from a `Vec[i64]`.
    pub fn kv_i64_array(mut self, k: str, v: Vec[i64])
    /// Emits `k = ["a", "b"]` from a `StrVec`.
    pub fn kv_str_array(mut self, k: str, v: StrVec)
    /// Emits a `# text` comment line.
    pub fn comment(mut self, text: str)
    /// Emits a blank separator line.
    pub fn blank(mut self)
    /// Returns the serialized TOML string.
    pub fn finish(self) -> str
}

/// Parses TOML string `s` into a zero-copy `TomlDoc` (RAII-freed on scope exit).
pub fn parse(s: str) -> TomlDoc {
    __rt.toml_parse(s)
}

/// Validates strict TOML v1.0.0 syntax.
pub fn validate(s: str) -> bool {
    __rt.toml_validate(s)
}

/// Parses TOML `s` and converts it directly into compact RFC 8259 JSON.
pub fn to_json(s: str) -> str {
    __rt.toml_str_to_json(s)
}

/// Creates a new streaming `TomlBuilder` (RAII-freed on scope exit).
pub fn builder() -> TomlBuilder {
    TomlBuilder.new()
}
