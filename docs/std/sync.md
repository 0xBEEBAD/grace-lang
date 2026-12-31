# `std.sync`

```grace
use std.sync
```

Grace Synchronization, Atomics & Shared Concurrency Primitives (`std.sync`).

All blocking primitives route contended waits through the fiber-aware runtime:
on OS threads they park via native wait primitives (`futex` on Linux/Android,
`__ulock_wait` on macOS/iOS, `WaitOnAddress` on Windows); inside deterministic
simulation (`with task.deterministic(seed)` + `task.race`) they yield
cooperatively in virtual time and trap cleanly on deadlock.

- **Data-protecting locks (non-poisoning, inline futex state):**
  - `Mutex[T]`: closure-scoped `with_lock(|mut x| ...)` (forbids suspending `ctl`
    effects at compile time) plus lexical `must` RAII `LockGuard[T]` (`lock()`,
    `try_lock()`, `try_lock_ns(timeout_ns)`).
  - `RwLock[T]`: writer-fair, zero-syscall uncontended read/write lock with
    closure-scoped `read(|x| ...)` / `write(|mut x| ...)`, lexical `must` guards
    (`ReadGuard[T]`, `WriteGuard[T]`), timed waits, and atomic `downgrade()`.
    Note: writer-fairness blocks new readers while a writer waits, so do not
    recursively acquire `read_lock()` on the same thread.
- **Shared ownership & message passing:**
  - `Shared[T]`: atomic reference-counted handle (`clone()`, `get()`, `strong_count()`).
  - `Channel[T]`: generic bounded MPMC FIFO (`send`, `try_send`, `send_timeout_ns`,
    `recv`, `try_recv`, `recv_timeout_ns`, `recv_or`, `close`).
- **Coordination & low-level primitives:**
  - `AtomicI64`, `AtomicBool`, `Condvar`, `Barrier`, `Once`, `Semaphore`,
    `RawMutex`, `RawRwLock`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/sync.grace)

## Types & Structs

### `AtomicI64` · [L34](https://github.com/egoist/grace/blob/master/std/sync.grace#L34)

```grace
pub struct AtomicI64
```

Sequentially consistent / ordered 64-bit atomic integer (RAII-freed at scope exit).

### `AtomicBool` · [L98](https://github.com/egoist/grace/blob/master/std/sync.grace#L98)

```grace
pub struct AtomicBool {
    val: i64,
}
```

Inline-storage atomic boolean with explicit memory-ordering helpers.

### `RawMutex` · [L152](https://github.com/egoist/grace/blob/master/std/sync.grace#L152)

```grace
pub struct RawMutex {
    state: i64,
}
```

Low-level mutual-exclusion lock with inline 8-byte futex state.
Prefer data-protecting `Mutex[T]` for application code.

### `RawRwLock` · [L186](https://github.com/egoist/grace/blob/master/std/sync.grace#L186)

```grace
pub struct RawRwLock {
    state: i64,
    writer_seq: i64,
    writer_waiters: i64,
}
```

Low-level writer-fair read-write lock with inline 24-byte futex state and
zero-syscall uncontended fast paths for both readers and writers.
Prefer data-protecting `RwLock[T]` for application code.

### `LockGuard` · [L250](https://github.com/egoist/grace/blob/master/std/sync.grace#L250)

```grace
pub struct LockGuard[T] {
    lock_ptr: i64,
    owner_ptr: i64,
}
```

Lexical RAII guard for a locked `Mutex[T]`. Unlocks automatically at scope exit.
`!Send`: cannot be captured across non-scoped thread boundaries.

### `Mutex` · [L257](https://github.com/egoist/grace/blob/master/std/sync.grace#L257)

```grace
pub struct Mutex[T] {
    state: i64,
    value: T,
}
```

Mutual-exclusion container protecting a value of type `T` with an inline
3-state futex lock (non-poisoning, fiber/simulation-aware).

### `ReadGuard` · [L402](https://github.com/egoist/grace/blob/master/std/sync.grace#L402)

```grace
pub struct ReadGuard[T] {
    lock_ptr: i64,
    owner_ptr: i64,
}
```

Lexical RAII guard for a shared read lock on `RwLock[T]`. `!Send`.

### `WriteGuard` · [L408](https://github.com/egoist/grace/blob/master/std/sync.grace#L408)

```grace
pub struct WriteGuard[T] {
    lock_ptr: i64,
    owner_ptr: i64,
}
```

Lexical RAII guard for an exclusive write lock on `RwLock[T]`. `!Send`.

### `RwLock` · [L418](https://github.com/egoist/grace/blob/master/std/sync.grace#L418)

```grace
pub struct RwLock[T] {
    state: i64,
    writer_seq: i64,
    writer_waiters: i64,
    value: T,
}
```

Writer-fair read-write lock protecting a value of type `T` with inline 24-byte
futex state and zero-syscall uncontended read and write fast paths.

Writer-fairness blocks new readers while a writer waits; never acquire a
recursive `read_lock()` on a thread that already holds a read lock.

### `Shared` · [L632](https://github.com/egoist/grace/blob/master/std/sync.grace#L632)

```grace
pub struct Shared[T] {
    cell_ptr: i64,
}
```

Thread-safe atomically reference-counted shared owner (ordinary affine `Drop`).
Pair `Shared[Mutex[T]]` or `Shared[RwLock[T]]` for multi-threaded shared ownership
across detached threads or pools.

### `Condvar` · [L681](https://github.com/egoist/grace/blob/master/std/sync.grace#L681)

```grace
pub struct Condvar {
    seq: i64,
    waiters: i64,
}
```

A waiter-tracked condition variable with inline 16-byte futex state.
`notify_one` and `notify_all` perform zero syscalls when no threads are waiting.

### `Barrier` · [L736](https://github.com/egoist/grace/blob/master/std/sync.grace#L736)

```grace
pub struct Barrier {
    count: i64,
    arrived: i64,
    gen: i64,
}
```

A reusable rendezvous for a fixed number of threads or simulated fibers.

### `Once` · [L757](https://github.com/egoist/grace/blob/master/std/sync.grace#L757)

```grace
pub struct Once {
    state: i64,
}
```

Performs initialization once, including when several threads race to do it.

### `Semaphore` · [L780](https://github.com/egoist/grace/blob/master/std/sync.grace#L780)

```grace
pub struct Semaphore {
    count: i64,
    waiters: i64,
}
```

A counting semaphore. One release admits one waiting or future caller.

### `Channel` · [L830](https://github.com/egoist/grace/blob/master/std/sync.grace#L830)

```grace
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
```

A bounded FIFO channel of type `T` shared by any number of senders and
receivers with inline mutex/condvar state. Closing wakes both sides and
preserves buffered items; dropping drains and frees any unconsumed items.

## Enums

### `RecvError` · [L814](https://github.com/egoist/grace/blob/master/std/sync.grace#L814)

```grace
pub copy enum RecvError {
    Empty,
    Closed,
    Timeout,
}
```

Error thrown by `Channel[T].recv`, `try_recv`, and `recv_timeout_ns`.

## Functions

### `atomic_inc` · [L68](https://github.com/egoist/grace/blob/master/std/sync.grace#L68)

```grace
pub fn atomic_inc(a: AtomicI64) -> i64
```

Atomically increments `a` by 1 and returns its previous value.

### `atomic_dec` · [L73](https://github.com/egoist/grace/blob/master/std/sync.grace#L73)

```grace
pub fn atomic_dec(a: AtomicI64) -> i64
```

Atomically decrements `a` by 1 and returns its previous value.

### `atomic_swap` · [L78](https://github.com/egoist/grace/blob/master/std/sync.grace#L78)

```grace
pub fn atomic_swap(a: AtomicI64, value: i64) -> i64
```

Replaces an atomic integer and returns its previous value.

### `atomic_fetch_and` · [L83](https://github.com/egoist/grace/blob/master/std/sync.grace#L83)

```grace
pub fn atomic_fetch_and(a: AtomicI64, mask: i64) -> i64
```

Clears bits outside `mask` and returns the previous value.

### `atomic_fetch_or` · [L88](https://github.com/egoist/grace/blob/master/std/sync.grace#L88)

```grace
pub fn atomic_fetch_or(a: AtomicI64, mask: i64) -> i64
```

Sets bits in `mask` and returns the previous value.

### `atomic_fetch_xor` · [L93](https://github.com/egoist/grace/blob/master/std/sync.grace#L93)

```grace
pub fn atomic_fetch_xor(a: AtomicI64, mask: i64) -> i64
```

Toggles bits in `mask` and returns the previous value.

## Methods

### `AtomicI64.new` · [L38](https://github.com/egoist/grace/blob/master/std/sync.grace#L38)

```grace
pub fn new(initial: i64) -> AtomicI64
```

Allocates a new atomic integer initialized to `initial`.

### `AtomicI64.load` · [L40](https://github.com/egoist/grace/blob/master/std/sync.grace#L40)

```grace
pub fn load(self) -> i64
```

Atomically loads the current value (`seq_cst`).

### `AtomicI64.load_relaxed` · [L42](https://github.com/egoist/grace/blob/master/std/sync.grace#L42)

```grace
pub fn load_relaxed(self) -> i64
```

Atomically loads the current value with `relaxed` ordering.

### `AtomicI64.load_acquire` · [L44](https://github.com/egoist/grace/blob/master/std/sync.grace#L44)

```grace
pub fn load_acquire(self) -> i64
```

Atomically loads the current value with `acquire` ordering.

### `AtomicI64.store` · [L46](https://github.com/egoist/grace/blob/master/std/sync.grace#L46)

```grace
pub fn store(self, val: i64)
```

Atomically stores `val` (`seq_cst`).

### `AtomicI64.store_relaxed` · [L48](https://github.com/egoist/grace/blob/master/std/sync.grace#L48)

```grace
pub fn store_relaxed(self, val: i64)
```

Atomically stores `val` with `relaxed` ordering.

### `AtomicI64.store_release` · [L50](https://github.com/egoist/grace/blob/master/std/sync.grace#L50)

```grace
pub fn store_release(self, val: i64)
```

Atomically stores `val` with `release` ordering.

### `AtomicI64.swap` · [L52](https://github.com/egoist/grace/blob/master/std/sync.grace#L52)

```grace
pub fn swap(self, val: i64) -> i64
```

Atomically replaces the value with `val` and returns the previous value.

### `AtomicI64.fetch_add` · [L54](https://github.com/egoist/grace/blob/master/std/sync.grace#L54)

```grace
pub fn fetch_add(self, delta: i64) -> i64
```

Atomically adds `delta` and returns the previous value.

### `AtomicI64.fetch_sub` · [L56](https://github.com/egoist/grace/blob/master/std/sync.grace#L56)

```grace
pub fn fetch_sub(self, delta: i64) -> i64
```

Atomically subtracts `delta` and returns the previous value.

### `AtomicI64.fetch_and` · [L58](https://github.com/egoist/grace/blob/master/std/sync.grace#L58)

```grace
pub fn fetch_and(self, mask: i64) -> i64
```

Atomically bitwise-ANDs `mask` and returns the previous value.

### `AtomicI64.fetch_or` · [L60](https://github.com/egoist/grace/blob/master/std/sync.grace#L60)

```grace
pub fn fetch_or(self, mask: i64) -> i64
```

Atomically bitwise-ORs `mask` and returns the previous value.

### `AtomicI64.fetch_xor` · [L62](https://github.com/egoist/grace/blob/master/std/sync.grace#L62)

```grace
pub fn fetch_xor(self, mask: i64) -> i64
```

Atomically bitwise-XORs `mask` and returns the previous value.

### `AtomicI64.cas` · [L64](https://github.com/egoist/grace/blob/master/std/sync.grace#L64)

```grace
pub fn cas(self, expected: i64, new_val: i64) -> bool
```

Atomically compares against `expected` and swaps in `new_val`; returns `true` on success.

### `AtomicBool.new` · [L103](https://github.com/egoist/grace/blob/master/std/sync.grace#L103)

```grace
pub fn new(initial: bool) -> AtomicBool
```

### `AtomicBool.load` · [L107](https://github.com/egoist/grace/blob/master/std/sync.grace#L107)

```grace
pub fn load(self) -> bool
```

### `AtomicBool.load_relaxed` · [L111](https://github.com/egoist/grace/blob/master/std/sync.grace#L111)

```grace
pub fn load_relaxed(self) -> bool
```

### `AtomicBool.load_acquire` · [L115](https://github.com/egoist/grace/blob/master/std/sync.grace#L115)

```grace
pub fn load_acquire(self) -> bool
```

### `AtomicBool.store` · [L119](https://github.com/egoist/grace/blob/master/std/sync.grace#L119)

```grace
pub fn store(self, value: bool)
```

### `AtomicBool.store_relaxed` · [L123](https://github.com/egoist/grace/blob/master/std/sync.grace#L123)

```grace
pub fn store_relaxed(self, value: bool)
```

### `AtomicBool.store_release` · [L127](https://github.com/egoist/grace/blob/master/std/sync.grace#L127)

```grace
pub fn store_release(self, value: bool)
```

### `AtomicBool.swap` · [L131](https://github.com/egoist/grace/blob/master/std/sync.grace#L131)

```grace
pub fn swap(self, value: bool) -> bool
```

### `AtomicBool.cas` · [L135](https://github.com/egoist/grace/blob/master/std/sync.grace#L135)

```grace
pub fn cas(self, expected: bool, new_val: bool) -> bool
```

### `RawMutex.new` · [L157](https://github.com/egoist/grace/blob/master/std/sync.grace#L157)

```grace
pub fn new() -> RawMutex
```

### `RawMutex.lock` · [L162](https://github.com/egoist/grace/blob/master/std/sync.grace#L162)

```grace
pub fn lock(self)
```

### `RawMutex.try_lock` · [L167](https://github.com/egoist/grace/blob/master/std/sync.grace#L167)

```grace
pub fn try_lock(self) -> bool
```

### `RawMutex.try_lock_ns` · [L171](https://github.com/egoist/grace/blob/master/std/sync.grace#L171)

```grace
pub fn try_lock_ns(self, timeout_ns: i64) -> bool
```

### `RawMutex.unlock` · [L176](https://github.com/egoist/grace/blob/master/std/sync.grace#L176)

```grace
pub fn unlock(self)
```

### `RawRwLock.new` · [L193](https://github.com/egoist/grace/blob/master/std/sync.grace#L193)

```grace
pub fn new() -> RawRwLock
```

### `RawRwLock.read_lock` · [L198](https://github.com/egoist/grace/blob/master/std/sync.grace#L198)

```grace
pub fn read_lock(self)
```

### `RawRwLock.try_read_lock` · [L203](https://github.com/egoist/grace/blob/master/std/sync.grace#L203)

```grace
pub fn try_read_lock(self) -> bool
```

### `RawRwLock.try_read_lock_ns` · [L207](https://github.com/egoist/grace/blob/master/std/sync.grace#L207)

```grace
pub fn try_read_lock_ns(self, timeout_ns: i64) -> bool
```

### `RawRwLock.read_unlock` · [L212](https://github.com/egoist/grace/blob/master/std/sync.grace#L212)

```grace
pub fn read_unlock(self)
```

### `RawRwLock.write_lock` · [L217](https://github.com/egoist/grace/blob/master/std/sync.grace#L217)

```grace
pub fn write_lock(self)
```

### `RawRwLock.try_write_lock` · [L222](https://github.com/egoist/grace/blob/master/std/sync.grace#L222)

```grace
pub fn try_write_lock(self) -> bool
```

### `RawRwLock.try_write_lock_ns` · [L226](https://github.com/egoist/grace/blob/master/std/sync.grace#L226)

```grace
pub fn try_write_lock_ns(self, timeout_ns: i64) -> bool
```

### `RawRwLock.write_unlock` · [L231](https://github.com/egoist/grace/blob/master/std/sync.grace#L231)

```grace
pub fn write_unlock(self)
```

### `RawRwLock.downgrade` · [L237](https://github.com/egoist/grace/blob/master/std/sync.grace#L237)

```grace
pub fn downgrade(self)
```

Atomically downgrades an active write lock to a shared read lock.

### `LockGuard.is_locked` · [L264](https://github.com/egoist/grace/blob/master/std/sync.grace#L264)

```grace
pub fn is_locked(self) -> bool
```

Returns `true` if this guard currently holds the lock.

### `LockGuard.get` · [L269](https://github.com/egoist/grace/blob/master/std/sync.grace#L269)

```grace
pub fn get(self) -> ref T of(self)
```

Returns a read-only reference to the protected value.

### `LockGuard.get_mut` · [L275](https://github.com/egoist/grace/blob/master/std/sync.grace#L275)

```grace
pub fn get_mut(mut self) -> ref mut T of(self)
```

Returns an exclusive mutable reference to the protected value.

### `LockGuard.set` · [L281](https://github.com/egoist/grace/blob/master/std/sync.grace#L281)

```grace
pub fn set(mut self, take value: T)
```

Drops the previous protected value and stores `value`.

### `LockGuard.replace` · [L289](https://github.com/egoist/grace/blob/master/std/sync.grace#L289)

```grace
pub fn replace(mut self, take value: T) -> T
```

Replaces the protected value and returns the previous value.

### `LockGuard.unlock` · [L298](https://github.com/egoist/grace/blob/master/std/sync.grace#L298)

```grace
pub fn unlock(mut self)
```

Explicitly releases the lock early (useful for hand-over-hand locking).

### `Mutex.new` · [L315](https://github.com/egoist/grace/blob/master/std/sync.grace#L315)

```grace
pub fn new(take value: T) -> Mutex[T]
```

Creates a new unlocked `Mutex[T]` owning `value`.

### `Mutex.with_lock` · [L322](https://github.com/egoist/grace/blob/master/std/sync.grace#L322)

```grace
pub fn with_lock[R](self, f: fn(mut T) -> R) -> R
```

Acquires the mutex, invokes `f` with exclusive mutable access to the
protected value, and releases the lock on exit (including early returns/throws).
Suspending `ctl` effects are rejected at compile time inside `f`.

### `Mutex.try_with_lock` · [L332](https://github.com/egoist/grace/blob/master/std/sync.grace#L332)

```grace
pub fn try_with_lock(self, f: fn(mut T)) -> bool
```

Attempts to acquire the mutex without blocking; runs `f` and returns `true`
if acquired, or returns `false` immediately if contended.

### `Mutex.lock` · [L342](https://github.com/egoist/grace/blob/master/std/sync.grace#L342)

```grace
pub must fn lock(self) -> LockGuard[T] of(self)
```

Acquires the mutex and returns a lexical RAII `LockGuard[T]`.

### `Mutex.try_lock` · [L349](https://github.com/egoist/grace/blob/master/std/sync.grace#L349)

```grace
pub must fn try_lock(self) -> LockGuard[T] of(self)
```

Attempts to acquire the mutex without blocking. Check `guard.is_locked()`.

### `Mutex.try_lock_ns` · [L358](https://github.com/egoist/grace/blob/master/std/sync.grace#L358)

```grace
pub must fn try_lock_ns(self, timeout_ns: i64) -> LockGuard[T] of(self)
```

Attempts to acquire the mutex within `timeout_ns` nanoseconds. Check `guard.is_locked()`.

### `Mutex.set` · [L367](https://github.com/egoist/grace/blob/master/std/sync.grace#L367)

```grace
pub fn set(self, take value: T)
```

Replaces the protected value under lock, dropping the previous value.

### `Mutex.replace` · [L377](https://github.com/egoist/grace/blob/master/std/sync.grace#L377)

```grace
pub fn replace(self, take value: T) -> T
```

Swaps in `value` under lock and returns the previous value.

### `Mutex.into_inner` · [L388](https://github.com/egoist/grace/blob/master/std/sync.grace#L388)

```grace
pub fn into_inner(take self) -> T
```

Consumes the mutex and returns the owned inner value without locking.

### `ReadGuard.is_locked` · [L426](https://github.com/egoist/grace/blob/master/std/sync.grace#L426)

```grace
pub fn is_locked(self) -> bool
```

### `ReadGuard.get` · [L430](https://github.com/egoist/grace/blob/master/std/sync.grace#L430)

```grace
pub fn get(self) -> ref T of(self)
```

### `ReadGuard.unlock` · [L435](https://github.com/egoist/grace/blob/master/std/sync.grace#L435)

```grace
pub fn unlock(mut self)
```

### `WriteGuard.is_locked` · [L451](https://github.com/egoist/grace/blob/master/std/sync.grace#L451)

```grace
pub fn is_locked(self) -> bool
```

### `WriteGuard.get` · [L455](https://github.com/egoist/grace/blob/master/std/sync.grace#L455)

```grace
pub fn get(self) -> ref T of(self)
```

### `WriteGuard.get_mut` · [L460](https://github.com/egoist/grace/blob/master/std/sync.grace#L460)

```grace
pub fn get_mut(mut self) -> ref mut T of(self)
```

### `WriteGuard.set` · [L465](https://github.com/egoist/grace/blob/master/std/sync.grace#L465)

```grace
pub fn set(mut self, take value: T)
```

### `WriteGuard.replace` · [L472](https://github.com/egoist/grace/blob/master/std/sync.grace#L472)

```grace
pub fn replace(mut self, take value: T) -> T
```

### `WriteGuard.downgrade` · [L482](https://github.com/egoist/grace/blob/master/std/sync.grace#L482)

```grace
pub must fn downgrade(mut self) -> ReadGuard[T]
```

Atomically downgrades this exclusive write lock into a shared `ReadGuard[T]`
without releasing the lock.

### `WriteGuard.unlock` · [L491](https://github.com/egoist/grace/blob/master/std/sync.grace#L491)

```grace
pub fn unlock(mut self)
```

### `RwLock.new` · [L508](https://github.com/egoist/grace/blob/master/std/sync.grace#L508)

```grace
pub fn new(take value: T) -> RwLock[T]
```

Creates a new unlocked `RwLock[T]` owning `value`.

### `RwLock.read` · [L514](https://github.com/egoist/grace/blob/master/std/sync.grace#L514)

```grace
pub fn read[R](self, f: fn(ref T) -> R) -> R
```

Acquires a shared read lock, invokes `f` with an immutable `ref T`, and
releases on exit. Mutating the argument or suspending (`ctl`) is a compile error.

### `RwLock.try_read` · [L522](https://github.com/egoist/grace/blob/master/std/sync.grace#L522)

```grace
pub fn try_read(self, f: fn(ref T)) -> bool
```

Attempts a non-blocking shared read lock; runs `f` and returns `true` if acquired.

### `RwLock.write` · [L532](https://github.com/egoist/grace/blob/master/std/sync.grace#L532)

```grace
pub fn write[R](self, f: fn(mut T) -> R) -> R
```

Acquires an exclusive write lock, invokes `f` with `mut T`, and releases on exit.
Suspending `ctl` effects are rejected at compile time inside `f`.

### `RwLock.try_write` · [L541](https://github.com/egoist/grace/blob/master/std/sync.grace#L541)

```grace
pub fn try_write(self, f: fn(mut T)) -> bool
```

Attempts a non-blocking exclusive write lock; runs `f` and returns `true` if acquired.

### `RwLock.read_lock` · [L551](https://github.com/egoist/grace/blob/master/std/sync.grace#L551)

```grace
pub must fn read_lock(self) -> ReadGuard[T] of(self)
```

Acquires a shared read lock and returns a lexical RAII `ReadGuard[T]`.

### `RwLock.try_read_lock` · [L558](https://github.com/egoist/grace/blob/master/std/sync.grace#L558)

```grace
pub must fn try_read_lock(self) -> ReadGuard[T] of(self)
```

Non-blocking shared read lock. Check `guard.is_locked()`.

### `RwLock.try_read_lock_ns` · [L567](https://github.com/egoist/grace/blob/master/std/sync.grace#L567)

```grace
pub must fn try_read_lock_ns(self, timeout_ns: i64) -> ReadGuard[T] of(self)
```

Timed shared read lock. Check `guard.is_locked()`.

### `RwLock.write_lock` · [L576](https://github.com/egoist/grace/blob/master/std/sync.grace#L576)

```grace
pub must fn write_lock(self) -> WriteGuard[T] of(self)
```

Acquires an exclusive write lock and returns a lexical RAII `WriteGuard[T]`.

### `RwLock.try_write_lock` · [L583](https://github.com/egoist/grace/blob/master/std/sync.grace#L583)

```grace
pub must fn try_write_lock(self) -> WriteGuard[T] of(self)
```

Non-blocking exclusive write lock. Check `guard.is_locked()`.

### `RwLock.try_write_lock_ns` · [L592](https://github.com/egoist/grace/blob/master/std/sync.grace#L592)

```grace
pub must fn try_write_lock_ns(self, timeout_ns: i64) -> WriteGuard[T] of(self)
```

Timed exclusive write lock. Check `guard.is_locked()`.

### `RwLock.set` · [L601](https://github.com/egoist/grace/blob/master/std/sync.grace#L601)

```grace
pub fn set(self, take value: T)
```

Replaces the protected value under write lock, dropping the previous value.

### `RwLock.into_inner` · [L611](https://github.com/egoist/grace/blob/master/std/sync.grace#L611)

```grace
pub fn into_inner(take self) -> T
```

Consumes the lock and returns the owned inner value without locking.

### `Shared.new` · [L638](https://github.com/egoist/grace/blob/master/std/sync.grace#L638)

```grace
pub fn new(take value: T) -> Shared[T]
```

Allocates a new reference-counted cell owning `value`.

### `Shared.clone` · [L644](https://github.com/egoist/grace/blob/master/std/sync.grace#L644)

```grace
pub fn clone(self) -> Shared[T]
```

Increments the atomic reference count and returns a new handle to the same value.

### `Shared.get` · [L651](https://github.com/egoist/grace/blob/master/std/sync.grace#L651)

```grace
pub fn get(self) -> ref T of(self)
```

Returns a borrowed reference to the shared value.

### `Shared.strong_count` · [L657](https://github.com/egoist/grace/blob/master/std/sync.grace#L657)

```grace
pub fn strong_count(self) -> i64
```

Returns the current strong reference count snapshot.

### `Condvar.new` · [L687](https://github.com/egoist/grace/blob/master/std/sync.grace#L687)

```grace
pub fn new() -> Condvar
```

### `Condvar.wait` · [L693](https://github.com/egoist/grace/blob/master/std/sync.grace#L693)

```grace
pub fn wait[T](self, mut guard: LockGuard[T])
```

Atomically releases `guard`'s mutex while waiting and reacquires it before returning.
Statically requires holding a `LockGuard[T]`.

### `Condvar.wait_timeout_ns` · [L699](https://github.com/egoist/grace/blob/master/std/sync.grace#L699)

```grace
pub fn wait_timeout_ns[T](self, mut guard: LockGuard[T], timeout_ns: i64) -> bool
```

Waits up to `timeout_ns` nanoseconds, returning `true` if the wait timed out.

### `Condvar.wait_while` · [L706](https://github.com/egoist/grace/blob/master/std/sync.grace#L706)

```grace
pub fn wait_while[T](self, mut guard: LockGuard[T], pred: fn(ref T) -> bool)
```

Repeatedly waits while `pred(guard.get())` returns `true`, eliminating
spurious-wakeup bugs by construction.

### `Condvar.wait_raw` · [L715](https://github.com/egoist/grace/blob/master/std/sync.grace#L715)

```grace
pub fn wait_raw(self, mu: RawMutex)
```

Low-level wait for use with a locked `RawMutex`.

### `Condvar.wait_raw_timeout_ns` · [L720](https://github.com/egoist/grace/blob/master/std/sync.grace#L720)

```grace
pub fn wait_raw_timeout_ns(self, mu: RawMutex, timeout_ns: i64) -> bool
```

Low-level timed wait for use with a locked `RawMutex`. Returns `true` on timeout.

### `Condvar.notify_one` · [L724](https://github.com/egoist/grace/blob/master/std/sync.grace#L724)

```grace
pub fn notify_one(self)
```

### `Condvar.notify_all` · [L728](https://github.com/egoist/grace/blob/master/std/sync.grace#L728)

```grace
pub fn notify_all(self)
```

### `Barrier.new` · [L744](https://github.com/egoist/grace/blob/master/std/sync.grace#L744)

```grace
pub fn new(count: i64) -> Barrier
```

Counts below one create a single-participant barrier.

### `Barrier.wait` · [L749](https://github.com/egoist/grace/blob/master/std/sync.grace#L749)

```grace
pub fn wait(self) -> bool
```

Blocks until all participants arrive. Exactly one gets `true` per round.

### `Once.new` · [L762](https://github.com/egoist/grace/blob/master/std/sync.grace#L762)

```grace
pub fn new() -> Once
```

### `Once.call_once` · [L767](https://github.com/egoist/grace/blob/master/std/sync.grace#L767)

```grace
pub fn call_once(self, init: fn())
```

All callers wait for the winning initializer to return.

### `Once.is_completed` · [L772](https://github.com/egoist/grace/blob/master/std/sync.grace#L772)

```grace
pub fn is_completed(self) -> bool
```

Returns `true` if initialization has completed.

### `Semaphore.new` · [L786](https://github.com/egoist/grace/blob/master/std/sync.grace#L786)

```grace
pub fn new(permits: i64) -> Semaphore
```

### `Semaphore.acquire` · [L790](https://github.com/egoist/grace/blob/master/std/sync.grace#L790)

```grace
pub fn acquire(self)
```

### `Semaphore.try_acquire` · [L794](https://github.com/egoist/grace/blob/master/std/sync.grace#L794)

```grace
pub fn try_acquire(self) -> bool
```

### `Semaphore.try_acquire_ns` · [L798](https://github.com/egoist/grace/blob/master/std/sync.grace#L798)

```grace
pub fn try_acquire_ns(self, timeout_ns: i64) -> bool
```

### `Semaphore.release` · [L802](https://github.com/egoist/grace/blob/master/std/sync.grace#L802)

```grace
pub fn release(self)
```

### `Channel.new` · [L846](https://github.com/egoist/grace/blob/master/std/sync.grace#L846)

```grace
pub fn new(capacity: i64) -> Channel[T]
```

Capacities below one create a one-slot buffer.

### `Channel.send` · [L867](https://github.com/egoist/grace/blob/master/std/sync.grace#L867)

```grace
pub fn send(self, take value: T) -> bool
```

Waits for room and enqueues `value`. Returns `false` if closed.

### `Channel.try_send` · [L893](https://github.com/egoist/grace/blob/master/std/sync.grace#L893)

```grace
pub fn try_send(self, take value: T) -> bool
```

Enqueues `value` without waiting. Returns `false` if full or closed.

### `Channel.send_timeout_ns` · [L915](https://github.com/egoist/grace/blob/master/std/sync.grace#L915)

```grace
pub fn send_timeout_ns(self, take value: T, timeout_ns: i64) -> bool
```

Waits up to `timeout_ns` nanoseconds for room. Returns `false` if closed or timed out.

### `Channel.recv` · [L965](https://github.com/egoist/grace/blob/master/std/sync.grace#L965)

```grace
pub fn recv(self) -> T throws RecvError
```

Waits for a value and returns it, or throws `RecvError.Closed` when closed
and drained.

### `Channel.try_recv` · [L991](https://github.com/egoist/grace/blob/master/std/sync.grace#L991)

```grace
pub fn try_recv(self) -> T throws RecvError
```

Receives without waiting, throwing `RecvError.Empty` or `RecvError.Closed`.

### `Channel.recv_timeout_ns` · [L1016](https://github.com/egoist/grace/blob/master/std/sync.grace#L1016)

```grace
pub fn recv_timeout_ns(self, timeout_ns: i64) -> T throws RecvError
```

Waits up to `timeout_ns` nanoseconds for a value, throwing `RecvError.Timeout`
or `RecvError.Closed`.

### `Channel.recv_or` · [L1069](https://github.com/egoist/grace/blob/master/std/sync.grace#L1069)

```grace
pub fn recv_or(self, take fallback: T) -> T
```

Waits for a value, or returns `fallback` if the channel is closed and drained.

### `Channel.len` · [L1095](https://github.com/egoist/grace/blob/master/std/sync.grace#L1095)

```grace
pub fn len(self) -> i64
```

Returns a snapshot of the buffered item count.

### `Channel.capacity` · [L1100](https://github.com/egoist/grace/blob/master/std/sync.grace#L1100)

```grace
pub fn capacity(self) -> i64
```

Returns the channel buffer capacity.

### `Channel.is_closed` · [L1105](https://github.com/egoist/grace/blob/master/std/sync.grace#L1105)

```grace
pub fn is_closed(self) -> bool
```

Returns `true` if `close()` has been called.

### `Channel.close` · [L1110](https://github.com/egoist/grace/blob/master/std/sync.grace#L1110)

```grace
pub fn close(self)
```

Closes the channel and wakes all waiting senders and receivers.

