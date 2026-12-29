# `regex`

```grace
use regex
```

Grace Extended Regular Expressions (`std.regex`).

Compiled `Regex` objects are RAII-freed at scope exit, backed by POSIX ERE on
Linux/macOS and Grace's built-in ERE engine on Windows with zero external dependencies.

## Types & Structs

### `Regex`

```grace
pub struct Regex
```

Compiled extended regular expression (RAII-freed at scope exit).

## Functions

### `compile`

```grace
pub fn compile(pattern: str) -> Regex
```

Compiles an extended regular expression `pattern` (shorthand for `Regex.compile(pattern)`).

### `is_match`

```grace
pub fn is_match(pattern: str, s: str) -> bool
```

One-shot check: returns `true` if `pattern` matches anywhere in `s`.

### `find`

```grace
pub fn find(pattern: str, s: str) -> str
```

One-shot search: returns first substring matching `pattern` in `s`, or `""`.

### `replace_all`

```grace
pub fn replace_all(pattern: str, s: str, repl: str) -> str
```

One-shot replacement: replaces all non-overlapping matches of `pattern` in `s` with `repl`.

## Methods

### `Regex.compile`

```grace
pub fn compile(pattern: str) -> Regex
```

Compiles an extended regular expression `pattern`.

### `Regex.is_valid`

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if the pattern compiled cleanly with valid syntax.

### `Regex.is_match`

```grace
pub fn is_match(self, s: str) -> bool
```

Returns `true` if the regex matches anywhere inside `s`.

### `Regex.find`

```grace
pub fn find(self, s: str) -> str
```

Returns the first matched substring in `s`, or `""` if no match.

### `Regex.find_start`

```grace
pub fn find_start(self, s: str) -> i64
```

Returns the 0-based start byte offset of the first match, or `-1`.

### `Regex.find_end`

```grace
pub fn find_end(self, s: str) -> i64
```

Returns the exclusive end byte offset of the first match, or `-1`.

### `Regex.group`

```grace
pub fn group(self, s: str, idx: i64) -> str
```

Returns capture group `idx` (`0` = full match, `1..15` = parenthesized groups) from the first match.

### `Regex.find_all`

```grace
pub fn find_all(self, s: str) -> StrVec
```

Returns all non-overlapping matched substrings in `s` as a `StrVec`.

### `Regex.replace_all`

```grace
pub fn replace_all(self, s: str, repl: str) -> str
```

Replaces every non-overlapping match in `s` with `repl`.

