//! Grace Pure Calendar DateTime, Duration & Monotonic Instant (`std.datetime`).
//!
//! 100% pure-Grace implementation with zero C calendar/formatting dependencies:
//! - `Duration`: signed nanosecond-precision span with full unit conversions & arithmetic
//! - `Instant`: monotonic clock timestamp (`std.time.now_ns`) for benchmarking & deadlines
//! - `DateTime`: proleptic Gregorian calendar with nanosecond precision and UTC offsets
//!   - Exact O(1) Howard Hinnant `days_from_civil` & `civil_from_days` algorithms
//!   - Full support for pre-1970 negative timestamps and leap centuries (1900/2000/2024/2100)
//!   - Strict ISO-8601 / RFC 3339 parser & formatter (fractional seconds & timezone offsets)
//!   - Strict RFC 7231 HTTP IMF-fixdate parser & formatter

use std.str
use std.time

pub const NANOS_PER_MICRO: i64 = 1_000
pub const NANOS_PER_MILLI: i64 = 1_000_000
pub const NANOS_PER_SEC: i64   = 1_000_000_000
pub const NANOS_PER_MIN: i64   = 60_000_000_000
pub const NANOS_PER_HOUR: i64  = 3_600_000_000_000
pub const NANOS_PER_DAY: i64   = 86_400_000_000_000
pub const SECS_PER_MIN: i64    = 60
pub const SECS_PER_HOUR: i64   = 3_600
pub const SECS_PER_DAY: i64    = 86_400

// ===========================================================================
// 1. Duration
// ===========================================================================

/// Signed nanosecond-precision time duration.
pub struct Duration {
    pub nanos: i64,
}

impl Duration {
    /// Creates a `Duration` of `ns` nanoseconds.
    pub fn from_nanos(ns: i64) -> Duration {
        Duration { nanos: ns }
    }

    /// Creates a `Duration` of `us` microseconds.
    pub fn from_micros(us: i64) -> Duration {
        Duration { nanos: us * NANOS_PER_MICRO }
    }

    /// Creates a `Duration` of `ms` milliseconds.
    pub fn from_millis(ms: i64) -> Duration {
        Duration { nanos: ms * NANOS_PER_MILLI }
    }

    /// Creates a `Duration` of `s` seconds.
    pub fn from_secs(s: i64) -> Duration {
        Duration { nanos: s * NANOS_PER_SEC }
    }

    /// Creates a `Duration` of `m` minutes.
    pub fn from_mins(m: i64) -> Duration {
        Duration { nanos: m * NANOS_PER_MIN }
    }

    /// Creates a `Duration` of `h` hours.
    pub fn from_hours(h: i64) -> Duration {
        Duration { nanos: h * NANOS_PER_HOUR }
    }

    /// Creates a `Duration` of `d` 24-hour days.
    pub fn from_days(d: i64) -> Duration {
        Duration { nanos: d * NANOS_PER_DAY }
    }

    /// Returns a zero-length `Duration`.
    pub fn zero() -> Duration {
        Duration { nanos: 0 }
    }

    /// Returns total duration in nanoseconds.
    pub fn as_nanos(self) -> i64 {
        self.nanos
    }

    /// Returns total whole microseconds (truncated toward zero).
    pub fn as_micros(self) -> i64 {
        self.nanos / NANOS_PER_MICRO
    }

    /// Returns total whole milliseconds (truncated toward zero).
    pub fn as_millis(self) -> i64 {
        self.nanos / NANOS_PER_MILLI
    }

    /// Returns total whole seconds (truncated toward zero).
    pub fn as_secs(self) -> i64 {
        self.nanos / NANOS_PER_SEC
    }

    /// Returns duration in floating-point seconds.
    pub fn as_secs_f64(self) -> f64 {
        (self.nanos as f64) / 1000000000.0
    }

    /// Returns the sub-second nanosecond remainder (`as_secs() * 1e9 + subsec_nanos() == nanos`).
    pub fn subsec_nanos(self) -> i64 {
        self.nanos % NANOS_PER_SEC
    }

    /// Returns the sum `self + other`.
    pub fn add(self, other: Duration) -> Duration {
        Duration { nanos: self.nanos + other.nanos }
    }

    /// Returns the difference `self - other`.
    pub fn sub(self, other: Duration) -> Duration {
        Duration { nanos: self.nanos - other.nanos }
    }

    /// Scales duration by integer `factor`.
    pub fn mul(self, factor: i64) -> Duration {
        Duration { nanos: self.nanos * factor }
    }

    /// Returns `true` iff duration is exactly zero nanoseconds.
    pub fn is_zero(self) -> bool {
        self.nanos == 0
    }
}

// ===========================================================================
// 2. Instant (Monotonic Clock)
// ===========================================================================

/// Monotonic clock timestamp in nanoseconds (immune to wall-clock jumps).
pub struct Instant {
    pub nanos: i64,
}

impl Instant {
    /// Captures the current monotonic timestamp via `std.time.now_ns()`.
    pub fn now() -> Instant {
        Instant { nanos: time.now_ns() }
    }

    /// Returns elapsed `Duration` since `self` was captured.
    pub fn elapsed(self) -> Duration {
        Duration { nanos: time.now_ns() - self.nanos }
    }

    /// Returns the signed `Duration` from `earlier` to `self` (`self - earlier`).
    pub fn duration_since(self, earlier: Instant) -> Duration {
        Duration { nanos: self.nanos - earlier.nanos }
    }
}

// ===========================================================================
// 3. Exact O(1) Howard Hinnant Gregorian Calendar Algorithms
// ===========================================================================

/// Euclidean floor division (`floor(a / b)`) for `b > 0`.
@inline
fn floor_div(a: i64, b: i64) -> i64 {
    let q = a / b
    let r = a % b
    if r < 0 { return q - 1 }
    q
}

/// Euclidean non-negative remainder (`a mod b` in `[0, b-1]`) for `b > 0`.
@inline
fn floor_mod(a: i64, b: i64) -> i64 {
    let r = a % b
    if r < 0 { return r + b }
    r
}

/// Returns `true` iff Gregorian year `y` is a leap year.
@inline
pub fn is_leap_year_num(y: i64) -> bool {
    (y % 4 == 0) && ((y % 100 != 0) || (y % 400 == 0))
}

/// Returns the number of days in month `m` (`1..12`) of Gregorian year `y` (or `0` if invalid).
pub fn days_in_month_ym(y: i64, m: i64) -> i64 {
    if m == 1 || m == 3 || m == 5 || m == 7 || m == 8 || m == 10 || m == 12 {
        return 31
    }
    if m == 4 || m == 6 || m == 9 || m == 11 {
        return 30
    }
    if m == 2 {
        if is_leap_year_num(y) { return 29 }
        return 28
    }
    0
}

/// Howard Hinnant's O(1) proleptic Gregorian `days_from_civil(y, m, d)`:
/// returns signed days since Unix epoch `1970-01-01` (exact for all years, including pre-1970 & BCE).
pub fn days_from_civil(y0: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y0 - 1 } else { y0 }
    let era = floor_div(y, 400)
    let yoe = y - era * 400
    let mp = if m > 2 { m - 3 } else { m + 9 }
    let doy = (153 * mp + 2) / 5 + d - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    era * 146097 + doe - 719468
}

/// Howard Hinnant's O(1) proleptic Gregorian `civil_from_days(z)`:
/// converts signed days since `1970-01-01` to a UTC midnight `DateTime`.
pub fn civil_from_days(z0: i64) -> DateTime {
    let z = z0 + 719468
    let era = floor_div(z, 146097)
    let doe = z - era * 146097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    let y0 = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = if mp < 10 { mp + 3 } else { mp - 9 }
    let y = if m <= 2 { y0 + 1 } else { y0 }
    DateTime {
        year: y,
        month: m,
        day: d,
        hour: 0,
        minute: 0,
        second: 0,
        nanos: 0,
        offset_secs: 0,
        valid: true,
    }
}

// ===========================================================================
// 4. Internal Parsing & Formatting Helpers
// ===========================================================================

@inline
fn is_ascii_digit(b: i64) -> bool {
    b >= 48 && b <= 57
}

fn parse_uint_fixed(s: str, off: i64, digits: i64) -> i64 {
    let n = str.len(s)
    if off < 0 || off + digits > n { return -1 }
    var val: i64 = 0
    var i: i64 = 0
    while i < digits {
        let ch = s[off + i]
        if !is_ascii_digit(ch) { return -1 }
        val = val * 10 + (ch - 48)
        i += 1
    }
    val
}

fn push_2digits(mut sb: StringBuilder, v: i64) {
    sb.push_byte(48 + (v / 10))
    sb.push_byte(48 + (v % 10))
}

fn push_3digits(mut sb: StringBuilder, v: i64) {
    sb.push_byte(48 + (v / 100))
    sb.push_byte(48 + ((v / 10) % 10))
    sb.push_byte(48 + (v % 10))
}

fn push_year4(mut sb: StringBuilder, y0: i64) {
    var y = y0
    if y < 0 {
        sb.push_byte(45) // '-'
        y = -y
    }
    if y < 10000 {
        sb.push_byte(48 + (y / 1000))
        sb.push_byte(48 + ((y / 100) % 10))
        sb.push_byte(48 + ((y / 10) % 10))
        sb.push_byte(48 + (y % 10))
    } else {
        sb.push_i64(y)
    }
}

fn push_tz_suffix(mut sb: StringBuilder, offset_secs: i64) {
    if offset_secs == 0 {
        sb.push_byte(90) // 'Z'
        return
    }
    var off = offset_secs
    if off < 0 {
        sb.push_byte(45) // '-'
        off = -off
    } else {
        sb.push_byte(43) // '+'
    }
    let hh = off / 3600
    let mm = (off % 3600) / 60
    let ss = off % 60
    push_2digits(mut sb, hh)
    sb.push_byte(58) // ':'
    push_2digits(mut sb, mm)
    if ss != 0 {
        sb.push_byte(58) // ':'
        push_2digits(mut sb, ss)
    }
}

fn weekday_name_short(wd: i64) -> str {
    if wd == 0 { return "Sun" }
    if wd == 1 { return "Mon" }
    if wd == 2 { return "Tue" }
    if wd == 3 { return "Wed" }
    if wd == 4 { return "Thu" }
    if wd == 5 { return "Fri" }
    "Sat"
}

fn month_name_short(m: i64) -> str {
    if m == 1  { return "Jan" }
    if m == 2  { return "Feb" }
    if m == 3  { return "Mar" }
    if m == 4  { return "Apr" }
    if m == 5  { return "May" }
    if m == 6  { return "Jun" }
    if m == 7  { return "Jul" }
    if m == 8  { return "Aug" }
    if m == 9  { return "Sep" }
    if m == 10 { return "Oct" }
    if m == 11 { return "Nov" }
    "Dec"
}

fn parse_weekday_short(s: str, off: i64) -> i64 {
    let w = str.slice(s, off, off + 3)
    if str.eq(w, "Sun") { return 0 }
    if str.eq(w, "Mon") { return 1 }
    if str.eq(w, "Tue") { return 2 }
    if str.eq(w, "Wed") { return 3 }
    if str.eq(w, "Thu") { return 4 }
    if str.eq(w, "Fri") { return 5 }
    if str.eq(w, "Sat") { return 6 }
    -1
}

fn parse_month_short(s: str, off: i64) -> i64 {
    let m = str.slice(s, off, off + 3)
    if str.eq(m, "Jan") { return 1 }
    if str.eq(m, "Feb") { return 2 }
    if str.eq(m, "Mar") { return 3 }
    if str.eq(m, "Apr") { return 4 }
    if str.eq(m, "May") { return 5 }
    if str.eq(m, "Jun") { return 6 }
    if str.eq(m, "Jul") { return 7 }
    if str.eq(m, "Aug") { return 8 }
    if str.eq(m, "Sep") { return 9 }
    if str.eq(m, "Oct") { return 10 }
    if str.eq(m, "Nov") { return 11 }
    if str.eq(m, "Dec") { return 12 }
    0
}

// ===========================================================================
// 5. DateTime
// ===========================================================================

/// Calendar date and time with nanosecond precision and signed UTC offset in seconds.
///
/// The fields `year`, `month`, `day`, `hour`, `minute`, `second` represent wall-clock
/// time in the timezone specified by `offset_secs` (positive east of UTC, e.g. `+08:00`
/// is `28800`, `-05:30` is `-19800`).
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

impl DateTime {
    /// Returns an invalid sentinel `DateTime` (`valid == false`).
    pub fn invalid() -> DateTime {
        DateTime {
            year: 0,
            month: 0,
            day: 0,
            hour: 0,
            minute: 0,
            second: 0,
            nanos: 0,
            offset_secs: 0,
            valid: false,
        }
    }

    /// Returns the current UTC wall-clock date/time with millisecond precision.
    pub fn now_utc() -> DateTime {
        DateTime.from_unix_ms(time.unix_ms())
    }

    /// Constructs a UTC `DateTime` from signed Unix seconds since `1970-01-01T00:00:00Z`.
    pub fn from_unix_sec(sec: i64) -> DateTime {
        let days = floor_div(sec, SECS_PER_DAY)
        let rem = floor_mod(sec, SECS_PER_DAY)
        var dt = civil_from_days(days)
        dt.hour = rem / SECS_PER_HOUR
        dt.minute = (rem % SECS_PER_HOUR) / SECS_PER_MIN
        dt.second = rem % SECS_PER_MIN
        dt
    }

    /// Constructs a UTC `DateTime` from signed Unix milliseconds since `1970-01-01T00:00:00Z`.
    pub fn from_unix_ms(ms: i64) -> DateTime {
        let sec = floor_div(ms, 1_000)
        let rem_ms = floor_mod(ms, 1_000)
        var dt = DateTime.from_unix_sec(sec)
        dt.nanos = rem_ms * NANOS_PER_MILLI
        dt
    }

    /// Constructs a UTC `DateTime` from signed Unix nanoseconds since `1970-01-01T00:00:00Z`.
    pub fn from_unix_ns(ns: i64) -> DateTime {
        let sec = floor_div(ns, NANOS_PER_SEC)
        let rem_ns = floor_mod(ns, NANOS_PER_SEC)
        var dt = DateTime.from_unix_sec(sec)
        dt.nanos = rem_ns
        dt
    }

    /// Constructs and validates a UTC `DateTime` from calendar & clock fields.
    /// Returns an invalid `DateTime` (`valid == false`) if any component is out of range.
    pub fn from_ymd_hms(y: i64, m: i64, d: i64, h: i64, mi: i64, s: i64) -> DateTime {
        if m < 1 || m > 12 { return DateTime.invalid() }
        let dim = days_in_month_ym(y, m)
        if d < 1 || d > dim { return DateTime.invalid() }
        if h < 0 || h > 23 { return DateTime.invalid() }
        if mi < 0 || mi > 59 { return DateTime.invalid() }
        if s < 0 || s > 59 { return DateTime.invalid() }
        DateTime {
            year: y,
            month: m,
            day: d,
            hour: h,
            minute: mi,
            second: s,
            nanos: 0,
            offset_secs: 0,
            valid: true,
        }
    }

    /// Parses an ISO-8601 / RFC 3339 date or timestamp string:
    /// - `YYYY-MM-DD`
    /// - `YYYY-MM-DDTHH:MM:SS` (with `T`, `t`, or space separator)
    /// - Optional fractional seconds `.123` / `.123456789` (up to nanosecond precision)
    /// - Optional timezone suffix: `Z` / `z`, `+HH:MM` / `-HH:MM`, `+HHMM` / `-HHMM`, or `+HH` / `-HH`
    /// - Optional leading `-` for negative proleptic years (e.g. `-0001-12-31`)
    pub fn parse_iso8601(s: str) -> DateTime {
        let n = str.len(s)
        var pos: i64 = 0
        var year_sign: i64 = 1
        if pos < n && s[pos] == 45 {
            year_sign = -1
            pos += 1
        }
        // Need at least YYYY-MM-DD (10 bytes from pos)
        if pos + 10 > n { return DateTime.invalid() }
        let y_abs = parse_uint_fixed(s, pos, 4)
        if y_abs < 0 || s[pos + 4] != 45 { return DateTime.invalid() }
        let month = parse_uint_fixed(s, pos + 5, 2)
        if month < 0 || s[pos + 7] != 45 { return DateTime.invalid() }
        let day = parse_uint_fixed(s, pos + 8, 2)
        if day < 0 { return DateTime.invalid() }
        let year = year_sign * y_abs
        pos += 10

        // Date-only form: YYYY-MM-DD
        if pos == n {
            return DateTime.from_ymd_hms(year, month, day, 0, 0, 0)
        }

        // Expect 'T' (84), 't' (116), or ' ' (32)
        let sep = s[pos]
        if sep != 84 && sep != 116 && sep != 32 { return DateTime.invalid() }
        pos += 1

        // Expect HH:MM:SS (8 bytes)
        if pos + 8 > n { return DateTime.invalid() }
        let hour = parse_uint_fixed(s, pos, 2)
        if hour < 0 || s[pos + 2] != 58 { return DateTime.invalid() }
        let minute = parse_uint_fixed(s, pos + 3, 2)
        if minute < 0 || s[pos + 5] != 58 { return DateTime.invalid() }
        let second = parse_uint_fixed(s, pos + 6, 2)
        if second < 0 { return DateTime.invalid() }
        pos += 8

        var nanos: i64 = 0
        // Optional fractional seconds: '.' (46) or ',' (44)
        if pos < n && (s[pos] == 46 || s[pos] == 44) {
            pos += 1
            var frac_digits: i64 = 0
            var mult: i64 = 100_000_000
            while pos < n && is_ascii_digit(s[pos]) {
                let dig = s[pos] - 48
                if mult > 0 {
                    nanos += dig * mult
                    mult = mult / 10
                }
                frac_digits += 1
                pos += 1
            }
            if frac_digits == 0 { return DateTime.invalid() }
        }

        var offset_secs: i64 = 0
        if pos < n {
            let tz = s[pos]
            if tz == 90 || tz == 122 {
                // 'Z' or 'z'
                pos += 1
                if pos != n { return DateTime.invalid() }
            } else if tz == 43 || tz == 45 {
                // '+' or '-'
                let tz_sign = if tz == 45 { -1 } else { 1 }
                pos += 1
                let rem = n - pos
                var tz_h: i64 = -1
                var tz_m: i64 = 0
                if rem == 5 && s[pos + 2] == 58 {
                    // HH:MM
                    tz_h = parse_uint_fixed(s, pos, 2)
                    tz_m = parse_uint_fixed(s, pos + 3, 2)
                    pos += 5
                } else if rem == 4 {
                    // HHMM
                    tz_h = parse_uint_fixed(s, pos, 2)
                    tz_m = parse_uint_fixed(s, pos + 2, 2)
                    pos += 4
                } else if rem == 2 {
                    // HH
                    tz_h = parse_uint_fixed(s, pos, 2)
                    tz_m = 0
                    pos += 2
                } else {
                    return DateTime.invalid()
                }
                if tz_h < 0 || tz_h > 23 || tz_m < 0 || tz_m > 59 {
                    return DateTime.invalid()
                }
                offset_secs = tz_sign * (tz_h * SECS_PER_HOUR + tz_m * SECS_PER_MIN)
            } else {
                return DateTime.invalid()
            }
        }

        var dt = DateTime.from_ymd_hms(year, month, day, hour, minute, second)
        if !dt.valid { return dt }
        dt.nanos = nanos
        dt.offset_secs = offset_secs
        dt
    }

    /// Parses an RFC 7231 IMF-fixdate HTTP timestamp (`"Wed, 21 Oct 2015 07:28:00 GMT"`).
    pub fn parse_http_date(s: str) -> DateTime {
        if str.len(s) != 29 { return DateTime.invalid() }
        let wd = parse_weekday_short(s, 0)
        if wd < 0 { return DateTime.invalid() }
        if s[3] != 44 || s[4] != 32 { return DateTime.invalid() }
        let day = parse_uint_fixed(s, 5, 2)
        if day < 0 || s[7] != 32 { return DateTime.invalid() }
        let month = parse_month_short(s, 8)
        if month == 0 || s[11] != 32 { return DateTime.invalid() }
        let year = parse_uint_fixed(s, 12, 4)
        if year < 0 || s[16] != 32 { return DateTime.invalid() }
        let hour = parse_uint_fixed(s, 17, 2)
        if hour < 0 || s[19] != 58 { return DateTime.invalid() }
        let minute = parse_uint_fixed(s, 20, 2)
        if minute < 0 || s[22] != 58 { return DateTime.invalid() }
        let second = parse_uint_fixed(s, 23, 2)
        if second < 0 { return DateTime.invalid() }
        if !str.eq(str.slice(s, 25, 29), " GMT") { return DateTime.invalid() }
        DateTime.from_ymd_hms(year, month, day, hour, minute, second)
    }

    /// Returns `true` iff this `DateTime` represents a valid calendar instant.
    pub fn is_valid(self) -> bool {
        self.valid
    }

    /// Returns signed Unix timestamp in whole seconds (UTC).
    pub fn to_unix_sec(self) -> i64 {
        let days = days_from_civil(self.year, self.month, self.day)
        days * SECS_PER_DAY + self.hour * SECS_PER_HOUR + self.minute * SECS_PER_MIN +
            self.second - self.offset_secs
    }

    /// Returns signed Unix timestamp in milliseconds (UTC).
    pub fn to_unix_ms(self) -> i64 {
        self.to_unix_sec() * 1_000 + (self.nanos / NANOS_PER_MILLI)
    }

    /// Returns signed Unix timestamp in nanoseconds (UTC).
    pub fn to_unix_ns(self) -> i64 {
        self.to_unix_sec() * NANOS_PER_SEC + self.nanos
    }

    /// Converts this instant to UTC (`offset_secs == 0`), preserving `nanos`.
    pub fn to_utc(self) -> DateTime {
        if !self.valid { return DateTime.invalid() }
        if self.offset_secs == 0 { return self }
        var dt = DateTime.from_unix_sec(self.to_unix_sec())
        dt.nanos = self.nanos
        dt
    }

    /// Converts the same instant to display at timezone offset `off` (seconds east of UTC).
    pub fn with_offset_secs(self, off: i64) -> DateTime {
        if !self.valid { return DateTime.invalid() }
        let local_sec = self.to_unix_sec() + off
        var dt = DateTime.from_unix_sec(local_sec)
        dt.nanos = self.nanos
        dt.offset_secs = off
        dt
    }

    /// Returns the day of week for this wall-clock date:
    /// `0 = Sun, 1 = Mon, 2 = Tue, 3 = Wed, 4 = Thu, 5 = Fri, 6 = Sat`.
    pub fn weekday(self) -> i64 {
        let days = days_from_civil(self.year, self.month, self.day)
        floor_mod(days + 4, 7)
    }

    /// Returns the ISO-8601 day of week: `1 = Mon, 2 = Tue, ..., 7 = Sun`.
    pub fn iso_weekday(self) -> i64 {
        let wd = self.weekday()
        if wd == 0 { return 7 }
        wd
    }

    /// Returns the 1-based ordinal day of the year (`1..366`).
    pub fn day_of_year(self) -> i64 {
        days_from_civil(self.year, self.month, self.day) - days_from_civil(self.year, 1, 1) + 1
    }

    /// Returns `true` iff `self.year` is a Gregorian leap year.
    pub fn is_leap_year(self) -> bool {
        is_leap_year_num(self.year)
    }

    /// Returns the number of days in `self.month` of `self.year`.
    pub fn days_in_month(self) -> i64 {
        days_in_month_ym(self.year, self.month)
    }

    /// Returns a new `DateTime` shifted by `s` seconds, preserving `nanos` and `offset_secs`.
    pub fn add_secs(self, s: i64) -> DateTime {
        if !self.valid { return DateTime.invalid() }
        let local_sec = self.to_unix_sec() + s + self.offset_secs
        var dt = DateTime.from_unix_sec(local_sec)
        dt.nanos = self.nanos
        dt.offset_secs = self.offset_secs
        dt
    }

    /// Returns a new `DateTime` shifted by `d` 24-hour days, preserving `nanos` and `offset_secs`.
    pub fn add_days(self, d: i64) -> DateTime {
        self.add_secs(d * SECS_PER_DAY)
    }

    /// Returns signed difference in seconds between two instants (`self - other`).
    pub fn diff_secs(self, other: DateTime) -> i64 {
        self.to_unix_sec() - other.to_unix_sec()
    }

    /// Formats date portion as `"YYYY-MM-DD"`.
    pub fn to_date_str(self) -> str {
        if !self.valid { return "" }
        var sb = StringBuilder.with_capacity(12)
        push_year4(mut sb, self.year)
        sb.push_byte(45)
        push_2digits(mut sb, self.month)
        sb.push_byte(45)
        push_2digits(mut sb, self.day)
        sb.finish()
    }

    /// Formats time portion as `"HH:MM:SS"`.
    pub fn to_time_str(self) -> str {
        if !self.valid { return "" }
        var sb = StringBuilder.with_capacity(8)
        push_2digits(mut sb, self.hour)
        sb.push_byte(58)
        push_2digits(mut sb, self.minute)
        sb.push_byte(58)
        push_2digits(mut sb, self.second)
        sb.finish()
    }

    /// Formats as ISO-8601 / RFC 3339 (`"YYYY-MM-DDTHH:MM:SSZ"` or `"YYYY-MM-DDTHH:MM:SS+HH:MM"`).
    pub fn to_iso8601(self) -> str {
        if !self.valid { return "" }
        var sb = StringBuilder.with_capacity(32)
        push_year4(mut sb, self.year)
        sb.push_byte(45)
        push_2digits(mut sb, self.month)
        sb.push_byte(45)
        push_2digits(mut sb, self.day)
        sb.push_byte(84) // 'T'
        push_2digits(mut sb, self.hour)
        sb.push_byte(58)
        push_2digits(mut sb, self.minute)
        sb.push_byte(58)
        push_2digits(mut sb, self.second)
        push_tz_suffix(mut sb, self.offset_secs)
        sb.finish()
    }

    /// Formats as ISO-8601 with milliseconds (`"YYYY-MM-DDTHH:MM:SS.mmmZ"` or with `+HH:MM`).
    pub fn to_iso8601_ms(self) -> str {
        if !self.valid { return "" }
        var sb = StringBuilder.with_capacity(36)
        push_year4(mut sb, self.year)
        sb.push_byte(45)
        push_2digits(mut sb, self.month)
        sb.push_byte(45)
        push_2digits(mut sb, self.day)
        sb.push_byte(84) // 'T'
        push_2digits(mut sb, self.hour)
        sb.push_byte(58)
        push_2digits(mut sb, self.minute)
        sb.push_byte(58)
        push_2digits(mut sb, self.second)
        sb.push_byte(46) // '.'
        push_3digits(mut sb, self.nanos / NANOS_PER_MILLI)
        push_tz_suffix(mut sb, self.offset_secs)
        sb.finish()
    }

    /// Formats in UTC as RFC 7231 IMF-fixdate (`"Wed, 21 Oct 2015 07:28:00 GMT"`).
    pub fn to_http_date(self) -> str {
        if !self.valid { return "" }
        let u = self.to_utc()
        var sb = StringBuilder.with_capacity(29)
        sb.push_str(weekday_name_short(u.weekday()))
        sb.push_str(", ")
        push_2digits(mut sb, u.day)
        sb.push_byte(32)
        sb.push_str(month_name_short(u.month))
        sb.push_byte(32)
        push_year4(mut sb, u.year)
        sb.push_byte(32)
        push_2digits(mut sb, u.hour)
        sb.push_byte(58)
        push_2digits(mut sb, u.minute)
        sb.push_byte(58)
        push_2digits(mut sb, u.second)
        sb.push_str(" GMT")
        sb.finish()
    }
}
