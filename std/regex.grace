//! Grace Extended Regular Expressions (`std.regex`).
//!
//! Compiled `Regex` objects are RAII-freed at scope exit, backed by POSIX ERE on
//! Linux/macOS and Grace's built-in ERE engine on Windows with zero external dependencies.

/// Compiled extended regular expression (RAII-freed at scope exit).
pub struct Regex

impl Regex {
    /// Compiles an extended regular expression `pattern`.
    pub fn compile(pattern: str) -> Regex
    /// Returns `true` if the pattern compiled cleanly with valid syntax.
    pub fn is_valid(self) -> bool
    /// Returns `true` if the regex matches anywhere inside `s`.
    pub fn is_match(self, s: str) -> bool
    /// Returns the first matched substring in `s`, or `""` if no match.
    pub fn find(self, s: str) -> str
    /// Returns the 0-based start byte offset of the first match, or `-1`.
    pub fn find_start(self, s: str) -> i64
    /// Returns the exclusive end byte offset of the first match, or `-1`.
    pub fn find_end(self, s: str) -> i64
    /// Returns capture group `idx` (`0` = full match, `1..N` = parenthesized groups) from the first match.
    pub fn group(self, s: str, idx: i64) -> str
    /// Single-pass capture extraction returning `[g0, g1, ..., gN]` as a `StrVec`, or empty if no match.
    pub fn groups(self, s: str) -> StrVec
    /// Returns number of parenthesized capture groups in the pattern.
    pub fn group_count(self) -> i64
    /// Returns all non-overlapping matched substrings in `s` as a `StrVec`.
    pub fn find_all(self, s: str) -> StrVec
    /// Returns 0-based start byte offsets of all non-overlapping matches in `s`.
    pub fn find_all_starts(self, s: str) -> Vec[i64]
    /// Returns exclusive end byte offsets of all non-overlapping matches in `s`.
    pub fn find_all_ends(self, s: str) -> Vec[i64]
    /// Replaces every non-overlapping match in `s` with `repl`.
    pub fn replace_all(self, s: str, repl: str) -> str
    /// Splits `s` by every non-overlapping match of this regex into a `StrVec`.
    pub fn split(self, s: str) -> StrVec
}

/// Compiles an extended regular expression `pattern` (shorthand for `Regex.compile(pattern)`).
pub fn compile(pattern: str) -> Regex {
    Regex.compile(pattern)
}

/// One-shot check: returns `true` if `pattern` matches anywhere in `s`.
pub fn is_match(pattern: str, s: str) -> bool {
    __rt.regex_is_match(pattern, s)
}

/// One-shot search: returns first substring matching `pattern` in `s`, or `""`.
pub fn find(pattern: str, s: str) -> str {
    __rt.regex_find(pattern, s)
}

/// One-shot replacement: replaces all non-overlapping matches of `pattern` in `s` with `repl`.
pub fn replace_all(pattern: str, s: str, repl: str) -> str {
    __rt.regex_replace_all(pattern, s, repl)
}
