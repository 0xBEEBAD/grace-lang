# Ownership, Borrows, Arenas & Resource Tiers

Grace delivers **full memory safety with zero garbage collection and zero hidden reference counting** — without Rust's `<'a, 'b>` lifetime annotations and without whole-body interprocedural borrow leakage.

Every function signature completely declares its aliasing, mutation, move, and provenance contract, so editing a function body without changing its signature never breaks callers or invalidates cached builds.

## 1. Immutability by Default (`let` vs `var`)

Local bindings are immutable unless explicitly declared with `var`. Mutating a `let` binding or calling a mutating method (`push`, `clear`, `insert`, or a `mut self` method) on a `let` value fails at compile time with `error[cannot_mutate_immutable]`:

```grace
fn main() -> i64 {
    let fixed: i64 = 10
    var count: i64 = fixed
    count += 5
    assert count == 15

    var nums = Vec.new()
    nums.push(1)
    nums.push(2)
    assert nums.len() == 2
    0
}
```

## 2. True Zero-Copy References (`let &r`, `var &r = mut`)

References alias existing storage directly in place — locals, struct fields, `Vec` elements, or `static` variables — with zero copying:

- **`let &r = place`** creates an immutable reference. Attempting `r = ...` fails with `error[cannot_mutate_ref]`.
- **`var &r = mut place`** creates an exclusive mutable reference. Assigning through `r` updates the underlying storage directly (and requires `place` to be mutable).

```grace
struct Pair {
    pub x: i64,
    pub y: i64,
}

fn main() -> i64 {
    // 1. Local immutable & mutable references
    var n: i64 = 10
    let &ro = n
    assert ro == 10
    var &rw = mut n
    rw += 5
    assert n == 15

    // 2. Mutable reference directly into a struct field
    var p = Pair { x: 1, y: 2 }
    var &fx = mut p.x
    fx = 99
    assert p.x == 99

    // 3. Mutable reference directly into a Vec element
    var v = Vec.new()
    v.push(10)
    v.push(20)
    var &slot = mut v[1]
    slot += 7
    assert v[1] == 27
    0
}
```

## 3. Parameter Modes (`read`, `mut`, `take`, `ref T`)

Parameter passing modes are explicit at both the function signature and the call site (for `mut` and `take`):

| Parameter Syntax | Call Site | Semantics |
|---|---|---|
| `x: T` | `f(x)` | **Shared read borrow** (default) — caller retains ownership, callee cannot mutate |
| `mut x: T` | `f(mut x)` | **Exclusive mutable borrow** — mutates scalars, struct fields, or containers in place |
| `take x: T` | `f(take x)` | **Consuming move** — transfers ownership; using `x` afterward fails with `error[use_after_move]` |
| `x: ref T` / `ref mut T` | `f(x)` / `f(mut x)` | Explicit reference parameter (used with `of(...)` provenance returns) |

```grace
fn swap(mut a: i64, mut b: i64) {
    let tmp = a
    a = b
    b = tmp
}

fn consume(take v: i64) -> i64 {
    v * 2
}

fn main() -> i64 {
    var a: i64 = 3
    var b: i64 = 9
    swap(mut a, mut b)
    assert a == 9 && b == 3

    let token = 21
    assert consume(take token) == 42
    // Using `token` here fails at compile time with `error[use_after_move]`
    0
}
```

## 4. Lifetime-Free Modular Provenance (`ref T of(...)`)

Instead of `'a` lifetime parameters, functions returning a reference declare the exact set of input parameters the reference may borrow from via `of(...)`:

- When returning a reference from one borrowing parameter (or `self`), provenance is automatically `of(param)` / `of(self)`.
- When returning a reference that may come from multiple parameters, list them explicitly with `of(a, b)`.
- Returning a reference to a local variable is rejected statically with `error[dangling_ref_escape]`.

```grace
fn pick(a: ref i64, b: ref i64, first: bool) -> ref i64 of(a, b) {
    if first { a } else { b }
}

fn pick_mut(mut a: i64, mut b: i64, first: bool) -> ref mut i64 of(a, b) {
    if first { a } else { b }
}

fn main() -> i64 {
    var a: i64 = 10
    var b: i64 = 20

    let &chosen = pick(a, b, true)
    assert chosen == 10

    var &target = mut pick_mut(mut a, mut b, false)
    target = 77
    assert b == 77 && a == 10
    0
}
```

Returning a reference to a local variable is always a compile-time error:

```grace
// Compile error: `error[dangling_ref_escape]: cannot return reference `r` borrowing local `local``
fn bad() -> ref i64 {
    let local = 10
    let &r = local
    return r
}
```

## 5. Modular Split-Borrow Projections (`self.{mut a, mut b}`)

Grace lets you borrow **disjoint fields** of the same struct simultaneously — both at call sites (`swap(mut p.x, mut p.y)`) and across method calls via explicit signature projections `self.{mut field1, mut field2}`:

- `swap(mut p.x, mut p.y)` compiles cleanly because `p.x` and `p.y` are disjoint paths.
- `swap(mut a, mut a)` is rejected statically with `error[conflicting_mut_borrow]`.
- In methods, `self.{mut rx_bytes, mut frames}` declares in the signature that only `rx_bytes` and `frames` are mutated — keeping `self.id` readable and cache-stable without inspecting the method body!

```grace
struct Session {
    pub id: str,
    pub rx_bytes: i64,
    pub frames: i64,
}

impl Session {
    pub fn record_frame(self.{mut rx_bytes, mut frames}, size: i64) {
        self.rx_bytes += size
        self.frames += 1
    }
}

fn swap_i64(mut a: i64, mut b: i64) {
    let t = a
    a = b
    b = t
}

fn main() -> i64 {
    var s = Session { id: "conn-01", rx_bytes: 0, frames: 0 }
    s.record_frame(256)
    s.record_frame(128)
    assert s.id == "conn-01" && s.rx_bytes == 384 && s.frames == 2

    // Disjoint struct fields can be mutably borrowed simultaneously
    swap_i64(mut s.rx_bytes, mut s.frames)
    assert s.rx_bytes == 2 && s.frames == 384
    0
}
```

## 6. NLL Active-Borrow & Use-After-Free Protection

Grace's checker tracks every live reference up to its **non-lexical last use (NLL)**, including across loop back-edges. If you hold a reference into a container (such as `let &e = v[0]`) and mutate or reallocate `v` while `e` is still live, Grace rejects the program at compile time with `error[borrow_conflict]`:

```grace
// Compile error: `error[borrow_conflict]` — `v.push(2)` may reallocate while `e` is still live!
fn bad_uaf() {
    var v = Vec.new()
    v.push(1)
    let &e = v[0]
    v.push(2)
    println(e)
}
```

Once `e` has had its last use, the borrow ends immediately and `v.push(2)` is legal — no extra `{ ... }` scopes required.

## 7. Three Resource Tiers: `copy`, Affine RAII (`Drop`) & `must`

Grace separates **automatic memory cleanup** from **mandatory protocol completion**:

| Tier | Syntax | Destruction / Guarantee | Best For |
|---|---|---|---|
| **Copy** | `copy struct` / `copy enum` | Trivial bitwise copy (zero drop cost) | Coordinates, IDs, durations, small POD values |
| **Affine RAII (`Drop`)** | `struct` / `enum` (default) | Automatic deterministic LIFO drop at **non-lexical last use (NLL)** | `Vec`, `Bytes`, `str`, `HashMap`, `Dict`, `JsonDoc`, `Regex`, domain types |
| **Obligation (`must`)** | `must fn`, `must struct` / `must enum` | Cannot be silently discarded (`error[unused_must]`) | Tickets, transactions, files, task handles, security tokens |

### Non-Lexical Last-Use Drops & Stack Unboxing

- All owned containers (`Vec`, `Bytes`, `StrVec`, `StringBuilder`, `HashMap`, `Dict`, `JsonDoc`, `TomlDoc`, `YamlDoc`, `Regex`, `HttpServer`, etc.) and heap-owned strings are deterministically freed **immediately after their last use** — minimizing Peak RSS with zero GC pauses.
- Non-escaping local `Vec` and `Bytes` headers are **stack-unboxed** (`alloca %GraceVec`), avoiding heap header allocation completely.

### Enforced `must` Obligations & Thread-Safe Ownership

Marking a free function or instance method with `must fn` makes ignoring its return value a compile error (`error[unused_must]`). The standard library uses this on RAII lock guards (`Mutex.lock()`, `RwLock.read_lock()`, `RwLock.write_lock()`, `WriteGuard.downgrade()`) so a guard cannot be accidentally acquired and immediately dropped:

```grace
must fn issue_token(seed: i64) -> i64 {
    (seed * 31) ^ 0x5A5A
}

fn main() -> i64 {
    let tok = issue_token(42) // OK: bound and used
    assert tok != 0
    // Calling `issue_token(42)` or `mu.lock()` as a bare statement fails with `error[unused_must]`!
    0
}
```

For concurrent programs, `Shared[T]` provides ordinary affine `Drop` atomic reference counting (`Shared[Mutex[T]]`, `Shared[RwLock[T]]`), while `thread.scope` safely borrows stack-allocated locks across scoped OS threads. Capturing `!Send` lock guards (`LockGuard[T]`, `ReadGuard[T]`, `WriteGuard[T]`), `Scope` handles, or borrowed local references inside detached `thread.spawn` / `ThreadPool.submit` closures is rejected statically (`error[non_send_capture]`).

> In the [Grace Language Spec](../grammar.html) (Section 7), `must struct` / `must enum` types extend this guarantee to values that must be consumed by a `take self` terminal method (like `file.close()?` or `tx.commit()?`), with `use mut f = ...` scoped cleanup and conditional-`Drop` generics (`Vec[File]` with zero `_linear` API duplication).

## 8. Scoped Bump Arenas (`with Arena.new()`) & Niche Enums

For recursive trees, ASTs, or request-scoped graphs, wrap a block in `with Arena.new() { ... }`:

- Every allocation inside the block bumps a pointer in **3 instructions** (`grace_arena_push` / inline bump).
- Leaving the scope reclaims the entire slab chain in **O(1)** time.
- Two-variant recursive enums with a unit variant (like `Tree.Leaf` / `Tree.Node`) automatically apply **niche optimization** (zero extra tag word).

```grace
enum Tree {
    Leaf,
    Node(Tree, Tree),
}

fn make_tree(depth: i64) -> Tree {
    if depth <= 0 { return Tree.Leaf }
    Tree.Node(make_tree(depth - 1), make_tree(depth - 1))
}

fn count_nodes(t: Tree) -> i64 {
    match t {
        .Leaf => 1,
        .Node(l, r) => 1 + count_nodes(l) + count_nodes(r),
    }
}

fn main() -> i64 {
    let total = with Arena.new() {
        count_nodes(make_tree(12)) // 8,191 nodes bump-allocated and bulk-freed in O(1)!
    }
    assert total == 8191
    0
}
```

Next: see how Grace proves bounds, divisors, and contracts statically in [Static Verification, DBM Prover & Contracts](./verification.html).
