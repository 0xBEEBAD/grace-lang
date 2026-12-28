//! Grace POSIX Extended Regular Expressions (`std.regex`).
//!
//! Compiled `Regex` objects are RAII-freed at scope exit (`regfree`), with zero
//! external dependencies across Linux and macOS.

/// Compiles an extended POSIX regular expression `pattern`.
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
