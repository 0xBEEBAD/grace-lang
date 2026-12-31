# `std.task`

```grace
use std.task
```

Grace Library-Level Structured Concurrency (`std.task`).

Provides structured task scopes (`task.scope`), linear `must struct Task[T]`
handles (requiring `.join()` or `.cancel()`), `task.race_ok`, and executor
inspection (`is_deterministic`, `is_multi_thread`) unifying deterministic
simulation (`with task.deterministic(seed)`) and multi-threaded execution
(`with task.multi_thread()`).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/task.grace)

## Types & Structs

### `Task` · [L73](https://github.com/egoist/grace/blob/master/std/task.grace#L73)

```grace
pub must struct Task[T] {
    ctrl: i64,
}
```

Linear handle to a spawned structured task. Must be explicitly consumed via
`.join()` or `.cancel()` (unconsumed `Task[T]` is a compile-time error).

### `TaskScope` · [L106](https://github.com/egoist/grace/blob/master/std/task.grace#L106)

```grace
pub struct TaskScope {
    lock: i64,
    ctrls: Vec[i64],
}
```

Structured concurrency scope created by `task.scope(...)`.
Guarantees every spawned task completes before the scope returns.

## Functions

### `scope` · [L159](https://github.com/egoist/grace/blob/master/std/task.grace#L159)

```grace
pub fn scope[R](body: fn(mut TaskScope) -> R) -> R
```

Runs `body(mut scope)` inside a structured concurrency scope, automatically
joining all child tasks before returning.

### `is_deterministic` · [L166](https://github.com/egoist/grace/blob/master/std/task.grace#L166)

```grace
pub fn is_deterministic() -> bool
```

Returns `true` if running inside `with task.deterministic(seed)`.

### `is_multi_thread` · [L171](https://github.com/egoist/grace/blob/master/std/task.grace#L171)

```grace
pub fn is_multi_thread() -> bool
```

Returns `true` if running inside `with task.multi_thread()`.

### `sleep` · [L176](https://github.com/egoist/grace/blob/master/std/task.grace#L176)

```grace
pub fn sleep(dur_ns: i64)
```

Suspends the current fiber/task for `dur_ns` nanoseconds (virtual time under `task.deterministic`).

### `deterministic` · [L181](https://github.com/egoist/grace/blob/master/std/task.grace#L181)

```grace
pub fn deterministic(seed: i64) -> i64
```

Handler marker for `with task.deterministic(seed) { ... }`.

### `multi_thread` · [L186](https://github.com/egoist/grace/blob/master/std/task.grace#L186)

```grace
pub fn multi_thread() -> i64
```

Handler marker for `with task.multi_thread() { ... }`.

### `race_ok` · [L193](https://github.com/egoist/grace/blob/master/std/task.grace#L193)

```grace
pub fn race_ok[T, E](a: fn() -> Result[T, E], b: fn() -> Result[T, E]) -> Result[T, E]
```

Races two fallible computations returning `Result[T, E]`.
Returns the first `Result.Ok(v)` (waiting for the second if the first returns `Err`).
If both fail, returns the last `Result.Err(e)`.

## Methods

### `Task.is_done` · [L79](https://github.com/egoist/grace/blob/master/std/task.grace#L79)

```grace
pub fn is_done(self) -> bool
```

Returns `true` if the task has already finished or been cancelled.

### `Task.join` · [L85](https://github.com/egoist/grace/blob/master/std/task.grace#L85)

```grace
pub fn join(take self) -> T
```

Waits for the task to complete and returns its result value `T`.

### `Task.cancel` · [L95](https://github.com/egoist/grace/blob/master/std/task.grace#L95)

```grace
pub fn cancel(take self)
```

Marks the task cancelled, joins its underlying worker safely, and releases resources.

### `TaskScope.spawn` · [L115](https://github.com/egoist/grace/blob/master/std/task.grace#L115)

```grace
pub fn spawn[T](mut self, body: fn() -> T) -> Task[T]
```

Spawns a structured child task returning a linear `must Task[T]` handle.
Runs deterministically under `with task.deterministic(seed)`, or on an
OS thread under `with task.multi_thread()` / default native mode.

