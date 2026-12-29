# `std.time`

```grace
use std.time
```

Grace Monotonic & Virtual Time (`std.time`).

Uses `CLOCK_MONOTONIC` natively and virtual discrete-event time inside
`with task.deterministic(seed)` — zero flakiness in tests.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/time.grace)

## Functions

### `now_ns` · [L7](https://github.com/egoist/grace/blob/master/std/time.grace#L7)

```grace
pub fn now_ns() -> i64
```

Returns current monotonic timestamp in nanoseconds.

### `millis_to_ns` · [L12](https://github.com/egoist/grace/blob/master/std/time.grace#L12)

```grace
pub fn millis_to_ns(ms: i64) -> i64
```

Converts milliseconds to nanoseconds.

### `micros_to_ns` · [L17](https://github.com/egoist/grace/blob/master/std/time.grace#L17)

```grace
pub fn micros_to_ns(us: i64) -> i64
```

Converts microseconds to nanoseconds.

### `secs_to_ns` · [L22](https://github.com/egoist/grace/blob/master/std/time.grace#L22)

```grace
pub fn secs_to_ns(s: i64) -> i64
```

Converts seconds to nanoseconds.

### `ns_to_millis` · [L27](https://github.com/egoist/grace/blob/master/std/time.grace#L27)

```grace
pub fn ns_to_millis(ns: i64) -> i64
```

Converts nanoseconds to whole milliseconds.

### `unix_sec` · [L32](https://github.com/egoist/grace/blob/master/std/time.grace#L32)

```grace
pub fn unix_sec() -> i64
```

Returns current Unix wall-clock timestamp in whole seconds (UTC).

### `unix_ms` · [L37](https://github.com/egoist/grace/blob/master/std/time.grace#L37)

```grace
pub fn unix_ms() -> i64
```

Returns current Unix wall-clock timestamp in milliseconds (UTC).

### `format_iso8601` · [L42](https://github.com/egoist/grace/blob/master/std/time.grace#L42)

```grace
pub fn format_iso8601(unix_sec: i64) -> str
```

Formats `unix_sec` as an ISO-8601 UTC timestamp (`YYYY-MM-DDTHH:MM:SSZ`).

### `format_http_date` · [L47](https://github.com/egoist/grace/blob/master/std/time.grace#L47)

```grace
pub fn format_http_date(unix_sec: i64) -> str
```

Formats `unix_sec` as an RFC 7231 HTTP date (`Day, DD Mon YYYY HH:MM:SS GMT`).

### `sleep_ms` · [L52](https://github.com/egoist/grace/blob/master/std/time.grace#L52)

```grace
pub fn sleep_ms(ms: i64)
```

Sleeps the current OS thread for `ms` milliseconds.

