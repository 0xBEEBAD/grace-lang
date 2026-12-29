# `effects`

```grace
use effects
```

Grace Standard Library Core Algebraic Effects (`std.effects`).

Every side effect in Grace is explicitly typed in the function's `with` row:
- `abort` effects unwind without resuming (zero-cost dual return).
- `sync` effects perform tail-resumptive host calls (direct vtable/intrinsic call).
- `ctl` effects capture one-shot delimited continuations (native fibers / generators).

## Effects

### `Fail`

```grace
pub effect Fail[E] {
    abort fn raise(err: E) -> never
}
```

Abortive typed failure effect (unwinds directly to the nearest `catch` / `handle`).

### `Clock`

```grace
pub effect Clock {
    sync fn now() -> Duration
}
```

Monotonic and wall-clock time capability (`with time.Clock`, mockable in deterministic tests).

### `Random`

```grace
pub effect Random {
    sync fn next_u64() -> u64
}
```

Entropy source capability (`with rand.Random`, seeded cleanly for reproducible simulation).

### `Log`

```grace
pub effect Log {
    sync fn info(msg: str)
    sync fn warn(msg: str)
    sync fn error(msg: str)
}
```

Structured logging effect with severity levels.

### `Yield`

```grace
pub effect Yield[T] {
    ctl fn yield(item: T)
}
```

One-shot delimited generator effect yielding values of type `T`.

### `Async`

```grace
pub effect Async {
    ctl fn sleep(dur: Duration)
}
```

Cooperative async suspension capability (replayed natively under `with task.deterministic`).

### `Stdio`

```grace
pub effect Stdio {
    sync fn print(msg: str)
    sync fn println(msg: str)
    sync fn eprintln(msg: str)
}
```

Standard input/output capability (`stdout` / `stderr`).

### `FsRead`

```grace
pub effect FsRead {
    sync fn read_text(path: str) -> str
    sync fn read_bytes(path: str) -> Bytes
    sync fn exists(path: str) -> bool
}
```

Read-only host filesystem capability (`with fs.Read`).

### `FsWrite`

```grace
pub effect FsWrite {
    sync fn write_text(path: str, content: str)
    sync fn write_bytes(path: str, content: Bytes)
    sync fn remove(path: str)
}
```

Write/mutate host filesystem capability (`with fs.Write`).

### `Env`

```grace
pub effect Env {
    sync fn get(key: str) -> str
}
```

Process environment variable read capability (`with sys.Env`).

### `NetListen`

```grace
pub effect NetListen {
    sync fn bind(port: i64) -> i64
}
```

TCP socket bind/listen capability (`with net.Listen`).

