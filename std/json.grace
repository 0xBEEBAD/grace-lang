//! Grace High-Performance Flat-Tape JSON Parser & Serializer (`std.json`).
//!
//! Parses RFC 8259 JSON into a single contiguous flat tape (zero per-node `malloc`),
//! using SWAR 8-byte whitespace skipping and direct slice references.
//! `JsonDoc` is RAII-freed automatically at scope exit.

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
