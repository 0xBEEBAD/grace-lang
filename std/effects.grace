//! Grace Standard Library Core Algebraic Effects (`std.effects`).
//!
//! Every side effect in Grace is explicitly typed in the function's `with` row:
//! - `abort` effects unwind without resuming (zero-cost dual return).
//! - `sync` effects perform tail-resumptive host calls (direct vtable/intrinsic call).
//! - `ctl` effects capture one-shot delimited continuations (native fibers / generators).

/// Abortive typed failure effect (unwinds directly to the nearest `catch` / `handle`).
pub effect Fail[E] {
    abort fn raise(err: E) -> never
}

/// Monotonic and wall-clock time capability (`with time.Clock`, mockable in deterministic tests).
pub effect Clock {
    sync fn now() -> Duration
}

/// Entropy source capability (`with rand.Random`, seeded cleanly for reproducible simulation).
pub effect Random {
    sync fn next_u64() -> u64
}

/// Structured logging effect with severity levels.
pub effect Log {
    sync fn info(msg: str)
    sync fn warn(msg: str)
    sync fn error(msg: str)
}

/// One-shot delimited generator effect yielding values of type `T`.
pub effect Yield[T] {
    ctl fn yield(item: T)
}

/// Cooperative async suspension capability (replayed natively under `with task.deterministic`).
pub effect Async {
    ctl fn sleep(dur: Duration)
}

/// Standard input/output capability (`stdout` / `stderr`).
pub effect Stdio {
    sync fn print(msg: str)
    sync fn println(msg: str)
    sync fn eprintln(msg: str)
}

/// Read-only host filesystem capability (`with fs.Read`).
pub effect FsRead {
    sync fn read_text(path: str) -> str
    sync fn read_bytes(path: str) -> Bytes
    sync fn exists(path: str) -> bool
}

/// Write/mutate host filesystem capability (`with fs.Write`).
pub effect FsWrite {
    sync fn write_text(path: str, content: str)
    sync fn write_bytes(path: str, content: Bytes)
    sync fn remove(path: str)
}

/// Process environment variable read capability (`with sys.Env`).
pub effect Env {
    sync fn get(key: str) -> str
}

/// TCP socket bind/listen capability (`with net.Listen`).
pub effect NetListen {
    sync fn bind(port: i64) -> i64
}
