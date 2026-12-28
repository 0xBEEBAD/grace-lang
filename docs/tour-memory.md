# 3. Ownership, Borrows, Arenas & Proofs

Grace has **zero garbage collection** and **zero hidden reference counting**. Every resource (`Vec`, `Bytes`, `StrVec`, `HashMap`, `HttpServer`, `Regex`, owned `str`, etc.) has a single owner and is freed deterministically via RAII drops — often immediately after its last lexical use (non-lexical drops) rather than waiting for function exit.

## Parameter Modes: Read, `mut`, and `take`

Grace eliminates Rust's `&` / `&mut` sigil noise at call sites by expressing ownership transfer directly in parameter modes:

| Mode | Syntax | Semantics |
|---|---|---|
| Read borrow (default) | `fn inspect(v: Vec[i64])` | Caller keeps ownership; callee cannot mutate |
| Exclusive mutable borrow | `fn grow(mut v: Vec[i64])` | Caller writes `grow(mut v)`; exclusive mutable access |
| Move ownership | `fn consume(take v: Vec[i64])` | Caller writes `consume(take v)`; using `v` afterward is a compile error |

```grace
struct Pair {
    pub x: i64,
    pub y: i64,
}

fn bump(mut a: i64, mut b: i64) {
    a += 1
    b += 10
}

fn consume(take n: i64) -> i64 {
    n * 2
}

fn main() -> i64 {
    // Disjoint split-field mutable borrows are allowed automatically
    var p = Pair { x: 1, y: 2 }
    bump(mut p.x, mut p.y)

    // Passing the same place twice (`bump(mut p.x, mut p.x)`) is rejected
    // at compile time with `error[conflicting_mut_borrow]`.

    let v = 21
    let doubled = consume(take v)
    // Using `v` here would fail with `error[use_after_move]`.
    assert doubled == 42
    0
}
```

## Lifetime-Free Provenance

Grace never asks you to write `<'a, 'b>` lifetime parameters. Instead, the compiler tracks where every `ref` binding originates and rejects escaping references to locals statically:

```grace
// Compile error: `error[dangling_ref_escape]`
// cannot return reference `r` borrowing local `x`
fn bad() -> ref i64 {
    let x = 10
    let &r = x
    return r
}
```

To share data beyond a function frame, return an owned value or allocate inside a caller-owned scoped `Arena`.

## Scoped Arenas (`with Arena.new()`)

When constructing graph-shaped or recursive data (ASTs, binary trees, per-request buffers), wrap the scope in `with Arena.new() { ... }`. Struct and enum allocations inside the block lower to a **3-instruction inline pointer bump** (`@g_arena_cur` / `@g_arena_end`) and the entire arena reclaims in O(1) at scope exit:

```grace
enum Tree {
    Leaf,
    Node(Tree, Tree),
}

fn make_tree(d: i64) -> Tree {
    if d <= 0 { return Tree.Leaf }
    Tree.Node(make_tree(d - 1), make_tree(d - 1))
}

fn count(t: Tree) -> i64 {
    match t {
        .Leaf => 1,
        .Node(l, r) => 1 + count(l) + count(r),
    }
}

fn main() -> i64 {
    var total: i64 = 0
    with Arena.new() {
        let t = make_tree(12)
        total = count(t)
    }
    assert total == 8191
    0
}
```

Non-escaping local `Vec` and `Bytes` values are also **stack-unboxed** into a 24-byte `{ ptr, len, cap }` header on the stack frame with a 6-instruction inline `push` fast path.

## Static Verification: The Octagon / DBM Prover

Grace includes a fast Difference-Bound Matrix (DBM) relational prover that runs on every `grace check` and `grace build` (typically `< 0.1 ms`):

1. **Loop & guard facts**: `for i in 0..v.len()`, `if i >= 0 && i < v.len()`, `if d != 0`, `check d != 0 else ...`, `assert ...`, and `requires` clauses populate relational facts (`0 <= i < v.len()`, `d != 0`).
2. **Zero-cost elision**: Whenever `v[i]` is proved in-bounds, LLVM emits unchecked `getelementptr inbounds` instead of a branch-and-trap bounds check — unlocking AVX2 auto-vectorization. Whenever `a / d` is proved non-zero, the division-by-zero trap is elided.
3. **Compile-time tagged literals**: Regex literals (`re"..."`) are syntax-checked at compile time (`error[invalid_regex]`), SQL literals (`sql"..."`) reject unparameterized quote interpolation (`error[sql_injection]`), and `html { ... }` rejects children inside void elements like `br { ... }` (`error[void_html_children]`).

```grace
fn sum_and_avg(v: Vec[i64]) -> i64 {
    let n = v.len()
    check n > 0 else return 0

    var total: i64 = 0
    for i in 0..n {
        // DBM proves 0 <= i < v.len() -> bounds check elided!
        total += v[i]
    }
    // DBM proves n > 0 -> div0 check elided!
    total / n
}

fn main() -> i64 {
    var xs = Vec.with_capacity(4)
    xs.push(10)
    xs.push(20)
    xs.push(30)
    xs.push(40)
    assert sum_and_avg(xs) == 25
    0
}
```

Run `grace check` on any file to see the exact proof counts:

```bash
$ grace check app.grace
ok: app.grace checked in 0.2ms (2 checked | DBM proved: 1 bounds, 1 div0, 0 preconditions, 0 refinements)
```
