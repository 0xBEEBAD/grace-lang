# Static Verification, DBM Prover & Contracts

Grace embeds a fast, deterministic **Octagon / Difference-Bound Matrix (DBM) relational static verifier** directly inside the compiler — with **zero external SMT solver** and sub-millisecond verification times.

When the verifier proves an array index is in bounds or a divisor is non-zero, **LLVM elides the runtime check completely**, emitting raw unchecked `getelementptr inbounds` and integer division instructions.

## 1. What the DBM Verifier Proves Automatically

1. **Slice & `Vec` bounds (`0 <= i < v.len()`):** Proves loop indices, `if`/`while` guards, `check` guards, and `requires` preconditions so `v[i]` executes with zero bounds checks.
2. **Non-zero divisors (`d != 0`, `d > 0`):** Proves `a / d` and `a % d` cannot trap on division by zero.
3. **Function preconditions (`requires`) & postconditions (`ensures`):** Checks and propagates relational invariants across function boundaries (used throughout `std.math` and `std.mem`).
4. **Refined predicates & `check` / `assert` fact injection:** Every `check cond else ...` or `assert cond` statement injects `cond` as a proven relational fact for the rest of the block.

## 2. Inspecting Proofs Live (`grace check` & `grace build`)

Every run of `grace check` and `grace build` reports the exact number of checks statically proved and elided:

```bash
$ grace check app.grace
ok: app.grace checked in 0.3ms (25 checked | DBM proved: 2 bounds, 3 div0, 3 preconditions, 0 refinements)

$ grace build app.grace --release -o app
built app (-O3) in 28.4ms (elided 2 bounds, 3 div0)
```

## 3. Preconditions (`requires`), Postconditions (`ensures`) & `check`

Declare relational contracts right on function signatures using `requires` and `ensures`. At untrusted boundaries, use `check cond else return/throw` to validate once at runtime and hand the proven fact to the DBM verifier for all remaining statements in the block:

```grace
use std.math
use std.mem

// Precondition injects `idx >= 0 && idx < v.len()` -> `v[idx]` bounds check elided!
fn safe_get(v: Vec[i64], idx: i64) -> i64
    requires idx >= 0 && idx < v.len()
{
    v[idx]
}

// Precondition injects `d != 0` -> `a / d` division-by-zero check elided!
fn checked_div(a: i64, d: i64) -> i64
    requires d != 0
{
    a / d
}

fn average(v: Vec[i64]) -> i64 {
    let n = v.len()
    check n > 0 else return 0  // Runtime check once; DBM now knows `n > 0`!

    var sum: i64 = 0
    for i in 0..n {
        sum += v[i]            // DBM proves `0 <= i < v.len()` -> bounds check elided!
    }
    sum / n                    // DBM proves `n > 0` -> div0 check elided!
}

fn main() -> i64 {
    var xs = Vec.with_capacity(4)
    xs.push(10); xs.push(20); xs.push(30); xs.push(40)

    assert safe_get(xs, 2) == 30
    assert checked_div(42, 6) == 7
    assert average(xs) == 25

    // Stdlib functions also carry DBM contracts:
    assert math.div_ceil(10, 3) == 4    // requires a >= 0 && b > 0
    assert math.clamp(99, 0, 10) == 10  // requires lo <= hi
    assert mem.align_up(13, 8) == 16    // requires align > 0
    0
}
```

### Guarding With `if` and `while`

Relational guards inside `if` and `while` narrow DBM facts strictly inside the guarded branch and never leak outside:

```grace
fn safe_ratio(num: i64, den: i64) -> i64 {
    if den != 0 {
        return num / den // DBM proves `den != 0` -> div0 check elided
    }
    0
}

fn sum_prefix(v: Vec[i64], limit: i64) -> i64 {
    var i: i64 = 0
    var acc: i64 = 0
    while i < v.len() && i < limit {
        acc += v[i]      // DBM proves `0 <= i < v.len()` -> bounds check elided
        i += 1
    }
    acc
}

fn main() -> i64 {
    var v = Vec.new()
    v.push(4); v.push(5); v.push(6)
    assert safe_ratio(20, 4) == 5
    assert safe_ratio(20, 0) == 0
    assert sum_prefix(v, 2) == 9
    0
}
```

## 4. Sound Flow-Sensitive Proof Invalidation

A static verifier is only useful if it is **100% sound** — it must never elide a runtime check after a mutation invalidates a prior fact. Grace's DBM domain performs sound dataflow invalidation across:

1. **Length-shrinking mutations:** Calling `v.clear()`, `v.pop()`, or a `mut self` method immediately invalidates any prior `i < v.len()` fact.
2. **Variable & compound mutations:** Writing `d = 0` or `d -= 5` inside `if d != 0 { ... }` immediately invalidates `d != 0`.
3. **Mutable aliases (`var &r = mut d`):** Mutating `r = 0` invalidates DBM facts on the aliased variable `d`.
4. **Branch joins (`if` / `else`):** Facts after an `if` are the **intersection** of both branches — a fact invalidated inside an `if` is never resurrected after the join.
5. **Loop back-edges (`for` / `while` / `loop`):** Before checking a loop body, Grace pre-scans mutations inside the body so `v.clear()` after `v[i]` in a loop never produces a stale bounds proof on the next iteration.

When a proof is invalidated, Grace keeps the runtime safety trap (`index_oob` or `div_by_zero`) in the generated binary — never allowing undefined memory access.

## 5. Checked Integer Arithmetic (`--checked-arith`)

By default, release builds optimize integer arithmetic for maximum throughput while keeping bounds and division-by-zero checks (unless proved safe by DBM). When you want runtime traps on signed integer overflow as well, pass `--checked-arith`:

```bash
grace build app.grace --release --checked-arith -o app
grace run app.grace --checked-arith
```

## 6. Refined Types (Language Spec)

In the [Grace Language Specification](../grammar.html) (Section 9) and [Architecture Spec](../spec.html) (Pillar 5), the DBM verifier also extends to **statically verified refined types**:

```grace
// Spec syntax (GRACE.md Section 9)
pub type NonEmpty[T] = Vec[T] where self.len() > 0
pub type Percent = u8 where self <= 100
```

Constructing a refined type requires a static DBM proof at the call site (compile error otherwise), while untrusted runtime values convert explicitly via fallible constructors (`Percent.try_new(n)`).

> Try the live interactive Wasm32 DBM verifier right on the [Grace homepage](../index.html#proved) to see how `0 <= i < n` and `d != 0` toggle LLVM check elision in real time.

Next: explore explicit capabilities, custom effects, and deterministic concurrency in [Algebraic Effects, Errors & Deterministic Concurrency](./effects.html).
