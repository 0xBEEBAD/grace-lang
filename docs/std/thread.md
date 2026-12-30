# `std.thread`

```grace
use std.thread
```

Native threads and a bounded worker pool.

    use std.thread
    var worker = thread.spawn(|| { 6 * 7 })
    assert worker.is_valid()
    assert worker.join() == 42

Each asynchronous submission takes a snapshot of the callback's captured
values. Handles and other references still point to shared data. Keep that
data alive until `join()` or `wait()` returns and synchronize mutable access
using locks, atomics or channels.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/thread.grace)

## Types & Structs

### `Thread` · [L54](https://github.com/egoist/grace/blob/master/std/thread.grace#L54)

```grace
pub struct Thread {
    raw: i64,
    result: i64,
    callback: i64,
}
```

A single-owner join handle. Dropping the handle joins a live child.

### `ThreadPool` · [L115](https://github.com/egoist/grace/blob/master/std/thread.grace#L115)

```grace
pub struct ThreadPool {
    // Inline GraceClosure { fn, env } shared by the workers. Its lifetime
    // ends with the pool, after __drop has joined every thread.
    entry: i64,
    env: i64,
    queue: i64,
    pending: i64,
    workers: Vec[i64],
}
```

Fixed workers with a bounded queue. Scope exit drains all accepted jobs
and joins the workers. Call `wait` and `shutdown` from outside the pool.

## Functions

### `current_id` · [L19](https://github.com/egoist/grace/blob/master/std/thread.grace#L19)

```grace
pub fn current_id() -> i64
```

Returns the calling thread's OS identifier.

### `yield_now` · [L24](https://github.com/egoist/grace/blob/master/std/thread.grace#L24)

```grace
pub fn yield_now()
```

Yields the calling thread's time slice to the OS scheduler.

### `sleep_ns` · [L30](https://github.com/egoist/grace/blob/master/std/thread.grace#L30)

```grace
pub fn sleep_ns(ns: i64)
```

Sleeps for at least `ns` nanoseconds, retrying interruptions.
Nonpositive durations return immediately.

### `spawn` · [L61](https://github.com/egoist/grace/blob/master/std/thread.grace#L61)

```grace
pub fn spawn(body: fn() -> i64) -> Thread
```

Starts `body` on a new OS thread. Check `is_valid()` for creation failure.

## Methods

### `Thread.is_valid` · [L70](https://github.com/egoist/grace/blob/master/std/thread.grace#L70)

```grace
pub fn is_valid(self) -> bool
```

True if creation succeeded and the thread has yet to be joined.

### `Thread.join` · [L76](https://github.com/egoist/grace/blob/master/std/thread.grace#L76)

```grace
pub fn join(mut self) -> i64
```

Waits for completion and releases the stack. Repeated calls return the
cached result. An unsuccessful spawn returns zero.

### `ThreadPool.new` · [L128](https://github.com/egoist/grace/blob/master/std/thread.grace#L128)

```grace
pub fn new(workers: i64) -> ThreadPool
```

Starts a pool with room for 64 queued jobs. Nonpositive `workers`
selects the available CPU count.

### `ThreadPool.with_capacity` · [L134](https://github.com/egoist/grace/blob/master/std/thread.grace#L134)

```grace
pub fn with_capacity(workers: i64, capacity: i64) -> ThreadPool
```

Starts up to `workers` threads. If none can start, submissions fail
immediately. Use `size()` to check the actual number started.

### `ThreadPool.size` · [L154](https://github.com/egoist/grace/blob/master/std/thread.grace#L154)

```grace
pub fn size(self) -> i64
```

### `ThreadPool.submit` · [L175](https://github.com/egoist/grace/blob/master/std/thread.grace#L175)

```grace
pub fn submit(self, job: fn()) -> bool
```

Waits for queue space. Returns false after shutdown.

### `ThreadPool.try_submit` · [L181](https://github.com/egoist/grace/blob/master/std/thread.grace#L181)

```grace
pub fn try_submit(self, job: fn()) -> bool
```

Returns false if full or closed. Use this for nested submissions so
workers never all block on a full queue.

### `ThreadPool.wait` · [L186](https://github.com/egoist/grace/blob/master/std/thread.grace#L186)

```grace
pub fn wait(self)
```

Waits until no queued or running jobs remain. Workers stay available.

### `ThreadPool.shutdown` · [L203](https://github.com/egoist/grace/blob/master/std/thread.grace#L203)

```grace
pub fn shutdown(mut self)
```

Stops accepting jobs, drains the queue and joins every worker.
Calling shutdown again is harmless.

