//! Calendar conversion and UTC timestamp formatting.
use std.str

// Exact Howard Hinnant O(1) Civil Calendar (Zero `gmtime_r` / Zero `snprintf`)
// ---------------------------------------------------------------------------

@inline
fn civil_floor_div(a: i64, b: i64) -> i64 {
    let q = a / b
    let r = a % b
    if r != 0 && ((r < 0) != (b < 0)) {
        return q - 1
    }
    q
}

@inline
fn civil_floor_mod(a: i64, b: i64) -> i64 {
    a - civil_floor_div(a, b) * b
}

struct CivilUtc {
    year: i64,
    month: i64,
    day: i64,
    hour: i64,
    minute: i64,
    second: i64,
    wday: i64, // 0=Sun, 1=Mon, ..., 6=Sat
}

/// Converts signed Unix seconds `unix_sec` to proleptic Gregorian UTC components in O(1).
fn unix_sec_to_civil(unix_sec: i64) -> CivilUtc {
    let days = civil_floor_div(unix_sec, 86400)
    let rem = unix_sec - days * 86400
    let hour = rem / 3600
    let minute = (rem % 3600) / 60
    let second = rem % 60
    // 1970-01-01 was Thursday (4)
    let wday = civil_floor_mod(days + 4, 7)

    // Howard Hinnant `civil_from_days`
    let z = days + 719468
    let era = if z >= 0 { z / 146097 } else { (z - 146096) / 146097 }
    let doe = z - era * 146097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    var y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp + (if mp < 10 { 3 } else { -9 })
    if m <= 2 { y += 1 }

    CivilUtc {
        year: y,
        month: m,
        day: d,
        hour: hour,
        minute: minute,
        second: second,
        wday: wday,
    }
}

@inline
fn push_2digits(mut b: Bytes, v: i64) {
    let x = if v < 0 { 0 } else { v }
    b.push(48 + (x / 10) % 10)
    b.push(48 + x % 10)
}

@inline
fn push_4digits(mut b: Bytes, v: i64) {
    var x = v
    if x < 0 {
        b.push(45)
        x = -x
    }
    if x >= 10000 {
        b.push_str(str.from_i64(x))
        return
    }
    b.push(48 + (x / 1000) % 10)
    b.push(48 + (x / 100) % 10)
    b.push(48 + (x / 10) % 10)
    b.push(48 + x % 10)
}

fn weekday_name_3(wday: i64) -> str {
    if wday == 0 { return "Sun" }
    if wday == 1 { return "Mon" }
    if wday == 2 { return "Tue" }
    if wday == 3 { return "Wed" }
    if wday == 4 { return "Thu" }
    if wday == 5 { return "Fri" }
    "Sat"
}

fn month_name_3(mon: i64) -> str {
    if mon == 1 { return "Jan" }
    if mon == 2 { return "Feb" }
    if mon == 3 { return "Mar" }
    if mon == 4 { return "Apr" }
    if mon == 5 { return "May" }
    if mon == 6 { return "Jun" }
    if mon == 7 { return "Jul" }
    if mon == 8 { return "Aug" }
    if mon == 9 { return "Sep" }
    if mon == 10 { return "Oct" }
    if mon == 11 { return "Nov" }
    "Dec"
}

/// Formats `unix_sec` as an ISO-8601 UTC timestamp (`YYYY-MM-DDTHH:MM:SSZ`).
pub fn grace_time_format_iso8601(unix_sec: i64) -> str {
    let c = unix_sec_to_civil(unix_sec)
    var b = Bytes.with_capacity(24)
    push_4digits(mut b, c.year)
    b.push(45) // '-'
    push_2digits(mut b, c.month)
    b.push(45) // '-'
    push_2digits(mut b, c.day)
    b.push(84) // 'T'
    push_2digits(mut b, c.hour)
    b.push(58) // ':'
    push_2digits(mut b, c.minute)
    b.push(58) // ':'
    push_2digits(mut b, c.second)
    b.push(90) // 'Z'
    b.to_str()
}

/// Formats `unix_sec` as an RFC 7231 HTTP IMF-fixdate (`Day, DD Mon YYYY HH:MM:SS GMT`).
pub fn grace_time_format_http_date(unix_sec: i64) -> str {
    let c = unix_sec_to_civil(unix_sec)
    var b = Bytes.with_capacity(32)
    b.push_str(weekday_name_3(c.wday))
    b.push_str(", ")
    push_2digits(mut b, c.day)
    b.push(32) // ' '
    b.push_str(month_name_3(c.month))
    b.push(32) // ' '
    push_4digits(mut b, c.year)
    b.push(32) // ' '
    push_2digits(mut b, c.hour)
    b.push(58) // ':'
    push_2digits(mut b, c.minute)
    b.push(58) // ':'
    push_2digits(mut b, c.second)
    b.push_str(" GMT")
    b.to_str()
}
