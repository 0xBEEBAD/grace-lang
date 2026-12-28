//! Grace Standard Library Core Algebraic Effects (`std.effects`).
//!
//! Every side effect in Grace is explicitly typed in the function's `with` row:
//! - `abort` effects unwind without resuming (zero-cost dual return).
//! - `sync` effects perform tail-resumptive host calls (direct vtable/intrinsic call).
//! - `ctl` effects capture one-shot delimited continuations (native fibers / generators).

pub effect Fail[E] {
    abort fn raise(err: E) -> never
}

pub effect Clock {
    sync fn now() -> Duration
}

pub effect Random {
    sync fn next_u64() -> u64
}

pub effect Log {
    sync fn info(msg: str)
    sync fn warn(msg: str)
    sync fn error(msg: str)
}

pub effect Yield[T] {
    ctl fn yield(item: T)
}

pub effect Async {
    ctl fn sleep(dur: Duration)
}

pub effect Stdio {
    sync fn print(msg: str)
    sync fn println(msg: str)
    sync fn eprintln(msg: str)
}

pub effect FsRead {
    sync fn read_text(path: str) -> str
    sync fn read_bytes(path: str) -> Bytes
    sync fn exists(path: str) -> bool
}

pub effect FsWrite {
    sync fn write_text(path: str, content: str)
    sync fn write_bytes(path: str, content: Bytes)
    sync fn remove(path: str)
}

pub effect Env {
    sync fn get(key: str) -> str
}

pub effect NetListen {
    sync fn bind(port: i64) -> i64
}
