# 2. Structs, Enums, Methods & Errors

Grace models domain data with structs, tagged enums, inherent `impl` blocks, typed `throws` error propagation, and deterministic `defer` / `errdefer` cleanup.

## Structs & `impl` Methods

Struct fields and methods are private by default and exposed across modules with `pub`. Inside an `impl` block:

- Functions without `self` are static associated functions (`Point.new(3, 4)`).
- Functions taking `self` borrow the receiver read-only; functions taking `mut self` borrow it mutably.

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

fn main() -> i64 {
    var u = User.new("Grace", 10)
    u.add_points(32)
    assert u.label() == "Grace:42"
    assert User.new("Ashcroft", 99).label() == "Ashcroft:99"
    0
}
```

## Tagged & Niche-Optimized Enums

Enums hold optional payload fields per variant and are matched exhaustively with `.Variant` shorthand. Two-variant recursive enums with one empty variant (like `Leaf` / `Node(Tree, Tree)`) automatically use niche optimization: `Leaf` encodes as a zero null pointer with zero tag overhead.

```grace
enum Expr {
    Num(i64),
    Add(i64, i64),
    Neg(i64),
}

fn eval(e: Expr) -> i64 {
    match e {
        .Num(v) => v,
        .Add(a, b) => a + b,
        .Neg(x) => -x,
    }
}

enum Tree {
    Leaf,
    Node(Tree, Tree),
}

fn build_tree(depth: i64) -> Tree {
    if depth <= 0 { return Tree.Leaf }
    Tree.Node(build_tree(depth - 1), build_tree(depth - 1))
}

fn count_nodes(t: Tree) -> i64 {
    match t {
        .Leaf => 1,
        .Node(l, r) => 1 + count_nodes(l) + count_nodes(r),
    }
}

fn main() -> i64 {
    assert eval(Expr.Add(19, 23)) == 42
    assert eval(Expr.Neg(7)) == -7

    with Arena.new() {
        let t = build_tree(6)
        assert count_nodes(t) == 127
    }
    0
}
```

## Typed Errors: `throws`, `?`, `catch` & `check`

Functions that can fail declare `throws ErrorType`. They lower to a zero-allocation unboxed `%GraceResult { i1, i64 }` return value (no stack unwinding or exception tables):

- `throw err` returns an error value immediately.
- `expr?` unwraps the success value or propagates the error to the caller.
- `expr catch e => fallback` handles the error inline.
- `check cond else return/throw` guards preconditions cleanly and teaches the DBM verifier that `cond` holds for the rest of the block.

```grace
fn safe_div(a: i64, b: i64) -> i64 throws i64 {
    check b != 0 else throw 400
    a / b
}

fn double_quotient(a: i64, b: i64) -> i64 throws i64 {
    let q = safe_div(a, b)?
    q * 2
}

fn main() -> i64 {
    let ok = double_quotient(20, 4) catch _ => -1
    assert ok == 10

    let err_code = double_quotient(20, 0) catch e => e
    assert err_code == 400
    0
}
```

## Deterministic Cleanup: `defer` and `errdefer`

`defer { ... }` runs in reverse (LIFO) order whenever the enclosing scope exits — via fallthrough, `return`, `break`, or `throw`. `errdefer { ... }` runs **only** when the scope exits via `throw`.

```grace
fn transact(should_fail: bool, mut log: StrVec) -> i64 throws i64 {
    log.push("open")
    defer { log.push("close") }
    errdefer { log.push("rollback") }

    if should_fail {
        throw 1
    }
    log.push("commit")
    0
}

fn main() -> i64 {
    var ok_log = StrVec.new()
    let _ = transact(false, mut ok_log) catch _ => -1
    assert ok_log.join(",") == "open,commit,close"

    var fail_log = StrVec.new()
    let _ = transact(true, mut fail_log) catch _ => -1
    assert fail_log.join(",") == "open,rollback,close"
    0
}
```
