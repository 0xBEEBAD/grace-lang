//! Grace Monotonic & Virtual Time (`std.time`).
//!
//! Uses `CLOCK_MONOTONIC` natively and virtual discrete-event time inside
//! `with task.deterministic(seed)` — zero flakiness in tests.

/// Returns current monotonic timestamp in nanoseconds.
pub fn now_ns() -> i64 {
    __rt.time_now_ns()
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

/// Returns current Unix wall-clock timestamp in whole seconds (UTC).
pub fn unix_sec() -> i64 {
    __rt.time_unix_sec()
}

/// Returns current Unix wall-clock timestamp in milliseconds (UTC).
pub fn unix_ms() -> i64 {
    __rt.time_unix_ms()
}

/// Formats `unix_sec` as an ISO-8601 UTC timestamp (`YYYY-MM-DDTHH:MM:SSZ`).
pub fn format_iso8601(unix_sec: i64) -> str {
    __rt.time_format_iso8601(unix_sec)
}

/// Formats `unix_sec` as an RFC 7231 HTTP date (`Day, DD Mon YYYY HH:MM:SS GMT`).
pub fn format_http_date(unix_sec: i64) -> str {
    __rt.time_format_http_date(unix_sec)
}

/// Sleeps the current OS thread for `ms` milliseconds.
pub fn sleep_ms(ms: i64) {
    __rt.time_sleep_ms(ms)
}
