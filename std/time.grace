//! Grace Monotonic & Virtual Time (`std.time`).
//!
//! Uses `CLOCK_MONOTONIC` natively and virtual discrete-event time inside
//! `with task.deterministic(seed)` — zero flakiness in tests.

/// Returns current monotonic timestamp in nanoseconds.
pub fn monotonic_now_ns() -> i64 {
    time.now_ns()
}

/// Converts milliseconds to nanoseconds.
pub fn millis_to_ns(ms: i64) -> i64 {
    ms * 1_000_000
}

/// Converts microseconds to nanoseconds.
pub fn micros_to_ns(us: i64) -> i64 {
    us * 1_000
}

/// Converts seconds to nanoseconds.
pub fn secs_to_ns(s: i64) -> i64 {
    s * 1_000_000_000
}

/// Converts nanoseconds to whole milliseconds.
pub fn ns_to_millis(ns: i64) -> i64 {
    ns / 1_000_000
}
