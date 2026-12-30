//! Linux synchronization for native threads. These types own their runtime
//! objects. Keep them in scope until every thread using them has joined.
//! Use `std.sync.Mutex` with a condition variable and `std.sync.AtomicI64`
//! with the atomic operations below.

use std.rt_core
use std.sync.{AtomicI64, Mutex}

/// Replaces an atomic integer and returns its previous value.
pub fn atomic_swap(a: AtomicI64, value: i64) -> i64 {
    rt_core.grace_atomic_swap(__mem.ptr_of(a), value)
}

/// Clears the bits outside `mask` and returns the previous value.
pub fn atomic_fetch_and(a: AtomicI64, mask: i64) -> i64 {
    rt_core.grace_atomic_and(__mem.ptr_of(a), mask)
}

/// Sets the bits in `mask` and returns the previous value.
pub fn atomic_fetch_or(a: AtomicI64, mask: i64) -> i64 {
    rt_core.grace_atomic_or(__mem.ptr_of(a), mask)
}

/// Toggles the bits in `mask` and returns the previous value.
pub fn atomic_fetch_xor(a: AtomicI64, mask: i64) -> i64 {
    rt_core.grace_atomic_xor(__mem.ptr_of(a), mask)
}

/// Multiple readers may hold this lock together. Writers require exclusive
/// access. Pair each lock with its matching unlock, e.g. `defer { rw.read_unlock() }`.
pub struct RwLock {
    raw: i64,
}

impl RwLock {
    pub fn new() -> RwLock {
        RwLock { raw: rt_core.grace_rwlock_new() }
    }

    pub fn read_lock(self) {
        rt_core.grace_rwlock_read_lock(self.raw)
    }

    pub fn read_unlock(self) {
        rt_core.grace_rwlock_read_unlock(self.raw)
    }

    pub fn write_lock(self) {
        rt_core.grace_rwlock_write_lock(self.raw)
    }

    pub fn write_unlock(self) {
        rt_core.grace_rwlock_write_unlock(self.raw)
    }

    fn __drop(mut self) {
        rt_core.grace_rwlock_free(self.raw)
    }
}

/// A condition variable for use with a locked `std.sync.Mutex`.
pub struct Condvar {
    raw: i64,
}

impl Condvar {
    pub fn new() -> Condvar {
        Condvar { raw: rt_core.grace_condvar_new() }
    }

    /// Releases `mu` while waiting and reacquires it before returning.
    /// Always check the predicate in a loop because wakeups can be spurious.
    pub fn wait(self, mu: Mutex) {
        rt_core.grace_condvar_wait(self.raw, __mem.ptr_of(mu))
    }

    pub fn notify_one(self) {
        rt_core.grace_condvar_notify_one(self.raw)
    }

    pub fn notify_all(self) {
        rt_core.grace_condvar_notify_all(self.raw)
    }

    fn __drop(mut self) {
        rt_core.grace_condvar_free(self.raw)
    }
}

/// A reusable rendezvous for a fixed number of threads.
pub struct Barrier {
    raw: i64,
}

impl Barrier {
    /// Counts below one create a single-participant barrier.
    pub fn new(count: i64) -> Barrier {
        Barrier { raw: rt_core.grace_barrier_new(count) }
    }

    /// Blocks until all participants arrive. Exactly one gets `true` per round.
    pub fn wait(self) -> bool {
        rt_core.grace_barrier_wait(self.raw) != 0
    }

    fn __drop(mut self) {
        rt_core.grace_barrier_free(self.raw)
    }
}

/// Performs initialization once, including when several threads race to do it.
pub struct Once {
    raw: i64,
}

impl Once {
    pub fn new() -> Once {
        Once { raw: rt_core.grace_once_new() }
    }

    /// All callers wait for the winning initializer to return.
    pub fn call_once(self, init: fn()) {
        rt_core.grace_once_call_once(self.raw, __mem.ptr_of(init))
    }

    fn __drop(mut self) {
        rt_core.grace_once_free(self.raw)
    }
}

/// A counting semaphore. One release admits one waiting or future caller.
pub struct Semaphore {
    raw: i64,
}

impl Semaphore {
    pub fn new(permits: i64) -> Semaphore {
        Semaphore { raw: rt_core.grace_semaphore_new(permits) }
    }

    pub fn acquire(self) {
        rt_core.grace_semaphore_acquire(self.raw)
    }

    pub fn release(self) {
        rt_core.grace_semaphore_release(self.raw)
    }

    fn __drop(mut self) {
        rt_core.grace_semaphore_free(self.raw)
    }
}

/// A bounded FIFO of signed 64-bit values shared by any number of senders
/// and receivers. Closing wakes both sides and preserves buffered values.
pub struct Channel {
    raw: i64,
}

impl Channel {
    /// Capacities below one create a one-slot buffer.
    pub fn new(capacity: i64) -> Channel {
        Channel { raw: rt_core.grace_channel_new(capacity) }
    }

    /// Waits for room. Returns false if closed.
    pub fn send(self, value: i64) -> bool {
        rt_core.grace_channel_send(self.raw, value) != 0
    }

    /// Returns false if full or closed.
    pub fn try_send(self, value: i64) -> bool {
        rt_core.grace_channel_try_send(self.raw, value) != 0
    }

    /// Waits for a value. Returns zero when closed and drained. Use
    /// `recv_into` when zero is also a valid message.
    pub fn recv(self) -> i64 {
        rt_core.grace_channel_recv(self.raw)
    }

    /// Waits for a value, returning false only when the channel is closed
    /// and drained. On failure `out` is unchanged.
    pub fn recv_into(self, mut out: i64) -> bool {
        rt_core.grace_channel_recv_into(self.raw, __mem.addr_of(out)) != 0
    }

    /// Receives without waiting, leaving `out` unchanged if empty.
    /// A queued zero is a successful receive.
    pub fn try_recv(self, mut out: i64) -> bool {
        rt_core.grace_channel_try_recv(self.raw, __mem.addr_of(out)) != 0
    }

    /// Returns a snapshot of the buffered item count.
    pub fn len(self) -> i64 {
        rt_core.grace_channel_len(self.raw)
    }

    pub fn close(self) {
        rt_core.grace_channel_close(self.raw)
    }

    fn __drop(mut self) {
        rt_core.grace_channel_free(self.raw)
    }
}
