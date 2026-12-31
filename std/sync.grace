//! Grace Synchronization, Atomics & Shared Concurrency Primitives (`std.sync`).
//!
//! All blocking primitives route contended waits through the fiber-aware runtime:
//! on OS threads they park via native wait primitives (`futex` on Linux/Android,
//! `__ulock_wait` on macOS/iOS, `WaitOnAddress` on Windows); inside deterministic
//! simulation (`with task.deterministic(seed)` + `task.race`) they yield
//! cooperatively in virtual time and trap cleanly on deadlock.
//!
//! - **Data-protecting locks (non-poisoning, inline futex state):**
//!   - `Mutex[T]`: closure-scoped `with_lock(|mut x| ...)` (forbids suspending `ctl`
//!     effects at compile time) plus lexical `must` RAII `LockGuard[T]` (`lock()`,
//!     `try_lock()`, `try_lock_ns(timeout_ns)`).
//!   - `RwLock[T]`: writer-fair, zero-syscall uncontended read/write lock with
//!     closure-scoped `read(|x| ...)` / `write(|mut x| ...)`, lexical `must` guards
//!     (`ReadGuard[T]`, `WriteGuard[T]`), timed waits, and atomic `downgrade()`.
//!     Note: writer-fairness blocks new readers while a writer waits, so do not
//!     recursively acquire `read_lock()` on the same thread.
//! - **Shared ownership & message passing:**
//!   - `Shared[T]`: atomic reference-counted handle (`clone()`, `get()`, `strong_count()`).
//!   - `Channel[T]`: generic bounded MPMC FIFO (`send`, `try_send`, `send_timeout_ns`,
//!     `recv`, `try_recv`, `recv_timeout_ns`, `recv_or`, `close`).
//! - **Coordination & low-level primitives:**
//!   - `AtomicI64`, `AtomicBool`, `Condvar`, `Barrier`, `Once`, `Semaphore`,
//!     `RawMutex`, `RawRwLock`.

use std.rt_alloc
use std.rt_core

// ---------------------------------------------------------------------------
// 1. Atomics (`AtomicI64`, `AtomicBool`)
// ---------------------------------------------------------------------------

/// Sequentially consistent / ordered 64-bit atomic integer (RAII-freed at scope exit).
pub struct AtomicI64

impl AtomicI64 {
    /// Allocates a new atomic integer initialized to `initial`.
    pub fn new(initial: i64) -> AtomicI64
    /// Atomically loads the current value (`seq_cst`).
    pub fn load(self) -> i64
    /// Atomically loads the current value with `relaxed` ordering.
    pub fn load_relaxed(self) -> i64
    /// Atomically loads the current value with `acquire` ordering.
    pub fn load_acquire(self) -> i64
    /// Atomically stores `val` (`seq_cst`).
    pub fn store(self, val: i64)
    /// Atomically stores `val` with `relaxed` ordering.
    pub fn store_relaxed(self, val: i64)
    /// Atomically stores `val` with `release` ordering.
    pub fn store_release(self, val: i64)
    /// Atomically replaces the value with `val` and returns the previous value.
    pub fn swap(self, val: i64) -> i64
    /// Atomically adds `delta` and returns the previous value.
    pub fn fetch_add(self, delta: i64) -> i64
    /// Atomically subtracts `delta` and returns the previous value.
    pub fn fetch_sub(self, delta: i64) -> i64
    /// Atomically bitwise-ANDs `mask` and returns the previous value.
    pub fn fetch_and(self, mask: i64) -> i64
    /// Atomically bitwise-ORs `mask` and returns the previous value.
    pub fn fetch_or(self, mask: i64) -> i64
    /// Atomically bitwise-XORs `mask` and returns the previous value.
    pub fn fetch_xor(self, mask: i64) -> i64
    /// Atomically compares against `expected` and swaps in `new_val`; returns `true` on success.
    pub fn cas(self, expected: i64, new_val: i64) -> bool
}

/// Atomically increments `a` by 1 and returns its previous value.
pub fn atomic_inc(a: AtomicI64) -> i64 {
    a.fetch_add(1)
}

/// Atomically decrements `a` by 1 and returns its previous value.
pub fn atomic_dec(a: AtomicI64) -> i64 {
    a.fetch_sub(1)
}

/// Replaces an atomic integer and returns its previous value.
pub fn atomic_swap(a: AtomicI64, value: i64) -> i64 {
    a.swap(value)
}

/// Clears bits outside `mask` and returns the previous value.
pub fn atomic_fetch_and(a: AtomicI64, mask: i64) -> i64 {
    a.fetch_and(mask)
}

/// Sets bits in `mask` and returns the previous value.
pub fn atomic_fetch_or(a: AtomicI64, mask: i64) -> i64 {
    a.fetch_or(mask)
}

/// Toggles bits in `mask` and returns the previous value.
pub fn atomic_fetch_xor(a: AtomicI64, mask: i64) -> i64 {
    a.fetch_xor(mask)
}

/// Inline-storage atomic boolean with explicit memory-ordering helpers.
pub struct AtomicBool {
    val: i64,
}

impl AtomicBool {
    pub fn new(initial: bool) -> AtomicBool {
        AtomicBool { val: if initial { 1 } else { 0 } }
    }

    pub fn load(self) -> bool {
        __atomic.load(__mem.addr_of(self.val), 0) != 0
    }

    pub fn load_relaxed(self) -> bool {
        __atomic.load(__mem.addr_of(self.val), 1) != 0
    }

    pub fn load_acquire(self) -> bool {
        __atomic.load(__mem.addr_of(self.val), 2) != 0
    }

    pub fn store(self, value: bool) {
        __atomic.store(__mem.addr_of(self.val), if value { 1 } else { 0 }, 0)
    }

    pub fn store_relaxed(self, value: bool) {
        __atomic.store(__mem.addr_of(self.val), if value { 1 } else { 0 }, 1)
    }

    pub fn store_release(self, value: bool) {
        __atomic.store(__mem.addr_of(self.val), if value { 1 } else { 0 }, 3)
    }

    pub fn swap(self, value: bool) -> bool {
        __atomic.xchg(__mem.addr_of(self.val), if value { 1 } else { 0 }) != 0
    }

    pub fn cas(self, expected: bool, new_val: bool) -> bool {
        __atomic.cas(
            __mem.addr_of(self.val),
            if expected { 1 } else { 0 },
            if new_val { 1 } else { 0 },
        ) != 0
    }

    fn __drop(mut self) {}
}

// ---------------------------------------------------------------------------
// 2. Low-Level Inline Locks (`RawMutex`, `RawRwLock`)
// ---------------------------------------------------------------------------

/// Low-level mutual-exclusion lock with inline 8-byte futex state.
/// Prefer data-protecting `Mutex[T]` for application code.
pub struct RawMutex {
    state: i64,
}

impl RawMutex {
    pub fn new() -> RawMutex {
        RawMutex { state: 0 }
    }

    @inline
    pub fn lock(self) {
        rt_core.grace_mutex_lock(__mem.addr_of(self.state))
    }

    @inline
    pub fn try_lock(self) -> bool {
        rt_core.grace_mutex_try_lock(__mem.addr_of(self.state)) != 0
    }

    pub fn try_lock_ns(self, timeout_ns: i64) -> bool {
        rt_core.grace_mutex_try_lock_ns(__mem.addr_of(self.state), timeout_ns) != 0
    }

    @inline
    pub fn unlock(self) {
        rt_core.grace_mutex_unlock(__mem.addr_of(self.state))
    }

    fn __drop(mut self) {}
}

/// Low-level writer-fair read-write lock with inline 24-byte futex state and
/// zero-syscall uncontended fast paths for both readers and writers.
/// Prefer data-protecting `RwLock[T]` for application code.
pub struct RawRwLock {
    state: i64,
    writer_seq: i64,
    writer_waiters: i64,
}

impl RawRwLock {
    pub fn new() -> RawRwLock {
        RawRwLock { state: 0, writer_seq: 0, writer_waiters: 0 }
    }

    @inline
    pub fn read_lock(self) {
        rt_core.grace_rwlock_read_lock(__mem.addr_of(self.state))
    }

    @inline
    pub fn try_read_lock(self) -> bool {
        rt_core.grace_rwlock_try_read_lock(__mem.addr_of(self.state)) != 0
    }

    pub fn try_read_lock_ns(self, timeout_ns: i64) -> bool {
        rt_core.grace_rwlock_try_read_lock_ns(__mem.addr_of(self.state), timeout_ns) != 0
    }

    @inline
    pub fn read_unlock(self) {
        rt_core.grace_rwlock_read_unlock(__mem.addr_of(self.state))
    }

    @inline
    pub fn write_lock(self) {
        rt_core.grace_rwlock_write_lock(__mem.addr_of(self.state))
    }

    @inline
    pub fn try_write_lock(self) -> bool {
        rt_core.grace_rwlock_try_write_lock(__mem.addr_of(self.state)) != 0
    }

    pub fn try_write_lock_ns(self, timeout_ns: i64) -> bool {
        rt_core.grace_rwlock_try_write_lock_ns(__mem.addr_of(self.state), timeout_ns) != 0
    }

    @inline
    pub fn write_unlock(self) {
        rt_core.grace_rwlock_write_unlock(__mem.addr_of(self.state))
    }

    /// Atomically downgrades an active write lock to a shared read lock.
    @inline
    pub fn downgrade(self) {
        rt_core.grace_rwlock_downgrade(__mem.addr_of(self.state))
    }

    fn __drop(mut self) {}
}

// ---------------------------------------------------------------------------
// 3. Data-Protecting `Mutex[T]` & Lexical RAII `LockGuard[T]`
// ---------------------------------------------------------------------------

/// Lexical RAII guard for a locked `Mutex[T]`. Unlocks automatically at scope exit.
/// `!Send`: cannot be captured across non-scoped thread boundaries.
pub struct LockGuard[T] {
    lock_ptr: i64,
    owner_ptr: i64,
}

/// Mutual-exclusion container protecting a value of type `T` with an inline
/// 3-state futex lock (non-poisoning, fiber/simulation-aware).
pub struct Mutex[T] {
    state: i64,
    value: T,
}

impl[T] LockGuard[T] {
    /// Returns `true` if this guard currently holds the lock.
    pub fn is_locked(self) -> bool {
        self.lock_ptr != 0
    }

    /// Returns a read-only reference to the protected value.
    pub fn get(self) -> ref T of(self) {
        assert(self.lock_ptr != 0, "dereferenced unlocked LockGuard")
        (self.owner_ptr as Mutex[T]).value
    }

    /// Returns an exclusive mutable reference to the protected value.
    pub fn get_mut(mut self) -> ref mut T of(self) {
        assert(self.lock_ptr != 0, "dereferenced unlocked LockGuard")
        (self.owner_ptr as Mutex[T]).value
    }

    /// Drops the previous protected value and stores `value`.
    pub fn set(mut self, take value: T) {
        assert(self.lock_ptr != 0, "mutated unlocked LockGuard")
        var m = self.owner_ptr as Mutex[T]
        __mem.drop_val(m.value)
        m.value = take value
    }

    /// Replaces the protected value and returns the previous value.
    pub fn replace(mut self, take value: T) -> T {
        assert(self.lock_ptr != 0, "mutated unlocked LockGuard")
        var m = self.owner_ptr as Mutex[T]
        let old = take m.value
        m.value = take value
        old
    }

    /// Explicitly releases the lock early (useful for hand-over-hand locking).
    pub fn unlock(mut self) {
        if self.lock_ptr != 0 {
            rt_core.grace_mutex_unlock(self.lock_ptr)
            self.lock_ptr = 0
        }
    }

    fn __drop(mut self) {
        if self.lock_ptr != 0 {
            rt_core.grace_mutex_unlock(self.lock_ptr)
            self.lock_ptr = 0
        }
    }
}

impl[T] Mutex[T] {
    /// Creates a new unlocked `Mutex[T]` owning `value`.
    pub fn new(take value: T) -> Mutex[T] {
        Mutex { state: 0, value: take value }
    }

    /// Acquires the mutex, invokes `f` with exclusive mutable access to the
    /// protected value, and releases the lock on exit (including early returns/throws).
    /// Suspending `ctl` effects are rejected at compile time inside `f`.
    pub fn with_lock[R](self, f: fn(mut T) -> R) -> R {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_mutex_lock(lp)
        defer { rt_core.grace_mutex_unlock(lp) }
        var cell = __mem.ptr_of(self) as Mutex[T]
        f(mut cell.value)
    }

    /// Attempts to acquire the mutex without blocking; runs `f` and returns `true`
    /// if acquired, or returns `false` immediately if contended.
    pub fn try_with_lock(self, f: fn(mut T)) -> bool {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_mutex_try_lock(lp) == 0 { return false }
        defer { rt_core.grace_mutex_unlock(lp) }
        var cell = __mem.ptr_of(self) as Mutex[T]
        f(mut cell.value)
        true
    }

    /// Acquires the mutex and returns a lexical RAII `LockGuard[T]`.
    pub must fn lock(self) -> LockGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_mutex_lock(lp)
        LockGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Attempts to acquire the mutex without blocking. Check `guard.is_locked()`.
    pub must fn try_lock(self) -> LockGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_mutex_try_lock(lp) == 0 {
            return LockGuard { lock_ptr: 0, owner_ptr: 0 }
        }
        LockGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Attempts to acquire the mutex within `timeout_ns` nanoseconds. Check `guard.is_locked()`.
    pub must fn try_lock_ns(self, timeout_ns: i64) -> LockGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_mutex_try_lock_ns(lp, timeout_ns) == 0 {
            return LockGuard { lock_ptr: 0, owner_ptr: 0 }
        }
        LockGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Replaces the protected value under lock, dropping the previous value.
    pub fn set(self, take value: T) {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_mutex_lock(lp)
        defer { rt_core.grace_mutex_unlock(lp) }
        var cell = __mem.ptr_of(self) as Mutex[T]
        __mem.drop_val(cell.value)
        cell.value = take value
    }

    /// Swaps in `value` under lock and returns the previous value.
    pub fn replace(self, take value: T) -> T {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_mutex_lock(lp)
        defer { rt_core.grace_mutex_unlock(lp) }
        var cell = __mem.ptr_of(self) as Mutex[T]
        let old = take cell.value
        cell.value = take value
        old
    }

    /// Consumes the mutex and returns the owned inner value without locking.
    pub fn into_inner(take self) -> T {
        take self.value
    }

    fn __drop(mut self) {
        __mem.drop_val(self.value)
    }
}

// ---------------------------------------------------------------------------
// 4. Data-Protecting `RwLock[T]` & Lexical RAII Guards (`ReadGuard`, `WriteGuard`)
// ---------------------------------------------------------------------------

/// Lexical RAII guard for a shared read lock on `RwLock[T]`. `!Send`.
pub struct ReadGuard[T] {
    lock_ptr: i64,
    owner_ptr: i64,
}

/// Lexical RAII guard for an exclusive write lock on `RwLock[T]`. `!Send`.
pub struct WriteGuard[T] {
    lock_ptr: i64,
    owner_ptr: i64,
}

/// Writer-fair read-write lock protecting a value of type `T` with inline 24-byte
/// futex state and zero-syscall uncontended read and write fast paths.
///
/// Writer-fairness blocks new readers while a writer waits; never acquire a
/// recursive `read_lock()` on a thread that already holds a read lock.
pub struct RwLock[T] {
    state: i64,
    writer_seq: i64,
    writer_waiters: i64,
    value: T,
}

impl[T] ReadGuard[T] {
    pub fn is_locked(self) -> bool {
        self.lock_ptr != 0
    }

    pub fn get(self) -> ref T of(self) {
        assert(self.lock_ptr != 0, "dereferenced unlocked ReadGuard")
        (self.owner_ptr as RwLock[T]).value
    }

    pub fn unlock(mut self) {
        if self.lock_ptr != 0 {
            rt_core.grace_rwlock_read_unlock(self.lock_ptr)
            self.lock_ptr = 0
        }
    }

    fn __drop(mut self) {
        if self.lock_ptr != 0 {
            rt_core.grace_rwlock_read_unlock(self.lock_ptr)
            self.lock_ptr = 0
        }
    }
}

impl[T] WriteGuard[T] {
    pub fn is_locked(self) -> bool {
        self.lock_ptr != 0
    }

    pub fn get(self) -> ref T of(self) {
        assert(self.lock_ptr != 0, "dereferenced unlocked WriteGuard")
        (self.owner_ptr as RwLock[T]).value
    }

    pub fn get_mut(mut self) -> ref mut T of(self) {
        assert(self.lock_ptr != 0, "dereferenced unlocked WriteGuard")
        (self.owner_ptr as RwLock[T]).value
    }

    pub fn set(mut self, take value: T) {
        assert(self.lock_ptr != 0, "mutated unlocked WriteGuard")
        var rw = self.owner_ptr as RwLock[T]
        __mem.drop_val(rw.value)
        rw.value = take value
    }

    pub fn replace(mut self, take value: T) -> T {
        assert(self.lock_ptr != 0, "mutated unlocked WriteGuard")
        var rw = self.owner_ptr as RwLock[T]
        let old = take rw.value
        rw.value = take value
        old
    }

    /// Atomically downgrades this exclusive write lock into a shared `ReadGuard[T]`
    /// without releasing the lock.
    pub must fn downgrade(mut self) -> ReadGuard[T] {
        assert(self.lock_ptr != 0, "downgraded unlocked WriteGuard")
        let lp = self.lock_ptr
        let op = self.owner_ptr
        self.lock_ptr = 0
        rt_core.grace_rwlock_downgrade(lp)
        ReadGuard { lock_ptr: lp, owner_ptr: op }
    }

    pub fn unlock(mut self) {
        if self.lock_ptr != 0 {
            rt_core.grace_rwlock_write_unlock(self.lock_ptr)
            self.lock_ptr = 0
        }
    }

    fn __drop(mut self) {
        if self.lock_ptr != 0 {
            rt_core.grace_rwlock_write_unlock(self.lock_ptr)
            self.lock_ptr = 0
        }
    }
}

impl[T] RwLock[T] {
    /// Creates a new unlocked `RwLock[T]` owning `value`.
    pub fn new(take value: T) -> RwLock[T] {
        RwLock { state: 0, writer_seq: 0, writer_waiters: 0, value: take value }
    }

    /// Acquires a shared read lock, invokes `f` with an immutable `ref T`, and
    /// releases on exit. Mutating the argument or suspending (`ctl`) is a compile error.
    pub fn read[R](self, f: fn(ref T) -> R) -> R {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_rwlock_read_lock(lp)
        defer { rt_core.grace_rwlock_read_unlock(lp) }
        f(self.value)
    }

    /// Attempts a non-blocking shared read lock; runs `f` and returns `true` if acquired.
    pub fn try_read(self, f: fn(ref T)) -> bool {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_rwlock_try_read_lock(lp) == 0 { return false }
        defer { rt_core.grace_rwlock_read_unlock(lp) }
        f(self.value)
        true
    }

    /// Acquires an exclusive write lock, invokes `f` with `mut T`, and releases on exit.
    /// Suspending `ctl` effects are rejected at compile time inside `f`.
    pub fn write[R](self, f: fn(mut T) -> R) -> R {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_rwlock_write_lock(lp)
        defer { rt_core.grace_rwlock_write_unlock(lp) }
        var cell = __mem.ptr_of(self) as RwLock[T]
        f(mut cell.value)
    }

    /// Attempts a non-blocking exclusive write lock; runs `f` and returns `true` if acquired.
    pub fn try_write(self, f: fn(mut T)) -> bool {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_rwlock_try_write_lock(lp) == 0 { return false }
        defer { rt_core.grace_rwlock_write_unlock(lp) }
        var cell = __mem.ptr_of(self) as RwLock[T]
        f(mut cell.value)
        true
    }

    /// Acquires a shared read lock and returns a lexical RAII `ReadGuard[T]`.
    pub must fn read_lock(self) -> ReadGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_rwlock_read_lock(lp)
        ReadGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Non-blocking shared read lock. Check `guard.is_locked()`.
    pub must fn try_read_lock(self) -> ReadGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_rwlock_try_read_lock(lp) == 0 {
            return ReadGuard { lock_ptr: 0, owner_ptr: 0 }
        }
        ReadGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Timed shared read lock. Check `guard.is_locked()`.
    pub must fn try_read_lock_ns(self, timeout_ns: i64) -> ReadGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_rwlock_try_read_lock_ns(lp, timeout_ns) == 0 {
            return ReadGuard { lock_ptr: 0, owner_ptr: 0 }
        }
        ReadGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Acquires an exclusive write lock and returns a lexical RAII `WriteGuard[T]`.
    pub must fn write_lock(self) -> WriteGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_rwlock_write_lock(lp)
        WriteGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Non-blocking exclusive write lock. Check `guard.is_locked()`.
    pub must fn try_write_lock(self) -> WriteGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_rwlock_try_write_lock(lp) == 0 {
            return WriteGuard { lock_ptr: 0, owner_ptr: 0 }
        }
        WriteGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Timed exclusive write lock. Check `guard.is_locked()`.
    pub must fn try_write_lock_ns(self, timeout_ns: i64) -> WriteGuard[T] of(self) {
        let lp = __mem.addr_of(self.state)
        if rt_core.grace_rwlock_try_write_lock_ns(lp, timeout_ns) == 0 {
            return WriteGuard { lock_ptr: 0, owner_ptr: 0 }
        }
        WriteGuard { lock_ptr: lp, owner_ptr: __mem.ptr_of(self) }
    }

    /// Replaces the protected value under write lock, dropping the previous value.
    pub fn set(self, take value: T) {
        let lp = __mem.addr_of(self.state)
        rt_core.grace_rwlock_write_lock(lp)
        defer { rt_core.grace_rwlock_write_unlock(lp) }
        var cell = __mem.ptr_of(self) as RwLock[T]
        __mem.drop_val(cell.value)
        cell.value = take value
    }

    /// Consumes the lock and returns the owned inner value without locking.
    pub fn into_inner(take self) -> T {
        take self.value
    }

    fn __drop(mut self) {
        __mem.drop_val(self.value)
    }
}

// ---------------------------------------------------------------------------
// 5. Thread-Safe Atomic Reference Counting (`Shared[T]`)
// ---------------------------------------------------------------------------

struct __SharedCell[T] {
    refs: i64,
    value: T,
}

/// Thread-safe atomically reference-counted shared owner (ordinary affine `Drop`).
/// Pair `Shared[Mutex[T]]` or `Shared[RwLock[T]]` for multi-threaded shared ownership
/// across detached threads or pools.
pub struct Shared[T] {
    cell_ptr: i64,
}

impl[T] Shared[T] {
    /// Allocates a new reference-counted cell owning `value`.
    pub fn new(take value: T) -> Shared[T] {
        let cp = __mem.ptr_of(__SharedCell { refs: 1, value: take value })
        Shared { cell_ptr: cp }
    }

    /// Increments the atomic reference count and returns a new handle to the same value.
    pub fn clone(self) -> Shared[T] {
        assert(self.cell_ptr != 0, "cloned moved Shared")
        let _ = __atomic.xadd(self.cell_ptr, 1)
        Shared { cell_ptr: self.cell_ptr }
    }

    /// Returns a borrowed reference to the shared value.
    pub fn get(self) -> ref T of(self) {
        assert(self.cell_ptr != 0, "dereferenced moved Shared")
        (self.cell_ptr as __SharedCell[T]).value
    }

    /// Returns the current strong reference count snapshot.
    pub fn strong_count(self) -> i64 {
        if self.cell_ptr == 0 { return 0 }
        __atomic.load(self.cell_ptr, 2)
    }

    fn __drop(mut self) {
        if self.cell_ptr != 0 {
            let prev = __atomic.xadd(self.cell_ptr, -1)
            if prev == 1 {
                let cell = self.cell_ptr as __SharedCell[T]
                __mem.drop_val(cell.value)
                rt_alloc.grace_free(self.cell_ptr)
            }
            self.cell_ptr = 0
        }
    }
}

// ---------------------------------------------------------------------------
// 6. Condition Variable (`Condvar`), `Barrier`, `Once`, `Semaphore`
// ---------------------------------------------------------------------------

/// A waiter-tracked condition variable with inline 16-byte futex state.
/// `notify_one` and `notify_all` perform zero syscalls when no threads are waiting.
pub struct Condvar {
    seq: i64,
    waiters: i64,
}

impl Condvar {
    pub fn new() -> Condvar {
        Condvar { seq: 0, waiters: 0 }
    }

    /// Atomically releases `guard`'s mutex while waiting and reacquires it before returning.
    /// Statically requires holding a `LockGuard[T]`.
    pub fn wait[T](self, mut guard: LockGuard[T]) {
        assert(guard.lock_ptr != 0, "Condvar.wait requires a locked LockGuard")
        rt_core.grace_condvar_wait(__mem.addr_of(self.seq), guard.lock_ptr)
    }

    /// Waits up to `timeout_ns` nanoseconds, returning `true` if the wait timed out.
    pub fn wait_timeout_ns[T](self, mut guard: LockGuard[T], timeout_ns: i64) -> bool {
        assert(guard.lock_ptr != 0, "Condvar.wait_timeout_ns requires a locked LockGuard")
        rt_core.grace_condvar_wait_ns(__mem.addr_of(self.seq), guard.lock_ptr, timeout_ns) != 0
    }

    /// Repeatedly waits while `pred(guard.get())` returns `true`, eliminating
    /// spurious-wakeup bugs by construction.
    pub fn wait_while[T](self, mut guard: LockGuard[T], pred: fn(ref T) -> bool) {
        assert(guard.lock_ptr != 0, "Condvar.wait_while requires a locked LockGuard")
        let cv = __mem.addr_of(self.seq)
        while pred((guard.owner_ptr as Mutex[T]).value) {
            rt_core.grace_condvar_wait(cv, guard.lock_ptr)
        }
    }

    /// Low-level wait for use with a locked `RawMutex`.
    pub fn wait_raw(self, mu: RawMutex) {
        rt_core.grace_condvar_wait(__mem.addr_of(self.seq), __mem.addr_of(mu.state))
    }

    /// Low-level timed wait for use with a locked `RawMutex`. Returns `true` on timeout.
    pub fn wait_raw_timeout_ns(self, mu: RawMutex, timeout_ns: i64) -> bool {
        rt_core.grace_condvar_wait_ns(__mem.addr_of(self.seq), __mem.addr_of(mu.state), timeout_ns) != 0
    }

    pub fn notify_one(self) {
        rt_core.grace_condvar_notify_one(__mem.addr_of(self.seq))
    }

    pub fn notify_all(self) {
        rt_core.grace_condvar_notify_all(__mem.addr_of(self.seq))
    }

    fn __drop(mut self) {}
}

/// A reusable rendezvous for a fixed number of threads or simulated fibers.
pub struct Barrier {
    count: i64,
    arrived: i64,
    gen: i64,
}

impl Barrier {
    /// Counts below one create a single-participant barrier.
    pub fn new(count: i64) -> Barrier {
        Barrier { count: if count > 0 { count } else { 1 }, arrived: 0, gen: 0 }
    }

    /// Blocks until all participants arrive. Exactly one gets `true` per round.
    pub fn wait(self) -> bool {
        rt_core.grace_barrier_wait(__mem.addr_of(self.count)) != 0
    }

    fn __drop(mut self) {}
}

/// Performs initialization once, including when several threads race to do it.
pub struct Once {
    state: i64,
}

impl Once {
    pub fn new() -> Once {
        Once { state: 0 }
    }

    /// All callers wait for the winning initializer to return.
    pub fn call_once(self, init: fn()) {
        rt_core.grace_once_call_once(__mem.addr_of(self.state), __mem.ptr_of(init))
    }

    /// Returns `true` if initialization has completed.
    pub fn is_completed(self) -> bool {
        rt_core.grace_once_is_completed(__mem.addr_of(self.state)) != 0
    }

    fn __drop(mut self) {}
}

/// A counting semaphore. One release admits one waiting or future caller.
pub struct Semaphore {
    count: i64,
    waiters: i64,
}

impl Semaphore {
    pub fn new(permits: i64) -> Semaphore {
        Semaphore { count: if permits > 0 { permits } else { 0 }, waiters: 0 }
    }

    pub fn acquire(self) {
        rt_core.grace_semaphore_acquire(__mem.addr_of(self.count))
    }

    pub fn try_acquire(self) -> bool {
        rt_core.grace_semaphore_try_acquire(__mem.addr_of(self.count)) != 0
    }

    pub fn try_acquire_ns(self, timeout_ns: i64) -> bool {
        rt_core.grace_semaphore_try_acquire_ns(__mem.addr_of(self.count), timeout_ns) != 0
    }

    pub fn release(self) {
        rt_core.grace_semaphore_release(__mem.addr_of(self.count))
    }

    fn __drop(mut self) {}
}

// ---------------------------------------------------------------------------
// 7. Generic Bounded MPMC FIFO Channel (`Channel[T]`)
// ---------------------------------------------------------------------------

/// Error thrown by `Channel[T].recv`, `try_recv`, and `recv_timeout_ns`.
pub copy enum RecvError {
    Empty,
    Closed,
    Timeout,
}

// Single-word slot wrapper so `Channel[T]` stores every `T` (scalars, floats,
// strings, struct handles, containers) as an independent 8-byte slot without
// flat-Vec inline aliasing on ring wraparound.
struct __ChanSlot[T] {
    val: T,
}

/// A bounded FIFO channel of type `T` shared by any number of senders and
/// receivers with inline mutex/condvar state. Closing wakes both sides and
/// preserves buffered items; dropping drains and frees any unconsumed items.
pub struct Channel[T] {
    buf_ptr: i64,
    cap: i64,
    head: i64,
    tail: i64,
    count: i64,
    closed: i64,
    mu: i64,
    not_empty_seq: i64,
    not_empty_waiters: i64,
    not_full_seq: i64,
    not_full_waiters: i64,
}

impl[T] Channel[T] {
    /// Capacities below one create a one-slot buffer.
    pub fn new(capacity: i64) -> Channel[T] {
        let cap = if capacity > 0 { capacity } else { 1 }
        let bytes = rt_alloc.rt_size_mul(cap, 8)
        let bp = rt_alloc.grace_alloc(bytes)
        __mem.memset(bp, 0, bytes)
        Channel {
            buf_ptr: bp,
            cap: cap,
            head: 0,
            tail: 0,
            count: 0,
            closed: 0,
            mu: 0,
            not_empty_seq: 0,
            not_empty_waiters: 0,
            not_full_seq: 0,
            not_full_waiters: 0,
        }
    }

    /// Waits for room and enqueues `value`. Returns `false` if closed.
    pub fn send(self, take value: T) -> bool {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        let not_empty = __mem.addr_of(ch.not_empty_seq)
        let not_full = __mem.addr_of(ch.not_full_seq)
        rt_core.grace_mutex_lock(mu)
        while ch.count >= ch.cap && ch.closed == 0 {
            rt_core.grace_condvar_wait(not_full, mu)
        }
        if ch.closed != 0 {
            rt_core.grace_mutex_unlock(mu)
            return false
        }
        let idx = ch.tail
        var slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
        slot.val = take value
        var nt = idx + 1
        if nt >= ch.cap { nt = 0 }
        ch.tail = nt
        __atomic.store(__mem.addr_of(ch.count), ch.count + 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_one(not_empty)
        true
    }

    /// Enqueues `value` without waiting. Returns `false` if full or closed.
    pub fn try_send(self, take value: T) -> bool {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        let not_empty = __mem.addr_of(ch.not_empty_seq)
        rt_core.grace_mutex_lock(mu)
        if ch.closed != 0 || ch.count >= ch.cap {
            rt_core.grace_mutex_unlock(mu)
            return false
        }
        let idx = ch.tail
        var slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
        slot.val = take value
        var nt = idx + 1
        if nt >= ch.cap { nt = 0 }
        ch.tail = nt
        __atomic.store(__mem.addr_of(ch.count), ch.count + 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_one(not_empty)
        true
    }

    /// Waits up to `timeout_ns` nanoseconds for room. Returns `false` if closed or timed out.
    pub fn send_timeout_ns(self, take value: T, timeout_ns: i64) -> bool {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        let not_empty = __mem.addr_of(ch.not_empty_seq)
        let not_full = __mem.addr_of(ch.not_full_seq)
        rt_core.grace_mutex_lock(mu)
        if ch.closed == 0 && ch.count < ch.cap {
            let idx = ch.tail
            var slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
            slot.val = take value
            var nt = idx + 1
            if nt >= ch.cap { nt = 0 }
            ch.tail = nt
            __atomic.store(__mem.addr_of(ch.count), ch.count + 1, 3)
            rt_core.grace_mutex_unlock(mu)
            rt_core.grace_condvar_notify_one(not_empty)
            return true
        }
        if timeout_ns <= 0 || ch.closed != 0 {
            rt_core.grace_mutex_unlock(mu)
            return false
        }
        let now0 = rt_core.grace_clock_now_ns()
        let deadline = now0 + timeout_ns
        while ch.count >= ch.cap && ch.closed == 0 {
            let rem = deadline - rt_core.grace_clock_now_ns()
            if rem <= 0 {
                rt_core.grace_mutex_unlock(mu)
                return false
            }
            let _ = rt_core.grace_condvar_wait_ns(not_full, mu, rem)
        }
        if ch.closed != 0 {
            rt_core.grace_mutex_unlock(mu)
            return false
        }
        let idx = ch.tail
        var slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
        slot.val = take value
        var nt = idx + 1
        if nt >= ch.cap { nt = 0 }
        ch.tail = nt
        __atomic.store(__mem.addr_of(ch.count), ch.count + 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_one(not_empty)
        true
    }

    /// Waits for a value and returns it, or throws `RecvError.Closed` when closed
    /// and drained.
    pub fn recv(self) -> T throws RecvError {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        let not_empty = __mem.addr_of(ch.not_empty_seq)
        let not_full = __mem.addr_of(ch.not_full_seq)
        rt_core.grace_mutex_lock(mu)
        while ch.count == 0 && ch.closed == 0 {
            rt_core.grace_condvar_wait(not_empty, mu)
        }
        if ch.count == 0 {
            rt_core.grace_mutex_unlock(mu)
            throw RecvError.Closed
        }
        let idx = ch.head
        let slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
        let item = take slot.val
        var nh = idx + 1
        if nh >= ch.cap { nh = 0 }
        ch.head = nh
        __atomic.store(__mem.addr_of(ch.count), ch.count - 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_one(not_full)
        item
    }

    /// Receives without waiting, throwing `RecvError.Empty` or `RecvError.Closed`.
    pub fn try_recv(self) -> T throws RecvError {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        let not_full = __mem.addr_of(ch.not_full_seq)
        rt_core.grace_mutex_lock(mu)
        if ch.count == 0 {
            let is_cl = ch.closed != 0
            rt_core.grace_mutex_unlock(mu)
            if is_cl { throw RecvError.Closed }
            throw RecvError.Empty
        }
        let idx = ch.head
        let slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
        let item = take slot.val
        var nh = idx + 1
        if nh >= ch.cap { nh = 0 }
        ch.head = nh
        __atomic.store(__mem.addr_of(ch.count), ch.count - 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_one(not_full)
        item
    }

    /// Waits up to `timeout_ns` nanoseconds for a value, throwing `RecvError.Timeout`
    /// or `RecvError.Closed`.
    pub fn recv_timeout_ns(self, timeout_ns: i64) -> T throws RecvError {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        let not_empty = __mem.addr_of(ch.not_empty_seq)
        let not_full = __mem.addr_of(ch.not_full_seq)
        rt_core.grace_mutex_lock(mu)
        if ch.count > 0 {
            let idx = ch.head
            let slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
            let item = take slot.val
            var nh = idx + 1
            if nh >= ch.cap { nh = 0 }
            ch.head = nh
            __atomic.store(__mem.addr_of(ch.count), ch.count - 1, 3)
            rt_core.grace_mutex_unlock(mu)
            rt_core.grace_condvar_notify_one(not_full)
            return item
        }
        if ch.closed != 0 {
            rt_core.grace_mutex_unlock(mu)
            throw RecvError.Closed
        }
        if timeout_ns <= 0 {
            rt_core.grace_mutex_unlock(mu)
            throw RecvError.Timeout
        }
        let now0 = rt_core.grace_clock_now_ns()
        let deadline = now0 + timeout_ns
        while ch.count == 0 && ch.closed == 0 {
            let rem = deadline - rt_core.grace_clock_now_ns()
            if rem <= 0 {
                rt_core.grace_mutex_unlock(mu)
                throw RecvError.Timeout
            }
            let _ = rt_core.grace_condvar_wait_ns(not_empty, mu, rem)
        }
        if ch.count == 0 {
            rt_core.grace_mutex_unlock(mu)
            throw RecvError.Closed
        }
        let idx = ch.head
        let slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
        let item = take slot.val
        var nh = idx + 1
        if nh >= ch.cap { nh = 0 }
        ch.head = nh
        __atomic.store(__mem.addr_of(ch.count), ch.count - 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_one(not_full)
        item
    }

    /// Waits for a value, or returns `fallback` if the channel is closed and drained.
    pub fn recv_or(self, take fallback: T) -> T {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        let not_empty = __mem.addr_of(ch.not_empty_seq)
        let not_full = __mem.addr_of(ch.not_full_seq)
        rt_core.grace_mutex_lock(mu)
        while ch.count == 0 && ch.closed == 0 {
            rt_core.grace_condvar_wait(not_empty, mu)
        }
        if ch.count == 0 {
            rt_core.grace_mutex_unlock(mu)
            return fallback
        }
        let idx = ch.head
        let slot = (ch.buf_ptr + idx * 8) as __ChanSlot[T]
        let item = take slot.val
        var nh = idx + 1
        if nh >= ch.cap { nh = 0 }
        ch.head = nh
        __atomic.store(__mem.addr_of(ch.count), ch.count - 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_one(not_full)
        item
    }

    /// Returns a snapshot of the buffered item count.
    pub fn len(self) -> i64 {
        __atomic.load(__mem.addr_of(self.count), 2)
    }

    /// Returns the channel buffer capacity.
    pub fn capacity(self) -> i64 {
        self.cap
    }

    /// Returns `true` if `close()` has been called.
    pub fn is_closed(self) -> bool {
        __atomic.load(__mem.addr_of(self.closed), 2) != 0
    }

    /// Closes the channel and wakes all waiting senders and receivers.
    pub fn close(self) {
        var ch = __mem.ptr_of(self) as Channel[T]
        let mu = __mem.addr_of(ch.mu)
        rt_core.grace_mutex_lock(mu)
        __atomic.store(__mem.addr_of(ch.closed), 1, 3)
        rt_core.grace_mutex_unlock(mu)
        rt_core.grace_condvar_notify_all(__mem.addr_of(ch.not_empty_seq))
        rt_core.grace_condvar_notify_all(__mem.addr_of(ch.not_full_seq))
    }

    fn __drop(mut self) {
        if self.buf_ptr != 0 {
            var rem = self.count
            var idx = self.head
            while rem > 0 {
                let slot = (self.buf_ptr + idx * 8) as __ChanSlot[T]
                __mem.drop_val(slot.val)
                idx += 1
                if idx >= self.cap { idx = 0 }
                rem -= 1
            }
            rt_alloc.grace_free(self.buf_ptr)
            self.buf_ptr = 0
        }
    }
}
