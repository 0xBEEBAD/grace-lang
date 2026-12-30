# `std.datetime`

```grace
use std.datetime
```

Grace Pure Calendar DateTime, Duration & Monotonic Instant (`std.datetime`).

100% pure-Grace implementation with zero C calendar/formatting dependencies:
- `Duration`: signed nanosecond-precision span with full unit conversions & arithmetic
- `Instant`: monotonic clock timestamp (`std.time.now_ns`) for benchmarking & deadlines
- `DateTime`: proleptic Gregorian calendar with nanosecond precision and UTC offsets
  - Exact O(1) Howard Hinnant `days_from_civil` & `civil_from_days` algorithms
  - Full support for pre-1970 negative timestamps and leap centuries (1900/2000/2024/2100)
  - Strict ISO-8601 / RFC 3339 parser & formatter (fractional seconds & timezone offsets)
  - Strict RFC 7231 HTTP IMF-fixdate parser & formatter

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/datetime.grace)

## Types & Structs

### `Duration` · [L30](https://github.com/egoist/grace/blob/master/std/datetime.grace#L30)

```grace
pub struct Duration {
    pub nanos: i64,
}
```

Signed nanosecond-precision time duration.

### `Instant` · [L131](https://github.com/egoist/grace/blob/master/std/datetime.grace#L131)

```grace
pub struct Instant {
    pub nanos: i64,
}
```

Monotonic clock timestamp in nanoseconds (immune to wall-clock jumps).

### `DateTime` · [L369](https://github.com/egoist/grace/blob/master/std/datetime.grace#L369)

```grace
pub struct DateTime {
    pub year: i64,
    pub month: i64,
    pub day: i64,
    pub hour: i64,
    pub minute: i64,
    pub second: i64,
    pub nanos: i64,
    pub offset_secs: i64,
    pub valid: bool,
}
```

Calendar date and time with nanosecond precision and signed UTC offset in seconds.

The fields `year`, `month`, `day`, `hour`, `minute`, `second` represent wall-clock
time in the timezone specified by `offset_secs` (positive east of UTC, e.g. `+08:00`
is `28800`, `-05:30` is `-19800`).

## Constants

### `NANOS_PER_MICRO` · [L15](https://github.com/egoist/grace/blob/master/std/datetime.grace#L15)

```grace
pub const NANOS_PER_MICRO: i64 = 1_000
```

### `NANOS_PER_MILLI` · [L16](https://github.com/egoist/grace/blob/master/std/datetime.grace#L16)

```grace
pub const NANOS_PER_MILLI: i64 = 1_000_000
```

### `NANOS_PER_SEC` · [L17](https://github.com/egoist/grace/blob/master/std/datetime.grace#L17)

```grace
pub const NANOS_PER_SEC: i64   = 1_000_000_000
```

### `NANOS_PER_MIN` · [L18](https://github.com/egoist/grace/blob/master/std/datetime.grace#L18)

```grace
pub const NANOS_PER_MIN: i64   = 60_000_000_000
```

### `NANOS_PER_HOUR` · [L19](https://github.com/egoist/grace/blob/master/std/datetime.grace#L19)

```grace
pub const NANOS_PER_HOUR: i64  = 3_600_000_000_000
```

### `NANOS_PER_DAY` · [L20](https://github.com/egoist/grace/blob/master/std/datetime.grace#L20)

```grace
pub const NANOS_PER_DAY: i64   = 86_400_000_000_000
```

### `SECS_PER_MIN` · [L21](https://github.com/egoist/grace/blob/master/std/datetime.grace#L21)

```grace
pub const SECS_PER_MIN: i64    = 60
```

### `SECS_PER_HOUR` · [L22](https://github.com/egoist/grace/blob/master/std/datetime.grace#L22)

```grace
pub const SECS_PER_HOUR: i64   = 3_600
```

### `SECS_PER_DAY` · [L23](https://github.com/egoist/grace/blob/master/std/datetime.grace#L23)

```grace
pub const SECS_PER_DAY: i64    = 86_400
```

## Functions

### `is_leap_year_num` · [L175](https://github.com/egoist/grace/blob/master/std/datetime.grace#L175)

```grace
pub fn is_leap_year_num(y: i64) -> bool
```

Returns `true` iff Gregorian year `y` is a leap year.

### `days_in_month_ym` · [L180](https://github.com/egoist/grace/blob/master/std/datetime.grace#L180)

```grace
pub fn days_in_month_ym(y: i64, m: i64) -> i64
```

Returns the number of days in month `m` (`1..12`) of Gregorian year `y` (or `0` if invalid).

### `days_from_civil` · [L196](https://github.com/egoist/grace/blob/master/std/datetime.grace#L196)

```grace
pub fn days_from_civil(y0: i64, m: i64, d: i64) -> i64
```

Howard Hinnant's O(1) proleptic Gregorian `days_from_civil(y, m, d)`:
returns signed days since Unix epoch `1970-01-01` (exact for all years, including pre-1970 & BCE).

### `civil_from_days` · [L208](https://github.com/egoist/grace/blob/master/std/datetime.grace#L208)

```grace
pub fn civil_from_days(z0: i64) -> DateTime
```

Howard Hinnant's O(1) proleptic Gregorian `civil_from_days(z)`:
converts signed days since `1970-01-01` to a UTC midnight `DateTime`.

## Methods

### `Duration.from_nanos` · [L36](https://github.com/egoist/grace/blob/master/std/datetime.grace#L36)

```grace
pub fn from_nanos(ns: i64) -> Duration
```

Creates a `Duration` of `ns` nanoseconds.

### `Duration.from_micros` · [L41](https://github.com/egoist/grace/blob/master/std/datetime.grace#L41)

```grace
pub fn from_micros(us: i64) -> Duration
```

Creates a `Duration` of `us` microseconds.

### `Duration.from_millis` · [L46](https://github.com/egoist/grace/blob/master/std/datetime.grace#L46)

```grace
pub fn from_millis(ms: i64) -> Duration
```

Creates a `Duration` of `ms` milliseconds.

### `Duration.from_secs` · [L51](https://github.com/egoist/grace/blob/master/std/datetime.grace#L51)

```grace
pub fn from_secs(s: i64) -> Duration
```

Creates a `Duration` of `s` seconds.

### `Duration.from_mins` · [L56](https://github.com/egoist/grace/blob/master/std/datetime.grace#L56)

```grace
pub fn from_mins(m: i64) -> Duration
```

Creates a `Duration` of `m` minutes.

### `Duration.from_hours` · [L61](https://github.com/egoist/grace/blob/master/std/datetime.grace#L61)

```grace
pub fn from_hours(h: i64) -> Duration
```

Creates a `Duration` of `h` hours.

### `Duration.from_days` · [L66](https://github.com/egoist/grace/blob/master/std/datetime.grace#L66)

```grace
pub fn from_days(d: i64) -> Duration
```

Creates a `Duration` of `d` 24-hour days.

### `Duration.zero` · [L71](https://github.com/egoist/grace/blob/master/std/datetime.grace#L71)

```grace
pub fn zero() -> Duration
```

Returns a zero-length `Duration`.

### `Duration.as_nanos` · [L76](https://github.com/egoist/grace/blob/master/std/datetime.grace#L76)

```grace
pub fn as_nanos(self) -> i64
```

Returns total duration in nanoseconds.

### `Duration.as_micros` · [L81](https://github.com/egoist/grace/blob/master/std/datetime.grace#L81)

```grace
pub fn as_micros(self) -> i64
```

Returns total whole microseconds (truncated toward zero).

### `Duration.as_millis` · [L86](https://github.com/egoist/grace/blob/master/std/datetime.grace#L86)

```grace
pub fn as_millis(self) -> i64
```

Returns total whole milliseconds (truncated toward zero).

### `Duration.as_secs` · [L91](https://github.com/egoist/grace/blob/master/std/datetime.grace#L91)

```grace
pub fn as_secs(self) -> i64
```

Returns total whole seconds (truncated toward zero).

### `Duration.as_secs_f64` · [L96](https://github.com/egoist/grace/blob/master/std/datetime.grace#L96)

```grace
pub fn as_secs_f64(self) -> f64
```

Returns duration in floating-point seconds.

### `Duration.subsec_nanos` · [L101](https://github.com/egoist/grace/blob/master/std/datetime.grace#L101)

```grace
pub fn subsec_nanos(self) -> i64
```

Returns the sub-second nanosecond remainder (`as_secs() * 1e9 + subsec_nanos() == nanos`).

### `Duration.add` · [L106](https://github.com/egoist/grace/blob/master/std/datetime.grace#L106)

```grace
pub fn add(self, other: Duration) -> Duration
```

Returns the sum `self + other`.

### `Duration.sub` · [L111](https://github.com/egoist/grace/blob/master/std/datetime.grace#L111)

```grace
pub fn sub(self, other: Duration) -> Duration
```

Returns the difference `self - other`.

### `Duration.mul` · [L116](https://github.com/egoist/grace/blob/master/std/datetime.grace#L116)

```grace
pub fn mul(self, factor: i64) -> Duration
```

Scales duration by integer `factor`.

### `Duration.is_zero` · [L121](https://github.com/egoist/grace/blob/master/std/datetime.grace#L121)

```grace
pub fn is_zero(self) -> bool
```

Returns `true` iff duration is exactly zero nanoseconds.

### `Instant.now` · [L137](https://github.com/egoist/grace/blob/master/std/datetime.grace#L137)

```grace
pub fn now() -> Instant
```

Captures the current monotonic timestamp via `std.time.now_ns()`.

### `Instant.elapsed` · [L142](https://github.com/egoist/grace/blob/master/std/datetime.grace#L142)

```grace
pub fn elapsed(self) -> Duration
```

Returns elapsed `Duration` since `self` was captured.

### `Instant.duration_since` · [L147](https://github.com/egoist/grace/blob/master/std/datetime.grace#L147)

```grace
pub fn duration_since(self, earlier: Instant) -> Duration
```

Returns the signed `Duration` from `earlier` to `self` (`self - earlier`).

### `DateTime.invalid` · [L383](https://github.com/egoist/grace/blob/master/std/datetime.grace#L383)

```grace
pub fn invalid() -> DateTime
```

Returns an invalid sentinel `DateTime` (`valid == false`).

### `DateTime.now_utc` · [L398](https://github.com/egoist/grace/blob/master/std/datetime.grace#L398)

```grace
pub fn now_utc() -> DateTime
```

Returns the current UTC wall-clock date/time with millisecond precision.

### `DateTime.from_unix_sec` · [L403](https://github.com/egoist/grace/blob/master/std/datetime.grace#L403)

```grace
pub fn from_unix_sec(sec: i64) -> DateTime
```

Constructs a UTC `DateTime` from signed Unix seconds since `1970-01-01T00:00:00Z`.

### `DateTime.from_unix_ms` · [L414](https://github.com/egoist/grace/blob/master/std/datetime.grace#L414)

```grace
pub fn from_unix_ms(ms: i64) -> DateTime
```

Constructs a UTC `DateTime` from signed Unix milliseconds since `1970-01-01T00:00:00Z`.

### `DateTime.from_unix_ns` · [L423](https://github.com/egoist/grace/blob/master/std/datetime.grace#L423)

```grace
pub fn from_unix_ns(ns: i64) -> DateTime
```

Constructs a UTC `DateTime` from signed Unix nanoseconds since `1970-01-01T00:00:00Z`.

### `DateTime.from_ymd_hms` · [L433](https://github.com/egoist/grace/blob/master/std/datetime.grace#L433)

```grace
pub fn from_ymd_hms(y: i64, m: i64, d: i64, h: i64, mi: i64, s: i64) -> DateTime
```

Constructs and validates a UTC `DateTime` from calendar & clock fields.
Returns an invalid `DateTime` (`valid == false`) if any component is out of range.

### `DateTime.parse_iso8601` · [L459](https://github.com/egoist/grace/blob/master/std/datetime.grace#L459)

```grace
pub fn parse_iso8601(s: str) -> DateTime
```

Parses an ISO-8601 / RFC 3339 date or timestamp string:
- `YYYY-MM-DD`
- `YYYY-MM-DDTHH:MM:SS` (with `T`, `t`, or space separator)
- Optional fractional seconds `.123` / `.123456789` (up to nanosecond precision)
- Optional timezone suffix: `Z` / `z`, `+HH:MM` / `-HH:MM`, `+HHMM` / `-HHMM`, or `+HH` / `-HH`
- Optional leading `-` for negative proleptic years (e.g. `-0001-12-31`)

### `DateTime.parse_http_date` · [L565](https://github.com/egoist/grace/blob/master/std/datetime.grace#L565)

```grace
pub fn parse_http_date(s: str) -> DateTime
```

Parses an RFC 7231 IMF-fixdate HTTP timestamp (`"Wed, 21 Oct 2015 07:28:00 GMT"`).

### `DateTime.is_valid` · [L587](https://github.com/egoist/grace/blob/master/std/datetime.grace#L587)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` iff this `DateTime` represents a valid calendar instant.

### `DateTime.to_unix_sec` · [L592](https://github.com/egoist/grace/blob/master/std/datetime.grace#L592)

```grace
pub fn to_unix_sec(self) -> i64
```

Returns signed Unix timestamp in whole seconds (UTC).

### `DateTime.to_unix_ms` · [L599](https://github.com/egoist/grace/blob/master/std/datetime.grace#L599)

```grace
pub fn to_unix_ms(self) -> i64
```

Returns signed Unix timestamp in milliseconds (UTC).

### `DateTime.to_unix_ns` · [L604](https://github.com/egoist/grace/blob/master/std/datetime.grace#L604)

```grace
pub fn to_unix_ns(self) -> i64
```

Returns signed Unix timestamp in nanoseconds (UTC).

### `DateTime.to_utc` · [L609](https://github.com/egoist/grace/blob/master/std/datetime.grace#L609)

```grace
pub fn to_utc(self) -> DateTime
```

Converts this instant to UTC (`offset_secs == 0`), preserving `nanos`.

### `DateTime.with_offset_secs` · [L618](https://github.com/egoist/grace/blob/master/std/datetime.grace#L618)

```grace
pub fn with_offset_secs(self, off: i64) -> DateTime
```

Converts the same instant to display at timezone offset `off` (seconds east of UTC).

### `DateTime.weekday` · [L629](https://github.com/egoist/grace/blob/master/std/datetime.grace#L629)

```grace
pub fn weekday(self) -> i64
```

Returns the day of week for this wall-clock date:
`0 = Sun, 1 = Mon, 2 = Tue, 3 = Wed, 4 = Thu, 5 = Fri, 6 = Sat`.

### `DateTime.iso_weekday` · [L635](https://github.com/egoist/grace/blob/master/std/datetime.grace#L635)

```grace
pub fn iso_weekday(self) -> i64
```

Returns the ISO-8601 day of week: `1 = Mon, 2 = Tue, ..., 7 = Sun`.

### `DateTime.day_of_year` · [L642](https://github.com/egoist/grace/blob/master/std/datetime.grace#L642)

```grace
pub fn day_of_year(self) -> i64
```

Returns the 1-based ordinal day of the year (`1..366`).

### `DateTime.is_leap_year` · [L647](https://github.com/egoist/grace/blob/master/std/datetime.grace#L647)

```grace
pub fn is_leap_year(self) -> bool
```

Returns `true` iff `self.year` is a Gregorian leap year.

### `DateTime.days_in_month` · [L652](https://github.com/egoist/grace/blob/master/std/datetime.grace#L652)

```grace
pub fn days_in_month(self) -> i64
```

Returns the number of days in `self.month` of `self.year`.

### `DateTime.add_secs` · [L657](https://github.com/egoist/grace/blob/master/std/datetime.grace#L657)

```grace
pub fn add_secs(self, s: i64) -> DateTime
```

Returns a new `DateTime` shifted by `s` seconds, preserving `nanos` and `offset_secs`.

### `DateTime.add_days` · [L667](https://github.com/egoist/grace/blob/master/std/datetime.grace#L667)

```grace
pub fn add_days(self, d: i64) -> DateTime
```

Returns a new `DateTime` shifted by `d` 24-hour days, preserving `nanos` and `offset_secs`.

### `DateTime.diff_secs` · [L672](https://github.com/egoist/grace/blob/master/std/datetime.grace#L672)

```grace
pub fn diff_secs(self, other: DateTime) -> i64
```

Returns signed difference in seconds between two instants (`self - other`).

### `DateTime.to_date_str` · [L677](https://github.com/egoist/grace/blob/master/std/datetime.grace#L677)

```grace
pub fn to_date_str(self) -> str
```

Formats date portion as `"YYYY-MM-DD"`.

### `DateTime.to_time_str` · [L689](https://github.com/egoist/grace/blob/master/std/datetime.grace#L689)

```grace
pub fn to_time_str(self) -> str
```

Formats time portion as `"HH:MM:SS"`.

### `DateTime.to_iso8601` · [L701](https://github.com/egoist/grace/blob/master/std/datetime.grace#L701)

```grace
pub fn to_iso8601(self) -> str
```

Formats as ISO-8601 / RFC 3339 (`"YYYY-MM-DDTHH:MM:SSZ"` or `"YYYY-MM-DDTHH:MM:SS+HH:MM"`).

### `DateTime.to_iso8601_ms` · [L720](https://github.com/egoist/grace/blob/master/std/datetime.grace#L720)

```grace
pub fn to_iso8601_ms(self) -> str
```

Formats as ISO-8601 with milliseconds (`"YYYY-MM-DDTHH:MM:SS.mmmZ"` or with `+HH:MM`).

### `DateTime.to_http_date` · [L741](https://github.com/egoist/grace/blob/master/std/datetime.grace#L741)

```grace
pub fn to_http_date(self) -> str
```

Formats in UTC as RFC 7231 IMF-fixdate (`"Wed, 21 Oct 2015 07:28:00 GMT"`).

