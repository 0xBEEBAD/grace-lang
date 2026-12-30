# `std.sync`

```grace
use std.sync
```

Grace Structured Concurrency & Atomic Primitives (`std.sync`).

- `AtomicI64`: sequentially consistent / acquire-release atomic counter
  (`AtomicI64.new(v)`, `load()`, `store(v)`, `fetch_add(d)`, `fetch_sub(d)`, `cas(exp, new)`)
- Structured concurrency (`with task.deterministic(seed)`, `task.race`, `task.sleep`)

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/sync.grace)

## Types & Structs

### `AtomicI64` · [L8](https://github.com/egoist/grace/blob/master/std/sync.grace#L8)

```grace
pub struct AtomicI64
```

Heap-allocated sequentially consistent 64-bit atomic integer (RAII-freed at scope exit).

### `Mutex` · [L26](https://github.com/egoist/grace/blob/master/std/sync.grace#L26)

```grace
pub struct Mutex
```

Cross-platform OS mutual-exclusion lock (`pthread_mutex_t` / Win32 `CRITICAL_SECTION`, RAII-destroyed at scope exit).

## Functions

### `atomic_inc` · [L40](https://github.com/egoist/grace/blob/master/std/sync.grace#L40)

```grace
pub fn atomic_inc(a: AtomicI64) -> i64
```

Atomically increments `a` by 1 and returns its previous value.

### `atomic_dec` · [L45](https://github.com/egoist/grace/blob/master/std/sync.grace#L45)

```grace
pub fn atomic_dec(a: AtomicI64) -> i64
```

Atomically decrements `a` by 1 and returns its previous value.

## Methods

### `AtomicI64.new` · [L12](https://github.com/egoist/grace/blob/master/std/sync.grace#L12)

```grace
pub fn new(initial: i64) -> AtomicI64
```

Allocates a new atomic integer initialized to `initial`.

### `AtomicI64.load` · [L14](https://github.com/egoist/grace/blob/master/std/sync.grace#L14)

```grace
pub fn load(self) -> i64
```

Atomically loads and returns the current value.

### `AtomicI64.store` · [L16](https://github.com/egoist/grace/blob/master/std/sync.grace#L16)

```grace
pub fn store(self, val: i64)
```

Atomically stores `val`.

### `AtomicI64.fetch_add` · [L18](https://github.com/egoist/grace/blob/master/std/sync.grace#L18)

```grace
pub fn fetch_add(self, delta: i64) -> i64
```

Atomically adds `delta` and returns the previous value.

### `AtomicI64.fetch_sub` · [L20](https://github.com/egoist/grace/blob/master/std/sync.grace#L20)

```grace
pub fn fetch_sub(self, delta: i64) -> i64
```

Atomically subtracts `delta` and returns the previous value.

### `AtomicI64.cas` · [L22](https://github.com/egoist/grace/blob/master/std/sync.grace#L22)

```grace
pub fn cas(self, expected: i64, new_val: i64) -> bool
```

Atomically compares current value against `expected` and swaps in `new_val`; returns `true` on success.

### `Mutex.new` · [L30](https://github.com/egoist/grace/blob/master/std/sync.grace#L30)

```grace
pub fn new() -> Mutex
```

Allocates and initializes a new unlocked `Mutex`.

### `Mutex.lock` · [L32](https://github.com/egoist/grace/blob/master/std/sync.grace#L32)

```grace
pub fn lock(self)
```

Acquires the mutex, blocking until available.

### `Mutex.try_lock` · [L34](https://github.com/egoist/grace/blob/master/std/sync.grace#L34)

```grace
pub fn try_lock(self) -> bool
```

Attempts to acquire the mutex without blocking; returns `true` if acquired.

### `Mutex.unlock` · [L36](https://github.com/egoist/grace/blob/master/std/sync.grace#L36)

```grace
pub fn unlock(self)
```

Releases the mutex.

