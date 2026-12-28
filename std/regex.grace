//! Grace POSIX Extended Regular Expressions (`std.regex`).
//!
//! Compiled `Regex` objects are RAII-freed at scope exit (`regfree`), with zero
//! external dependencies across Linux and macOS.

/// Compiles an extended POSIX regular expression `pattern`.
pub fn regex_compile(pattern: str) -> Regex {
    Regex.compile(pattern)
}

/// One-shot check: returns `true` if `pattern` matches anywhere in `s`.
pub fn regex_is_match(pattern: str, s: str) -> bool {
    regex.is_match(pattern, s)
}

/// One-shot search: returns first substring matching `pattern` in `s`, or `""`.
pub fn regex_find(pattern: str, s: str) -> str {
    regex.find(pattern, s)
}

/// One-shot replacement: replaces all non-overlapping matches of `pattern` in `s` with `repl`.
pub fn regex_replace_all(pattern: str, s: str, repl: str) -> str {
    regex.replace_all(pattern, s, repl)
}
