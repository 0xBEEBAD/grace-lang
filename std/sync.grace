//! Grace Structured Concurrency & Atomic Primitives (`std.sync`).
//!
//! - `AtomicI64`: sequentially consistent / acquire-release atomic counter
//!   (`AtomicI64.new(v)`, `load()`, `store(v)`, `fetch_add(d)`, `fetch_sub(d)`, `cas(exp, new)`)
//! - Structured concurrency (`with task.deterministic(seed)`, `task.race`, `task.sleep`)

/// Heap-allocated sequentially consistent 64-bit atomic integer (RAII-freed at scope exit).
pub struct AtomicI64

impl AtomicI64 {
    /// Allocates a new atomic integer initialized to `initial`.
    pub fn new(initial: i64) -> AtomicI64
    /// Atomically loads and returns the current value.
    pub fn load(self) -> i64
    /// Atomically stores `val`.
    pub fn store(self, val: i64)
    /// Atomically adds `delta` and returns the previous value.
    pub fn fetch_add(self, delta: i64) -> i64
    /// Atomically subtracts `delta` and returns the previous value.
    pub fn fetch_sub(self, delta: i64) -> i64
    /// Atomically compares current value against `expected` and swaps in `new_val`; returns `true` on success.
    pub fn cas(self, expected: i64, new_val: i64) -> bool
}

/// Cross-platform OS mutual-exclusion lock (`pthread_mutex_t` / Win32 `CRITICAL_SECTION`, RAII-destroyed at scope exit).
pub struct Mutex

impl Mutex {
    /// Allocates and initializes a new unlocked `Mutex`.
    pub fn new() -> Mutex
    /// Acquires the mutex, blocking until available.
    pub fn lock(self)
    /// Attempts to acquire the mutex without blocking; returns `true` if acquired.
    pub fn try_lock(self) -> bool
    /// Releases the mutex.
    pub fn unlock(self)
}

/// Atomically increments `a` by 1 and returns its previous value.
pub fn atomic_inc(a: AtomicI64) -> i64 {
    a.fetch_add(1)
}

/// Atomically decrements `a` by 1 and returns its previous value.
pub fn atomic_dec(a: AtomicI64) -> i64 {
    a.fetch_sub(1)
}
