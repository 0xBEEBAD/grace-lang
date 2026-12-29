# `sync`

```grace
use sync
```

Grace Structured Concurrency & Atomic Primitives (`std.sync`).

- `AtomicI64`: sequentially consistent / acquire-release atomic counter
  (`AtomicI64.new(v)`, `load()`, `store(v)`, `fetch_add(d)`, `fetch_sub(d)`, `cas(exp, new)`)
- Structured concurrency (`with task.deterministic(seed)`, `task.race`, `task.sleep`)

## Types & Structs

### `AtomicI64`

```grace
pub struct AtomicI64
```

Heap-allocated sequentially consistent 64-bit atomic integer (RAII-freed at scope exit).

## Functions

### `atomic_inc`

```grace
pub fn atomic_inc(a: AtomicI64) -> i64
```

Atomically increments `a` by 1 and returns its previous value.

### `atomic_dec`

```grace
pub fn atomic_dec(a: AtomicI64) -> i64
```

Atomically decrements `a` by 1 and returns its previous value.

## Methods

### `AtomicI64.new`

```grace
pub fn new(initial: i64) -> AtomicI64
```

Allocates a new atomic integer initialized to `initial`.

### `AtomicI64.load`

```grace
pub fn load(self) -> i64
```

Atomically loads and returns the current value.

### `AtomicI64.store`

```grace
pub fn store(self, val: i64)
```

Atomically stores `val`.

### `AtomicI64.fetch_add`

```grace
pub fn fetch_add(self, delta: i64) -> i64
```

Atomically adds `delta` and returns the previous value.

### `AtomicI64.fetch_sub`

```grace
pub fn fetch_sub(self, delta: i64) -> i64
```

Atomically subtracts `delta` and returns the previous value.

### `AtomicI64.cas`

```grace
pub fn cas(self, expected: i64, new_val: i64) -> bool
```

Atomically compares current value against `expected` and swaps in `new_val`; returns `true` on success.

