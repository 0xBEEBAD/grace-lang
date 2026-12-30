// tests/std_datetime_sort_enc_tests.grace — Exhaustive Test Suite for Pure-Grace
// `std.datetime`, `std.sort`, and `std.enc`.

use std.datetime
use std.datetime.{Duration, Instant, DateTime}
use std.sort
use std.enc
use std.time
use std.str
use std.math
use std.bits

fn lcg_next(state: i64) -> i64 {
    // Full-period 64-bit LCG (wrapping arithmetic)
    bits.add_wrap(bits.mul_wrap(state, 6364136223846793005), 1442695040888963407)
}

fn bytes_eq(a: Bytes, b: Bytes) -> bool {
    if a.len() != b.len() { return false }
    var i: i64 = 0
    while i < a.len() {
        if a[i] != b[i] { return false }
        i += 1
    }
    true
}

fn cmp_desc_i64(a: i64, b: i64) -> i64 {
    if a > b { return -1 }
    if a < b { return 1 }
    0
}

fn cmp_abs_asc(a: i64, b: i64) -> i64 {
    let aa = math.abs(a)
    let bb = math.abs(b)
    if aa < bb { return -1 }
    if aa > bb { return 1 }
    if a < b { return -1 }
    if a > b { return 1 }
    0
}

fn cmp_mod10(a: i64, b: i64) -> i64 {
    let ma = a % 10
    let mb = b % 10
    if ma < mb { return -1 }
    if ma > mb { return 1 }
    0
}

fn cmp_all_equal(a: i64, b: i64) -> i64 {
    let _ = a + b
    0
}

// ===========================================================================
// 1. std.datetime — Duration, Instant, Calendar, ISO-8601 & RFC 7231 HTTP Date
// ===========================================================================

test "std.datetime: Duration constructors, conversions, arithmetic & Instant" {
    let z = Duration.zero()
    assert z.is_zero()
    assert z.as_nanos() == 0
    assert z.as_secs() == 0

    let d1 = Duration.from_nanos(1_234_567_890)
    assert !d1.is_zero()
    assert d1.as_nanos() == 1_234_567_890
    assert d1.as_micros() == 1_234_567
    assert d1.as_millis() == 1_234
    assert d1.as_secs() == 1
    assert d1.subsec_nanos() == 234_567_890
    assert math.fabs(d1.as_secs_f64() - 1.23456789) < 1.0e-9

    assert Duration.from_micros(500).as_nanos() == 500_000
    assert Duration.from_millis(250).as_micros() == 250_000
    assert Duration.from_secs(90).as_millis() == 90_000
    assert Duration.from_mins(2).as_secs() == 120
    assert Duration.from_hours(3).as_secs() == 10_800
    assert Duration.from_days(7).as_secs() == 604_800

    let sum = Duration.from_secs(10).add(Duration.from_millis(500))
    assert sum.as_millis() == 10_500
    let diff = sum.sub(Duration.from_secs(12))
    assert diff.as_millis() == -1_500
    assert diff.as_secs() == -1
    assert diff.subsec_nanos() == -500_000_000
    assert Duration.from_millis(40).mul(5).as_millis() == 200

    let t0 = Instant.now()
    var spin: i64 = 0
    var i: i64 = 0
    while i < 10000 {
        spin += i
        i += 1
    }
    assert spin > 0
    let t1 = Instant.now()
    let dt = t1.duration_since(t0)
    assert dt.as_nanos() >= 0
    assert t0.elapsed().as_nanos() >= dt.as_nanos()
}

test "std.datetime: Howard Hinnant civil calendar edge cases & 200-year daily roundtrip" {
    // Unix epoch 1970-01-01 (Thursday = 4)
    assert datetime.days_from_civil(1970, 1, 1) == 0
    let epoch = DateTime.from_unix_sec(0)
    assert epoch.is_valid()
    assert epoch.year == 1970 && epoch.month == 1 && epoch.day == 1
    assert epoch.hour == 0 && epoch.minute == 0 && epoch.second == 0 && epoch.nanos == 0
    assert epoch.weekday() == 4 // Thu
    assert epoch.iso_weekday() == 4
    assert epoch.day_of_year() == 1
    assert !epoch.is_leap_year()
    assert epoch.days_in_month() == 31
    assert epoch.to_unix_sec() == 0
    assert str.eq(epoch.to_iso8601(), "1970-01-01T00:00:00Z")

    // Pre-1970 negative timestamps: 1969-12-31T23:59:59Z (-1s, -1ms, -1ns)
    let neg1 = DateTime.from_unix_sec(-1)
    assert neg1.is_valid()
    assert neg1.year == 1969 && neg1.month == 12 && neg1.day == 31
    assert neg1.hour == 23 && neg1.minute == 59 && neg1.second == 59
    assert neg1.weekday() == 3 // Wed
    assert neg1.day_of_year() == 365
    assert neg1.to_unix_sec() == -1
    assert str.eq(neg1.to_iso8601(), "1969-12-31T23:59:59Z")

    let neg1_ms = DateTime.from_unix_ms(-1)
    assert neg1_ms.year == 1969 && neg1_ms.month == 12 && neg1_ms.day == 31
    assert neg1_ms.hour == 23 && neg1_ms.minute == 59 && neg1_ms.second == 59
    assert neg1_ms.nanos == 999_000_000
    assert neg1_ms.to_unix_ms() == -1
    assert str.eq(neg1_ms.to_iso8601_ms(), "1969-12-31T23:59:59.999Z")

    let neg1_ns = DateTime.from_unix_ns(-1)
    assert neg1_ns.year == 1969 && neg1_ns.month == 12 && neg1_ns.day == 31
    assert neg1_ns.nanos == 999_999_999
    assert neg1_ns.to_unix_ns() == -1

    // Leap century 2000-02-29 (IS leap year, div by 400)
    let y2k_leap = DateTime.from_ymd_hms(2000, 2, 29, 12, 34, 56)
    assert y2k_leap.is_valid()
    assert y2k_leap.is_leap_year()
    assert y2k_leap.days_in_month() == 29
    assert y2k_leap.day_of_year() == 60
    assert y2k_leap.weekday() == 2 // Tue
    let y2k_next = y2k_leap.add_days(1)
    assert y2k_next.year == 2000 && y2k_next.month == 3 && y2k_next.day == 1
    assert y2k_next.diff_secs(y2k_leap) == 86400

    // Non-leap century 1900 (div by 100, not 400)
    assert !DateTime.from_ymd_hms(1900, 2, 29, 0, 0, 0).is_valid()
    let feb28_1900 = DateTime.from_ymd_hms(1900, 2, 28, 0, 0, 0)
    let mar01_1900 = DateTime.from_ymd_hms(1900, 3, 1, 0, 0, 0)
    assert feb28_1900.is_valid() && mar01_1900.is_valid()
    assert !mar01_1900.is_leap_year()
    assert feb28_1900.days_in_month() == 28
    assert mar01_1900.diff_secs(feb28_1900) == 86400
    assert mar01_1900.day_of_year() == 60
    assert mar01_1900.weekday() == 4 // Thu

    // Non-leap century 2100 & regular leap 2024
    assert !DateTime.from_ymd_hms(2100, 2, 29, 0, 0, 0).is_valid()
    assert DateTime.from_ymd_hms(2024, 2, 29, 0, 0, 0).is_valid()
    assert DateTime.from_ymd_hms(2024, 12, 31, 0, 0, 0).day_of_year() == 366

    // 2026-12-30
    let d2026 = DateTime.from_ymd_hms(2026, 12, 30, 15, 45, 30)
    assert d2026.is_valid()
    assert d2026.weekday() == 3 // Wed
    assert d2026.iso_weekday() == 3
    assert d2026.day_of_year() == 364
    assert str.eq(d2026.to_date_str(), "2026-12-30")
    assert str.eq(d2026.to_time_str(), "15:45:30")
    assert DateTime.from_unix_sec(d2026.to_unix_sec()).year == 2026

    // Exhaustive daily roundtrip across 202 years (1899-01-01 .. 2101-12-31, >74,000 days)
    let start_day = datetime.days_from_civil(1899, 1, 1)
    let end_day = datetime.days_from_civil(2101, 12, 31)
    var z = start_day
    while z <= end_day {
        let dt = datetime.civil_from_days(z)
        assert dt.is_valid()
        assert datetime.days_from_civil(dt.year, dt.month, dt.day) == z
        z += 1
    }

    // Current UTC wall clock sanity
    let now = DateTime.now_utc()
    assert now.is_valid()
    assert now.year >= 2025
    assert now.to_unix_sec() > 1700000000
}

test "std.datetime: ISO-8601 & RFC 7231 HTTP-date parsing, timezones & roundtrips" {
    // Date-only ISO-8601
    let d_only = DateTime.parse_iso8601("2026-12-30")
    assert d_only.is_valid()
    assert d_only.year == 2026 && d_only.month == 12 && d_only.day == 30
    assert d_only.hour == 0 && d_only.minute == 0 && d_only.second == 0 && d_only.offset_secs == 0

    // UTC with nanoseconds
    let dt_ns = DateTime.parse_iso8601("2026-12-30T19:21:05.123456789Z")
    assert dt_ns.is_valid()
    assert dt_ns.year == 2026 && dt_ns.month == 12 && dt_ns.day == 30
    assert dt_ns.hour == 19 && dt_ns.minute == 21 && dt_ns.second == 5
    assert dt_ns.nanos == 123_456_789
    assert dt_ns.offset_secs == 0
    assert str.eq(dt_ns.to_iso8601(), "2026-12-30T19:21:05Z")
    assert str.eq(dt_ns.to_iso8601_ms(), "2026-12-30T19:21:05.123Z")

    // Positive timezone offset +08:00
    let dt_p8 = DateTime.parse_iso8601("2026-12-30T08:30:00.5+08:00")
    assert dt_p8.is_valid()
    assert dt_p8.hour == 8 && dt_p8.minute == 30 && dt_p8.nanos == 500_000_000
    assert dt_p8.offset_secs == 28800
    assert str.eq(dt_p8.to_iso8601(), "2026-12-30T08:30:00+08:00")
    assert str.eq(dt_p8.to_iso8601_ms(), "2026-12-30T08:30:00.500+08:00")

    let dt_p8_utc = dt_p8.to_utc()
    assert dt_p8_utc.year == 2026 && dt_p8_utc.month == 12 && dt_p8_utc.day == 30
    assert dt_p8_utc.hour == 0 && dt_p8_utc.minute == 30 && dt_p8_utc.second == 0
    assert dt_p8_utc.nanos == 500_000_000 && dt_p8_utc.offset_secs == 0
    assert dt_p8_utc.to_unix_sec() == dt_p8.to_unix_sec()

    // Negative timezone offset -05:30 crossing midnight
    let dt_m530 = DateTime.parse_iso8601("2026-01-01T02:00:00-05:30")
    assert dt_m530.is_valid()
    assert dt_m530.offset_secs == -19800
    assert str.eq(dt_m530.to_iso8601(), "2026-01-01T02:00:00-05:30")
    let dt_m530_utc = dt_m530.to_utc()
    assert dt_m530_utc.year == 2026 && dt_m530_utc.month == 1 && dt_m530_utc.day == 1
    assert dt_m530_utc.hour == 7 && dt_m530_utc.minute == 30
    let back_m530 = dt_m530_utc.with_offset_secs(-19800)
    assert back_m530.hour == 2 && back_m530.minute == 0 && back_m530.offset_secs == -19800
    assert back_m530.to_unix_sec() == dt_m530.to_unix_sec()

    // Shifting across year boundary with add_secs / add_days
    let nye = DateTime.parse_iso8601("2025-12-31T23:59:50Z")
    let nyd = nye.add_secs(15)
    assert nyd.year == 2026 && nyd.month == 1 && nyd.day == 1
    assert nyd.hour == 0 && nyd.minute == 0 && nyd.second == 5
    assert nyd.diff_secs(nye) == 15

    // Invalid ISO-8601 cases
    assert !DateTime.parse_iso8601("").is_valid()
    assert !DateTime.parse_iso8601("1900-02-29").is_valid()
    assert !DateTime.parse_iso8601("2026-13-01").is_valid()
    assert !DateTime.parse_iso8601("2026-01-01T24:00:00Z").is_valid()
    assert !DateTime.parse_iso8601("2026-01-01T12:00:00.Z").is_valid()
    assert !DateTime.parse_iso8601("2026-01-01T12:00:00+25:00").is_valid()
    assert !DateTime.parse_iso8601("2026-01-01T12:00:00Zextra").is_valid()

    // RFC 7231 IMF-fixdate HTTP date roundtrip
    let http_str = "Wed, 21 Oct 2015 07:28:00 GMT"
    let hdt = DateTime.parse_http_date(http_str)
    assert hdt.is_valid()
    assert hdt.year == 2015 && hdt.month == 10 && hdt.day == 21
    assert hdt.hour == 7 && hdt.minute == 28 && hdt.second == 0
    assert hdt.weekday() == 3 // Wed
    assert str.eq(hdt.to_http_date(), http_str)

    // Non-UTC DateTime converts to GMT for HTTP header
    let hdt_jst = hdt.with_offset_secs(9 * 3600)
    assert hdt_jst.hour == 16
    assert str.eq(hdt_jst.to_http_date(), http_str)

    // Epoch HTTP date
    let ep_http = DateTime.from_unix_sec(0).to_http_date()
    assert str.eq(ep_http, "Thu, 01 Jan 1970 00:00:00 GMT")
    assert DateTime.parse_http_date(ep_http).to_unix_sec() == 0

    // Invalid HTTP dates
    assert !DateTime.parse_http_date("Wed, 21 Oct 2015 07:28:00 UTC").is_valid()
    assert !DateTime.parse_http_date("Foo, 21 Oct 2015 07:28:00 GMT").is_valid()
    assert !DateTime.parse_http_date("Wed, 29 Feb 1900 07:28:00 GMT").is_valid()
    assert !DateTime.parse_http_date("short").is_valid()
}

// ===========================================================================
// 2. std.sort — 100K Radix Sort, PDQSort, Quickselect, f64, StrVec, sort_by
// ===========================================================================

test "std.sort: 100,000 random 64-bit i64s (11-bit LSD radix path) asc & desc" {
    let n: i64 = 100_000
    var v = Vec.with_capacity(n)
    var st: i64 = 0x123456789ABCDEF
    var xor_before: i64 = 0
    var sum_before: i64 = 0
    var i: i64 = 0
    while i < n {
        st = lcg_next(st)
        v.push(st)
        xor_before = xor_before ^ st
        sum_before = bits.add_wrap(sum_before, st)
        i += 1
    }

    sort.asc(mut v)
    assert sort.is_sorted(v)
    var xor_after: i64 = 0
    var sum_after: i64 = 0
    i = 0
    while i < n {
        xor_after = xor_after ^ v[i]
        sum_after = bits.add_wrap(sum_after, v[i])
        i += 1
    }
    assert xor_after == xor_before
    assert sum_after == sum_before
    assert v[0] < 0 && v[n - 1] > 0

    // Now sort same 100,000 elements descending
    sort.desc(mut v)
    i = 1
    while i < n {
        assert v[i - 1] >= v[i]
        i += 1
    }
    assert v[0] > 0 && v[n - 1] < 0
}

test "std.sort: 8-bit radix (4096), PDQSort (500), adversarial & extreme i64s" {
    // 8-bit LSD radix path (2048 <= n < 8192)
    var v8 = Vec.with_capacity(4096)
    var st: i64 = 987654321
    var x8: i64 = 0
    var i: i64 = 0
    while i < 4096 {
        st = lcg_next(st)
        v8.push(st)
        x8 = x8 ^ st
        i += 1
    }
    sort.asc(mut v8)
    assert sort.is_sorted(v8)
    var x8_after: i64 = 0
    i = 0
    while i < 4096 { x8_after = x8_after ^ v8[i]; i += 1 }
    assert x8_after == x8

    // PDQSort path (n = 500)
    var vp = Vec.with_capacity(500)
    i = 0
    while i < 500 {
        st = lcg_next(st)
        vp.push(st)
        i += 1
    }
    sort.asc(mut vp)
    assert sort.is_sorted(vp)
    sort.desc(mut vp)
    i = 1
    while i < 500 { assert vp[i - 1] >= vp[i]; i += 1 }

    // Already sorted, reverse-sorted, all-equal (both PDQSort & Radix sizes)
    var eq_s = Vec.with_capacity(600)
    i = 0
    while i < 600 { eq_s.push(42); i += 1 }
    sort.asc(mut eq_s)
    assert sort.is_sorted(eq_s) && eq_s[0] == 42 && eq_s[599] == 42

    var eq_l = Vec.with_capacity(10000)
    i = 0
    while i < 10000 { eq_l.push(-7); i += 1 }
    sort.asc(mut eq_l)
    assert sort.is_sorted(eq_l) && eq_l[0] == -7 && eq_l[9999] == -7

    var rev_s = Vec.with_capacity(1000)
    i = 0
    while i < 1000 { rev_s.push(1000 - i); i += 1 }
    sort.asc(mut rev_s)
    assert sort.is_sorted(rev_s) && rev_s[0] == 1 && rev_s[999] == 1000

    var rev_l = Vec.with_capacity(12000)
    i = 0
    while i < 12000 { rev_l.push(12000 - i); i += 1 }
    sort.asc(mut rev_l)
    assert sort.is_sorted(rev_l) && rev_l[0] == 1 && rev_l[11999] == 12000

    // Adversarial organ-pipe (0..750..0 for PDQSort, 0..10000..0 for Radix)
    var pipe_s = Vec.with_capacity(1500)
    i = 0
    while i < 750 { pipe_s.push(i); i += 1 }
    while i < 1500 { pipe_s.push(1499 - i); i += 1 }
    sort.asc(mut pipe_s)
    assert sort.is_sorted(pipe_s) && pipe_s[0] == 0 && pipe_s[1] == 0 && pipe_s[1499] == 749

    var pipe_l = Vec.with_capacity(20000)
    i = 0
    while i < 10000 { pipe_l.push(i); i += 1 }
    while i < 20000 { pipe_l.push(19999 - i); i += 1 }
    sort.asc(mut pipe_l)
    assert sort.is_sorted(pipe_l) && pipe_l[0] == 0 && pipe_l[19999] == 9999

    // Negative + I64_MIN + I64_MAX extremes (both PDQSort & Radix)
    let i64_min: i64 = 1 << 63
    let i64_max: i64 = 0x7FFFFFFFFFFFFFFF
    var ext = Vec.new()
    ext.push(0)
    ext.push(i64_max)
    ext.push(-1)
    ext.push(i64_min)
    ext.push(1)
    ext.push(i64_min + 1)
    ext.push(i64_max - 1)
    ext.push(-999999999999)
    ext.push(999999999999)
    sort.asc(mut ext)
    assert sort.is_sorted(ext)
    assert ext[0] == i64_min
    assert ext[1] == i64_min + 1
    assert ext[3] == -1 && ext[4] == 0 && ext[5] == 1
    assert ext[7] == i64_max - 1 && ext[8] == i64_max

    // Extremes inside 3000-element radix vector
    var ext_r = Vec.with_capacity(3000)
    i = 0
    while i < 3000 {
        let m = i % 6
        if m == 0 { ext_r.push(i64_max) }
        else if m == 1 { ext_r.push(i64_min) }
        else if m == 2 { ext_r.push(-1) }
        else if m == 3 { ext_r.push(0) }
        else if m == 4 { ext_r.push(1) }
        else { ext_r.push(i64_min + 1) }
        i += 1
    }
    sort.asc(mut ext_r)
    assert sort.is_sorted(ext_r)
    assert ext_r[0] == i64_min && ext_r[499] == i64_min
    assert ext_r[500] == i64_min + 1
    assert ext_r[2999] == i64_max
    sort.desc(mut ext_r)
    assert ext_r[0] == i64_max && ext_r[2999] == i64_min

    // Empty & singleton
    var empty_v = Vec.new()
    sort.asc(mut empty_v)
    assert sort.is_sorted(empty_v)
    var one_v = Vec.new()
    one_v.push(77)
    sort.asc(mut one_v)
    assert sort.is_sorted(one_v) && one_v[0] == 77
}

test "std.sort: nth_element, binary_search, lower_bound, upper_bound" {
    let n: i64 = 1001
    var orig = Vec.with_capacity(n)
    var st: i64 = 424242
    var i: i64 = 0
    while i < n {
        st = lcg_next(st)
        orig.push(st % 50000)
        i += 1
    }
    var sorted = Vec.with_capacity(n)
    i = 0
    while i < n { sorted.push(orig[i]); i += 1 }
    sort.asc(mut sorted)

    // Test min (0), median (500), 3/4 (750), max (1000)
    var q0 = Vec.with_capacity(n)
    var qm = Vec.with_capacity(n)
    var q3 = Vec.with_capacity(n)
    var qn = Vec.with_capacity(n)
    i = 0
    while i < n {
        q0.push(orig[i])
        qm.push(orig[i])
        q3.push(orig[i])
        qn.push(orig[i])
        i += 1
    }
    assert sort.nth_element(mut q0, 0) == sorted[0]
    let med = sort.nth_element(mut qm, 500)
    assert med == sorted[500]
    i = 0
    while i < 500 { assert qm[i] <= med; i += 1 }
    i = 501
    while i < n { assert qm[i] >= med; i += 1 }
    assert sort.nth_element(mut q3, 750) == sorted[750]
    assert sort.nth_element(mut qn, n - 1) == sorted[n - 1]

    // Binary search / lower_bound / upper_bound on array with duplicates
    var b = Vec.new()
    b.push(10); b.push(20); b.push(20); b.push(20); b.push(30); b.push(50)
    assert sort.binary_search(b, 10) == 0
    let idx20 = sort.binary_search(b, 20)
    assert idx20 >= 1 && idx20 <= 3 && b[idx20] == 20
    assert sort.binary_search(b, 50) == 5
    assert sort.binary_search(b, 25) == -1
    assert sort.binary_search(b, 0) == -1
    assert sort.binary_search(b, 99) == -1

    assert sort.lower_bound(b, 20) == 1
    assert sort.upper_bound(b, 20) == 4
    assert sort.lower_bound(b, 25) == 4
    assert sort.upper_bound(b, 25) == 4
    assert sort.lower_bound(b, 0) == 0
    assert sort.lower_bound(b, 100) == 6
    assert sort.upper_bound(b, 100) == 6
}

test "std.sort: sort_f64_asc/desc (IEEE-754 totalOrder), sort_str_asc/desc & sort_by" {
    // IEEE-754 totalOrder special values:
    // -NaN < -Inf < -3.5 < -0.0 < +0.0 < +0.5 < +3.5 < +Inf < +NaN
    let neg_nan = math.f64_from_bits(-2251799813685248) // 0xFFF8000000000000
    let neg_inf = math.f64_from_bits(-4503599627370496) // 0xFFF0000000000000
    let neg_zero = math.f64_from_bits(1 << 63)          // 0x8000000000000000
    let pos_zero = 0.0
    let pos_inf = math.f64_from_bits(0x7FF0000000000000)
    let pos_nan = math.f64_from_bits(0x7FF8000000000000)

    var vf = Vec[f64].new()
    vf.push(3.5)
    vf.push(pos_nan)
    vf.push(pos_zero)
    vf.push(neg_inf)
    vf.push(-3.5)
    vf.push(neg_zero)
    vf.push(pos_inf)
    vf.push(neg_nan)
    vf.push(0.5)

    sort.sort_f64_asc(mut vf)
    assert math.f64_to_bits(vf[0]) == math.f64_to_bits(neg_nan)
    assert math.f64_to_bits(vf[1]) == math.f64_to_bits(neg_inf)
    assert math.fabs(vf[2] + 3.5) < 1.0e-12
    assert math.f64_to_bits(vf[3]) == math.f64_to_bits(neg_zero)
    assert math.f64_to_bits(vf[4]) == math.f64_to_bits(pos_zero)
    assert math.fabs(vf[5] - 0.5) < 1.0e-12
    assert math.fabs(vf[6] - 3.5) < 1.0e-12
    assert math.f64_to_bits(vf[7]) == math.f64_to_bits(pos_inf)
    assert math.f64_to_bits(vf[8]) == math.f64_to_bits(pos_nan)

    sort.sort_f64_desc(mut vf)
    assert math.f64_to_bits(vf[0]) == math.f64_to_bits(pos_nan)
    assert math.f64_to_bits(vf[1]) == math.f64_to_bits(pos_inf)
    assert math.f64_to_bits(vf[4]) == math.f64_to_bits(pos_zero)
    assert math.f64_to_bits(vf[5]) == math.f64_to_bits(neg_zero)
    assert math.f64_to_bits(vf[8]) == math.f64_to_bits(neg_nan)

    // Large Vec[f64] (radix float path: 4000 elements)
    var vfl = Vec[f64].with_capacity(4000)
    var st: i64 = 1337
    var i: i64 = 0
    while i < 4000 {
        st = lcg_next(st)
        vfl.push(((st % 100000) as f64) * 0.01)
        i += 1
    }
    sort.sort_f64_asc(mut vfl)
    i = 1
    while i < 4000 {
        assert vfl[i - 1] <= vfl[i]
        i += 1
    }

    // 3-way PDQSort on StrVec (empty, long common prefixes, duplicates, UTF-8)
    var sv = StrVec.new()
    sv.push("prefix_12345678_z")
    sv.push("banana")
    sv.push("")
    sv.push("prefix_12345678_a")
    sv.push("apple")
    sv.push("banana")
    sv.push("prefix_12345678")
    sv.push("alpha")
    sv.push("a")
    sv.push("aa")
    sort.sort_str_asc(mut sv)
    assert str.eq(sv.get(0), "")
    assert str.eq(sv.get(1), "a")
    assert str.eq(sv.get(2), "aa")
    assert str.eq(sv.get(3), "alpha")
    assert str.eq(sv.get(4), "apple")
    assert str.eq(sv.get(5), "banana")
    assert str.eq(sv.get(6), "banana")
    assert str.eq(sv.get(7), "prefix_12345678")
    assert str.eq(sv.get(8), "prefix_12345678_a")
    assert str.eq(sv.get(9), "prefix_12345678_z")

    sort.sort_str_desc(mut sv)
    assert str.eq(sv.get(0), "prefix_12345678_z")
    assert str.eq(sv.get(9), "")

    // Larger StrVec (600 strings with many duplicates)
    var svl = StrVec.with_capacity(600)
    i = 0
    while i < 600 {
        st = lcg_next(st)
        let bucket = math.abs(st % 50)
        svl.push(str.concat("item_long_prefix_", str.from_i64(bucket)))
        i += 1
    }
    sort.sort_str_asc(mut svl)
    i = 1
    while i < 600 {
        assert str.cmp(svl.get(i - 1), svl.get(i)) <= 0
        i += 1
    }

    // Generic comparator sort_by
    var vb = Vec.new()
    vb.push(-5); vb.push(2); vb.push(-1); vb.push(0); vb.push(4); vb.push(-2); vb.push(1)
    sort.sort_by(mut vb, cmp_abs_asc)
    assert vb[0] == 0
    assert vb[1] == -1 && vb[2] == 1
    assert vb[3] == -2 && vb[4] == 2
    assert vb[5] == 4 && vb[6] == -5

    // Organ-pipe with custom descending comparator (500 elements)
    var vc = Vec.with_capacity(500)
    i = 0
    while i < 250 { vc.push(i); i += 1 }
    while i < 500 { vc.push(499 - i); i += 1 }
    sort.sort_by(mut vc, cmp_desc_i64)
    i = 1
    while i < 500 { assert vc[i - 1] >= vc[i]; i += 1 }
    assert vc[0] == 249 && vc[499] == 0

    // Sort by mod 10 (heavy duplicates) & all-equal comparator
    sort.sort_by(mut vc, cmp_mod10)
    i = 1
    while i < 500 {
        let m0 = vc[i - 1] % 10
        let m1 = vc[i] % 10
        assert m0 <= m1
        i += 1
    }
    sort.sort_by(mut vc, cmp_all_equal)
    assert vc.len() == 500
}

// ===========================================================================
// 3. std.enc — RFC 4648 Hex, Base64, Base64URL, Base32 & 64 KiB Roundtrip
// ===========================================================================

test "std.enc: RFC 4648 Hex, Base64, Base64URL & Base32 test vectors" {
    // --- Hex (RFC 4648 §8 / §10) ---
    assert str.eq(enc.hex_encode_str(""), "")
    assert str.eq(enc.hex_encode_str("f"), "66")
    assert str.eq(enc.hex_encode_str("fo"), "666f")
    assert str.eq(enc.hex_encode_str("foo"), "666f6f")
    assert str.eq(enc.hex_encode_str("foob"), "666f6f62")
    assert str.eq(enc.hex_encode_str("fooba"), "666f6f6261")
    assert str.eq(enc.hex_encode_str("foobar"), "666f6f626172")
    assert str.eq(enc.hex_decode("666F6f626172").to_str(), "foobar")
    assert enc.hex_decode("").len() == 0

    // All 256 byte values
    var all256 = Bytes.with_capacity(256)
    var b: i64 = 0
    while b < 256 { all256.push(b); b += 1 }
    let all256_hex = enc.hex_encode_bytes(all256)
    assert str.len(all256_hex) == 512
    assert enc.hex_decode_valid(all256_hex)
    assert bytes_eq(enc.hex_decode(all256_hex), all256)

    // Hex validation edge cases
    assert enc.hex_decode_valid("")
    assert enc.hex_decode_valid("0123456789abcdefABCDEF")
    assert !enc.hex_decode_valid("abc")       // odd length
    assert !enc.hex_decode_valid("0g")        // non-hex
    assert !enc.hex_decode_valid("01234567zz")
    assert enc.hex_decode("0g").len() == 0
    assert enc.hex_decode("abc").len() == 0

    // --- Base64 Standard (RFC 4648 §4 / §10) ---
    assert str.eq(enc.base64_encode_str(""), "")
    assert str.eq(enc.base64_encode_str("f"), "Zg==")
    assert str.eq(enc.base64_encode_str("fo"), "Zm8=")
    assert str.eq(enc.base64_encode_str("foo"), "Zm9v")
    assert str.eq(enc.base64_encode_str("foob"), "Zm9vYg==")
    assert str.eq(enc.base64_encode_str("fooba"), "Zm9vYmE=")
    assert str.eq(enc.base64_encode_str("foobar"), "Zm9vYmFy")

    assert enc.base64_decode("").len() == 0
    assert str.eq(enc.base64_decode("Zg==").to_str(), "f")
    assert str.eq(enc.base64_decode("Zm8=").to_str(), "fo")
    assert str.eq(enc.base64_decode("Zm9v").to_str(), "foo")
    assert str.eq(enc.base64_decode("Zm9vYg==").to_str(), "foob")
    assert str.eq(enc.base64_decode("Zm9vYmE=").to_str(), "fooba")
    assert str.eq(enc.base64_decode("Zm9vYmFy").to_str(), "foobar")
    // Unpadded standard Base64 decode also supported
    assert str.eq(enc.base64_decode("Zg").to_str(), "f")
    assert str.eq(enc.base64_decode("Zm8").to_str(), "fo")
    // Reject invalid Base64
    assert enc.base64_decode("A").len() == 0
    assert enc.base64_decode("Zg===").len() == 0
    assert enc.base64_decode("Zm=v").len() == 0
    assert enc.base64_decode("!!!!").len() == 0

    // --- Base64URL (RFC 4648 §5, padded & unpadded!) ---
    // 0xFB = 111110_11, 0xFF = 1111_1111, 0xBF = 10_111111 -> 62(+), 63(/), 62(+), 63(/)
    var b_sym = Bytes.new()
    b_sym.push(0xFB); b_sym.push(0xFF); b_sym.push(0xBF)
    assert str.eq(enc.base64_encode_bytes(b_sym), "+/+/")
    assert str.eq(enc.base64url_encode_bytes(b_sym), "-_-_")
    assert bytes_eq(enc.base64_decode("+/+/"), b_sym)
    assert bytes_eq(enc.base64_decode("-_-_"), b_sym)
    assert bytes_eq(enc.base64_decode("+_-/"), b_sym)
    assert bytes_eq(enc.base64url_decode("-_-_"), b_sym)
    assert bytes_eq(enc.base64_decode("-_8="), enc.hex_decode("fbff"))
    assert bytes_eq(enc.base64url_decode("-_8"), enc.hex_decode("fbff"))
    assert enc.base64url_decode("+/8=").len() == 0

    // 0xFB = 111110_11, 0xEF = 1110_1111, 0xFE = 11_111110 -> 62(+), 62(+), 63(/), 62(+)
    var b_sym2 = Bytes.new()
    b_sym2.push(0xFB); b_sym2.push(0xEF); b_sym2.push(0xFE)
    assert str.eq(enc.base64_encode_bytes(b_sym2), "++/+")
    assert str.eq(enc.base64url_encode_bytes(b_sym2), "--_-")
    assert bytes_eq(enc.base64url_decode("--_-"), b_sym2)

    assert str.eq(enc.base64url_encode_str(""), "")
    assert str.eq(enc.base64url_encode_str("f"), "Zg")
    assert str.eq(enc.base64url_encode_str("fo"), "Zm8")
    assert str.eq(enc.base64url_encode_str("foo"), "Zm9v")
    assert str.eq(enc.base64url_encode_str("foobar"), "Zm9vYmFy")
    // Base64URL decode handles BOTH unpadded and padded!
    assert str.eq(enc.base64url_decode("Zg").to_str(), "f")
    assert str.eq(enc.base64url_decode("Zg==").to_str(), "f")
    assert str.eq(enc.base64url_decode("Zm8").to_str(), "fo")
    assert str.eq(enc.base64url_decode("Zm8=").to_str(), "fo")
    // Invalid Base64URL rejected
    assert enc.base64url_decode("+/+/").len() == 0
    assert enc.base64url_decode("A").len() == 0
    assert enc.base64url_decode("Zg===").len() == 0

    // --- RFC 4648 §6 / §10 Base32 ---
    assert str.eq(enc.base32_encode_str(""), "")
    assert str.eq(enc.base32_encode_str("f"), "MY======")
    assert str.eq(enc.base32_encode_str("fo"), "MZXQ====")
    assert str.eq(enc.base32_encode_str("foo"), "MZXW6===")
    assert str.eq(enc.base32_encode_str("foob"), "MZXW6YQ=")
    assert str.eq(enc.base32_encode_str("fooba"), "MZXW6YTB")
    assert str.eq(enc.base32_encode_str("foobar"), "MZXW6YTBOI======")

    assert enc.base32_decode("").len() == 0
    assert str.eq(enc.base32_decode("MY======").to_str(), "f")
    assert str.eq(enc.base32_decode("MZXQ====").to_str(), "fo")
    assert str.eq(enc.base32_decode("MZXW6===").to_str(), "foo")
    assert str.eq(enc.base32_decode("MZXW6YQ=").to_str(), "foob")
    assert str.eq(enc.base32_decode("MZXW6YTB").to_str(), "fooba")
    assert str.eq(enc.base32_decode("MZXW6YTBOI======").to_str(), "foobar")
    // Unpadded & lowercase Base32 decode
    assert str.eq(enc.base32_decode("my").to_str(), "f")
    assert str.eq(enc.base32_decode("mzxw6ytboi").to_str(), "foobar")
    // Invalid Base32 rejected
    assert enc.base32_decode("M").len() == 0
    assert enc.base32_decode("MZX").len() == 0
    assert enc.base32_decode("MZXW6Y").len() == 0
    assert enc.base32_decode("0189====").len() == 0
    assert enc.base32_decode("MY=====").len() == 0
}

test "std.enc: 64 KiB & unaligned tail binary roundtrips for Hex, Base64, Base64URL, Base32" {
    // Test exact 64 KiB (65536) plus lengths hitting all mod-3 and mod-5 tails (65535..65540)
    var sz: i64 = 65535
    while sz <= 65540 {
        var raw = Bytes.with_capacity(sz)
        var st: i64 = 0xCAFEBABE + sz
        var i: i64 = 0
        while i < sz {
            st = lcg_next(st)
            raw.push(bits.lshr(st, 56) & 255)
            i += 1
        }

        // Hex roundtrip
        let hx = enc.hex_encode_bytes(raw)
        assert str.len(hx) == sz * 2
        assert enc.hex_decode_valid(hx)
        assert bytes_eq(enc.hex_decode(hx), raw)

        // Base64 roundtrip
        let b64 = enc.base64_encode_bytes(raw)
        assert bytes_eq(enc.base64_decode(b64), raw)

        // Base64URL roundtrip (unpadded)
        let b64u = enc.base64url_encode_bytes(raw)
        assert bytes_eq(enc.base64url_decode(b64u), raw)

        // Base32 roundtrip
        let b32 = enc.base32_encode_bytes(raw)
        assert bytes_eq(enc.base32_decode(b32), raw)

        sz += 1
    }
}

test "std.enc: wide blocks and tails reject invalid symbols and misplaced padding" {
    assert enc.base64_decode("Zm9vYmFy====").len() == 0
    assert enc.base64_decode("Zm9vYmFyZg==Zm9v").len() == 0
    assert enc.base64_decode("Zm9vYmFyZg=").len() == 0
    assert enc.base64url_decode("Zm9vYmF+").len() == 0
    assert enc.base64url_decode("Zm9vYmF/").len() == 0
    assert enc.base32_decode("MZXW6YTB========").len() == 0
    assert enc.base32_decode("MZXW6YTBMY=====Z").len() == 0
    assert enc.base32_decode("MZXW6YTBMZX=====").len() == 0
    assert enc.hex_decode("22222222ß").len() == 0
    assert enc.base64_decode("Zm9vYmπ").len() == 0
    assert enc.base32_decode("MZXW6Yπ").len() == 0
}

test "std.enc: large UTF-8 strings use the same alphabets as byte buffers" {
    let text = str.repeat("Grace π 雨", 8192)
    let raw = Bytes.from_str(text)
    assert str.eq(enc.hex_encode_str(text), enc.hex_encode_bytes(raw))
    assert str.eq(enc.base64_encode_str(text), enc.base64_encode_bytes(raw))
    assert str.eq(enc.base64url_encode_str(text), enc.base64url_encode_bytes(raw))
    assert str.eq(enc.base32_encode_str(text), enc.base32_encode_bytes(raw))
    assert str.eq(enc.base64_decode(enc.base64url_encode_str(text)).to_str(), text)
    assert str.eq(enc.base32_decode(enc.base32_encode_str(text)).to_str(), text)
}

test "std.datetime: parity with std.time & extended ISO-8601 forms" {
    // Cross-check pure-Grace calendar formatting against std.time across key epochs
    var epochs = Vec.new()
    epochs.push(-86400)        // 1969-12-31T00:00:00Z
    epochs.push(-1)            // 1969-12-31T23:59:59Z
    epochs.push(0)             // 1970-01-01T00:00:00Z
    epochs.push(951782400)     // 2000-02-29T00:00:00Z
    epochs.push(1445412480)    // 2015-10-21T07:28:00Z
    epochs.push(1709164800)    // 2024-02-29T00:00:00Z
    epochs.push(1798632000)    // 2026-12-30T12:00:00Z
    epochs.push(2147483647)    // 2038-01-19T03:14:07Z
    var i: i64 = 0
    while i < epochs.len() {
        let ts = epochs[i]
        let dt = DateTime.from_unix_sec(ts)
        assert str.eq(dt.to_iso8601(), time.format_iso8601(ts))
        assert str.eq(dt.to_http_date(), time.format_http_date(ts))
        assert DateTime.parse_iso8601(dt.to_iso8601()).to_unix_sec() == ts
        assert DateTime.parse_http_date(dt.to_http_date()).to_unix_sec() == ts
        i += 1
    }

    // Extended ISO-8601 variants: naive, space sep, lowercase t/z, >9 frac digits, +HHMM, -HH, BCE
    let naive = DateTime.parse_iso8601("2026-12-30 19:21:05")
    assert naive.is_valid() && naive.hour == 19 && naive.minute == 21 && naive.second == 5
    let lower = DateTime.parse_iso8601("2026-12-30t19:21:05.123456789999z")
    assert lower.is_valid() && lower.nanos == 123_456_789 && lower.offset_secs == 0
    let hhmm = DateTime.parse_iso8601("2026-12-30T12:00:00+0900")
    assert hhmm.is_valid() && hhmm.offset_secs == 32400
    let hh_only = DateTime.parse_iso8601("2026-12-30T12:00:00-05")
    assert hh_only.is_valid() && hh_only.offset_secs == -18000
    let bce = DateTime.parse_iso8601("-0001-12-31T23:59:59Z")
    assert bce.is_valid() && bce.year == -1 && bce.month == 12 && bce.day == 31
    assert DateTime.from_unix_sec(bce.to_unix_sec()).year == -1
}

test "std.sort: sparse-bit radix, subnormal f64 radix, UTF-8 StrVec & nth_element edges" {
    // High-bit-only radix keys (exercises constant low-pass skipping!)
    var hi_v = Vec.with_capacity(10000)
    var st: i64 = 777777
    var i: i64 = 0
    while i < 10000 {
        st = lcg_next(st)
        hi_v.push((st & 511) << 44)
        i += 1
    }
    sort.asc(mut hi_v)
    assert sort.is_sorted(hi_v)
    sort.desc(mut hi_v)
    i = 1
    while i < 10000 { assert hi_v[i - 1] >= hi_v[i]; i += 1 }

    // Low-bit-only single-pass radix (values in 0..100 -> only 1 pass active -> copies back from tmp!)
    var lo_v = Vec.with_capacity(10000)
    i = 0
    while i < 10000 {
        st = lcg_next(st)
        lo_v.push(st & 63)
        i += 1
    }
    sort.asc(mut lo_v)
    assert sort.is_sorted(lo_v) && lo_v[0] == 0 && lo_v[9999] == 63

    // Large Vec[f64] radix path including -NaN, -Inf, negative subnormal, -0.0, +0.0, +subnormal, +Inf, +NaN
    let neg_nan = math.f64_from_bits(-2251799813685248)
    let neg_inf = math.f64_from_bits(-4503599627370496)
    let neg_sub = math.f64_from_bits((1 << 63) | 1)
    let neg_zero = math.f64_from_bits(1 << 63)
    let pos_sub = math.f64_from_bits(1)
    let pos_inf = math.f64_from_bits(0x7FF0000000000000)
    let pos_nan = math.f64_from_bits(0x7FF8000000000000)
    var vf = Vec[f64].with_capacity(2500)
    vf.push(pos_nan)
    vf.push(pos_sub)
    vf.push(neg_zero)
    vf.push(0.0)
    vf.push(neg_sub)
    vf.push(neg_inf)
    vf.push(pos_inf)
    vf.push(neg_nan)
    i = 8
    while i < 2500 {
        st = lcg_next(st)
        vf.push(((st % 10000) as f64) + 0.25)
        i += 1
    }
    sort.sort_f64_asc(mut vf)
    assert math.f64_to_bits(vf[0]) == math.f64_to_bits(neg_nan)
    assert math.f64_to_bits(vf[1]) == math.f64_to_bits(neg_inf)
    assert math.f64_to_bits(vf[2498]) == math.f64_to_bits(pos_inf)
    assert math.f64_to_bits(vf[2499]) == math.f64_to_bits(pos_nan)
    // Verify negative subnormal < -0.0 < +0.0 < positive subnormal in exact order
    var pos_neg_sub: i64 = -1
    var pos_neg_z: i64 = -1
    var pos_pos_z: i64 = -1
    var pos_pos_sub: i64 = -1
    i = 0
    while i < 2500 {
        let bits_i = math.f64_to_bits(vf[i])
        if bits_i == math.f64_to_bits(neg_sub) { pos_neg_sub = i }
        if bits_i == math.f64_to_bits(neg_zero) { pos_neg_z = i }
        if bits_i == 0 { pos_pos_z = i }
        if bits_i == 1 { pos_pos_sub = i }
        i += 1
    }
    assert pos_neg_sub >= 0 && pos_neg_sub < pos_neg_z
    assert pos_neg_z < pos_pos_z && pos_pos_z < pos_pos_sub

    // UTF-8 multi-byte strings & empty/singleton StrVec
    var sv_empty = StrVec.new()
    sort.sort_str_asc(mut sv_empty)
    assert sv_empty.len() == 0

    var sv_utf8 = StrVec.new()
    sv_utf8.push("🚀")
    sv_utf8.push("é")
    sv_utf8.push("z")
    sv_utf8.push("日本語")
    sv_utf8.push("~")
    sv_utf8.push("ñ")
    sort.sort_str_asc(mut sv_utf8)
    i = 1
    while i < sv_utf8.len() {
        assert str.cmp(sv_utf8.get(i - 1), sv_utf8.get(i)) <= 0
        i += 1
    }

    // nth_element edge cases: empty, out-of-range, singleton, all-equal
    var e = Vec.new()
    assert sort.nth_element(mut e, 0) == 0
    var s1 = Vec.new()
    s1.push(-99)
    assert sort.nth_element(mut s1, 0) == -99
    assert sort.nth_element(mut s1, -1) == 0
    assert sort.nth_element(mut s1, 1) == 0
    var all_eq = Vec.with_capacity(2000)
    i = 0
    while i < 2000 { all_eq.push(12345); i += 1 }
    assert sort.nth_element(mut all_eq, 1000) == 12345
}

test "std.enc: round trips over binary inputs of every length from 0 to 64" {
    var len: i64 = 0
    while len <= 64 {
        var raw = Bytes.with_capacity(len)
        var st: i64 = 0x55AA55AA + len * 31
        var i: i64 = 0
        while i < len {
            st = lcg_next(st)
            raw.push(bits.lshr(st, 56) & 255)
            i += 1
        }

        let hx = enc.hex_encode_bytes(raw)
        assert str.len(hx) == len * 2
        assert enc.hex_decode_valid(hx)
        assert bytes_eq(enc.hex_decode(hx), raw)

        let b64 = enc.base64_encode_bytes(raw)
        assert str.len(b64) == ((len + 2) / 3) * 4
        assert bytes_eq(enc.base64_decode(b64), raw)

        let b64u = enc.base64url_encode_bytes(raw)
        assert str.len(b64u) == (len * 4 + 2) / 3
        assert bytes_eq(enc.base64url_decode(b64u), raw)
        // Also test manually padded Base64URL decode!
        let rem4 = str.len(b64u) & 3
        let b64u_pad = if rem4 == 2 {
            str.concat(b64u, "==")
        } else if rem4 == 3 {
            str.concat(b64u, "=")
        } else {
            b64u
        }
        assert bytes_eq(enc.base64url_decode(b64u_pad), raw)

        // Base32 padded, unpadded, and lowercased roundtrip
        let b32 = enc.base32_encode_bytes(raw)
        assert bytes_eq(enc.base32_decode(b32), raw)
        assert bytes_eq(enc.base32_decode(str.to_lower(b32)), raw)
        let b32_unpad = str.replace_all(b32, "=", "")
        assert bytes_eq(enc.base32_decode(b32_unpad), raw)

        len += 1
    }
}
