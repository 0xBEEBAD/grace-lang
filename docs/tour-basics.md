# 1. Values, Types & Control Flow

Grace syntax is concise and brace-delimited, with no mandatory semicolons and clean type inference inside function bodies.

## Bindings: `let` vs `var`

Bindings are immutable by default (`let`). Use `var` when a binding will be reassigned or mutated in place.

```grace
fn main() -> i64 {
    let answer: i64 = 42       // immutable
    let inferred = 1_000_000   // underscores allowed in numeric literals
    var count: i64 = 0         // mutable
    count += 1

    assert answer + count == 43
    assert inferred == 1000000
    0
}
```

Attempting to assign to a `let` binding or call a mutating method (like `v.push(1)`) on a `let` variable is rejected at compile time with `error[cannot_mutate_immutable]`.

## Primitive Types & Casts

| Type | Description |
|---|---|
| `i64`, `i32`, `i16`, `i8` | Signed integers (default integer literal is `i64`) |
| `u64`, `u32`, `u16`, `u8` | Unsigned integers |
| `f64`, `f32` | IEEE-754 floating point (`3.14`, `1.5e-3`) |
| `bool` | `true` / `false` |
| `str` | UTF-8 string with native `+`, `==`, `!=`, `<`, `>` and built-in methods |
| `char` | Unicode scalar value (`'a'`) |

Explicit numeric conversions use `as`:

```grace
fn main() -> i64 {
    let n: i64 = 7
    let ratio: f64 = (n as f64) / 2.0
    assert ratio > 3.4 && ratio < 3.6
    let truncated: i64 = ratio as i64
    assert truncated == 3
    0
}
```

## Strings, Interpolation & Coalesce (`??`)

Strings support direct concatenation (`+`), equality (`==`), rich methods (`.len()`, `.trim()`, `.split(...)`, `.contains(...)`, `.replace(...)`, `.starts_with(...)`, `.ends_with(...)`), and `$var` / `${expr}` interpolation. Escape a literal dollar sign with `$$`.

The `??` operator returns the right-hand fallback when the left-hand string is empty (or an integer expression is `0`):

```grace
use std.str
use std.sys

fn main() -> i64 {
    let lang = "Grace"
    let ver = 2026
    let banner = "Welcome to $lang ${ver + 1} (cost: $$0)"
    assert banner == "Welcome to Grace 2027 (cost: $0)"

    let env_port = sys.env("APP_PORT") ?? "8080"
    let parts = "fast,safe,native".split(",")
    assert parts.len() == 3
    assert parts.get(0) == "fast"
    assert env_port.len() > 0
    0
}
```

## Functions, `must`, and Guaranteed Tail Calls (`become`)

Every function declares explicit parameter and return types. Single-expression functions can use `= expr`, and the final expression in a block is its implicit return value.

- Mark a function `must fn` to make ignoring its return value a compile-time error (`error[unused_must]`).
- Use `become fn(...)` for guaranteed O(1)-stack tail calls compiled to LLVM `musttail call fastcc` — even in `--dev` builds.

```grace
fn double(x: i64) -> i64 = x * 2

must fn compute_checksum(x: i64) -> i64 {
    (x * 31) ^ 0x5A5A
}

fn tail_sum(n: i64, acc: i64) -> i64 {
    if n <= 0 { return acc }
    become tail_sum(n - 1, acc + n)
}

fn main() -> i64 {
    let c = compute_checksum(double(21))
    assert c != 0
    assert tail_sum(1_000_000, 0) == 500000500000
    0
}
```

## Control Flow: `if`, Loops & `match`

`if` is an expression. `for` iterates over half-open ranges (`0..n`), inclusive ranges (`0..=n`), or directly over collections (`Vec`, `StrVec`, `Bytes`, `str`, and array literals).

```grace
use std.str

fn classify(code: i64) -> str {
    match code {
        200 | 201 | 204 => "ok",
        300..=399 => "redirect",
        404 => "not_found",
        _ => "other",
    }
}

fn main() -> i64 {
    let status = if 10 > 5 { "high" } else { "low" }
    assert status == "high"
    assert classify(201) == "ok"
    assert classify(302) == "redirect"

    var sum: i64 = 0
    for i in 0..5 {
        sum += i
    }
    assert sum == 10

    var joined: str = ""
    for word in ["zero", "gc", "native"] {
        joined += word + "-"
    }
    assert joined == "zero-gc-native-"

    // String match and `is` pattern test
    let cmd = "build"
    let is_exec = cmd is "run" | "build"
    assert is_exec
    0
}
```

## Tuples & Destructuring

Return multiple values cleanly with stack tuples `(T1, T2, ...)` and destructure them with `let (a, b) = ...` or index fields with `.0`, `.1`:

```grace
fn divmod(a: i64, b: i64) -> (i64, i64, bool) {
    if b == 0 { return (0, 0, false) }
    (a / b, a % b, true)
}

fn main() -> i64 {
    let res = divmod(23, 5)
    assert res.0 == 4 && res.1 == 3 && res.2

    let (q, r, ok) = divmod(23, 5)
    assert ok && q == 4 && r == 3
    0
}
```

## First-Class Functions & Capturing Closures

Functions and inline closures (`|x| expr` or `|x: i64| { ... }`) are first-class values with type `fn(Args...) -> Ret`. Closures automatically capture enclosing variables (including `i64`, `str`, and handles such as `AtomicI64`).

```grace
fn apply(f: fn(i64) -> i64, x: i64) -> i64 {
    f(x)
}

fn main() -> i64 {
    let scale: i64 = 3
    let bias: i64 = 10
    let affine = |x: i64| x * scale + bias

    assert apply(affine, 5) == 25
    assert apply(|n: i64| n + 1, 41) == 42
    0
}
```
