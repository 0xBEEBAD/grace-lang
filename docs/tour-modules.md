# 5. Modules, Imports & Prelude

Every `.grace` file is its own isolated namespace. Nothing leaks into global scope unless you explicitly import it, and top-level items are **private by default** unless marked `pub`.

## File-to-Module Mapping

Module paths map directly to filesystem paths relative to the project root (or to the embedded 24-module `std.*` standard library):

| Import Path | Source File |
|---|---|
| `use std.fs` | Embedded `std/fs.grace` |
| `use std.collections` | Embedded `std/collections.grace` |
| `use app.routes` | `app/routes.grace` |
| `use app.models.user` | `app/models/user.grace` |

## Visibility (`pub`)

Only items prefixed with `pub` (`pub fn`, `pub struct`, `pub enum`, `pub const`, `pub static`, `pub effect`, `pub trait`) can be imported or accessed from another module. Accessing a private item fails at compile time with `error[private_item]`.

```grace
// math_utils.grace
fn internal_step(x: i64) -> i64 { x + 1 }   // private to math_utils

pub const DEFAULT_LIMIT: i64 = 100          // exported

pub struct Counter {
    pub value: i64,
}

impl Counter {
    pub fn new(start: i64) -> Counter {
        Counter { value: start }
    }
    pub fn next(mut self) -> i64 {
        self.value = internal_step(self.value)
        self.value
    }
}
```

## All 5 Import Forms

Grace supports every clean import style — and every form works identically for functions, constants, user structs/enums, and stdlib runtime types:

```grace
// 1. Module alias (default: last segment) -> call via `fs.read_text(...)`, `cli.Cli.new(...)`
use std.fs
use std.cli

// 2. Custom module alias -> call via `c.Dict.new()`
use std.collections as c

// 3. Selective item import -> call `HashMap.new()`, `Regex.compile(...)`, `gcd(...)` directly
use std.collections.{HashMap}
use std.regex.{Regex}
use std.math.{gcd}

// 4. Aliased selective import -> avoid collisions cleanly in both expressions and types!
use std.cli.{Cli as MyCli}
use std.math.{abs as math_abs}

// 5. Wildcard import (use sparingly, e.g. cohesive internal packages)
use std.str.*
```

Here is a complete runnable example exercising module-qualified, selective, and aliased imports together:

```grace
use std.cli
use std.cli.{Cli as ArgParser}
use std.collections as col
use std.collections.{HashMap}
use std.math.{gcd}

fn count_positionals(p: ArgParser) -> i64 {
    p.pos_count()
}

fn main() -> i64 {
    // Module-qualified type & constructor
    var dict: col.Dict = col.Dict.new()
    dict.set("mode", "strict")
    assert dict.get("mode") == "strict"

    // Selective import
    var scores = HashMap.new()
    scores.insert(1, 99)
    assert scores.get_or(1, 0) == 99

    // Aliased import in both constructor and function parameter type
    var parser = ArgParser.new("demo", "0.2.6", "Import demo")
    var args = StrVec.new()
    args.push("run")
    assert parser.parse_args(args)
    assert count_positionals(parser) == 1

    // Qualified module call alongside selective math function
    var q: cli.Cli = cli.Cli.new("q", "1.0", "qualified")
    assert q.pos_count() == 0
    assert gcd(18, 24) == 6
    0
}
```

## Prelude vs Explicit `std.*` Imports

Only the tiny core [std.prelude](../std/prelude.html) is ambiently available without a `use` statement:

- **Core prelude types**: `Vec`, `Bytes`, `StrVec`, `StringBuilder`, `Arena`
- **Built-in stdout/stderr printers**: `println`, `print`, `eprintln`, `eprint`
- **Core runtime namespaces**: `Clock`, `task`, `sim`

Every other standard library type belongs strictly to its owning `std.*` module and **must be imported** before use (both in expressions and in type annotations):

| Module | Exported Types |
|---|---|
| [std.collections](../std/collections.html) | `HashMap`, `SecureMap`, `HashSet`, `StrMap`, `Dict`, `Deque`, `BinaryHeap` |
| [std.http](../std/http.html) | `HttpServer`, `Request`, `Response`, `HttpResp` |
| [std.json](../std/json.html) | `JsonDoc`, `JsonBuilder` |
| [std.web](../std/web.html) | `Html`, `UiNode` |
| [std.cli](../std/cli.html) | `Cli` |
| [std.regex](../std/regex.html) | `Regex` |
| [std.bits](../std/bits.html) | `BitSet` |
| [std.rand](../std/rand.html) | `Rng` |
| [std.sync](../std/sync.html) | `AtomicI64` |

Using any of these without importing its module fails immediately with `error[undefined_name]` or `error[undefined_type]`.

## Compile-Time File Embedding (`include_str`)

Embed static files (templates, SQL schemas, CSS, assets) directly into your binary's `.rodata` section at compile time with `include_str("relative/path")`:

```grace
const SCHEMA_SQL: str = include_str("package.grace")

fn main() -> i64 {
    assert SCHEMA_SQL.len() > 0
    0
}
```

Grace's `.gmeta` build cache automatically tracks content hashes of every `include_str` target and recompiles whenever the embedded file changes.
