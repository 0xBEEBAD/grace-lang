//! Grace High-Performance Flat-Tape JSON Parser & Serializer (`std.json`).
//!
//! Parses RFC 8259 JSON into a single contiguous flat tape (zero per-node `malloc`),
//! using SWAR 8-byte whitespace skipping and direct slice references.
//! `JsonDoc` is RAII-freed automatically at scope exit.

/// Validates strict RFC 8259 JSON syntax without allocating a DOM.
pub fn json_validate(s: str) -> bool {
    json.validate(s)
}

/// Parses `s` into a flat-tape `JsonDoc` handle (RAII-freed on scope exit).
pub fn json_parse(s: str) -> JsonDoc {
    JsonDoc.parse(s)
}

/// Minifies valid JSON `s` by stripping insignificant whitespace.
pub fn json_minify(s: str) -> str {
    json.minify(s)
}

/// Serializes a `Vec[i64]` directly into compact JSON `[a,b,c]`.
pub fn json_stringify_i64_vec(v: Vec[i64]) -> str {
    json.stringify_i64_vec(v)
}

/// Creates a new RFC 8259 streaming `JsonBuilder` (RAII-freed on scope exit).
pub fn json_builder() -> JsonBuilder {
    JsonBuilder.new()
}
