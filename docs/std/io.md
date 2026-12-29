# `std.io`

```grace
use std.io
```

Grace Capability-Gated I/O (`std.io`).

Provides standard stream writing (`print`, `println`, `eprint`, `eprintln`, `flush`)
and structured I/O error types (`IoKind`, `IoError`).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/io.grace)

## Types & Structs

### `IoError` · [L16](https://github.com/egoist/grace/blob/master/std/io.grace#L16)

```grace
pub struct IoError {
    pub kind: IoKind,
    pub path: str,
}
```

Structured host I/O error pairing an `IoKind` with the offending file path.

## Enums

### `IoKind` · [L7](https://github.com/egoist/grace/blob/master/std/io.grace#L7)

```grace
pub enum IoKind {
    NotFound,
    PermissionDenied,
    InvalidInput,
    UnexpectedEof,
    Other,
}
```

Categorized host I/O error kind.

## Functions

### `print` · [L22](https://github.com/egoist/grace/blob/master/std/io.grace#L22)

```grace
pub fn print(msg: str)
```

Writes `msg` to stdout without a trailing newline.

### `println` · [L27](https://github.com/egoist/grace/blob/master/std/io.grace#L27)

```grace
pub fn println(msg: str)
```

Writes `msg` followed by `\n` to stdout.

### `eprintln` · [L32](https://github.com/egoist/grace/blob/master/std/io.grace#L32)

```grace
pub fn eprintln(msg: str)
```

Writes `msg` followed by `\n` to stderr.

### `eprint` · [L37](https://github.com/egoist/grace/blob/master/std/io.grace#L37)

```grace
pub fn eprint(msg: str)
```

Writes `msg` to stderr without a trailing newline.

### `flush` · [L42](https://github.com/egoist/grace/blob/master/std/io.grace#L42)

```grace
pub fn flush()
```

Flushes buffered stdout.

