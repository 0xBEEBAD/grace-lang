# `io`

```grace
use io
```

Grace Capability-Gated I/O (`std.io`).

Provides standard stream writing (`print`, `println`, `eprint`, `eprintln`, `flush`)
and structured I/O error types (`IoKind`, `IoError`).

## Types & Structs

### `IoError`

```grace
pub struct IoError {
    pub kind: IoKind,
    pub path: str,
}
```

Structured host I/O error pairing an `IoKind` with the offending file path.

## Enums

### `IoKind`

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

### `print`

```grace
pub fn print(msg: str)
```

Writes `msg` to stdout without a trailing newline.

### `println`

```grace
pub fn println(msg: str)
```

Writes `msg` followed by `\n` to stdout.

### `eprintln`

```grace
pub fn eprintln(msg: str)
```

Writes `msg` followed by `\n` to stderr.

### `eprint`

```grace
pub fn eprint(msg: str)
```

Writes `msg` to stderr without a trailing newline.

### `flush`

```grace
pub fn flush()
```

Flushes buffered stdout.

