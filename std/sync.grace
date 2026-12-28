//! Grace Structured Concurrency & Atomic Primitives (`std.sync`).
//!
//! - `AtomicI64`: sequentially consistent / acquire-release atomic counter
//!   (`AtomicI64.new(v)`, `load()`, `store(v)`, `fetch_add(d)`, `fetch_sub(d)`, `cas(exp, new)`)
//! - Structured concurrency (`with task.deterministic(seed)`, `task.race`, `task.sleep`)

/// Atomically increments `a` by 1 and returns its previous value.
pub fn atomic_inc(a: AtomicI64) -> i64 {
    a.fetch_add(1)
}

/// Atomically decrements `a` by 1 and returns its previous value.
pub fn atomic_dec(a: AtomicI64) -> i64 {
    a.fetch_sub(1)
}
