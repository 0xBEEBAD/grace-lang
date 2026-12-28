# Language Tour

A complete tour of Grace in one page — from bindings and control flow to true references, zero-GC arenas, DBM static proofs, algebraic effects, and modules. Every runnable example below is verified directly by the Grace compiler.

## 1. Bindings, Types & Strings

Bindings are immutable by default (`let`). Use `var` when a variable will be reassigned or mutated in place. Mutating a `let` binding fails at compile time with `error[cannot_mutate_immutable]`.

| Primitive | Description |
|---|---|
| `i64`, `i32`, `i16`, `i8` | Signed integers (integer literals default to `i64`; underscores like `1_000_000` allowed) |
| `u64`, `u32`, `u16`, `u8` | Unsigned integers |
| `f64`, `f32` | IEEE-754 floating-point numbers (`3.14`, `1.5e-3`) |
| `bool` | `true` / `false` |
| `str` | UTF-8 strings with `+`, `==`, `!=`, `<`, `>`, `$var` / `${expr}` interpolation, and rich methods |
| `char` | Unicode scalar value (`'a'`) |

Explicit numeric casts use `as`, literal `$` is escaped as `$$`, and `??` falls back when the left-hand string is empty (or an integer is `0`):

```grace
use std.str
use std.sys

fn main() -> i64 {
    let answer: i64 = 42
    var count: i64 = 0
    count += 1

    let ratio: f64 = (answer as f64) / 4.0
    assert ratio > 10.4 && ratio < 10.6

    let lang = "Grace"
    let banner = "Welcome to $lang ${2026 + count} (cost: $$0)"
    assert banner == "Welcome to Grace 2027 (cost: $0)"

    let port = sys.env("APP_PORT") ?? "8080"
    let tags = "fast,safe,native".split(",")
    assert tags.len() == 3 && tags.get(0) == "fast"
    assert port.len() > 0
    0
}
```

## 2. Functions, Closures, Tuples & Tail Calls

Functions declare explicit parameter and return types. Single-expression functions can use `= expr`, and the final expression of any block is its return value.

- `must fn` makes ignoring the return value a compile error (`error[unused_must]`).
- `become fn(...)` guarantees an O(1)-stack tail call compiled to LLVM `musttail call fastcc` (even in `--dev` builds).
- Tuples `(T1, T2, ...)` destructure with `let (a, b) = ...` or index with `.0`, `.1`.
- Closures (`|x| expr`) are first-class values (`fn(Args...) -> Ret`) and capture outer variables automatically.

```grace
fn double(x: i64) -> i64 = x * 2

must fn checksum(x: i64) -> i64 {
    (x * 31) ^ 0x5A5A
}

fn tail_sum(n: i64, acc: i64) -> i64 {
    if n <= 0 { return acc }
    become tail_sum(n - 1, acc + n)
}

fn divmod(a: i64, b: i64) -> (i64, i64, bool) {
    if b == 0 { return (0, 0, false) }
    (a / b, a % b, true)
}

fn apply(f: fn(i64) -> i64, x: i64) -> i64 {
    f(x)
}

fn main() -> i64 {
    let c = checksum(double(21))
    assert c != 0
    assert tail_sum(1_000_000, 0) == 500000500000

    let (q, r, ok) = divmod(23, 5)
    assert ok && q == 4 && r == 3

    let scale: i64 = 3
    let bias: i64 = 10
    assert apply(|x: i64| x * scale + bias, 5) == 25
    0
}
```

## 3. Control Flow, Loops & `match`

`if` is an expression. `for` iterates over half-open ranges (`0..n`), inclusive ranges (`0..=n`), or directly over `Vec`, `StrVec`, `Bytes`, `str`, and array literals. `match` supports integers, strings, ranges (`300..=399`), OR patterns (`200 | 201`), and `is` checks:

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
    let tier = if 10 > 5 { "high" } else { "low" }
    assert tier == "high"
    assert classify(201) == "ok" && classify(302) == "redirect"

    var sum: i64 = 0
    for i in 0..5 { sum += i }
    assert sum == 10

    var joined: str = ""
    for word in ["zero", "gc", "native"] { joined += word + "-" }
    assert joined == "zero-gc-native-"

    let cmd = "build"
    assert cmd is "run" | "build"
    0
}
```

## 4. Structs, Enums, Methods & Errors

Structs and enums encapsulate data with inherent `impl` blocks. Fields and methods are private by default and exported with `pub`. Two-variant recursive enums with one unit variant (like `Tree.Leaf` / `Tree.Node`) automatically use niche optimization (zero tag word).

Errors use typed `throws E` (zero-allocation `%GraceResult` return values), `?` propagation, `catch e => fallback`, `check cond else throw/return`, and LIFO `defer` / `errdefer` blocks:

```grace
use std.str

struct User {
    pub name: str,
    pub score: i64,
}

impl User {
    pub fn new(name: str, score: i64) -> User {
        User { name: name, score: score }
    }
    pub fn add_points(mut self, delta: i64) {
        self.score += delta
    }
    pub fn label(self) -> str {
        self.name + ":" + str.from_i64(self.score)
    }
}

enum Op {
    Zero,
    Add(i64, i64),
    Neg(i64),
}

fn eval(op: Op) -> i64 {
    match op {
        .Zero => 0,
        .Add(a, b) => a + b,
        .Neg(x) => -x,
    }
}

fn safe_div(a: i64, b: i64, mut log: StrVec) -> i64 throws i64 {
    log.push("enter")
    defer { log.push("exit") }
    errdefer { log.push("err") }
    check b != 0 else throw 400
    a / b
}

fn main() -> i64 {
    var u = User.new("Grace", 10)
    u.add_points(32)
    assert u.label() == "Grace:42"
    assert eval(Op.Add(19, 23)) == 42

    var ok_log = StrVec.new()
    let q = safe_div(20, 4, mut ok_log) catch _ => -1
    assert q == 5 && ok_log.join(",") == "enter,exit"

    var err_log = StrVec.new()
    let code = safe_div(20, 0, mut err_log) catch e => e
    assert code == 400 && err_log.join(",") == "enter,err,exit"
    0
}
```

## 5. References, Borrows & Provenance

Grace gives you **true zero-copy references** and **exclusive mutable borrows** without Rust's `<'a, 'b>` lifetime annotations.

### Local References (`let &r` and `var &r = mut`)

- `let &r = place` creates an immutable reference aliasing `place` (a local variable, struct field, `Vec` element, or `static`). Writing `r = ...` fails at compile time with `error[cannot_mutate_ref]`.
- `var &r = mut place` creates an exclusive mutable reference aliasing `place`. Assigning through `r` updates the original storage in place (and requires `place` itself to be mutable).

### Parameter Modes (`read`, `mut`, `take`, `ref T`)

| Syntax | Semantics |
|---|---|
| `x: T` | Read borrow (default) — caller keeps ownership, callee cannot mutate |
| `mut x: T` | Exclusive mutable borrow — caller writes `mut place`; mutates scalars, struct fields, and `Vec` elements in place |
| `take x: T` | Consumes ownership — caller writes `take x`; using `x` afterward fails with `error[use_after_move]` |
| `x: ref T` / `-> ref T of(a, b)` | Explicit reference parameter / returned reference with modular provenance set |

### Provenance & Split-Field Borrows

- Disjoint struct fields can be mutably borrowed simultaneously (`swap(mut p.x, mut p.y)`), while aliasing the same place (`swap(mut a, mut a)`) is rejected with `error[conflicting_mut_borrow]`.
- Functions returning a reference declare which input parameter(s) it may borrow via `of(...)` (e.g. `-> ref i64 of(a, b)`). Returning a reference to a local variable is rejected with `error[dangling_ref_escape]`.

```grace
struct Pair {
    pub x: i64,
    pub y: i64,
}

fn swap(mut a: i64, mut b: i64) {
    let tmp = a
    a = b
    b = tmp
}

fn consume(take n: i64) -> i64 {
    n * 2
}

fn pick(a: ref i64, b: ref i64, first: bool) -> ref i64 of(a, b) {
    if first { a } else { b }
}

fn pick_mut(mut a: i64, mut b: i64, first: bool) -> ref mut i64 of(a, b) {
    if first { a } else { b }
}

fn main() -> i64 {
    // 1. Local immutable & mutable references
    var x: i64 = 10
    let &ro = x
    assert ro == 10
    var &rw = mut x
    rw += 5
    assert x == 15

    // 2. Mutable references directly into struct fields and Vec elements
    var p = Pair { x: 1, y: 2 }
    var &fx = mut p.x
    fx = 99
    assert p.x == 99

    var v = Vec.new()
    v.push(10)
    v.push(20)
    var &elem = mut v[1]
    elem += 7
    assert v[1] == 27

    // 3. Pass-by-ref `mut` params & disjoint split-field borrows
    var a: i64 = 3
    var b: i64 = 9
    swap(mut a, mut b)
    assert a == 9 && b == 3

    swap(mut p.x, mut p.y)
    assert p.x == 2 && p.y == 99

    // 4. Returning references tracked by provenance `of(a, b)`
    let &chosen = pick(a, b, true)
    assert chosen == 9
    var &target = mut pick_mut(mut a, mut b, false)
    target = 77
    assert b == 77

    // 5. Explicit ownership move (`take`)
    let val = 21
    assert consume(take val) == 42
    0
}
```

Attempting to escape a reference to a local variable is rejected statically:

```grace
// Compile error: `error[dangling_ref_escape]`
fn bad() -> ref i64 {
    let local = 10
    let &r = local
    return r
}
```

## 6. Scoped Arenas & DBM Static Proofs

Grace has **zero GC** and **zero hidden reference counting**. Containers (`Vec`, `Bytes`, `HashMap`, `Dict`, `HttpServer`, etc.) are freed deterministically via RAII drops (and non-escaping local `Vec`/`Bytes` are stack-unboxed into 24-byte stack headers).

For recursive or graph data structures, wrap the scope in `with Arena.new() { ... }` for **3-instruction bump allocation** and O(1) bulk reclaim. Meanwhile, Grace's built-in **Octagon/DBM prover** statically discharges slice/Vec bounds and division-by-zero checks before LLVM emits code:

```grace
enum Tree {
    Leaf,
    Node(Tree, Tree),
}

fn make_tree(d: i64) -> Tree {
    if d <= 0 { return Tree.Leaf }
    Tree.Node(make_tree(d - 1), make_tree(d - 1))
}

fn count_tree(t: Tree) -> i64 {
    match t {
        .Leaf => 1,
        .Node(l, r) => 1 + count_tree(l) + count_tree(r),
    }
}

fn sum_and_avg(v: Vec[i64]) -> i64 {
    let n = v.len()
    check n > 0 else return 0

    var total: i64 = 0
    for i in 0..n {
        total += v[i] // DBM proves 0 <= i < v.len() -> bounds check elided!
    }
    total / n         // DBM proves n > 0 -> div0 check elided!
}

fn main() -> i64 {
    with Arena.new() {
        assert count_tree(make_tree(10)) == 2047
    }
    var xs = Vec.with_capacity(4)
    xs.push(10); xs.push(20); xs.push(30); xs.push(40)
    assert sum_and_avg(xs) == 25
    0
}
```

## 7. Algebraic Effects & Deterministic Concurrency

Functions are **pure by default**. Any function touching disk (`fs.Read`, `fs.Write`), network (`net.Listen`, `net.Http`), or wall time (`Clock`) declares those capabilities in its `with` row — calling I/O from a pure function fails with `error[unhandled_effect]`.

Effects also power **deterministic virtual-time concurrency**: `with task.deterministic(seed) { task.race(..., ...) }` replays concurrent races deterministically in microseconds:

```grace
use std.fs

fn read_manifest(path: str) -> str with fs.Read {
    fs.read_text(path)
}

fn fastest_replica() -> i64 {
    with task.deterministic(42) {
        task.race(
            || { task.sleep(25.ms); 1 },
            || { task.sleep(4.ms);  2 },
        )
    }
}

fn main() -> i64 {
    assert fastest_replica() == 2
    let _ = read_manifest("package.grace")
    0
}
```

## 8. Modules, Imports & Prelude

Every `.grace` file is an isolated namespace whose items are private unless marked `pub`. Only the minimal [std.prelude](../std/prelude.html) (`Vec`, `Bytes`, `StrVec`, `StringBuilder`, `Arena`, `println`/`print`/`eprintln`/`eprint`, `Clock`, `task`, `sim`) is ambient; every other stdlib type (`Cli`, `Regex`, `HashMap`, `Dict`, `HttpServer`, `Request`, `Response`, `JsonDoc`, `JsonBuilder`, `Html`, `UiNode`, `Rng`, `AtomicI64`, `BitSet`, `Deque`, `BinaryHeap`, ...) **must be imported** from its `std.*` module.

All 5 import forms work uniformly across `std.*`, local project files, and third-party packages:

```grace
use std.cli                       // module alias: `cli.Cli.new(...)`, `cli.cyan(...)`
use std.cli.{Cli as ArgParser}    // aliased selective import (works in exprs & types!)
use std.collections as col        // custom module alias: `col.Dict.new()`
use std.collections.{HashMap}     // selective import: `HashMap.new()`
use std.math.{gcd}

fn count_pos(p: ArgParser) -> i64 { p.pos_count() }

fn main() -> i64 {
    var d: col.Dict = col.Dict.new()
    d.set("mode", "strict")
    assert d.get("mode") == "strict"

    var m = HashMap.new()
    m.insert(1, 99)
    assert m.get_or(1, 0) == 99

    var cmd = ArgParser.new("demo", "0.2.7", "Tour demo")
    var args = StrVec.new()
    args.push("run")
    assert cmd.parse_args(args) && count_pos(cmd) == 1
    assert gcd(18, 24) == 6
    0
}
```

Next up: learn how to structure multi-file apps and use third-party packages in [Packages & Third-Party Dependencies](./guide-packages.html).
