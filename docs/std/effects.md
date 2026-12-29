# `std.effects`

```grace
use std.effects
```

Grace Standard Library Core Algebraic Effects (`std.effects`).

Every side effect in Grace is explicitly typed in the function's `with` row:
- `abort` effects unwind without resuming (zero-cost dual return).
- `sync` effects perform tail-resumptive host calls (direct vtable/intrinsic call).
- `ctl` effects capture one-shot delimited continuations (native fibers / generators).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/effects.grace)

## Effects

### `Fail` · [L9](https://github.com/egoist/grace/blob/master/std/effects.grace#L9)

```grace
pub effect Fail[E] {
    abort fn raise(err: E) -> never
}
```

Abortive typed failure effect (unwinds directly to the nearest `catch` / `handle`).

### `Clock` · [L14](https://github.com/egoist/grace/blob/master/std/effects.grace#L14)

```grace
pub effect Clock {
    sync fn now() -> Duration
}
```

Monotonic and wall-clock time capability (`with time.Clock`, mockable in deterministic tests).

### `Random` · [L19](https://github.com/egoist/grace/blob/master/std/effects.grace#L19)

```grace
pub effect Random {
    sync fn next_u64() -> u64
}
```

Entropy source capability (`with rand.Random`, seeded cleanly for reproducible simulation).

### `Log` · [L24](https://github.com/egoist/grace/blob/master/std/effects.grace#L24)

```grace
pub effect Log {
    sync fn info(msg: str)
    sync fn warn(msg: str)
    sync fn error(msg: str)
}
```

Structured logging effect with severity levels.

### `Yield` · [L31](https://github.com/egoist/grace/blob/master/std/effects.grace#L31)

```grace
pub effect Yield[T] {
    ctl fn yield(item: T)
}
```

One-shot delimited generator effect yielding values of type `T`.

### `Async` · [L36](https://github.com/egoist/grace/blob/master/std/effects.grace#L36)

```grace
pub effect Async {
    ctl fn sleep(dur: Duration)
}
```

Cooperative async suspension capability (replayed natively under `with task.deterministic`).

### `Stdio` · [L41](https://github.com/egoist/grace/blob/master/std/effects.grace#L41)

```grace
pub effect Stdio {
    sync fn print(msg: str)
    sync fn println(msg: str)
    sync fn eprintln(msg: str)
}
```

Standard input/output capability (`stdout` / `stderr`).

### `FsRead` · [L48](https://github.com/egoist/grace/blob/master/std/effects.grace#L48)

```grace
pub effect FsRead {
    sync fn read_text(path: str) -> str
    sync fn read_bytes(path: str) -> Bytes
    sync fn exists(path: str) -> bool
}
```

Read-only host filesystem capability (`with fs.Read`).

### `FsWrite` · [L55](https://github.com/egoist/grace/blob/master/std/effects.grace#L55)

```grace
pub effect FsWrite {
    sync fn write_text(path: str, content: str)
    sync fn write_bytes(path: str, content: Bytes)
    sync fn remove(path: str)
}
```

Write/mutate host filesystem capability (`with fs.Write`).

### `Env` · [L62](https://github.com/egoist/grace/blob/master/std/effects.grace#L62)

```grace
pub effect Env {
    sync fn get(key: str) -> str
}
```

Process environment variable read capability (`with sys.Env`).

### `NetListen` · [L67](https://github.com/egoist/grace/blob/master/std/effects.grace#L67)

```grace
pub effect NetListen {
    sync fn bind(port: i64) -> i64
}
```

TCP socket bind/listen capability (`with net.Listen`).

