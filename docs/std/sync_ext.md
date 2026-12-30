# `std.sync_ext`

```grace
use std.sync_ext
```

Linux synchronization for native threads. These types own their runtime
objects. Keep them in scope until every thread using them has joined.
Use `std.sync.Mutex` with a condition variable and `std.sync.AtomicI64`
with the atomic operations below.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/sync_ext.grace)

## Types & Structs

### `RwLock` · [L31](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L31)

```grace
pub struct RwLock {
    raw: i64,
}
```

Multiple readers may hold this lock together. Writers require exclusive
access. Pair each lock with its matching unlock, e.g. `defer { rw.read_unlock() }`.

### `Condvar` · [L62](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L62)

```grace
pub struct Condvar {
    raw: i64,
}
```

A condition variable for use with a locked `std.sync.Mutex`.

### `Barrier` · [L91](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L91)

```grace
pub struct Barrier {
    raw: i64,
}
```

A reusable rendezvous for a fixed number of threads.

### `Once` · [L112](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L112)

```grace
pub struct Once {
    raw: i64,
}
```

Performs initialization once, including when several threads race to do it.

### `Semaphore` · [L132](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L132)

```grace
pub struct Semaphore {
    raw: i64,
}
```

A counting semaphore. One release admits one waiting or future caller.

### `Channel` · [L156](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L156)

```grace
pub struct Channel {
    raw: i64,
}
```

A bounded FIFO of signed 64-bit values shared by any number of senders
and receivers. Closing wakes both sides and preserves buffered values.

## Functions

### `atomic_swap` · [L10](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L10)

```grace
pub fn atomic_swap(a: AtomicI64, value: i64) -> i64
```

Replaces an atomic integer and returns its previous value.

### `atomic_fetch_and` · [L15](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L15)

```grace
pub fn atomic_fetch_and(a: AtomicI64, mask: i64) -> i64
```

Clears the bits outside `mask` and returns the previous value.

### `atomic_fetch_or` · [L20](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L20)

```grace
pub fn atomic_fetch_or(a: AtomicI64, mask: i64) -> i64
```

Sets the bits in `mask` and returns the previous value.

### `atomic_fetch_xor` · [L25](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L25)

```grace
pub fn atomic_fetch_xor(a: AtomicI64, mask: i64) -> i64
```

Toggles the bits in `mask` and returns the previous value.

## Methods

### `RwLock.new` · [L36](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L36)

```grace
pub fn new() -> RwLock
```

### `RwLock.read_lock` · [L40](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L40)

```grace
pub fn read_lock(self)
```

### `RwLock.read_unlock` · [L44](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L44)

```grace
pub fn read_unlock(self)
```

### `RwLock.write_lock` · [L48](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L48)

```grace
pub fn write_lock(self)
```

### `RwLock.write_unlock` · [L52](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L52)

```grace
pub fn write_unlock(self)
```

### `Condvar.new` · [L67](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L67)

```grace
pub fn new() -> Condvar
```

### `Condvar.wait` · [L73](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L73)

```grace
pub fn wait(self, mu: Mutex)
```

Releases `mu` while waiting and reacquires it before returning.
Always check the predicate in a loop because wakeups can be spurious.

### `Condvar.notify_one` · [L77](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L77)

```grace
pub fn notify_one(self)
```

### `Condvar.notify_all` · [L81](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L81)

```grace
pub fn notify_all(self)
```

### `Barrier.new` · [L97](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L97)

```grace
pub fn new(count: i64) -> Barrier
```

Counts below one create a single-participant barrier.

### `Barrier.wait` · [L102](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L102)

```grace
pub fn wait(self) -> bool
```

Blocks until all participants arrive. Exactly one gets `true` per round.

### `Once.new` · [L117](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L117)

```grace
pub fn new() -> Once
```

### `Once.call_once` · [L122](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L122)

```grace
pub fn call_once(self, init: fn())
```

All callers wait for the winning initializer to return.

### `Semaphore.new` · [L137](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L137)

```grace
pub fn new(permits: i64) -> Semaphore
```

### `Semaphore.acquire` · [L141](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L141)

```grace
pub fn acquire(self)
```

### `Semaphore.release` · [L145](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L145)

```grace
pub fn release(self)
```

### `Channel.new` · [L162](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L162)

```grace
pub fn new(capacity: i64) -> Channel
```

Capacities below one create a one-slot buffer.

### `Channel.send` · [L167](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L167)

```grace
pub fn send(self, value: i64) -> bool
```

Waits for room. Returns false if closed.

### `Channel.try_send` · [L172](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L172)

```grace
pub fn try_send(self, value: i64) -> bool
```

Returns false if full or closed.

### `Channel.recv` · [L178](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L178)

```grace
pub fn recv(self) -> i64
```

Waits for a value. Returns zero when closed and drained. Use
`recv_into` when zero is also a valid message.

### `Channel.recv_into` · [L184](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L184)

```grace
pub fn recv_into(self, mut out: i64) -> bool
```

Waits for a value, returning false only when the channel is closed
and drained. On failure `out` is unchanged.

### `Channel.try_recv` · [L190](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L190)

```grace
pub fn try_recv(self, mut out: i64) -> bool
```

Receives without waiting, leaving `out` unchanged if empty.
A queued zero is a successful receive.

### `Channel.len` · [L195](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L195)

```grace
pub fn len(self) -> i64
```

Returns a snapshot of the buffered item count.

### `Channel.close` · [L199](https://github.com/egoist/grace/blob/master/std/sync_ext.grace#L199)

```grace
pub fn close(self)
```

